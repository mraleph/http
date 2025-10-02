// Copyright (c) 2024, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

void startServer(int port) async {
  void p(Object v) {
    print('[on $port]: $v');
  }

  (await HttpServer.bind('localhost', port))
    ..listen((request) async {
      p('REQUEST: ${request.method} ${request.uri}');

      request.response.headers.set('Access-Control-Allow-Origin', '*');

      if (request.method == 'GET' && request.uri.path == '/index.html') {
        request.response.headers.set('Content-Type', 'text/html');
        request.response.write(File('index.html').readAsStringSync());
        await request.response.close();
        return;
      }

      request.response
        ..contentLength = 0
        ..statusCode = HttpStatus.ok;

      if (request.method == 'OPTIONS') {
        // Handle a CORS preflight request:
        // https://developer.mozilla.org/en-US/docs/Web/HTTP/CORS#preflighted_requests
        request.response.headers
          ..set('Access-Control-Allow-Methods', '*')
          ..set('Access-Control-Allow-Headers', '*');
        await request.response.close();
      } else {
        final headers = <String, List<String>>{};
        request.headers.forEach((field, value) {
          headers[field] = value;
        });

        final chunks = <List<int>>[];
        await for (var chunk in request) {
          chunks.add(chunk);
          p(chunk.length);
          await Future.delayed(const Duration(milliseconds: 100));
        }

        final body = await const Utf8Decoder()
            .bind(Stream.fromIterable(chunks))
            .fold('', (x, y) => '$x$y');
        p('got: ${body.length} bytes');
        await request.response.close();
      }
    });

  p('server started at ${port}');
}

void main() async {
  startServer(8181);
  startServer(8182);

  //unawaited(server.close());
}
