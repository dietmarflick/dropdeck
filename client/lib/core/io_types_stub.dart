class File {
  final String path;
  const File(this.path);
}

class Directory {
  final String path;
  const Directory(this.path);
}

class FileSystemException implements Exception {
  final String message;
  final String? path;
  const FileSystemException([this.message = '', this.path]);

  @override
  String toString() => path != null ? 'FileSystemException: $message ($path)' : 'FileSystemException: $message';
}
