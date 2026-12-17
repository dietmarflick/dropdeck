import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'local_tag_reader.dart';

Future<Uint8List?> readCoverArtFromPath(String path) async {
  final ext = p.extension(path).toLowerCase();
  if (ext != '.mp3' && ext != '.flac' && ext != '.ogg' && ext != '.opus' && ext != '.m4a') {
    return null;
  }
  try {
    final raf = await File(path).open();
    try {
      final fileLen = await raf.length();
      if (fileLen <= 0) return null;
      // Read up to 2 MiB from the start of the file to cover embedded cover art.
      final headLen = fileLen < 2097152 ? fileLen : 2097152;
      final head = await raf.read(headLen);
      final headCover = LocalTagReader.parseCoverArtBytes(head, ext: ext);
      if (headCover != null) return headCover;

      // Non-faststart M4A files may store the moov atom at the end of the file.
      if (ext == '.m4a' && fileLen > headLen) {
        final tailLen = fileLen < 2097152 ? fileLen : 2097152;
        await raf.setPosition(fileLen - tailLen);
        final tail = await raf.read(tailLen);
        return LocalTagReader.parseCoverArtBytes(tail, ext: ext);
      }
      return null;
    } finally {
      await raf.close();
    }
  } catch (_) {
    return null;
  }
}

Future<ParsedAudioMetadata> readMetadataFromPath(String path) async {
  final ext = p.extension(path).toLowerCase();
  try {
    final raf = await File(path).open();
    try {
      final fileLen = await raf.length();
      if (fileLen <= 0) return const ParsedAudioMetadata();

      // Read up to 256 KiB from the start of the file (covers almost all tag headers).
      final headLen = fileLen < 262144 ? fileLen : 262144;
      final head = await raf.read(headLen);

      Uint8List? tail;
      if (ext == '.mp3' && fileLen >= 128) {
        await raf.setPosition(fileLen - 128);
        tail = await raf.read(128);
      }

      final parsed = LocalTagReader.parseBytes(head, ext: ext, tail: tail);
      if (ext == '.m4a' &&
          fileLen > headLen &&
          parsed.title == null &&
          parsed.artist == null &&
          parsed.album == null &&
          parsed.durationMs == 0) {
        final tailLen = fileLen < 262144 ? fileLen : 262144;
        await raf.setPosition(fileLen - tailLen);
        final m4aTail = await raf.read(tailLen);
        return LocalTagReader.parseBytes(m4aTail, ext: ext);
      }
      return parsed;
    } finally {
      await raf.close();
    }
  } catch (_) {
    return const ParsedAudioMetadata();
  }
}
