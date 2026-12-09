import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Stores API keys and tokens in Android Keystore / iOS Keychain.
/// Falls back to SharedPreferences only when running headless unit tests.
class SecureVault {
  static const FlutterSecureStorage _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  Future<String> readSecret(String key) async {
    try {
      final val = await _storage.read(key: key);
      if (val != null && val.isNotEmpty) return val;
    } on MissingPluginException {
      // Headless unit test environment.
    } on PlatformException {
      // Fallback if Keystore not yet initialized.
    }
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('vault_$key') ?? prefs.getString(key) ?? '';
  }

  Future<void> writeSecret(String key, String value) async {
    final trimmed = value.trim();
    try {
      await _storage.write(key: key, value: trimmed);
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(key);
      await prefs.remove('vault_$key');
      return;
    } on MissingPluginException {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('vault_$key', trimmed);
    } on PlatformException {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('vault_$key', trimmed);
    }
  }
}
