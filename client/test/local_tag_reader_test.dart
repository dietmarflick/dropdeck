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

    test('parses OpusTags Vorbis comments and cover art', () {
      List<int> uint32LE(int v) =>
          [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF];
      List<int> uint32BE(int v) =>
          [(v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF];

      final fakePng = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x01, 0x02]);
      final picBlock = BytesBuilder()
        ..add(uint32BE(3)) // front cover
        ..add(uint32BE(9))
        ..add(ascii.encode('image/png'))
        ..add(uint32BE(0)) // empty description
        ..add(uint32BE(0))
        ..add(uint32BE(0))
        ..add(uint32BE(0))
        ..add(uint32BE(0))
        ..add(uint32BE(fakePng.length))
        ..add(fakePng);

      final comments = [
        'TITLE=Opus Song',
        'ARTIST=Opus Artist',
        'ALBUM=Opus Album',
        'ALBUMARTIST=Opus Main',
        'TRACKNUMBER=5/10',
        'METADATA_BLOCK_PICTURE=${base64Encode(picBlock.toBytes())}',
      ];
      final opus = BytesBuilder()
        ..add(ascii.encode('OggS'))
        ..add(List.filled(16, 0))
        ..add(ascii.encode('OpusTags'))
        ..add(uint32LE(0)) // vendor length
        ..add(uint32LE(comments.length));
      for (final c in comments) {
        final b = utf8.encode(c);
        opus.add(uint32LE(b.length));
        opus.add(b);
      }

      final bytes = opus.toBytes();
      final meta = LocalTagReader.parseBytes(bytes, ext: '.opus');
      expect(meta.title, 'Opus Song');
      expect(meta.artist, 'Opus Artist');
      expect(meta.album, 'Opus Album');
      expect(meta.albumArtist, 'Opus Main');
      expect(meta.trackNumber, 5);

      final cover = LocalTagReader.parseCoverArtBytes(bytes, ext: '.opus');
      expect(cover, fakePng);
    });

    test('parses multi-page Ogg OpusTags metadata and large cover art', () {
      List<int> uint32LE(int v) =>
          [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF];
      List<int> uint32BE(int v) =>
          [(v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF];

      Uint8List buildOggPage(
        List<int> payload, {
        required List<int> segments,
        required int serial,
        required int seqNo,
        int headerType = 0,
      }) {
        final header = BytesBuilder()
          ..add(ascii.encode('OggS'))
          ..addByte(0) // version
          ..addByte(headerType)
          ..add(List.filled(8, 0)) // granule
          ..add(uint32LE(serial))
          ..add(uint32LE(seqNo))
          ..add(List.filled(4, 0)) // CRC (unchecked by LocalTagReader)
          ..addByte(segments.length)
          ..add(segments)
          ..add(payload);
        return header.toBytes();
      }

      // 80 KiB image so Base64-encoded METADATA_BLOCK_PICTURE spans multiple Ogg pages.
      final largeImg = Uint8List.fromList(
        List<int>.generate(80000, (i) => (i * 31 + 7) & 0xFF),
      );
      final picBlock = BytesBuilder()
        ..add(uint32BE(3)) // front cover
        ..add(uint32BE(10))
        ..add(ascii.encode('image/jpeg'))
        ..add(uint32BE(0))
        ..add(uint32BE(0))
        ..add(uint32BE(0))
        ..add(uint32BE(0))
        ..add(uint32BE(0))
        ..add(uint32BE(largeImg.length))
        ..add(largeImg);

      final comments = [
        'TITLE=CD Track',
        'ARTIST=CD Artist',
        'ALBUM=CD Album',
        'TRACKNUMBER=1',
        'METADATA_BLOCK_PICTURE=${base64Encode(picBlock.toBytes())}',
      ];
      final commentPkt = BytesBuilder()
        ..add(ascii.encode('OpusTags'))
        ..add(uint32LE(0))
        ..add(uint32LE(comments.length));
      for (final c in comments) {
        final b = utf8.encode(c);
        commentPkt.add(uint32LE(b.length));
        commentPkt.add(b);
      }
      final pktBytes = commentPkt.toBytes();

      // Segment pktBytes into RFC 3533 Ogg pages (max 255 segments of 255 bytes per page).
      final segs = <int>[];
      var rem = pktBytes.length;
      while (rem >= 255) {
        segs.add(255);
        rem -= 255;
      }
      segs.add(rem);

      const serial = 0x12345678;
      final stream = BytesBuilder()
        ..add(buildOggPage(
          [
            ...ascii.encode('OpusHead'),
            0x01, 0x02, 0x00, 0x00, 0x80, 0xBB, 0x00, 0x00, 0x00, 0x00, 0x00,
          ],
          segments: [19],
          serial: serial,
          seqNo: 0,
          headerType: 0x02,
        ));

      var pktOff = 0;
      var segOff = 0;
      var seq = 1;
      while (segOff < segs.length) {
        final endSeg = (segOff + 255) < segs.length ? (segOff + 255) : segs.length;
        final pageSegs = segs.sublist(segOff, endSeg);
        final chunkLen = pageSegs.fold<int>(0, (a, b) => a + b);
        stream.add(buildOggPage(
          pktBytes.sublist(pktOff, pktOff + chunkLen),
          segments: pageSegs,
          serial: serial,
          seqNo: seq++,
          headerType: segOff > 0 ? 0x01 : 0x00,
        ));
        pktOff += chunkLen;
        segOff = endSeg;
      }

      final bytes = stream.toBytes();
      final meta = LocalTagReader.parseBytes(bytes, ext: '.opus');
      expect(meta.title, 'CD Track');
      expect(meta.artist, 'CD Artist');
      expect(meta.album, 'CD Album');
      expect(meta.trackNumber, 1);

      final cover = LocalTagReader.parseCoverArtBytes(bytes, ext: '.opus');
      expect(cover, largeImg);
    });

    test('parses M4A MP4 ilst metadata, mvhd duration, and covr cover art', () {
      Uint8List box(List<int> type, List<int> payload) {
        final len = 8 + payload.length;
        return Uint8List.fromList([
          (len >> 24) & 0xFF,
          (len >> 16) & 0xFF,
          (len >> 8) & 0xFF,
          len & 0xFF,
          ...type,
          ...payload,
        ]);
      }

      Uint8List dataBox(List<int> payload) =>
          box(ascii.encode('data'), [0, 0, 0, 1, 0, 0, 0, 0, ...payload]);

      // mvhd v0: 12 zero bytes + timescale(1000) + duration(185000 ms)
      final mvhdPayload = ByteData(20)
        ..setUint32(12, 1000, Endian.big)
        ..setUint32(16, 185000, Endian.big);
      final mvhd = box(ascii.encode('mvhd'), mvhdPayload.buffer.asUint8List());

      final fakeJpg = [0xFF, 0xD8, 0xFF, 0xE0];
      final ilst = box(ascii.encode('ilst'), [
        ...box([0xA9, 0x6E, 0x61, 0x6D], dataBox(utf8.encode('M4A Song'))),
        ...box([0xA9, 0x41, 0x52, 0x54], dataBox(utf8.encode('M4A Artist'))),
        ...box([0xA9, 0x61, 0x6C, 0x62], dataBox(utf8.encode('M4A Album'))),
        ...box(ascii.encode('aART'), dataBox(utf8.encode('M4A Album Artist'))),
        ...box(ascii.encode('trkn'), dataBox([0, 0, 0, 3, 0, 12, 0, 0])),
        ...box(ascii.encode('covr'), dataBox(fakeJpg)),
      ]);
      final metaBox = box(ascii.encode('meta'), [0, 0, 0, 0, ...ilst]);
      final udta = box(ascii.encode('udta'), metaBox);
      final moov = box(ascii.encode('moov'), [...mvhd, ...udta]);

      final meta = LocalTagReader.parseBytes(moov, ext: '.m4a');
      expect(meta.title, 'M4A Song');
      expect(meta.artist, 'M4A Artist');
      expect(meta.album, 'M4A Album');
      expect(meta.albumArtist, 'M4A Album Artist');
      expect(meta.trackNumber, 3);
      expect(meta.durationMs, 185000);

      final cover = LocalTagReader.parseCoverArtBytes(moov, ext: '.m4a');
      expect(cover, Uint8List.fromList(fakeJpg));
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
