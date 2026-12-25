import 'dart:convert';

import 'package:http/http.dart' as http;

const String kDefaultClientAppVersion =
    String.fromEnvironment('APP_VERSION', defaultValue: '');

const String kLatestReleaseApiUrl =
    'https://api.github.com/repos/dietmarflick/dropdeck/releases/latest';

class ReleaseInfo {
  final String tagName;
  final String name;
  final String htmlUrl;
  final String body;

  const ReleaseInfo({
    required this.tagName,
    required this.name,
    required this.htmlUrl,
    required this.body,
  });

  String get displayName => name.trim().isNotEmpty ? name.trim() : tagName;
}

class _SemVer implements Comparable<_SemVer> {
  final int major;
  final int minor;
  final int patch;
  final List<String> prerelease;

  const _SemVer({
    required this.major,
    required this.minor,
    required this.patch,
    this.prerelease = const [],
  });

  @override
  int compareTo(_SemVer other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    if (patch != other.patch) return patch.compareTo(other.patch);

    if (prerelease.isEmpty && other.prerelease.isEmpty) return 0;
    if (prerelease.isEmpty) return 1;
    if (other.prerelease.isEmpty) return -1;

    final len = prerelease.length < other.prerelease.length
        ? prerelease.length
        : other.prerelease.length;
    for (var i = 0; i < len; i++) {
      final a = prerelease[i];
      final b = other.prerelease[i];
      if (a == b) continue;
      final aNum = int.tryParse(a);
      final bNum = int.tryParse(b);
      if (aNum != null && bNum != null) return aNum.compareTo(bNum);
      if (aNum != null) return -1;
      if (bNum != null) return 1;
      return a.compareTo(b);
    }
    return prerelease.length.compareTo(other.prerelease.length);
  }
}

final _semVerRegex = RegExp(
  r'^[vV]?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$',
);

/// Parses a SemVer string (with optional leading `v`/`V`, `-prerelease`, and
/// `+build` metadata). Returns `null` if invalid.
_SemVer? _parseSemVer(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final match = _semVerRegex.firstMatch(trimmed);
  if (match == null) return null;
  final major = int.tryParse(match.group(1)!);
  final minor = int.tryParse(match.group(2)!);
  final patch = int.tryParse(match.group(3)!);
  if (major == null || minor == null || patch == null) return null;
  final preRaw = match.group(4);
  final prerelease = (preRaw != null && preRaw.isNotEmpty)
      ? preRaw.split('.')
      : const <String>[];
  return _SemVer(
    major: major,
    minor: minor,
    patch: patch,
    prerelease: prerelease,
  );
}

/// Normalizes a version string for display with a leading `v`.
String formatVersionLabel(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  if (trimmed.startsWith('v') || trimmed.startsWith('V')) {
    return 'v${trimmed.substring(1)}';
  }
  return 'v$trimmed';
}

/// Returns `true` when both [current] and [candidate] are valid SemVer strings
/// and [candidate] is strictly newer than [current].
bool isNewerVersion(String current, String candidate) {
  final cur = _parseSemVer(current);
  final cand = _parseSemVer(candidate);
  if (cur == null || cand == null) return false;
  return cand.compareTo(cur) > 0;
}

class UpdateService {
  final http.Client? _httpClient;
  final String currentVersion;
  final Uri releaseApiUri;
  final Duration timeout;

  UpdateService({
    http.Client? httpClient,
    this.currentVersion = kDefaultClientAppVersion,
    Uri? releaseApiUri,
    this.timeout = const Duration(seconds: 5),
  })  : _httpClient = httpClient,
        releaseApiUri = releaseApiUri ?? Uri.parse(kLatestReleaseApiUrl);

  /// Checks GitHub Releases for a version newer than [currentVersion].
  ///
  /// Returns `null` silently when [currentVersion] is empty, no newer stable
  /// release exists, or any network/parsing error occurs.
  Future<ReleaseInfo?> checkForUpdate() async {
    if (currentVersion.trim().isEmpty) return null;

    final client = _httpClient ?? http.Client();
    final ownsClient = _httpClient == null;
    try {
      final response = await client.get(
        releaseApiUri,
        headers: const {
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'DropDeck-Client',
        },
      ).timeout(timeout);

      if (response.statusCode != 200) return null;
      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) return null;

      if (decoded['draft'] == true || decoded['prerelease'] == true) {
        return null;
      }

      final tagName = (decoded['tag_name'] as String? ?? '').trim();
      final htmlUrl = (decoded['html_url'] as String? ?? '').trim();
      if (tagName.isEmpty || htmlUrl.isEmpty) return null;
      if (!isNewerVersion(currentVersion, tagName)) return null;

      return ReleaseInfo(
        tagName: tagName,
        name: (decoded['name'] as String? ?? '').trim(),
        htmlUrl: htmlUrl,
        body: (decoded['body'] as String? ?? '').trim(),
      );
    } catch (_) {
      return null;
    } finally {
      if (ownsClient) {
        client.close();
      }
    }
  }
}
