Future<bool> fileExistsImpl(String filePath) async => false;

Future<void> verifyDirectoryWritableImpl(String targetDir) async {
  throw UnsupportedError('verifyDirectoryWritable is not supported on Web');
}
