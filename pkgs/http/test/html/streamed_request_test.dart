// Copyright (c) 2024, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';

import 'package:async/async.dart';
import 'package:http/browser_client.dart';
import 'package:http/http.dart' as http;
import 'package:stream_channel/stream_channel.dart';
import 'package:test/test.dart';

Future<StreamChannel<Object?>> startServer() async =>
    spawnHybridUri('streamed_request_server.dart');

extension on StreamQueue<Object?> {
  /// When run under dart2wasm, JSON numbers are always returned as [double].
  Future<int> get nextAsInt async => ((await next) as num).toInt();
}

Stream<List<int>> slowStream() async* {
  for (var i = 0; i <= 10; i++) {
    yield [i];
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Future<void> sendBody(
    StreamSink<List<int>> sink, Stream<List<int>> bodyStream) async {
  await sink.addStream(bodyStream);
  await sink.close();
}

void main() {
  group('contentLength', () {
    late Uri serverUri;
    late StreamChannel<Object?> httpServerChannel;
    late StreamQueue<Object?> httpServerQueue;

    setUp(() async {
      httpServerChannel = await startServer();
      httpServerQueue = StreamQueue(httpServerChannel.stream);
      serverUri =
          Uri.parse('https://localhost:${await httpServerQueue.nextAsInt}');
      httpServerQueue.peek.ignore();
    });
    tearDown(() => httpServerChannel.sink.add(null));

    test("works when it's set", () async {
      var request = http.StreamedRequest('POST', serverUri)..contentLength = 10;
      unawaited(sendBody(request.sink, slowStream()));

      final response = await BrowserClient().send(request);

      final requestLog =
          jsonDecode(utf8.decode(await response.stream.toBytes()))
              as List<dynamic>;
      final headers =
          (requestLog[0] as Map<String, dynamic>).cast<String, String>();
      expect(headers[':method'], equals('POST'));
      expect(requestLog.length, equals(12));
      final allBodyBytes = requestLog.skip(1).fold(
          <int>[],
          (bytes, chunk) =>
              bytes..addAll((chunk as List<dynamic>).cast<int>()));
      expect(allBodyBytes, equals([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10]));
    });

    test("works when it's not set", () async {
      var request = http.StreamedRequest('POST', serverUri);
      unawaited(sendBody(request.sink, slowStream()));
      final response = await BrowserClient().send(request);
      final requestLog =
          jsonDecode(utf8.decode(await response.stream.toBytes()))
              as List<dynamic>;
      final headers =
          (requestLog[0] as Map<String, dynamic>).cast<String, String>();
      expect(headers[':method'], equals('POST'));
      expect(requestLog.length, equals(12));
      final allBodyBytes = requestLog.skip(1).fold(
          <int>[],
          (bytes, chunk) =>
              bytes..addAll((chunk as List<dynamic>).cast<int>()));
      expect(allBodyBytes, equals([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10]));
    });
  });
}
