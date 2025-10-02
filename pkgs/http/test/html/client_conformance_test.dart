// Copyright (c) 2022, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:http/browser_client.dart';
import 'package:http_client_conformance_tests/http_client_conformance_tests.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

void main() {
  testAll(
    BrowserClient.new,
    redirectAlwaysAllowed: true,
    canStreamRequestBody: false,
    canStreamResponseBody: true,
    canWorkInIsolates: false,
    supportsMultipartRequest: true,
    blobFactory: _blobFactory,
  );
}

Future<web.Blob> _blobFactory({
  required String fileName,
  required String content,
}) async {
  final root = await web.window.navigator.storage.getDirectory().toDart;
  final fileHandle = await root
      .getFileHandle(
        fileName,
        web.FileSystemGetFileOptions(create: true),
      )
      .toDart;
  final writable = await fileHandle.createWritable().toDart;
  await writable.write(content.toJS).toDart;
  await writable.close().toDart;
  return await fileHandle.getFile().toDart;
}
