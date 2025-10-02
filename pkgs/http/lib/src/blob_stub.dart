// Copyright (c) 2024, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

abstract final class Blob {
  Blob._();

  int get size =>
      throw UnsupportedError('Blob is not supported on this platform');
}

extension BlobToByteStream on Blob {
  Stream<List<int>> toStream() {
    throw UnsupportedError('This platform does not support Blobs');
  }
}
