// Copyright (c) 2012, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:async';

import 'base_client.dart';
import 'base_request.dart';
import 'byte_stream.dart';

/// An HTTP request where the request body is sent asynchronously after the
/// connection has been established and the headers have been sent.
///
/// When the request is sent via [BaseClient.send], only the headers and
/// whatever data has already been written to [StreamedRequest.sink] will be
/// sent immediately. More data will be sent as soon as it's written to
/// [StreamedRequest.sink], and when the sink is closed the request will end.
///
/// For example:
/// ```dart
/// final request = http.StreamedRequest('POST', Uri.http('example.com', ''))
///     ..contentLength = 10
///     ..sink.add([1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
///
/// // The sink must be closed to end the request.
/// // The Future returned from `close()` may not complete until after the
/// // request is sent, and it should not be awaited.
/// unawaited(request.sink.close());
/// final response = await request.send();
/// ```
///
/// # Web compatibility
///
/// [StreamedRequest] requires the browser's Fetch API implementation to support
/// `ReadableStream` as a request in body. This is currently only implemented in
/// Chrome (and other Chromium based browsers) and will not work in Firefox or
/// Safari.
///
/// Default `HttpClient` implementation in the browser (`BrowserClient`) does
/// not attempt to hide browser limitations by silently buffering the whole
/// request body in memory if streaming is not supported, it instead simply
/// rejects [StreamedRequest]. This choice is made to make developer clearly
/// aware of the limitations of the underlying platform. If buffering request
/// body in memory is an acceptable behavior developer can always use
/// non-streaming `Request` instead.
///
/// Futhermore, even in Chrome streaming requests come with a number of
/// restrictions:
///
/// * Redirects (except [`303 See Other`](https://developer.mozilla.org/en-US/docs/Web/HTTP/Status/303))
///   are not supported: the request will simply fail. Note that `303` redirects
///   are supported because they discard the body;
/// * CORS is required and streaming requests always trigger
///   a [preflight request](https://developer.mozilla.org/en-US/docs/Glossary/Preflight_request);
/// * HTTP/2 or QUIC is required. Trying to perform streaming request over
///   HTTP/1.1 will simply fail.
///
/// If any of these requirements are not satisfied request will throw a
/// `ClientException` with `Failed to fetch` message. Actual error details
/// can only be found by inspecting browser console or networking tab in
/// browser's developer tools.
///
class StreamedRequest extends BaseRequest {
  /// The sink to which to write data that will be sent as the request body.
  ///
  /// This may be safely written to before the request is sent; the data will be
  /// buffered.
  ///
  /// Closing this signals the end of the request.
  StreamSink<List<int>> get sink => _controller.sink;

  /// The controller for [sink], from which [BaseRequest] will read data for
  /// [finalize].
  final StreamController<List<int>> _controller;

  /// Creates a new streaming request.
  StreamedRequest(super.method, super.url)
      : _controller = StreamController<List<int>>(sync: true);

  /// Freezes all mutable fields and returns a single-subscription [ByteStream]
  /// that emits the data being written to [sink].
  @override
  ByteStream finalize() {
    super.finalize();
    return ByteStream(_controller.stream);
  }
}
