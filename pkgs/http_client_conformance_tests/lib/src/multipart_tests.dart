// Copyright (c) 2024, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:convert';

import 'package:async/async.dart';
import 'package:http/http.dart';
import 'package:http_parser/http_parser.dart' show MediaType;
import 'package:stream_channel/stream_channel.dart';
import 'package:test/test.dart';
import 'package:http/src/blob.dart';

import 'multipart_server_vm.dart'
    if (dart.library.js_interop) 'multipart_server_web.dart';

typedef BlobFactory = Future<Blob> Function(
    {required String fileName, required String content});

/// Tests that the [Client] correctly sends [MultipartRequest].
///
/// If [supportsMultipartRequest] is `false` then tests that assume that
/// multipart requests can be sent will be skipped.
void testMultipartRequests(Client client,
    {required bool supportsMultipartRequest,
    required BlobFactory? blobFactory}) async {
  group('multipart requests', () {
    late final String host;
    late final StreamChannel<Object?> httpServerChannel;
    late final StreamQueue<Object?> httpServerQueue;

    setUpAll(() async {
      httpServerChannel = await startServer();
      httpServerQueue = StreamQueue(httpServerChannel.stream);
      host = 'localhost:${await httpServerQueue.nextAsInt}';
    });
    tearDownAll(() => httpServerChannel.sink.add(null));

    test('attached file', () async {
      final request = MultipartRequest('PUT', Uri.http(host, ''),
          onUploadProgress: ({required int uploaded, int? total}) {
        print('UPLOAD($uploaded, $total)');
      });
      request.fields['field1'] = 'value1';
      request.fields['field #2'] = 'value #2';
      request.fields['\u043f\u043e\u043b\u0435 \u21163'] =
          '\u0437\u043d\u0430\u0447\u0435\u043d\u0438\u0435 \u21163';

      final files = {
        'file1': (
          content: 'Hello, World!',
          fileName: '\u0444\u0430\u0439\u043b',
          contentType: 'application/json',
          asFile: false,
        ),
        'file2': (
          content: ('0' * 1024) * 1024 * 100,
          fileName: 'SomeNewFile.json',
          contentType: null,
          asFile: true,
        ),
      };

      for (var entry in files.entries) {
        final MultipartFile multipartFile;
        if (entry.value.asFile && blobFactory != null) {
          final file = await blobFactory(
            fileName: entry.value.fileName,
            content: entry.value.content,
          );
          multipartFile = MultipartFile.fromBlob(entry.key, file);
        } else {
          multipartFile = MultipartFile.fromString(
            entry.key,
            entry.value.content,
            filename: entry.value.fileName,
            contentType: entry.value.contentType != null
                ? MediaType.parse(entry.value.contentType!)
                : null,
          );
        }
        request.files.add(multipartFile);
      }

      await client.send(request);

      final serverRequest = await httpServerQueue.next as List;
      final headers = (serverRequest[0] as Map).cast<String, List<Object?>>();
      final contentType =
          MediaType.parse(headers['content-type']!.single as String);
      final body = serverRequest[1] as String;
      expect(contentType.mimeType, equals('multipart/form-data'));
      expect(contentType.parameters, contains('boundary'));
      final data = _parseFormData(body, contentType.parameters['boundary']!);
      for (var field in request.fields.entries) {
        expect(data, contains(field.key));
        expect(data[field.key]!.content, equals(field.value));
      }
      for (var file in files.entries) {
        expect(data, contains(file.key));
        final fileData = data[file.key]!;
        expect(fileData.content, equals(file.value.content));
        if (!(file.value.asFile && blobFactory != null) &&
            file.value.contentType != null) {
          expect(fileData.contentType, startsWith(file.value.contentType!));
        }
        expect(fileData.fileName, equals(file.value.fileName));
      }
    });
  },
      skip: supportsMultipartRequest
          ? false
          : 'does not support multipart requests');
}

typedef FormFieldData = ({
  String content,
  String? fileName,
  String? contentType,
});

Map<String, FormFieldData> _parseFormData(String body, String boundary) {
  final separator = '--$boundary\r\n';
  final suffix = '--$boundary--\r\n';

  expect(body, startsWith(separator));
  expect(body, endsWith(suffix));

  body = body.substring(separator.length, body.length - suffix.length);

  final dispositionRe = RegExp(
    r'form-data; name="(?<name>[^"]*)"(; filename="(?<fileName>[^"]*)")?',
  );

  final headerRe =
      RegExp(r'^(?<name>[-\w]+): (?<value>.*)\r\n', multiLine: true);
  final result =
      <String, ({String content, String? fileName, String? contentType})>{};
  for (var part in body.split(separator)) {
    var idx = 0;
    late final content;
    final headers = <String, String>{};
    while (idx < part.length) {
      if (part.startsWith('\r\n', idx)) {
        // End of headers.
        idx += 2;
        content = part.substring(idx, part.length - 2);
        break;
      }

      final m = headerRe.matchAsPrefix(part, idx)! as RegExpMatch;
      headers[m.namedGroup('name')!.toLowerCase()] = m.namedGroup('value')!;
      idx = m.end;
    }

    final m = dispositionRe.firstMatch(headers['content-disposition']!)!;

    final name = m.namedGroup('name')!;
    final fileName = m.namedGroup('fileName');
    result[name] = (
      content: content,
      contentType: headers['content-type'],
      fileName: fileName,
    );
  }
  return result;
}
