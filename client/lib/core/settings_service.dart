import 'package:shared_preferences/shared_preferences.dart';

class ConnectionSettings {
  final String baseUrl;
  final String username;
  final String password;
  final String token;

  const ConnectionSettings({
    this.baseUrl = 'http://localhost:8080',
    this.username = '',
    this.password = '',
    this.token = '',
  });

  bool get isConfigured => baseUrl.trim().isNotEmpty && username.trim().isNotEmpty;

  ConnectionSettings copyWith({
    String? baseUrl,
    String? username,
    String? password,
    String? token,
  }) {
    return ConnectionSettings(
      baseUrl: baseUrl ?? this.baseUrl,
      username: username ?? this.username,
      password: password ?? this.password,
      token: token ?? this.token,
    );
  }
}

class SettingsService {
  static const _kBaseUrl = 'dropdeck_base_url';
  static const _kUsername = 'dropdeck_username';
  static const _kPassword = 'dropdeck_password';
  static const _kToken = 'dropdeck_token';

  Future<ConnectionSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    return ConnectionSettings(
      baseUrl: prefs.getString(_kBaseUrl) ?? 'http://localhost:8080',
      username: prefs.getString(_kUsername) ?? '',
      password: prefs.getString(_kPassword) ?? '',
      token: prefs.getString(_kToken) ?? '',
    );
  }

  Future<void> save(ConnectionSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kBaseUrl, settings.baseUrl.trim().replaceAll(RegExp(r'/+$'), ''));
    await prefs.setString(_kUsername, settings.username.trim());
    await prefs.setString(_kPassword, settings.password);
    await prefs.setString(_kToken, settings.token);
  }
}
