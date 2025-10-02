import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart';

class MultipartRequestWithProgress extends MultipartRequest {
  MultipartRequestWithProgress(
    super.method,
    super.url,
    this._onProgress,
  );

  final void Function(double progress) _onProgress;

  @override
  ByteStream finalize() {
    print("Finalizing multipart request and attaching a progress tracker to the byte stream.");
    final sourceByteStream = super.finalize();
    print("Source stream: ${sourceByteStream.runtimeType} (${sourceByteStream.hashCode}).");
    final int totalBytes = contentLength;
    int sentBytes = 0;

    final streamWithProgress = ByteStream(
      sourceByteStream.map((bytes) {
        sentBytes += bytes.length;
        _onProgress(sentBytes / totalBytes);

        return bytes;
      }),
    );
    print("Stream with progress: ${streamWithProgress.runtimeType} (${streamWithProgress.hashCode}).");

    return streamWithProgress;
  }
}

int totalDownloaded = 0;
int totalUploaded = 0;
int expectedTotal = 0;

String get statusAsString => '${totalDownloaded / expectedTotal}';
    //'total uploaded so far: ${totalUploaded} vs total downloaded ${totalDownloaded} (delta ${totalUploaded - totalDownloaded} bytes)';

Stream<List<int>> streamWithProgress(Stream<List<int>> data) {
  late final StreamController<List<int>> controller;
  StreamSubscription<List<int>>? innerSubscription;

  controller = StreamController<List<int>>(
    onListen: () {
      print('listened');
      innerSubscription = data.listen(
        (data) {
          totalUploaded += data.length;
          print(
            'forwarding chunk of data (${data.length} bytes): $statusAsString',
          );
          controller.add(data);
        },
        onDone: () {
          print('underlying stream done');
          controller.close();
        },
      );
    },
    onPause: () {
      print('paused: $statusAsString');
      innerSubscription?.pause();
    },
    onResume: () {
      print('resumed: $statusAsString');
      innerSubscription?.resume();
    },
    onCancel: () async {
      print('cancelled');
      await innerSubscription?.cancel();
      innerSubscription = null;
    },
  );
  return controller.stream;
}

Stream<List<int>> dummy({required int nChunks, required int chunkSize}) async* {
  for (var i = 0; i < nChunks; i++) {
    print('yielding chunk of ${chunkSize} bytes');
    yield Uint8List(chunkSize);
  }
}

Future<void> server(Completer<int> portCompleter) async {
  final server = await RawServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  print('server listening on ${server.port}');
  portCompleter.complete(server.port);
  await for (var conn in server) {
    await for (var event in conn) {
      switch (event) {
        case RawSocketEvent.closed:
        case RawSocketEvent.readClosed:
        case RawSocketEvent.write:
          print(event);
          break;

        case RawSocketEvent.read:
          await Future.delayed(const Duration(milliseconds: 500));
          Uint8List? chunk;
          while ((chunk = conn.read()) != null) {
            chunk!;
            totalDownloaded += chunk.length;
            print('Got ${chunk.length} bytes: $statusAsString');
          }
      }
    }
  }
}

void main(List<String> args) async {
  final useRawClient = args.contains('raw');
  final useIoClient = args.contains('io-client');

  final portCompleter = Completer<int>();
  server(portCompleter);

  final port = await portCompleter.future;

  if (useRawClient) {
    final chunk = Uint8List(128 * 1024);
    final client = await RawSocket.connect('127.0.0.1', port);
    await for (var event in client) {
      switch (event) {
        case RawSocketEvent.write:
          print('socket is ready to write: $statusAsString');

          int written = 0;
          int n;
          while ((n = client.write(chunk)) > 0) {
            written += n;
          }

          totalUploaded += written;
          print('written: $written bytes: $statusAsString');
          client.writeEventsEnabled = true;
          break;
        default:
          print('$event');
      }
    }
  } else if (useIoClient) {
    final client = HttpClient();
    try {
      final rq = await client.openUrl(
          'POST',
          Uri.parse('http://127.0.0.1:$port/upload'),
        )
        ..contentLength = -1;
      await streamWithProgress(
        File('/Users/vegorov/Downloads/Obsidian-1.8.4.dmg').openRead(),
      ).pipe(rq);
      print('pipe done');
      rq.close();
      exit(0);
    } finally {
      client.close();
    }
  } else {
    final mediaFile = File('/Users/vegorov/Downloads/Obsidian-1.8.4.dmg');
    expectedTotal = mediaFile.lengthSync();
    var request = MultipartRequestWithProgress(
      'POST',
      Uri.parse('http://127.0.0.1:$port/upload'),
      (double progress) => print('progress $progress'),
    );
    request.files.add(
      MultipartFile(
        'file',
        mediaFile.openRead(),
        mediaFile.lengthSync(),
        filename: 'xyz',
      ),
    );
    final authToken = 'token';
    request.headers.addAll({
      "Authorization": "Bearer $authToken",
      "Content-Type": "multipart/form-data",
    });

    // Execute the request.
    StreamedResponse response = await request.send();
  }
}
