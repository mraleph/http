// Copyright (c) 2018, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart'
    show
        AbortController,
        HeadersInit,
        ReadableByteStreamController,
        ReadableStream,
        ReadableStreamDefaultReader,
        RequestInit,
        Response,
        window;

import 'base_client.dart';
import 'base_request.dart';
import 'exception.dart';
import 'streamed_response.dart';
import 'streamed_request.dart';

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

final bool _supportsReadableByteStream = () {
  try {
    ReadableStream(_StreamSource(type: 'bytes'));
    return true;
  } catch (e) {
    return false;
  }
}();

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

    final JSAny? requestBody;
    String? requestDuplex;

    if (request is StreamedRequest) {
      // If the user has requested body streaming then try using ReadableStream
      // as the body. This is currently only supported by Chrome we fail
      // eagerly to prevent users relying on streaming in the browsers where it
      // is not supported.
      if (!_supportsReadableByteStream) {
        _reportStreamingSupportError();
      }

      late StreamSubscription<List<int>> bodySubscription;
      requestBody = ReadableStream(
        _StreamSource(
          type: 'bytes',
          start: (ReadableByteStreamController controller) {
            bodySubscription = request.finalize().listen(
              (chunk) {
                final chunkBytes =
                    chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
                controller.enqueue(chunkBytes.toJS);
                if ((controller.desiredSize ?? 0.0) <= 0.0 &&
                    !bodySubscription.isPaused) {
                  bodySubscription.pause();
                }
              },
              onError: (Object e) => controller.error('$e'.toJS),
              onDone: () => controller.close(),
            );
          }.toJS,
          pull: () {
            if (bodySubscription.isPaused) {
              bodySubscription.resume();
            }
          }.toJS,
          cancel: () {
            bodySubscription.cancel();
          }.toJS,
        ),
      );

      // Override toString on the created readable stream. If the browser does
      // not support ReadableStream as a body it will try to stringify it
      // instead. Attaching toString allows us to intercept this and report
      // a proper error.

      (requestBody as JSObject)
          .setProperty('toString'.toJS, _reportStreamingSupportError.toJS);
      requestDuplex = 'half';
    } else {
      final bodyBytes = await request.finalize().toBytes();
      requestBody = bodyBytes.isNotEmpty ? bodyBytes.toJS : null;
    }

    try {
      final requestInit = RequestInit(
        method: request.method,
        body: requestBody,
        credentials: withCredentials ? 'include' : 'same-origin',
        headers: {
          if (request.contentLength case final contentLength?)
            'content-length': contentLength,
          for (var header in request.headers.entries) header.key: header.value,
        }.jsify()! as HeadersInit,
        signal: _abortController.signal,
        redirect: request.followRedirects ? 'follow' : 'error',
      );
      if (requestDuplex != null) {
        requestInit.duplex = requestDuplex;
      }

      final response =
          await window.fetch('${request.url}'.toJS, requestInit).toDart;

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
  }
}

Never _rethrowAsClientException(Object e, StackTrace st, BaseRequest request) {
  if (e is! ClientException) {
    var message = e.toString();
    if (message.startsWith('TypeError: ')) {
      message = message.substring('TypeError: '.length);
    }
    if (message == 'Failed to fetch') {
      // Browsers are not very forthcoming with networking errors, help
      // developer by telling them to look at the browser console and networking
      // tab.
      message += '. See browser console for more details.';
      if (request is StreamedRequest) {
        message +=
            ' Note that request streaming requires CORS, HTTP/2 or QUIC and '
            'does not support redirects (except 303) - violating these '
            'requirements will cause request to fail. Refer to StreamedRequest '
            'documentation for more compatibility info.';
      }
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

@JS()
extension type _StreamSource._(JSObject _) implements JSObject {
  external factory _StreamSource({
    JSFunction start,
    JSFunction cancel,
    JSFunction pull,
    String type,
  });
}

void _reportStreamingSupportError() {
  throw ClientException('This browser does not implement request streaming. '
      'Check StreamedRequest documentation for compatibility notes.');
}
