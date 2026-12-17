import 'dart:io';

import 'package:path/path.dart' as p;

Future<bool> fileExistsImpl(String filePath) => File(filePath).exists();

Future<void> verifyDirectoryWritableImpl(String targetDir) async {
  final dir = Directory(targetDir);
  await dir.create(recursive: true);
  final probe = File(
    p.join(dir.path, '.dropdeck_write_probe_${DateTime.now().microsecondsSinceEpoch}'),
  );
  await probe.writeAsBytes(const [], flush: true);
  await probe.delete();
}
