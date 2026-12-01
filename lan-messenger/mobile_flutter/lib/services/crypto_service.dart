import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';

class CryptoService {
  static final _aesGcm = AesGcm.with256bits();
  static final _pbkdf2 = Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: 60000,
    bits: 256,
  );
  static final _random = Random.secure();

  static Uint8List _randomBytes(int length) {
    final out = Uint8List(length);
    for (var i = 0; i < length; i++) {
      out[i] = _random.nextInt(256);
    }
    return out;
  }

  static Future<SecretKey> _deriveKey(String passphrase, List<int> salt) async {
    return _pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(passphrase)),
      nonce: salt,
    );
  }

  static Future<Map<String, String>> encryptBytes(
    Uint8List plainBytes,
    String passphrase,
  ) async {
    final salt = _randomBytes(16);
    final iv = _randomBytes(12);
    final key = await _deriveKey(passphrase, salt);
    final secretBox = await _aesGcm.encrypt(
      plainBytes,
      secretKey: key,
      nonce: iv,
    );
    // Match WebCrypto AES-GCM output: ciphertext || 16-byte auth tag
    final combined = Uint8List.fromList([
      ...secretBox.cipherText,
      ...secretBox.mac.bytes,
    ]);
    return {
      'ciphertext': base64Encode(combined),
      'iv': base64Encode(iv),
      'salt': base64Encode(salt),
    };
  }

  static Future<Uint8List> decryptBytes(
    String ciphertextB64,
    String ivB64,
    String saltB64,
    String passphrase,
  ) async {
    final salt = base64Decode(saltB64);
    final iv = base64Decode(ivB64);
    final combined = base64Decode(ciphertextB64);
    if (combined.length < 16) {
      throw ArgumentError('Ciphertext too short');
    }
    final cipherText = combined.sublist(0, combined.length - 16);
    final mac = Mac(combined.sublist(combined.length - 16));
    final key = await _deriveKey(passphrase, salt);
    final plain = await _aesGcm.decrypt(
      SecretBox(cipherText, nonce: iv, mac: mac),
      secretKey: key,
    );
    return Uint8List.fromList(plain);
  }

  static Future<Map<String, String>> encryptText(
    String plaintext,
    String passphrase,
  ) {
    return encryptBytes(Uint8List.fromList(utf8.encode(plaintext)), passphrase);
  }

  static Future<String> decryptText(
    String ciphertextB64,
    String ivB64,
    String saltB64,
    String passphrase,
  ) async {
    final bytes = await decryptBytes(ciphertextB64, ivB64, saltB64, passphrase);
    return utf8.decode(bytes);
  }
}

