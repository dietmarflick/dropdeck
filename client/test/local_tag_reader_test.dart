import 'dart:convert';
import 'dart:typed_data';

import 'package:dropdeck_client/core/local_tag_reader.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _buildId3v23(Map<String, String> frames) {
  final body = BytesBuilder();
  for (final entry in frames.entries) {
    final textBytes = utf8.encode(entry.value);
    final payloadLen = 1 + textBytes.length;
    body.add(ascii.encode(entry.key));
    body.add([
      (payloadLen >> 24) & 0xFF,
      (payloadLen >> 16) & 0xFF,
      (payloadLen >> 8) & 0xFF,
      payloadLen & 0xFF,
    ]);
    body.add([0, 0]); // flags
    body.add([3]); // UTF-8 encoding
    body.add(textBytes);
  }
  final bodyBytes = body.toBytes();
  final size = bodyBytes.length;
  final header = Uint8List.fromList([
    0x49, 0x44, 0x33, // "ID3"
    3, 0, // v2.3.0
    0, // flags
    (size >> 21) & 0x7F,
    (size >> 14) & 0x7F,
    (size >> 7) & 0x7F,
    size & 0x7F,
  ]);
  return Uint8List.fromList([...header, ...bodyBytes]);
}

Uint8List _buildId3v1({required String title, required String artist, required String album, int track = 0}) {
  final buf = Uint8List(128);
  buf.setRange(0, 3, ascii.encode('TAG'));
  final t = latin1.encode(title);
  final a = latin1.encode(artist);
  final al = latin1.encode(album);
  buf.setRange(3, 3 + t.length, t);
  buf.setRange(33, 33 + a.length, a);
  buf.setRange(63, 63 + al.length, al);
  if (track > 0) {
    buf[125] = 0;
    buf[126] = track;
  }
  return buf;
}

void main() {
  group('LocalTagReader', () {
    test('parses ID3v2.3 MP3 tags', () {
      final bytes = _buildId3v23({
        'TIT2': 'Hyperballad',
        'TPE1': 'Björk',
        'TALB': 'Post',
        'TRCK': '2/11',
      });
      final meta = LocalTagReader.parseBytes(bytes, ext: '.mp3');
      expect(meta.title, 'Hyperballad');
      expect(meta.artist, 'Björk');
      expect(meta.album, 'Post');
      expect(meta.trackNumber, 2);
    });

    test('falls back to ID3v1 when ID3v2 is absent', () {
      final head = Uint8List.fromList([0xFF, 0xFB, 0x90, 0x00, 0x00, 0x00]);
      final tail = _buildId3v1(title: 'Classic', artist: 'Retro', album: 'Tape', track: 4);
      final meta = LocalTagReader.parseBytes(head, ext: '.mp3', tail: tail);
      expect(meta.title, 'Classic');
      expect(meta.artist, 'Retro');
      expect(meta.album, 'Tape');
      expect(meta.trackNumber, 4);
    });

    test('returns empty metadata for untagged MP3 so filename is displayed', () {
      final rawMp3Frame = Uint8List.fromList([0xFF, 0xFB, 0x90, 0x64, ...List.filled(64, 0)]);
      final meta = LocalTagReader.parseBytes(rawMp3Frame, ext: '.mp3');
      expect(meta.title, isNull);
      expect(meta.artist, isNull);
      expect(meta.album, isNull);
      expect(meta.trackNumber, 0);
    });

    test('parses WAV duration from fmt and data chunks', () {
      const sampleRate = 44100;
      const byteRate = sampleRate * 4; // 16-bit stereo
      const dataSize = byteRate * 2; // 2 seconds
      final bd = ByteData(44);
      // RIFF....WAVEfmt 
      final bytes = bd.buffer.asUint8List();
      bytes.setRange(0, 4, ascii.encode('RIFF'));
      bd.setUint32(4, 36 + dataSize, Endian.little);
      bytes.setRange(8, 12, ascii.encode('WAVE'));
      bytes.setRange(12, 16, ascii.encode('fmt '));
      bd.setUint32(16, 16, Endian.little);
      bd.setUint16(20, 1, Endian.little);
      bd.setUint16(22, 2, Endian.little);
      bd.setUint32(24, sampleRate, Endian.little);
      bd.setUint32(28, byteRate, Endian.little);
      bd.setUint16(32, 4, Endian.little);
      bd.setUint16(34, 16, Endian.little);
      bytes.setRange(36, 40, ascii.encode('data'));
      bd.setUint32(40, dataSize, Endian.little);

      final meta = LocalTagReader.parseBytes(bytes, ext: '.wav');
      expect(meta.durationMs, 2000);
    });

    test('extracts ID3v2.3 APIC cover art from MP3', () {
      final fakePng = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x01, 0x02, 0x03]);
      final apicPayload = Uint8List.fromList([
        0, // ISO-8859-1
        ...ascii.encode('image/png'),
        0, // MIME null
        3, // Front cover
        0, // Empty description null
        ...fakePng,
      ]);
      final len = apicPayload.length;
      final frame = Uint8List.fromList([
        ...ascii.encode('APIC'),
        (len >> 24) & 0xFF,
        (len >> 16) & 0xFF,
        (len >> 8) & 0xFF,
        len & 0xFF,
        0, 0,
        ...apicPayload,
      ]);
      final tagSize = frame.length;
      final mp3Bytes = Uint8List.fromList([
        0x49, 0x44, 0x33, 3, 0, 0,
        (tagSize >> 21) & 0x7F,
        (tagSize >> 14) & 0x7F,
        (tagSize >> 7) & 0x7F,
        tagSize & 0x7F,
        ...frame,
      ]);

      final cover = LocalTagReader.parseCoverArtBytes(mp3Bytes, ext: '.mp3');
      expect(cover, fakePng);
    });

    test('extracts ID3v2.3 TPE2 albumArtist frame', () {
      List<int> textFrame(String id, String value) {
        final payload = [0, ...latin1.encode(value)];
        final len = payload.length;
        return [
          ...ascii.encode(id),
          (len >> 24) & 0xFF,
          (len >> 16) & 0xFF,
          (len >> 8) & 0xFF,
          len & 0xFF,
          0, 0,
          ...payload,
        ];
      }

      final frames = [
        ...textFrame('TIT2', 'Collab Song'),
        ...textFrame('TPE1', 'Guest Artist'),
        ...textFrame('TPE2', 'Main Album Artist'),
        ...textFrame('TALB', 'Collab Album'),
      ];
      final tagSize = frames.length;
      final mp3Bytes = Uint8List.fromList([
        0x49, 0x44, 0x33, 3, 0, 0,
        (tagSize >> 21) & 0x7F,
        (tagSize >> 14) & 0x7F,
        (tagSize >> 7) & 0x7F,
        tagSize & 0x7F,
        ...frames,
      ]);

      final meta = LocalTagReader.parseBytes(mp3Bytes, ext: '.mp3');
      expect(meta.title, 'Collab Song');
      expect(meta.artist, 'Guest Artist');
      expect(meta.albumArtist, 'Main Album Artist');
      expect(meta.album, 'Collab Album');
    });

    test('extracts FLAC Vorbis ALBUMARTIST comment', () {
      List<int> uint32LE(int v) => [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF];
      final comments = ['TITLE=Flac Track', 'ARTIST=Feat Artist', 'ALBUMARTIST=Primary Artist', 'ALBUM=Shared Album'];
      final vorbis = BytesBuilder()
        ..add(uint32LE(0)) // empty vendor string
        ..add(uint32LE(comments.length));
      for (final c in comments) {
        final b = utf8.encode(c);
        vorbis.add(uint32LE(b.length));
        vorbis.add(b);
      }
      final payload = vorbis.toBytes();
      final flacBytes = Uint8List.fromList([
        ...ascii.encode('fLaC'),
        0x84, // last-metadata-block flag (0x80) | VORBIS_COMMENT (4)
        (payload.length >> 16) & 0xFF,
        (payload.length >> 8) & 0xFF,
        payload.length & 0xFF,
        ...payload,
      ]);

      final meta = LocalTagReader.parseBytes(flacBytes, ext: '.flac');
      expect(meta.title, 'Flac Track');
      expect(meta.artist, 'Feat Artist');
      expect(meta.albumArtist, 'Primary Artist');
      expect(meta.album, 'Shared Album');
    });
  });
}
