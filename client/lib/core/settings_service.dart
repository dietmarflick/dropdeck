import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

class ServerProfile {
  final String id;
  final String name;
  final String baseUrl;
  final String username;
  final String password;
  final String token;

  const ServerProfile({
    required this.id,
    this.name = '',
    this.baseUrl = '',
    this.username = '',
    this.password = '',
    this.token = '',
  });

  static String normalizeUrl(String raw) =>
      raw.trim().replaceAll(RegExp(r'/+$'), '');

  String get normalizedUrl => normalizeUrl(baseUrl);

  bool get isConfigured =>
      normalizedUrl.isNotEmpty && username.trim().isNotEmpty;

  String get displayName {
    final trimmed = name.trim();
    if (trimmed.isNotEmpty) return trimmed;
    final uri = Uri.tryParse(normalizedUrl);
    if (uri != null && uri.host.isNotEmpty) {
      return uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
    }
    return normalizedUrl.isNotEmpty ? normalizedUrl : 'Unnamed Server';
  }

  ServerProfile copyWith({
    String? id,
    String? name,
    String? baseUrl,
    String? username,
    String? password,
    String? token,
  }) {
    return ServerProfile(
      id: id ?? this.id,
      name: name ?? this.name,
      baseUrl: baseUrl ?? this.baseUrl,
      username: username ?? this.username,
      password: password ?? this.password,
      token: token ?? this.token,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name.trim(),
        'base_url': normalizedUrl,
        'username': username.trim(),
        'password': password,
        'token': token,
      };

  factory ServerProfile.fromJson(Map<String, dynamic> json) {
    return ServerProfile(
      id: (json['id'] as String? ?? '').trim(),
      name: json['name'] as String? ?? '',
      baseUrl: normalizeUrl(json['base_url'] as String? ?? ''),
      username: (json['username'] as String? ?? '').trim(),
      password: json['password'] as String? ?? '',
      token: json['token'] as String? ?? '',
    );
  }
}

class ConnectionSettings {
  final String baseUrl;
  final String username;
  final String password;
  final String token;
  final bool autoConnect;
  final bool gaplessPlayback;
  final List<String> customMusicFolders;
  final String downloadFolder;
  final String radioCountryCode;
  final String radioSearchScope;
  final List<ServerProfile> servers;
  final String activeServerId;

  const ConnectionSettings({
    this.baseUrl = 'http://localhost:8877',
    this.username = '',
    this.password = '',
    this.token = '',
    this.autoConnect = true,
    this.gaplessPlayback = false,
    this.customMusicFolders = const [],
    this.downloadFolder = '',
    this.radioCountryCode = '',
    this.radioSearchScope = 'country',
    this.servers = const [],
    this.activeServerId = '',
  });

  bool get isConfigured => baseUrl.trim().isNotEmpty && username.trim().isNotEmpty;

  ServerProfile? get activeServer {
    if (activeServerId.isEmpty) return null;
    for (final s in servers) {
      if (s.id == activeServerId) return s;
    }
    return null;
  }

  ConnectionSettings copyWith({
    String? baseUrl,
    String? username,
    String? password,
    String? token,
    bool? autoConnect,
    bool? gaplessPlayback,
    List<String>? customMusicFolders,
    String? downloadFolder,
    String? radioCountryCode,
    String? radioSearchScope,
    List<ServerProfile>? servers,
    String? activeServerId,
  }) {
    return ConnectionSettings(
      baseUrl: baseUrl ?? this.baseUrl,
      username: username ?? this.username,
      password: password ?? this.password,
      token: token ?? this.token,
      autoConnect: autoConnect ?? this.autoConnect,
      gaplessPlayback: gaplessPlayback ?? this.gaplessPlayback,
      customMusicFolders: customMusicFolders ?? this.customMusicFolders,
      downloadFolder: downloadFolder ?? this.downloadFolder,
      radioCountryCode: radioCountryCode ?? this.radioCountryCode,
      radioSearchScope: radioSearchScope ?? this.radioSearchScope,
      servers: servers ?? this.servers,
      activeServerId: activeServerId ?? this.activeServerId,
    );
  }
}

class SettingsService {
  static const _kBaseUrl = 'dropdeck_base_url';
  static const _kUsername = 'dropdeck_username';
  static const _kPassword = 'dropdeck_password';
  static const _kToken = 'dropdeck_token';
  static const _kAutoConnect = 'dropdeck_auto_connect';
  static const _kGaplessPlayback = 'dropdeck_gapless_playback';
  static const _kCustomFolders = 'dropdeck_custom_music_folders';
  static const _kDownloadFolder = 'dropdeck_download_folder';
  static const _kStarredSha256s = 'dropdeck_starred_sha256s';
  static const _kStarredLocalPaths = 'dropdeck_starred_local_paths';
  static const _kHiddenItems = 'dropdeck_hidden_items';
  static const _kLocalMetadataOverrides = 'dropdeck_local_metadata_overrides';
  static const _kLocalShaCache = 'dropdeck_local_sha_cache';
  static const _kRadioCountryCode = 'dropdeck_radio_country_code';
  static const _kRadioSearchScope = 'dropdeck_radio_search_scope';
  static const _kServers = 'dropdeck_servers';
  static const _kActiveServerId = 'dropdeck_active_server_id';

  static String get defaultBaseUrl =>
      kIsWeb ? Uri.base.origin : 'http://localhost:8877';

  Future<ConnectionSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    final scopeStr = prefs.getString(_kRadioSearchScope);
    final scope = scopeStr == 'international' ? 'international' : 'country';
    final savedUrl = prefs.getString(_kBaseUrl);
    final legacyUrl = (savedUrl != null && savedUrl.trim().isNotEmpty)
        ? ServerProfile.normalizeUrl(savedUrl)
        : defaultBaseUrl;
    final legacyUser = (prefs.getString(_kUsername) ?? '').trim();
    final legacyPassword = prefs.getString(_kPassword) ?? '';
    final legacyToken = prefs.getString(_kToken) ?? '';

    var servers = <ServerProfile>[];
    var activeServerId = '';
    if (!kIsWeb) {
      final rawServers = prefs.getString(_kServers);
      if (rawServers != null && rawServers.isNotEmpty) {
        try {
          final decoded = jsonDecode(rawServers);
          if (decoded is List) {
            servers = decoded
                .whereType<Map<String, dynamic>>()
                .map(ServerProfile.fromJson)
                .where((s) => s.id.isNotEmpty && s.normalizedUrl.isNotEmpty)
                .toList();
          }
        } catch (_) {
          servers = [];
        }
      }
      activeServerId = prefs.getString(_kActiveServerId) ?? '';

      // One-time migration from legacy single-server keys.
      if (servers.isEmpty && legacyUser.isNotEmpty && legacyUrl.isNotEmpty) {
        final migrated = ServerProfile(
          id: 'default',
          baseUrl: legacyUrl,
          username: legacyUser,
          password: legacyPassword,
          token: legacyToken,
        );
        servers = [migrated];
        activeServerId = migrated.id;
      }
    }

    ServerProfile? active;
    if (activeServerId.isNotEmpty) {
      for (final s in servers) {
        if (s.id == activeServerId) {
          active = s;
          break;
        }
      }
    }

    final effectiveUrl = kIsWeb
        ? defaultBaseUrl
        : (active != null ? active.normalizedUrl : legacyUrl);
    final effectiveUser = active != null ? active.username : legacyUser;
    final effectivePassword = active != null ? active.password : legacyPassword;
    final effectiveToken = active != null ? active.token : legacyToken;

    return ConnectionSettings(
      baseUrl: effectiveUrl,
      username: effectiveUser,
      password: effectivePassword,
      token: effectiveToken,
      autoConnect: prefs.getBool(_kAutoConnect) ?? true,
      gaplessPlayback: prefs.getBool(_kGaplessPlayback) ?? false,
      customMusicFolders: prefs.getStringList(_kCustomFolders) ?? const [],
      downloadFolder: prefs.getString(_kDownloadFolder) ?? '',
      radioCountryCode: (prefs.getString(_kRadioCountryCode) ?? '').toUpperCase(),
      radioSearchScope: scope,
      servers: servers,
      activeServerId: active != null ? active.id : '',
    );
  }

  Future<void> save(ConnectionSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kBaseUrl, ServerProfile.normalizeUrl(settings.baseUrl));
    await prefs.setString(_kUsername, settings.username.trim());
    await prefs.setString(_kPassword, settings.password);
    await prefs.setString(_kToken, settings.token);
    await prefs.setBool(_kAutoConnect, settings.autoConnect);
    await prefs.setBool(_kGaplessPlayback, settings.gaplessPlayback);
    await prefs.setStringList(_kCustomFolders, settings.customMusicFolders);
    await prefs.setString(_kDownloadFolder, settings.downloadFolder.trim());
    await prefs.setString(_kRadioCountryCode, settings.radioCountryCode.trim().toUpperCase());
    await prefs.setString(
      _kRadioSearchScope,
      settings.radioSearchScope == 'international' ? 'international' : 'country',
    );
    if (!kIsWeb) {
      final encoded = jsonEncode(settings.servers.map((s) => s.toJson()).toList());
      await prefs.setString(_kServers, encoded);
      await prefs.setString(_kActiveServerId, settings.activeServerId);
    }
  }

  Future<({Set<String> sha256s, Set<String> localPaths})> loadStars() async {
    final prefs = await SharedPreferences.getInstance();
    final shas = prefs.getStringList(_kStarredSha256s) ?? const [];
    final paths = prefs.getStringList(_kStarredLocalPaths) ?? const [];
    return (
      sha256s: shas.map((s) => s.toLowerCase()).toSet(),
      localPaths: paths.toSet(),
    );
  }

  Future<void> saveStars(Set<String> sha256s, Set<String> localPaths) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kStarredSha256s, sha256s.toList()..sort());
    await prefs.setStringList(_kStarredLocalPaths, localPaths.toSet().toList()..sort());
  }

  Future<List<HiddenItem>> loadHiddenItems() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kHiddenItems);
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(HiddenItem.fromJson)
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveHiddenItems(List<HiddenItem> items) async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode(items.map((e) => e.toJson()).toList());
    await prefs.setString(_kHiddenItems, encoded);
  }

  Future<Map<String, LocalMetadataOverride>> loadLocalMetadataOverrides() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kLocalMetadataOverrides);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return {};
      final result = <String, LocalMetadataOverride>{};
      for (final entry in decoded.entries) {
        if (entry.value is Map<String, dynamic>) {
          result[entry.key] = LocalMetadataOverride.fromJson(entry.value as Map<String, dynamic>);
        }
      }
      return result;
    } catch (_) {
      return {};
    }
  }

  Future<void> saveLocalMetadataOverrides(Map<String, LocalMetadataOverride> overrides) async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode({
      for (final entry in overrides.entries) entry.key: entry.value.toJson(),
    });
    await prefs.setString(_kLocalMetadataOverrides, encoded);
  }

  Future<Map<String, CachedFileHash>> loadLocalShaCache() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kLocalShaCache);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return {};
      final result = <String, CachedFileHash>{};
      for (final entry in decoded.entries) {
        if (entry.value is Map<String, dynamic>) {
          final parsed = CachedFileHash.fromJson(entry.value as Map<String, dynamic>);
          if (parsed.sha256.isNotEmpty) {
            result[entry.key] = parsed;
          }
        }
      }
      return result;
    } catch (_) {
      return {};
    }
  }

  Future<void> saveLocalShaCache(Map<String, CachedFileHash> cache) async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode({
      for (final entry in cache.entries) entry.key: entry.value.toJson(),
    });
    await prefs.setString(_kLocalShaCache, encoded);
  }
}
