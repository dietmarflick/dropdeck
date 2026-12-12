import 'package:shared_preferences/shared_preferences.dart';

class ConnectionSettings {
  final String baseUrl;
  final String username;
  final String password;

  const ConnectionSettings({
    this.baseUrl = 'http://localhost:8080',
    this.username = '',
    this.password = '',
  });

  bool get isConfigured => baseUrl.trim().isNotEmpty && username.trim().isNotEmpty;
}

class SettingsService {
  static const _kBaseUrl = 'dropdeck_base_url';
  static const _kUsername = 'dropdeck_username';
  static const _kPassword = 'dropdeck_password';

  Future<ConnectionSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    return ConnectionSettings(
      baseUrl: prefs.getString(_kBaseUrl) ?? 'http://localhost:8080',
      username: prefs.getString(_kUsername) ?? '',
      password: prefs.getString(_kPassword) ?? '',
    );
  }

  Future<void> save(ConnectionSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kBaseUrl, settings.baseUrl.trim().replaceAll(RegExp(r'/+$'), ''));
    await prefs.setString(_kUsername, settings.username.trim());
    await prefs.setString(_kPassword, settings.password);
  }
}
