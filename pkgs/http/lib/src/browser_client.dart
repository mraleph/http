// Copyright (c) 2018, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:async';
import 'dart:js_interop';

import 'package:http/src/byte_stream.dart';
import 'package:web/web.dart'
    show
        AbortController,
        Blob,
        BlobPropertyBag,
        FormData,
        HeadersInit,
        ProgressEvent,
        ReadableStreamDefaultReader,
        RequestInit,
        Response,
        XMLHttpRequest,
        XHRGetters,
        window;

import 'base_client.dart';
import 'base_request.dart';
import 'exception.dart';
import 'multipart_request.dart';
import 'streamed_response.dart';

/// Create a [BrowserClient].
///
/// Used from conditional imports, matches the definition in `client_stub.dart`.
BaseClient createClient() {
  if (const bool.fromEnvironment('no_default_http_client')) {
    throw StateError('no_default_http_client was defined but runWithClient '
        'was not used to configure a Client implementation.');
  }
  return BrowserClient();
}

/// A `package:web`-based HTTP client that runs in the browser and is backed by
/// [`window.fetch`](https://fetch.spec.whatwg.org/).
///
/// This client inherits some limitations of `window.fetch`:
///
/// - [BaseRequest.persistentConnection] is ignored;
/// - Setting [BaseRequest.followRedirects] to `false` will cause
///   [ClientException] when a redirect is encountered;
/// - The value of [BaseRequest.maxRedirects] is ignored.
///
/// Responses are streamed but requests are not. A request will only be sent
/// once all the data is available.
class BrowserClient extends BaseClient {
  final _abortController = AbortController();

  final _xhrs = <XMLHttpRequest>[];

  /// Whether to send credentials such as cookies or authorization headers for
  /// cross-site requests.
  ///
  /// Defaults to `false`.
  bool withCredentials = false;

  bool _isClosed = false;

  /// Sends an HTTP request and asynchronously returns the response.
  @override
  Future<StreamedResponse> send(BaseRequest request) async {
    if (_isClosed) {
      throw ClientException(
          'HTTP request failed. Client is already closed.', request.url);
    }

    final JSAny? body;
    final ProgressCallback? onUploadProgress;
    if (request is MultipartRequest) {
      final formData = FormData();
      for (var e in request.fields.entries) {
        formData.append(e.key, e.value.toJS);
      }
      for (var file in request.files) {
        final bodyStream = file.finalize();
        final JSAny? bodyContent;
        if (bodyStream case BlobStream(:final blob)) {
          bodyContent = blob as JSAny;
        } else {
          final bodyBytes = await bodyStream.toBytes();
          bodyContent = Blob(
            [bodyBytes.toJS].toJS,
            BlobPropertyBag(type: file.contentType.mimeType),
          );
        }

        if (file.filename case final filename?) {
          formData.append(file.field, bodyContent, filename);
        } else {
          formData.append(file.field, bodyContent);
        }
      }
      body = formData;
      onUploadProgress = request.onUploadProgress;
    } else {
      final bodyBytes = await request.finalize().toBytes();
      body = bodyBytes.isNotEmpty ? bodyBytes.toJS : null;
      onUploadProgress = null;
    }

    try {
      if (onUploadProgress != null) {
        // The user requested progress updates about upload, fallback to
        // XHR to get that information because Fetch API does not provide it.
        var xhr = XMLHttpRequest();
        var completer = Completer<StreamedResponse>();

        final reportProgress =
            Zone.current.bindUnaryCallback((ProgressEvent event) {
          onUploadProgress!(
            uploaded: event.loaded,
            total: event.lengthComputable ? event.total : null,
          );
        }).toJS;

        xhr.upload.onloadstart = reportProgress;
        xhr.upload.onprogress = reportProgress;
        xhr.upload.onloadend = reportProgress;
        xhr
          ..open(request.method, '${request.url}', true)
          ..responseType = 'arraybuffer'
          ..withCredentials = withCredentials;
        _xhrs.add(xhr);
        for (var header in request.headers.entries) {
          xhr.setRequestHeader(header.key, header.value);
        }

        unawaited(xhr.onLoad.first.then((event) {
          if (xhr.responseHeaders['content-length']
              case final contentLengthHeader
              when contentLengthHeader != null &&
                  !_digitRegex.hasMatch(contentLengthHeader)) {
            completer.completeError(ClientException(
              'Invalid content-length header [$contentLengthHeader].',
              request.url,
            ));
            return;
          }
          var body = (xhr.response as JSArrayBuffer).toDart.asUint8List();
          var responseUrl = xhr.responseURL;
          var url =
              responseUrl.isNotEmpty ? Uri.parse(responseUrl) : request.url;
          completer.complete(
            StreamedResponseV2(
              ByteStream.fromBytes(body),
              xhr.status,
              contentLength: body.length,
              request: request,
              url: url,
              headers: xhr.responseHeaders,
              reasonPhrase: xhr.statusText,
            ),
          );
        }));

        unawaited(xhr.onError.first.then((_) {
          // Unfortunately, the underlying XMLHttpRequest API doesn't expose any
          // specific information about the error itself.
          completer.completeError(
              ClientException('XMLHttpRequest error.', request.url),
              StackTrace.current);
        }));

        xhr.send(body);

        try {
          return await completer.future;
        } finally {
          _xhrs.remove(xhr);
        }
      }

      final response = await window
          .fetch(
            '${request.url}'.toJS,
            RequestInit(
              method: request.method,
              body: body,
              credentials: withCredentials ? 'include' : 'same-origin',
              headers: {
                if (request.contentLength case final contentLength?)
                  'content-length': contentLength,
                for (var header in request.headers.entries)
                  header.key: header.value,
              }.jsify()! as HeadersInit,
              signal: _abortController.signal,
              redirect: request.followRedirects ? 'follow' : 'error',
            ),
          )
          .toDart;

      final contentLengthHeader = response.headers.get('content-length');

      final contentLength = contentLengthHeader != null
          ? int.tryParse(contentLengthHeader)
          : null;

      if (contentLength == null && contentLengthHeader != null) {
        throw ClientException(
          'Invalid content-length header [$contentLengthHeader].',
          request.url,
        );
      }

      final headers = <String, String>{};
      (response.headers as _IterableHeaders)
          .forEach((String value, String header, [JSAny? _]) {
        headers[header.toLowerCase()] = value;
      }.toJS);

      return StreamedResponseV2(
        _readBody(request, response),
        response.status,
        headers: headers,
        request: request,
        contentLength: contentLength,
        url: Uri.parse(response.url),
        reasonPhrase: response.statusText,
      );
    } catch (e, st) {
      _rethrowAsClientException(e, st, request);
    }
  }

  /// Closes the client.
  ///
  /// This terminates all active requests.
  @override
  void close() {
    _isClosed = true;
    _abortController.abort();
    for (var xhr in _xhrs) {
      xhr.abort();
    }
    _xhrs.clear();
  }
}

Never _rethrowAsClientException(Object e, StackTrace st, BaseRequest request) {
  if (e is! ClientException) {
    var message = e.toString();
    if (message.startsWith('TypeError: ')) {
      message = message.substring('TypeError: '.length);
    }
    e = ClientException(message, request.url);
  }
  Error.throwWithStackTrace(e, st);
}

Stream<List<int>> _readBody(BaseRequest request, Response response) async* {
  final bodyStreamReader =
      response.body?.getReader() as ReadableStreamDefaultReader?;

  if (bodyStreamReader == null) {
    return;
  }

  var isDone = false, isError = false;
  try {
    while (true) {
      final chunk = await bodyStreamReader.read().toDart;
      if (chunk.done) {
        isDone = true;
        break;
      }
      yield (chunk.value! as JSUint8Array).toDart;
    }
  } catch (e, st) {
    isError = true;
    _rethrowAsClientException(e, st, request);
  } finally {
    if (!isDone) {
      try {
        // catchError here is a temporary workaround for
        // http://dartbug.com/57046: an exception from cancel() will
        // clobber an exception which is currently in flight.
        await bodyStreamReader
            .cancel()
            .toDart
            .catchError((_) => null, test: (_) => isError);
      } catch (e, st) {
        // If we have already encountered an error swallow the
        // error from cancel and simply let the original error to be
        // rethrown.
        if (!isError) {
          _rethrowAsClientException(e, st, request);
        }
      }
    }
  }
}

/// Workaround for `Headers` not providing a way to iterate the headers.
@JS()
extension type _IterableHeaders._(JSObject _) implements JSObject {
  external void forEach(JSFunction fn);
}

final _digitRegex = RegExp(r'^\d+$');

extension on XMLHttpRequest {
  Map<String, String> get responseHeaders {
    // from Closure's goog.net.Xhrio.getResponseHeaders.
    var headers = <String, String>{};
    var headersString = getAllResponseHeaders();
    var headersList = headersString.split('\r\n');
    for (var header in headersList) {
      if (header.isEmpty) {
        continue;
      }

      var splitIdx = header.indexOf(': ');
      if (splitIdx == -1) {
        continue;
      }
      var key = header.substring(0, splitIdx).toLowerCase();
      var value = header.substring(splitIdx + 2);
      if (headers.containsKey(key)) {
        headers[key] = '${headers[key]}, $value';
      } else {
        headers[key] = value;
      }
    }
    return headers;
  }
}
