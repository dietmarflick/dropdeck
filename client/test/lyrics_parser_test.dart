import 'package:dropdeck_client/core/lyrics_parser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('LrcParser.parse', () {
    test('parses standard timestamps, milliseconds, and metadata tags', () {
      const raw = '''
[ar:Björk]
[ti:Hyperballad]
[00:12.34] We live on a mountain
[00:15.5] Right at the top
[01:02.125] There's a beautiful view
[01:10] No fraction here
[00:18.00]
''';
      final lines = LrcParser.parse(raw);
      expect(lines.length, 4);
      expect(lines[0].timestampMs, 12340);
      expect(lines[0].text, 'We live on a mountain');
      expect(lines[1].timestampMs, 15500);
      expect(lines[1].text, 'Right at the top');
      expect(lines[2].timestampMs, 62125);
      expect(lines[2].text, "There's a beautiful view");
      expect(lines[3].timestampMs, 70000);
      expect(lines[3].text, 'No fraction here');
    });

    test('expands multi-timestamp lines and sorts chronologically', () {
      const raw = '''
[00:30.00][00:10.00] Chorus line
[00:20.00] Verse line
''';
      final lines = LrcParser.parse(raw);
      expect(lines.length, 3);
      expect(lines.map((l) => l.timestampMs).toList(), [10000, 20000, 30000]);
      expect(lines[0].text, 'Chorus line');
      expect(lines[1].text, 'Verse line');
      expect(lines[2].text, 'Chorus line');
    });

    test('applies LRC offset tag and clamps at zero', () {
      const raw = '''
[offset:500]
[00:00.20] Too early
[00:02.00] Second line
''';
      final lines = LrcParser.parse(raw);
      expect(lines.length, 2);
      expect(lines[0].timestampMs, 0);
      expect(lines[1].timestampMs, 1500);
    });
  });

  group('LrcParser.activeLineIndex', () {
    const lines = [
      LyricLine(timestampMs: 5000, text: 'First'),
      LyricLine(timestampMs: 10000, text: 'Second'),
      LyricLine(timestampMs: 15000, text: 'Third'),
    ];

    test('returns -1 when empty or before first line', () {
      expect(LrcParser.activeLineIndex(const [], 1000), -1);
      expect(LrcParser.activeLineIndex(lines, 4999), -1);
    });

    test('returns matching index on exact, between, and trailing positions', () {
      expect(LrcParser.activeLineIndex(lines, 5000), 0);
      expect(LrcParser.activeLineIndex(lines, 9999), 0);
      expect(LrcParser.activeLineIndex(lines, 10000), 1);
      expect(LrcParser.activeLineIndex(lines, 14999), 1);
      expect(LrcParser.activeLineIndex(lines, 15000), 2);
      expect(LrcParser.activeLineIndex(lines, 90000), 2);
    });
  });
}
