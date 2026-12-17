import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

class ParsedAudioMetadata {
  final String? title;
  final String? artist;
  final String? album;
  final String? albumArtist;
  final int trackNumber;
  final int durationMs;

  const ParsedAudioMetadata({
    this.title,
    this.artist,
    this.album,
    this.albumArtist,
    this.trackNumber = 0,
    this.durationMs = 0,
  });
}

/// Pure-Dart audio tag reader supporting MP3 (ID3v2.2/2.3/2.4 + ID3v1),
/// FLAC (STREAMINFO + VORBIS_COMMENT), OGG (Vorbis comments), OPUS (OpusTags),
/// and M4A/MP4 (moov/udta/meta/ilst).
/// Returns null title/artist/album when metadata is absent so callers can fall back to filename.
class LocalTagReader {
  static Future<Uint8List?> readCoverArt(File file) async {
    final ext = p.extension(file.path).toLowerCase();
    if (ext != '.mp3' && ext != '.flac' && ext != '.ogg' && ext != '.opus' && ext != '.m4a') {
      return null;
    }
    try {
      final raf = await file.open();
      try {
        final fileLen = await raf.length();
        if (fileLen <= 0) return null;
        // Read up to 2 MiB from the start of the file to cover embedded cover art.
        final headLen = fileLen < 2097152 ? fileLen : 2097152;
        final head = await raf.read(headLen);
        final headCover = parseCoverArtBytes(head, ext: ext);
        if (headCover != null) return headCover;

        // Non-faststart M4A files may store the moov atom at the end of the file.
        if (ext == '.m4a' && fileLen > headLen) {
          final tailLen = fileLen < 2097152 ? fileLen : 2097152;
          await raf.setPosition(fileLen - tailLen);
          final tail = await raf.read(tailLen);
          return parseCoverArtBytes(tail, ext: ext);
        }
        return null;
      } finally {
        await raf.close();
      }
    } catch (_) {
      return null;
    }
  }

  static Uint8List? parseCoverArtBytes(Uint8List head, {required String ext}) {
    switch (ext.toLowerCase()) {
      case '.mp3':
        return _parseMp3Cover(head);
      case '.flac':
        return _parseFlacCover(head);
      case '.ogg':
        return _parseOggCover(head);
      case '.opus':
        return _parseOpusCover(head);
      case '.m4a':
        return _parseM4aCover(head);
      default:
        return null;
    }
  }

  static Future<ParsedAudioMetadata> readFile(File file) async {
    final ext = p.extension(file.path).toLowerCase();
    try {
      final raf = await file.open();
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

        final parsed = parseBytes(head, ext: ext, tail: tail);
        if (ext == '.m4a' &&
            fileLen > headLen &&
            parsed.title == null &&
            parsed.artist == null &&
            parsed.album == null &&
            parsed.durationMs == 0) {
          final tailLen = fileLen < 262144 ? fileLen : 262144;
          await raf.setPosition(fileLen - tailLen);
          final m4aTail = await raf.read(tailLen);
          return parseBytes(m4aTail, ext: ext);
        }
        return parsed;
      } finally {
        await raf.close();
      }
    } catch (_) {
      return const ParsedAudioMetadata();
    }
  }

  static ParsedAudioMetadata parseBytes(
    Uint8List head, {
    required String ext,
    Uint8List? tail,
  }) {
    switch (ext.toLowerCase()) {
      case '.mp3':
        return _parseMp3(head, tail);
      case '.flac':
        return _parseFlac(head);
      case '.ogg':
        return _parseOgg(head);
      case '.opus':
        return _parseOpus(head);
      case '.m4a':
        return _parseM4a(head);
      default:
        return const ParsedAudioMetadata();
    }
  }

  static ParsedAudioMetadata _parseMp3(Uint8List head, Uint8List? tail) {
    String? title;
    String? artist;
    String? album;
    String? albumArtist;
    int trackNumber = 0;

    // 1. Parse ID3v2 header if present.
    if (head.length >= 10 &&
        head[0] == 0x49 && // 'I'
        head[1] == 0x44 && // 'D'
        head[2] == 0x33) { // '3'
      final majorVersion = head[3];
      final flags = head[5];
      final tagSize = _synchsafe32(head, 6);
      var offset = 10;
      final end = (10 + tagSize) < head.length ? (10 + tagSize) : head.length;

      // Skip extended header if present (bit 6).
      if ((flags & 0x40) != 0 && offset + 4 <= end) {
        final extSize = majorVersion == 4
            ? _synchsafe32(head, offset)
            : _uint32BE(head, offset);
        offset += majorVersion == 4 ? extSize : (4 + extSize);
      }

      if (majorVersion == 2) {
        while (offset + 6 <= end) {
          if (head[offset] == 0) break;
          final frameId = latin1.decode(head.sublist(offset, offset + 3), allowInvalid: true);
          final frameSize = (head[offset + 3] << 16) | (head[offset + 4] << 8) | head[offset + 5];
          offset += 6;
          if (frameSize <= 0 || offset + frameSize > end) break;
          final payload = head.sublist(offset, offset + frameSize);
          offset += frameSize;
          final text = _decodeId3Text(payload);
          if (frameId == 'TT2' && text.isNotEmpty) title ??= text;
          if (frameId == 'TP1' && text.isNotEmpty) artist ??= text;
          if (frameId == 'TP2' && text.isNotEmpty) albumArtist ??= text;
          if (frameId == 'TAL' && text.isNotEmpty) album ??= text;
          if (frameId == 'TRK' && trackNumber == 0) trackNumber = _parseTrackNum(text);
        }
      } else if (majorVersion == 3 || majorVersion == 4) {
        while (offset + 10 <= end) {
          if (head[offset] == 0) break;
          final frameId = latin1.decode(head.sublist(offset, offset + 4), allowInvalid: true);
          final frameSize = majorVersion == 4
              ? _synchsafe32(head, offset + 4)
              : _uint32BE(head, offset + 4);
          offset += 10;
          if (frameSize <= 0 || offset + frameSize > end) break;
          final payload = head.sublist(offset, offset + frameSize);
          offset += frameSize;
          final text = _decodeId3Text(payload);
          if (frameId == 'TIT2' && text.isNotEmpty) title ??= text;
          if (frameId == 'TPE1' && text.isNotEmpty) artist ??= text;
          if (frameId == 'TPE2' && text.isNotEmpty) albumArtist ??= text;
          if (frameId == 'TALB' && text.isNotEmpty) album ??= text;
          if (frameId == 'TRCK' && trackNumber == 0) trackNumber = _parseTrackNum(text);
        }
      }
    }

    // 2. Fallback to ID3v1 trailer ("TAG", 128 bytes) for any missing fields.
    final v1 = tail ?? (head.length >= 128 ? head.sublist(head.length - 128) : null);
    if (v1 != null &&
        v1.length >= 128 &&
        v1[0] == 0x54 && // 'T'
        v1[1] == 0x41 && // 'A'
        v1[2] == 0x47) { // 'G'
      final v1Title = _cleanNulls(latin1.decode(v1.sublist(3, 33), allowInvalid: true));
      final v1Artist = _cleanNulls(latin1.decode(v1.sublist(33, 63), allowInvalid: true));
      final v1Album = _cleanNulls(latin1.decode(v1.sublist(63, 93), allowInvalid: true));
      if (title == null && v1Title.isNotEmpty) title = v1Title;
      if (artist == null && v1Artist.isNotEmpty) artist = v1Artist;
      if (album == null && v1Album.isNotEmpty) album = v1Album;
      if (trackNumber == 0 && v1[125] == 0 && v1[126] > 0) {
        trackNumber = v1[126];
      }
    }

    return ParsedAudioMetadata(
      title: title,
      artist: artist,
      album: album,
      albumArtist: albumArtist,
      trackNumber: trackNumber,
    );
  }

  static ParsedAudioMetadata _parseFlac(Uint8List data) {
    if (data.length < 8 ||
        data[0] != 0x66 || // 'f'
        data[1] != 0x4C || // 'L'
        data[2] != 0x61 || // 'a'
        data[3] != 0x43) { // 'C'
      return const ParsedAudioMetadata();
    }

    String? title;
    String? artist;
    String? album;
    String? albumArtist;
    int trackNumber = 0;
    int durationMs = 0;

    var offset = 4;
    while (offset + 4 <= data.length) {
      final header = data[offset];
      final isLast = (header & 0x80) != 0;
      final blockType = header & 0x7F;
      final blockLen = (data[offset + 1] << 16) | (data[offset + 2] << 8) | data[offset + 3];
      offset += 4;
      if (offset + blockLen > data.length) break;

      if (blockType == 0 && blockLen >= 18) {
        // STREAMINFO: bytes 10..17 contain 20-bit sampleRate, 3-bit channels, 5-bit bps, 36-bit totalSamples.
        final b = data.sublist(offset + 10, offset + 18);
        final sampleRate = (b[0] << 12) | (b[1] << 4) | ((b[2] & 0xF0) >> 4);
        final totalSamples = ((b[3] & 0x0F) << 32) |
            (b[4] << 24) |
            (b[5] << 16) |
            (b[6] << 8) |
            b[7];
        if (sampleRate > 0 && totalSamples > 0) {
          durationMs = (totalSamples * 1000) ~/ sampleRate;
        }
      } else if (blockType == 4) {
        // VORBIS_COMMENT
        final comments = _parseVorbisComments(data.sublist(offset, offset + blockLen));
        title ??= comments['TITLE'];
        artist ??= comments['ARTIST'];
        album ??= comments['ALBUM'];
        albumArtist ??= comments['ALBUMARTIST'] ?? comments['ALBUM ARTIST'];
        if (trackNumber == 0 && comments['TRACKNUMBER'] != null) {
          trackNumber = _parseTrackNum(comments['TRACKNUMBER']!);
        }
      }

      offset += blockLen;
      if (isLast) break;
    }

    return ParsedAudioMetadata(
      title: title,
      artist: artist,
      album: album,
      albumArtist: albumArtist,
      trackNumber: trackNumber,
      durationMs: durationMs,
    );
  }

  static ParsedAudioMetadata _parseOgg(Uint8List data) {
    // Locate Vorbis comment header signature: 0x03 'v' 'o' 'r' 'b' 'i' 's'
    const sig = [0x03, 0x76, 0x6F, 0x72, 0x62, 0x69, 0x73];
    final payload = _extractOggCommentPayload(data, sig);
    if (payload == null) {
      return const ParsedAudioMetadata();
    }
    final comments = _parseVorbisComments(payload);
    return ParsedAudioMetadata(
      title: comments['TITLE'],
      artist: comments['ARTIST'],
      album: comments['ALBUM'],
      albumArtist: comments['ALBUMARTIST'] ?? comments['ALBUM ARTIST'],
      trackNumber: comments['TRACKNUMBER'] != null ? _parseTrackNum(comments['TRACKNUMBER']!) : 0,
    );
  }

  static ParsedAudioMetadata _parseOpus(Uint8List data) {
    // Locate OpusTags header signature: 'O' 'p' 'u' 's' 'T' 'a' 'g' 's'
    const sig = [0x4F, 0x70, 0x75, 0x73, 0x54, 0x61, 0x67, 0x73];
    final payload = _extractOggCommentPayload(data, sig);
    if (payload == null) {
      return const ParsedAudioMetadata();
    }
    final comments = _parseVorbisComments(payload);
    return ParsedAudioMetadata(
      title: comments['TITLE'],
      artist: comments['ARTIST'],
      album: comments['ALBUM'],
      albumArtist: comments['ALBUMARTIST'] ?? comments['ALBUM ARTIST'],
      trackNumber: comments['TRACKNUMBER'] != null ? _parseTrackNum(comments['TRACKNUMBER']!) : 0,
    );
  }

  static ParsedAudioMetadata _parseM4a(Uint8List data) {
    final moovRange = _findMp4Atom(data, 0, data.length, const [0x6D, 0x6F, 0x6F, 0x76]);
    if (moovRange == null) return const ParsedAudioMetadata();

    int durationMs = 0;
    final mvhdRange = _findMp4Atom(data, moovRange.contentStart, moovRange.end, const [0x6D, 0x76, 0x68, 0x64]);
    if (mvhdRange != null) {
      final s = mvhdRange.contentStart;
      final end = mvhdRange.end;
      if (s < end) {
        final version = data[s];
        if (version == 0 && s + 20 <= end) {
          final timeScale = _uint32BE(data, s + 12);
          final dur = _uint32BE(data, s + 16);
          if (timeScale > 0 && dur > 0) {
            durationMs = (dur * 1000) ~/ timeScale;
          }
        } else if (version == 1 && s + 32 <= end) {
          final timeScale = _uint32BE(data, s + 20);
          final hi = _uint32BE(data, s + 24);
          final lo = _uint32BE(data, s + 28);
          final dur = (hi << 32) | lo;
          if (timeScale > 0 && dur > 0) {
            durationMs = (dur * 1000) ~/ timeScale;
          }
        }
      }
    }

    String? title;
    String? artist;
    String? album;
    String? albumArtist;
    int trackNumber = 0;

    final ilstRange = _findMp4Ilst(data, moovRange);
    if (ilstRange != null) {
      var pos = ilstRange.contentStart;
      while (pos + 8 <= ilstRange.end) {
        final atom = _readMp4AtomHeader(data, pos, ilstRange.end);
        if (atom == null) break;
        final payload = _extractMp4IlstDataPayload(data, atom.contentStart, atom.end);
        if (payload != null) {
          if (_atomTypeEquals(data, pos + 4, const [0xA9, 0x6E, 0x61, 0x6D])) {
            final v = _cleanNulls(utf8.decode(payload, allowMalformed: true));
            if (v.isNotEmpty) title ??= v;
          } else if (_atomTypeEquals(data, pos + 4, const [0xA9, 0x41, 0x52, 0x54])) {
            final v = _cleanNulls(utf8.decode(payload, allowMalformed: true));
            if (v.isNotEmpty) artist ??= v;
          } else if (_atomTypeEquals(data, pos + 4, const [0xA9, 0x61, 0x6C, 0x62])) {
            final v = _cleanNulls(utf8.decode(payload, allowMalformed: true));
            if (v.isNotEmpty) album ??= v;
          } else if (_atomTypeEquals(data, pos + 4, const [0x61, 0x41, 0x52, 0x54])) {
            final v = _cleanNulls(utf8.decode(payload, allowMalformed: true));
            if (v.isNotEmpty) albumArtist ??= v;
          } else if (_atomTypeEquals(data, pos + 4, const [0x74, 0x72, 0x6B, 0x6E])) {
            if (trackNumber == 0 && payload.length >= 4) {
              final trk = (payload[2] << 8) | payload[3];
              if (trk > 0) trackNumber = trk;
            }
          }
        }
        pos = atom.end;
      }
    }

    return ParsedAudioMetadata(
      title: title,
      artist: artist,
      album: album,
      albumArtist: albumArtist,
      trackNumber: trackNumber,
      durationMs: durationMs,
    );
  }

  static Map<String, String> _parseVorbisComments(Uint8List data) {
    final result = <String, String>{};
    if (data.length < 8) return result;
    final vendorLen = _uint32LE(data, 0);
    var offset = 4 + vendorLen;
    if (offset + 4 > data.length) return result;
    final count = _uint32LE(data, offset);
    offset += 4;
    for (var i = 0; i < count; i++) {
      if (offset + 4 > data.length) break;
      final len = _uint32LE(data, offset);
      offset += 4;
      if (len < 0 || offset + len > data.length) break;
      final entry = utf8.decode(data.sublist(offset, offset + len), allowMalformed: true);
      offset += len;
      final eq = entry.indexOf('=');
      if (eq > 0) {
        final key = entry.substring(0, eq).toUpperCase().trim();
        final val = entry.substring(eq + 1).trim();
        if (val.isNotEmpty && !result.containsKey(key)) {
          result[key] = val;
        }
      }
    }
    return result;
  }

  static String _decodeId3Text(Uint8List payload) {
    if (payload.isEmpty) return '';
    final encoding = payload[0];
    final bytes = payload.sublist(1);
    if (bytes.isEmpty) return '';

    switch (encoding) {
      case 0: // ISO-8859-1
        return _cleanNulls(latin1.decode(bytes, allowInvalid: true));
      case 1: // UTF-16 with BOM
        return _cleanNulls(_decodeUtf16WithBom(bytes));
      case 2: // UTF-16BE without BOM
        return _cleanNulls(_decodeUtf16(bytes, littleEndian: false));
      case 3: // UTF-8
        return _cleanNulls(utf8.decode(bytes, allowMalformed: true));
      default:
        return _cleanNulls(utf8.decode(payload, allowMalformed: true));
    }
  }

  static String _decodeUtf16WithBom(Uint8List bytes) {
    if (bytes.length < 2) return '';
    var littleEndian = false;
    var start = 0;
    if (bytes[0] == 0xFF && bytes[1] == 0xFE) {
      littleEndian = true;
      start = 2;
    } else if (bytes[0] == 0xFE && bytes[1] == 0xFF) {
      littleEndian = false;
      start = 2;
    }
    return _decodeUtf16(bytes.sublist(start), littleEndian: littleEndian);
  }

  static String _decodeUtf16(Uint8List bytes, {required bool littleEndian}) {
    final codeUnits = <int>[];
    for (var i = 0; i + 1 < bytes.length; i += 2) {
      final unit = littleEndian
          ? (bytes[i] | (bytes[i + 1] << 8))
          : ((bytes[i] << 8) | bytes[i + 1]);
      if (unit == 0) break;
      codeUnits.add(unit);
    }
    return String.fromCharCodes(codeUnits);
  }

  static String _cleanNulls(String s) {
    final nul = s.indexOf('\u0000');
    final trimmed = nul >= 0 ? s.substring(0, nul) : s;
    return trimmed.trim();
  }

  static int _parseTrackNum(String raw) {
    final slash = raw.indexOf('/');
    final part = (slash >= 0 ? raw.substring(0, slash) : raw).trim();
    return int.tryParse(part) ?? 0;
  }

  static int _synchsafe32(Uint8List b, int offset) =>
      ((b[offset] & 0x7F) << 21) |
      ((b[offset + 1] & 0x7F) << 14) |
      ((b[offset + 2] & 0x7F) << 7) |
      (b[offset + 3] & 0x7F);

  static int _uint32BE(Uint8List b, int offset) =>
      (b[offset] << 24) | (b[offset + 1] << 16) | (b[offset + 2] << 8) | b[offset + 3];

  static int _uint32LE(Uint8List b, int offset) =>
      b[offset] | (b[offset + 1] << 8) | (b[offset + 2] << 16) | (b[offset + 3] << 24);

  static Uint8List? _parseMp3Cover(Uint8List head) {
    if (head.length < 10 || head[0] != 0x49 || head[1] != 0x44 || head[2] != 0x33) {
      return null;
    }
    final majorVersion = head[3];
    final flags = head[5];
    final tagSize = _synchsafe32(head, 6);
    var offset = 10;
    final end = (10 + tagSize) < head.length ? (10 + tagSize) : head.length;

    if ((flags & 0x40) != 0 && offset + 4 <= end) {
      final extSize = majorVersion == 4 ? _synchsafe32(head, offset) : _uint32BE(head, offset);
      offset += majorVersion == 4 ? extSize : (4 + extSize);
    }

    if (majorVersion == 2) {
      while (offset + 6 <= end) {
        if (head[offset] == 0) break;
        final frameId = latin1.decode(head.sublist(offset, offset + 3), allowInvalid: true);
        final frameSize = (head[offset + 3] << 16) | (head[offset + 4] << 8) | head[offset + 5];
        offset += 6;
        if (frameSize <= 0 || offset + frameSize > end) break;
        final payload = head.sublist(offset, offset + frameSize);
        offset += frameSize;
        if (frameId == 'PIC') {
          final img = _extractId3v22Pic(payload);
          if (img != null) return img;
        }
      }
    } else if (majorVersion == 3 || majorVersion == 4) {
      while (offset + 10 <= end) {
        if (head[offset] == 0) break;
        final frameId = latin1.decode(head.sublist(offset, offset + 4), allowInvalid: true);
        final frameSize = majorVersion == 4
            ? _synchsafe32(head, offset + 4)
            : _uint32BE(head, offset + 4);
        offset += 10;
        if (frameSize <= 0 || offset + frameSize > end) break;
        final payload = head.sublist(offset, offset + frameSize);
        offset += frameSize;
        if (frameId == 'APIC') {
          final img = _extractId3Apic(payload);
          if (img != null) return img;
        }
      }
    }
    return null;
  }

  static Uint8List? _extractId3v22Pic(Uint8List payload) {
    if (payload.length < 6) return null;
    final encoding = payload[0];
    // 1 byte encoding + 3 bytes image format + 1 byte picture type + null-terminated description
    final descStart = 5;
    final imgStart = _skipNullTerminated(payload, descStart, encoding);
    if (imgStart < 0 || imgStart >= payload.length) return null;
    return payload.sublist(imgStart);
  }

  static Uint8List? _extractId3Apic(Uint8List payload) {
    if (payload.length < 4) return null;
    final encoding = payload[0];
    var pos = 1;
    // Skip MIME type (always ISO-8859-1 null-terminated)
    while (pos < payload.length && payload[pos] != 0) {
      pos++;
    }
    pos++; // skip null terminator
    if (pos >= payload.length) return null;
    pos++; // skip picture type byte
    final imgStart = _skipNullTerminated(payload, pos, encoding);
    if (imgStart < 0 || imgStart >= payload.length) return null;
    return payload.sublist(imgStart);
  }

  static int _skipNullTerminated(Uint8List data, int start, int encoding) {
    if (start >= data.length) return -1;
    if (encoding == 1 || encoding == 2) {
      var pos = start;
      while (pos + 1 < data.length) {
        if (data[pos] == 0 && data[pos + 1] == 0) {
          return pos + 2;
        }
        pos += 2;
      }
      return -1;
    }
    var pos = start;
    while (pos < data.length && data[pos] != 0) {
      pos++;
    }
    return pos < data.length ? pos + 1 : -1;
  }

  static Uint8List? _parseFlacCover(Uint8List data) {
    if (data.length < 8 ||
        data[0] != 0x66 ||
        data[1] != 0x4C ||
        data[2] != 0x61 ||
        data[3] != 0x43) {
      return null;
    }
    var offset = 4;
    while (offset + 4 <= data.length) {
      final header = data[offset];
      final isLast = (header & 0x80) != 0;
      final blockType = header & 0x7F;
      final blockLen = (data[offset + 1] << 16) | (data[offset + 2] << 8) | data[offset + 3];
      offset += 4;
      if (offset + blockLen > data.length) break;
      if (blockType == 6) {
        final img = _parseFlacPictureBlock(data.sublist(offset, offset + blockLen));
        if (img != null) return img;
      }
      offset += blockLen;
      if (isLast) break;
    }
    return null;
  }

  static Uint8List? _parseOggCover(Uint8List data) {
    const sig = [0x03, 0x76, 0x6F, 0x72, 0x62, 0x69, 0x73];
    final payload = _extractOggCommentPayload(data, sig);
    if (payload == null) return null;
    final comments = _parseVorbisComments(payload);
    final b64 = comments['METADATA_BLOCK_PICTURE'];
    if (b64 == null || b64.isEmpty) return null;
    try {
      return _parseFlacPictureBlock(base64Decode(b64));
    } catch (_) {
      return null;
    }
  }

  static Uint8List? _parseOpusCover(Uint8List data) {
    const sig = [0x4F, 0x70, 0x75, 0x73, 0x54, 0x61, 0x67, 0x73];
    final payload = _extractOggCommentPayload(data, sig);
    if (payload == null) return null;
    final comments = _parseVorbisComments(payload);
    final b64 = comments['METADATA_BLOCK_PICTURE'];
    if (b64 == null || b64.isEmpty) return null;
    try {
      return _parseFlacPictureBlock(base64Decode(b64));
    } catch (_) {
      return null;
    }
  }

  /// Reassembles the Ogg comment header packet containing [sig] across any
  /// continuation OggS pages, returning the Vorbis-comment payload after [sig].
  /// Falls back to a raw byte search for synthetic non-paged test buffers.
  static Uint8List? _extractOggCommentPayload(Uint8List data, List<int> sig) {
    final paged = _reassembleOggPacketAfterSig(data, sig);
    if (paged != null) return paged;

    final idx = _indexOfBytes(data, sig);
    if (idx < 0 || idx + sig.length >= data.length) return null;
    return data.sublist(idx + sig.length);
  }

  static Uint8List? _reassembleOggPacketAfterSig(Uint8List data, List<int> sig) {
    if (data.length < 27 ||
        data[0] != 0x4F ||
        data[1] != 0x67 ||
        data[2] != 0x67 ||
        data[3] != 0x53 ||
        data[4] != 0) {
      return null;
    }

    var pos = 0;
    var collecting = false;
    var targetSerial = 0;
    final builder = BytesBuilder(copy: false);

    while (pos + 27 <= data.length) {
      if (data[pos] != 0x4F ||
          data[pos + 1] != 0x67 ||
          data[pos + 2] != 0x67 ||
          data[pos + 3] != 0x53 ||
          data[pos + 4] != 0) {
        break;
      }

      final numSegments = data[pos + 26];
      final headerEnd = pos + 27 + numSegments;
      if (headerEnd > data.length) break;

      var payloadLen = 0;
      for (var i = 0; i < numSegments; i++) {
        payloadLen += data[pos + 27 + i];
      }
      final pageEnd = headerEnd + payloadLen;
      final availableEnd = pageEnd <= data.length ? pageEnd : data.length;
      final pagePayload = data.sublist(headerEnd, availableEnd);
      final serial = _uint32LE(data, pos + 14);

      if (!collecting) {
        final sigIdx = _indexOfBytes(pagePayload, sig);
        if (sigIdx >= 0 && sigIdx + sig.length <= pagePayload.length) {
          collecting = true;
          targetSerial = serial;
          builder.add(pagePayload.sublist(sigIdx + sig.length));
          if (numSegments > 0 && data[headerEnd - 1] < 255) {
            return builder.toBytes();
          }
        }
      } else if (serial == targetSerial) {
        var packetBytesOnPage = 0;
        var packetEnded = false;
        for (var i = 0; i < numSegments; i++) {
          final segLen = data[pos + 27 + i];
          packetBytesOnPage += segLen;
          if (segLen < 255) {
            packetEnded = true;
            break;
          }
        }
        final take = packetBytesOnPage <= pagePayload.length
            ? packetBytesOnPage
            : pagePayload.length;
        builder.add(pagePayload.sublist(0, take));
        if (packetEnded) {
          return builder.toBytes();
        }
      }

      if (pageEnd > data.length) break;
      pos = pageEnd;
    }

    return collecting ? builder.toBytes() : null;
  }

  static Uint8List? _parseM4aCover(Uint8List data) {
    final moovRange = _findMp4Atom(data, 0, data.length, const [0x6D, 0x6F, 0x6F, 0x76]);
    if (moovRange == null) return null;
    final ilstRange = _findMp4Ilst(data, moovRange);
    if (ilstRange == null) return null;
    var pos = ilstRange.contentStart;
    while (pos + 8 <= ilstRange.end) {
      final atom = _readMp4AtomHeader(data, pos, ilstRange.end);
      if (atom == null) break;
      if (_atomTypeEquals(data, pos + 4, const [0x63, 0x6F, 0x76, 0x72])) {
        final payload = _extractMp4IlstDataPayload(data, atom.contentStart, atom.end);
        if (payload != null && payload.isNotEmpty) return payload;
      }
      pos = atom.end;
    }
    return null;
  }

  static ({int contentStart, int end})? _findMp4Ilst(
    Uint8List data,
    ({int contentStart, int end}) moovRange,
  ) {
    final udta = _findMp4Atom(data, moovRange.contentStart, moovRange.end, const [0x75, 0x64, 0x74, 0x61]);
    if (udta == null) return null;
    final meta = _findMp4Atom(data, udta.contentStart, udta.end, const [0x6D, 0x65, 0x74, 0x61]);
    if (meta == null || meta.contentStart + 4 > meta.end) return null;
    // 'meta' is a FullBox with 4 bytes of version + flags before child atoms.
    return _findMp4Atom(data, meta.contentStart + 4, meta.end, const [0x69, 0x6C, 0x73, 0x74]);
  }

  static ({int contentStart, int end})? _findMp4Atom(
    Uint8List data,
    int start,
    int end,
    List<int> targetType,
  ) {
    var pos = start;
    while (pos + 8 <= end) {
      final atom = _readMp4AtomHeader(data, pos, end);
      if (atom == null) break;
      if (_atomTypeEquals(data, pos + 4, targetType)) {
        return atom;
      }
      pos = atom.end;
    }
    return null;
  }

  static ({int contentStart, int end})? _readMp4AtomHeader(
    Uint8List data,
    int pos,
    int limit,
  ) {
    if (pos + 8 > limit) return null;
    final size32 = _uint32BE(data, pos);
    var headerLen = 8;
    int size;
    if (size32 == 0) {
      size = limit - pos;
    } else if (size32 == 1) {
      if (pos + 16 > limit) return null;
      headerLen = 16;
      final hi = _uint32BE(data, pos + 8);
      final lo = _uint32BE(data, pos + 12);
      size = (hi << 32) | lo;
    } else {
      size = size32;
    }
    if (size < headerLen) return null;
    final atomEnd = pos + size <= limit ? pos + size : limit;
    return (contentStart: pos + headerLen, end: atomEnd);
  }

  static bool _atomTypeEquals(Uint8List data, int offset, List<int> type) {
    if (offset + 4 > data.length) return false;
    return data[offset] == type[0] &&
        data[offset + 1] == type[1] &&
        data[offset + 2] == type[2] &&
        data[offset + 3] == type[3];
  }

  static Uint8List? _extractMp4IlstDataPayload(Uint8List data, int start, int end) {
    final dataAtom = _findMp4Atom(data, start, end, const [0x64, 0x61, 0x74, 0x61]);
    if (dataAtom == null) return null;
    // 'data' atom begins with 8 bytes (4-byte type/version/flags + 4-byte locale).
    if (dataAtom.contentStart + 8 > dataAtom.end) return null;
    return data.sublist(dataAtom.contentStart + 8, dataAtom.end);
  }

  static Uint8List? _parseFlacPictureBlock(Uint8List block) {
    if (block.length < 32) return null;
    var offset = 4; // picture type
    if (offset + 4 > block.length) return null;
    final mimeLen = _uint32BE(block, offset);
    offset += 4 + mimeLen;
    if (offset + 4 > block.length) return null;
    final descLen = _uint32BE(block, offset);
    offset += 4 + descLen;
    offset += 16; // width, height, color depth, indexed colors
    if (offset + 4 > block.length) return null;
    final dataLen = _uint32BE(block, offset);
    offset += 4;
    if (dataLen <= 0 || offset + dataLen > block.length) return null;
    return block.sublist(offset, offset + dataLen);
  }

  static int _indexOfBytes(Uint8List haystack, List<int> needle) {
    if (needle.isEmpty || haystack.length < needle.length) return -1;
    for (var i = 0; i <= haystack.length - needle.length; i++) {
      var matched = true;
      for (var j = 0; j < needle.length; j++) {
        if (haystack[i + j] != needle[j]) {
          matched = false;
          break;
        }
      }
      if (matched) return i;
    }
    return -1;
  }
}
