import 'dart:math' as math;

class LyricLine {
  final int timestampMs;
  final String text;

  const LyricLine({
    required this.timestampMs,
    required this.text,
  });
}

class LrcParser {
  static final RegExp _timestampRe = RegExp(r'\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]');
  static final RegExp _offsetRe = RegExp(r'^\[offset:\s*([+-]?\d+)\s*\]$', caseSensitive: false);

  /// Parses an LRC string into chronologically sorted [LyricLine] entries.
  /// Returns an empty list if no valid timestamped lines are present.
  static List<LyricLine> parse(String raw) {
    if (raw.trim().isEmpty) return const [];

    var offsetMs = 0;
    final parsed = <LyricLine>[];

    for (final rawLine in raw.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;

      final offsetMatch = _offsetRe.firstMatch(line);
      if (offsetMatch != null) {
        offsetMs = int.tryParse(offsetMatch.group(1) ?? '') ?? offsetMs;
        continue;
      }

      final matches = _timestampRe.allMatches(line).toList();
      if (matches.isEmpty) {
        continue;
      }

      final text = line.replaceAll(_timestampRe, '').trim();
      if (text.isEmpty) {
        continue;
      }

      for (final m in matches) {
        final minutes = int.tryParse(m.group(1) ?? '') ?? 0;
        final seconds = int.tryParse(m.group(2) ?? '') ?? 0;
        final fracStr = m.group(3);
        var millis = 0;
        if (fracStr != null && fracStr.isNotEmpty) {
          final frac = int.tryParse(fracStr) ?? 0;
          if (fracStr.length == 1) {
            millis = frac * 100;
          } else if (fracStr.length == 2) {
            millis = frac * 10;
          } else {
            millis = frac;
          }
        }
        final rawMs = (minutes * 60 + seconds) * 1000 + millis;
        final adjustedMs = math.max(0, rawMs - offsetMs);
        parsed.add(LyricLine(timestampMs: adjustedMs, text: text));
      }
    }

    parsed.sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
    return parsed;
  }

  /// Returns whether [raw] contains at least one valid LRC timestamped line.
  static bool hasSyncedTimestamps(String raw) => _timestampRe.hasMatch(raw);

  /// Binary-searches [lines] (sorted by [timestampMs]) for the active line index
  /// at [positionMs], or returns -1 if before the first timestamp or empty.
  static int activeLineIndex(List<LyricLine> lines, int positionMs) {
    if (lines.isEmpty || positionMs < lines.first.timestampMs) {
      return -1;
    }
    var low = 0;
    var high = lines.length - 1;
    var ans = 0;
    while (low <= high) {
      final mid = (low + high) >> 1;
      if (lines[mid].timestampMs <= positionMs) {
        ans = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return ans;
  }
}
