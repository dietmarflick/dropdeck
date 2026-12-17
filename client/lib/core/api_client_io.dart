import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'api_client.dart';

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}

Future<String> computeFileSha256Impl(String filePath) async {
  final digest = await sha256.bind(File(filePath).openRead()).first;
  return digest.toString();
}

Future<Map<String, dynamic>> uploadFileImpl(
  String filePath, {
  required Uri uri,
  required Map<String, String> authHeaders,
  required String filename,
  required Map<String, dynamic> Function(int statusCode, String body) decodeBody,
  void Function(double progress)? onProgress,
}) async {
  final file = File(filePath);
  final totalBytes = await file.length();
  final req = http.StreamedRequest('POST', uri);
  req.headers.addAll(authHeaders);
  req.headers['X-Filename'] = filename;
  req.contentLength = totalBytes;

  var sent = 0;
  file.openRead().listen(
    (chunk) {
      sent += chunk.length;
      req.sink.add(chunk);
      if (totalBytes > 0 && onProgress != null) {
        onProgress((sent / totalBytes).clamp(0.0, 1.0));
      }
    },
    onDone: () => req.sink.close(),
    onError: (e) => req.sink.addError(e),
  );

  final streamedResp = await req.send();
  final resp = await http.Response.fromStream(streamedResp);
  return decodeBody(resp.statusCode, resp.body);
}

Future<String> downloadTrackImpl(
  String sha256Hex,
  String destinationPath, {
  required Uri uri,
  required Map<String, String> authHeaders,
  void Function(double progress)? onProgress,
  bool Function()? isCancelled,
}) async {
  final expectedSha = sha256Hex.trim().toLowerCase();
  final client = http.Client();
  final destinationFile = File(destinationPath);
  final partFile = File('$destinationPath.part');
  IOSink? sink;
  var sinkClosed = false;

  try {
    if (isCancelled?.call() == true) {
      throw const DownloadCancelledException();
    }
    final req = http.Request('GET', uri);
    req.headers.addAll(authHeaders);

    final streamedResp = await client.send(req);
    if (streamedResp.statusCode >= 400) {
      final bodyText = await streamedResp.stream.bytesToString();
      var msg = bodyText;
      if (bodyText.isNotEmpty) {
        try {
          final decoded = jsonDecode(bodyText);
          if (decoded is Map<String, dynamic> && decoded['error'] != null) {
            msg = decoded['error'].toString();
          }
        } catch (_) {}
      }
      throw ApiException(streamedResp.statusCode, msg);
    }

    await destinationFile.parent.create(recursive: true);
    sink = partFile.openWrite();

    final digestSink = _DigestSink();
    final hashSink = sha256.startChunkedConversion(digestSink);
    final totalBytes = streamedResp.contentLength ?? 0;
    var receivedBytes = 0;

    await for (final chunk in streamedResp.stream) {
      if (isCancelled?.call() == true) {
        hashSink.close();
        throw const DownloadCancelledException();
      }
      sink.add(chunk);
      hashSink.add(chunk);
      receivedBytes += chunk.length;
      if (totalBytes > 0 && onProgress != null) {
        onProgress((receivedBytes / totalBytes).clamp(0.0, 1.0));
      }
    }

    hashSink.close();
    await sink.flush();
    await sink.close();
    sinkClosed = true;

    if (isCancelled?.call() == true) {
      throw const DownloadCancelledException();
    }

    final actualSha = digestSink.value?.toString().toLowerCase() ?? '';
    if (actualSha.isEmpty || actualSha != expectedSha) {
      throw StateError(
        'Downloaded file SHA-256 mismatch (expected $expectedSha, got $actualSha)',
      );
    }

    if (await destinationFile.exists()) {
      await destinationFile.delete();
    }
    await partFile.rename(destinationFile.path);
    return actualSha;
  } catch (_) {
    if (sink != null && !sinkClosed) {
      try {
        await sink.close();
      } catch (_) {}
    }
    try {
      if (await partFile.exists()) {
        await partFile.delete();
      }
    } catch (_) {}
    rethrow;
  } finally {
    client.close();
  }
}
