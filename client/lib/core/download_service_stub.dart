import 'io_types_stub.dart';

Future<bool> fileExistsImpl(File file) async => false;

Future<void> verifyDirectoryWritableImpl(String targetDir) async {
  throw UnsupportedError('verifyDirectoryWritable is not supported on Web');
}
