import 'io_types_stub.dart';

bool get isAndroidPlatform => false;

Future<String?> readTextFileIfExists(String path) async => null;

({int size, int modifiedMs})? statFileSyncIfExists(String path) => null;

Future<void> deleteFileIfExists(File file) async {}

String describeFileSystemError(
  FileSystemException e, {
  required bool isAndroid,
}) =>
    e.message;
