import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

class ConnectionSettings {
  final String baseUrl;
  final String username;
  final String password;
  final String token;
  final PlaybackTarget playbackTarget;
  final bool gaplessPlayback;
  final List<String> customMusicFolders;

  const ConnectionSettings({
    this.baseUrl = 'http://localhost:8877',
    this.username = '',
    this.password = '',
    this.token = '',
    this.playbackTarget = PlaybackTarget.local,
    this.gaplessPlayback = false,
    this.customMusicFolders = const [],
  });

  bool get isConfigured => baseUrl.trim().isNotEmpty && username.trim().isNotEmpty;

  ConnectionSettings copyWith({
    String? baseUrl,
    String? username,
    String? password,
    String? token,
    PlaybackTarget? playbackTarget,
    bool? gaplessPlayback,
    List<String>? customMusicFolders,
  }) {
    return ConnectionSettings(
      baseUrl: baseUrl ?? this.baseUrl,
      username: username ?? this.username,
      password: password ?? this.password,
      token: token ?? this.token,
      playbackTarget: playbackTarget ?? this.playbackTarget,
      gaplessPlayback: gaplessPlayback ?? this.gaplessPlayback,
      customMusicFolders: customMusicFolders ?? this.customMusicFolders,
    );
  }
}

class SettingsService {
  static const _kBaseUrl = 'dropdeck_base_url';
  static const _kUsername = 'dropdeck_username';
  static const _kPassword = 'dropdeck_password';
  static const _kToken = 'dropdeck_token';
  static const _kPlaybackTarget = 'dropdeck_playback_target';
  static const _kGaplessPlayback = 'dropdeck_gapless_playback';
  static const _kCustomFolders = 'dropdeck_custom_music_folders';

  Future<ConnectionSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    final targetStr = prefs.getString(_kPlaybackTarget);
    final target = targetStr == 'remote' ? PlaybackTarget.remote : PlaybackTarget.local;
    return ConnectionSettings(
      baseUrl: prefs.getString(_kBaseUrl) ?? 'http://localhost:8877',
      username: prefs.getString(_kUsername) ?? '',
      password: prefs.getString(_kPassword) ?? '',
      token: prefs.getString(_kToken) ?? '',
      playbackTarget: target,
      gaplessPlayback: prefs.getBool(_kGaplessPlayback) ?? false,
      customMusicFolders: prefs.getStringList(_kCustomFolders) ?? const [],
    );
  }

  Future<void> save(ConnectionSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kBaseUrl, settings.baseUrl.trim().replaceAll(RegExp(r'/+$'), ''));
    await prefs.setString(_kUsername, settings.username.trim());
    await prefs.setString(_kPassword, settings.password);
    await prefs.setString(_kToken, settings.token);
    await prefs.setString(
      _kPlaybackTarget,
      settings.playbackTarget == PlaybackTarget.remote ? 'remote' : 'local',
    );
    await prefs.setBool(_kGaplessPlayback, settings.gaplessPlayback);
    await prefs.setStringList(_kCustomFolders, settings.customMusicFolders);
  }
}
