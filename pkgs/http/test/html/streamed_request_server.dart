// Copyright (c) 2024, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http2/http2.dart' as http2;
import 'package:http2/multiprotocol_server.dart';
import 'package:http2/transport.dart';
import 'package:stream_channel/stream_channel.dart';

/// Starts an HTTP server that captures the content type header and request
/// body.
///
/// Channel protocol:
///    On Startup:
///     - send port
///    On Request Received:
///     - send "Content-Type" header
///     - send request body
///    When Receive Anything:
///     - exit
void hybridMain(StreamChannel<Object?> channel) async {
  late MultiProtocolHttpServer server;

  final securityContext = SecurityContext()
    ..useCertificateChain('../http2/test/certificates/server_chain.pem')
    ..usePrivateKey('../http2/test/certificates/server_key.pem',
        password: 'dartdart');

  server = await MultiProtocolHttpServer.bind('localhost', 0, securityContext);

  void handleHttp11Request(HttpRequest request) async {
    print('HTTP 1.1 request: $request');
    request.response.headers.set('Access-Control-Allow-Origin', '*');
    if (request.method == 'OPTIONS') {
      // Handle a CORS preflight request:
      // https://developer.mozilla.org/en-US/docs/Web/HTTP/CORS#preflighted_requests
      request.response.headers
        ..set('Access-Control-Allow-Methods', 'POST, DELETE')
        ..set('Access-Control-Allow-Headers', 'Content-Type');
    } else {
      channel.sink.add(request.headers[HttpHeaders.contentTypeHeader]);
      try {
        final serverReceivedBody =
            await const Utf8Decoder().bind(request).fold('', (p, e) => '$p$e');
        channel.sink.add(serverReceivedBody);
      } on HttpException catch (e) {
        // The server may through if the client disconnections.
        // This can happen if there is an error in the request
        // stream.
        print('Request Body Server Exception: $e');
        return;
      }
    }
    unawaited(request.response.close());
  }

  void handleHttp2Request(http2.ServerTransportStream stream) async {
    final requestLog = [];
    await for (var message in stream.incomingMessages) {
      if (message is HeadersStreamMessage) {
        final headers = {
          for (var header in message.headers)
            utf8.decode(header.name): utf8.decode(header.value),
        };
        requestLog.add(headers);
      } else if (message is DataStreamMessage) {
        requestLog.add(message.bytes);
      }
    }

    stream.outgoingMessages.add(http2.HeadersStreamMessage([
      http2.Header.ascii(':status', '200'),
      http2.Header.ascii('Access-Control-Allow-Origin', '*'),
      http2.Header.ascii('Access-Control-Allow-Methods', 'POST, DELETE'),
      http2.Header.ascii('Access-Control-Allow-Headers', 'Content-Type'),
    ]));

    stream.outgoingMessages.add(http2.DataStreamMessage(
      utf8.encode(jsonEncode(requestLog)),
    ));

    await stream.outgoingMessages.close();
  }

  server.startServing(
    handleHttp11Request,
    handleHttp2Request,
    onError: (e, st) {
      print('server error $e\n$st\n');
    },
  );

  print('listening on ${server.port}');
  channel.sink.add(server.port);
  print('after port');
  await channel
      .stream.first; // Any writes indicates that the server should exit.
  unawaited(server.close());
}
