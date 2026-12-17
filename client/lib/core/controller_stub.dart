bool get isAndroidPlatform => false;

Future<String?> readTextFileIfExists(String path) async => null;

({int size, int modifiedMs})? statFileSyncIfExists(String path) => null;

Future<void> deleteFileIfExists(String filePath) async {}

bool isFileSystemError(Object e) => false;

String describeFileSystemError(
  Object e, {
  required bool isAndroid,
}) =>
    e.toString();
