import 'dart:io';

bool get isAndroidPlatform => Platform.isAndroid;

Future<String?> readTextFileIfExists(String path) async {
  final file = File(path);
  if (!await file.exists()) return null;
  return file.readAsString();
}

({int size, int modifiedMs})? statFileSyncIfExists(String path) {
  final file = File(path);
  if (!file.existsSync()) return null;
  final stat = file.statSync();
  return (size: stat.size, modifiedMs: stat.modified.millisecondsSinceEpoch);
}

Future<void> deleteFileIfExists(String filePath) async {
  final file = File(filePath);
  if (await file.exists()) {
    await file.delete();
  }
}

bool isFileSystemError(Object e) => e is FileSystemException;

String describeFileSystemError(
  Object e, {
  required bool isAndroid,
}) {
  if (e is! FileSystemException) return e.toString();
  final osMsg = e.osError?.message ?? '';
  final isAccessDenied = e is PathAccessException ||
      e.osError?.errorCode == 13 ||
      osMsg.toLowerCase().contains('permission denied');
  if (isAndroid && isAccessDenied) {
    return 'Android restricts deleting files created by other apps. Only tracks downloaded by DropDeck can be deleted locally on Android 11+.';
  }
  if (osMsg.isNotEmpty) return osMsg;
  return e.message;
}
