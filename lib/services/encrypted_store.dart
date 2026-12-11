import 'dart:convert';
import 'dart:math';
import 'package:cryptography/cryptography.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'secure_vault.dart';

/// Encrypts all stored records (messages, calls, appointments, goals, profile)
/// with AES-256-GCM using a 256-bit master key held in Keystore / Keychain.
class EncryptedStore {
  static const _kMasterKeyName = 'pa_aes256_master_key';
  static const _encPrefix = 'enc_v1:';
  static final AesGcm _cipher = AesGcm.with256bits();
  final SecureVault _vault;
  Future<SecretKey>? _keyFuture;

  EncryptedStore(this._vault);

  /// Loads (or creates once) the master key. The future is shared so two
  /// parallel first writes can never generate two different keys.
  Future<SecretKey> _getMasterKey() => _keyFuture ??= _loadOrCreateKey();

  Future<SecretKey> _loadOrCreateKey() async {
    final existing = await _vault.readSecret(_kMasterKeyName);
    if (existing.isNotEmpty) {
      try {
        final bytes = base64Decode(existing);
        if (bytes.length == 32) return SecretKey(bytes);
      } on FormatException {
        // Corrupt key entry: fall through and create a fresh one.
      }
    }
    final rnd = Random.secure();
    final keyBytes = List<int>.generate(32, (_) => rnd.nextInt(256));
    await _vault.writeSecret(_kMasterKeyName, base64Encode(keyBytes));
    return SecretKey(keyBytes);
  }

  Future<String?> readDecryptedString(String key) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(key);
    if (raw == null || raw.isEmpty) return null;
    if (!raw.startsWith(_encPrefix)) {
      // Seamless migration of legacy plaintext entry into AES-256-GCM.
      await writeEncryptedString(key, raw);
      return raw;
    }
    final parts = raw.substring(_encPrefix.length).split(':');
    if (parts.length != 3) return null;
    final secretKey = await _getMasterKey();
    try {
      final box = SecretBox(
        base64Decode(parts[1]),
        nonce: base64Decode(parts[0]),
        mac: Mac(base64Decode(parts[2])),
      );
      final clearBytes = await _cipher.decrypt(box, secretKey: secretKey);
      return utf8.decode(clearBytes);
    } catch (_) {
      // Key lost (e.g. Keystore reset) or entry corrupted: keep the unreadable
      // blob aside instead of crashing every screen, and start this list fresh.
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('${key}_unreadable', raw);
      await prefs.remove(key);
      return null;
    }
  }

  Future<void> writeEncryptedString(String key, String plaintext) async {
    final secretKey = await _getMasterKey();
    final box = await _cipher.encrypt(
      utf8.encode(plaintext),
      secretKey: secretKey,
    );
    final encoded =
        '$_encPrefix${base64Encode(box.nonce)}:${base64Encode(box.cipherText)}:${base64Encode(box.mac.bytes)}';
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, encoded);
  }

  Future<SecretKey> _derivePassphraseKey(
      String passphrase, List<int> salt) async {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: 100000,
      bits: 256,
    );
    return pbkdf2.deriveKeyFromPassword(
      password: passphrase,
      nonce: salt,
    );
  }

  Future<String> exportPassphraseBundle(
    String passphrase,
    Map<String, dynamic> payload,
  ) async {
    if (passphrase.length < 6) {
      throw Exception('Backup passphrase must be at least 6 characters.');
    }
    final rnd = Random.secure();
    final salt = List<int>.generate(16, (_) => rnd.nextInt(256));
    final key = await _derivePassphraseKey(passphrase, salt);
    final box = await _cipher.encrypt(
      utf8.encode(jsonEncode(payload)),
      secretKey: key,
    );
    return jsonEncode({
      'format': 'personaa_backup',
      'v': 1,
      'salt': base64Encode(salt),
      'nonce': base64Encode(box.nonce),
      'ct': base64Encode(box.cipherText),
      'mac': base64Encode(box.mac.bytes),
    });
  }

  Future<Map<String, dynamic>> importPassphraseBundle(
    String passphrase,
    String rawBackup,
  ) async {
    final env = jsonDecode(rawBackup) as Map<String, dynamic>;
    if (env['format'] != 'personaa_backup') {
      throw Exception('Invalid Personaa backup file.');
    }
    final salt = base64Decode(env['salt'] as String);
    final key = await _derivePassphraseKey(passphrase, salt);
    final box = SecretBox(
      base64Decode(env['ct'] as String),
      nonce: base64Decode(env['nonce'] as String),
      mac: Mac(base64Decode(env['mac'] as String)),
    );
    final clearBytes = await _cipher.decrypt(box, secretKey: key);
    return Map<String, dynamic>.from(
        jsonDecode(utf8.decode(clearBytes)) as Map);
  }
}
