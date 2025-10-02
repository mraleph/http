// Copyright (c) 2012, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:js_interop';

import 'package:web/web.dart';

export 'package:web/web.dart' show Blob;

extension BlobToByteStream on Blob {
  Stream<List<int>> toStream() async* {
    final bodyStreamReader =
        stream().getReader() as ReadableStreamDefaultReader?;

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
    } catch (e) {
      isError = true;
      rethrow;
    } finally {
      if (!isDone) {
        // catchError here is a temporary workaround for
        // http://dartbug.com/57046: an exception from cancel() will
        // clobber an exception which is currently in flight.
        await bodyStreamReader
            .cancel()
            .toDart
            .catchError((_) => null, test: (_) => isError);
      }
    }
  }
}
