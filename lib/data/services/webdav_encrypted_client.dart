import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'webdav_client_port.dart';

class WebDavEncryptionException implements Exception {
  const WebDavEncryptionException();

  @override
  String toString() => '无法解密 WebDAV 备份，请检查同步密码或文件完整性。';
}

class WebDavEncryptedClient implements WebDavClient {
  WebDavEncryptedClient(this.client, this.password);

  final WebDavClient client;
  final String password;
  static final _magic = ascii.encode('SHINEN-ENC-1\n');
  static final _cipher = AesGcm.with256bits();
  static final _kdf =
      Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: 600000, bits: 256);
  final _keys = <String, Future<SecretKey>>{};
  late final _salt = [..._cipher.newNonce(), ..._cipher.newNonce()];

  Future<SecretKey> _key(List<int> salt) => _keys.putIfAbsent(
        base64.encode(salt),
        () => _kdf.deriveKey(
            secretKey: SecretKey(utf8.encode(password)), nonce: salt),
      );

  @override
  Future<List<int>> read(String path) async => decode(await client.read(path));

  Future<List<int>> decode(List<int> bytes) async {
    if (bytes.length < _magic.length ||
        !_magic
            .asMap()
            .entries
            .every((entry) => bytes[entry.key] == entry.value)) {
      return bytes;
    }
    final start = _magic.length;
    if (password.isEmpty || bytes.length < start + 52) {
      throw const WebDavEncryptionException();
    }
    try {
      return await _cipher.decrypt(
        SecretBox(
          bytes.sublist(start + 36, bytes.length - 16),
          nonce: bytes.sublist(start + 24, start + 36),
          mac: Mac(bytes.sublist(bytes.length - 16)),
        ),
        secretKey: await _key(bytes.sublist(start, start + 24)),
      );
    } on SecretBoxAuthenticationError {
      throw const WebDavEncryptionException();
    }
  }

  @override
  Future<void> write(String path, Uint8List data) async {
    await client.write(path, await encode(data));
  }

  Future<Uint8List> encode(Uint8List data) async {
    if (password.isEmpty) return data;
    final box = await _cipher.encrypt(data, secretKey: await _key(_salt));
    return Uint8List.fromList([
      ..._magic,
      ..._salt,
      ...box.nonce,
      ...box.cipherText,
      ...box.mac.bytes,
    ]);
  }

  @override
  void setTimeouts(Duration timeout) => client.setTimeouts(timeout);
  @override
  Future<void> ping() => client.ping();
  @override
  Future<void> mkdirAll(String path) => client.mkdirAll(path);
  @override
  Future<List<WebDavRemoteFile>> readDir(String path) => client.readDir(path);
}
