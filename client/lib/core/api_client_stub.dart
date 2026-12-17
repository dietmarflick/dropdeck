import 'dart:typed_data';

import 'io_types_stub.dart';

Future<String> computeFileSha256Impl(File file) async {
  throw UnsupportedError('computeFileSha256 is not supported on Web');
}

Future<Map<String, dynamic>> uploadFileImpl(
  File file, {
  required Uri uri,
  required Map<String, String> authHeaders,
  required String filename,
  required Map<String, dynamic> Function(int statusCode, String body) decodeBody,
  void Function(double progress)? onProgress,
}) async {
  throw UnsupportedError('uploadFile is not supported on Web');
}

Future<String> downloadTrackImpl(
  String sha256Hex,
  File destinationFile, {
  required Uri uri,
  required Map<String, String> authHeaders,
  void Function(double progress)? onProgress,
  bool Function()? isCancelled,
}) async {
  throw UnsupportedError('downloadTrack is not supported on Web');
}
