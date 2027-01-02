import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;
import 'package:cryptography/cryptography.dart';
import 'package:notemark_core/notemark_core.dart';

/// 密文信封对象类型。
enum SyncEnvelopeKind {
  meta(1),
  op(2),
  pack(3),
  commit(4),
  blob(5);

  const SyncEnvelopeKind(this.wireCode);

  final int wireCode;
}

/// 已解锁的同步作用域密钥材料（内存持有，不落明文盘）。
class SyncKeyMaterial {
  const SyncKeyMaterial({
    required this.scopeId,
    required this.dekBytes,
    required this.kdfSalt,
    required this.iterations,
  });

  final String scopeId;
  final List<int> dekBytes;
  final List<int> kdfSalt;
  final int iterations;
}

/// 端到端加密工具：PBKDF2-HMAC-SHA256 派生 KEK + AES-256-GCM 包裹 DEK 与对象密文。
///
/// 信封二进制布局：
/// `[version: 1B = 0x01][kind: 1B][nonce: 12B][ciphertext][mac: 16B]`。
class SyncCrypto {
  SyncCrypto({this.defaultIterations = 100000});

  final int defaultIterations;
  final AesGcm _aesGcm = AesGcm.with256bits();

  static const int envelopeVersion = 1;
  static const int _nonceLength = 12;
  static const int _macLength = 16;
  static const int _keyLength = 32;

  static String sha256Hex(List<int> bytes) => hash.sha256.convert(bytes).toString();

  static Uint8List randomBytes(int length) {
    final Random rng = Random.secure();
    return Uint8List.fromList(
      List<int>.generate(length, (_) => rng.nextInt(256)),
    );
  }

  /// 为新远端作用域生成随机 DEK，并用口令派生 KEK 包裹后输出 `meta` 密文。
  Future<({List<int> metaBytes, SyncKeyMaterial keys})> createSpaceMeta({
    required String scopeId,
    required String scopeKind,
    required String name,
    required String passphrase,
    required int createdMs,
  }) async {
    if (passphrase.isEmpty) {
      throw const SyncCryptoFailure('同步口令不能为空');
    }
    final Uint8List salt = randomBytes(32);
    final Uint8List dek = randomBytes(_keyLength);
    final SyncKeyMaterial keys = SyncKeyMaterial(
      scopeId: scopeId,
      dekBytes: dek,
      kdfSalt: salt,
      iterations: defaultIterations,
    );
    final List<int> metaBytes = await _sealMeta(
      keys: keys,
      scopeKind: scopeKind,
      name: name,
      passphrase: passphrase,
      createdMs: createdMs,
    );
    return (metaBytes: metaBytes, keys: keys);
  }

  /// 用口令解包远端 `meta` 字节，得到 DEK。
  Future<({SyncKeyMaterial keys, Map<String, dynamic> meta})> unlockSpaceMeta({
    required String scopeId,
    required List<int> metaBytes,
    required String passphrase,
  }) async {
    if (passphrase.isEmpty) {
      throw const SyncCryptoFailure('同步口令不能为空');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(metaBytes));
    } catch (error) {
      throw SyncCryptoFailure('远端同步元数据格式损坏', cause: error);
    }
    if (decoded is! Map) {
      throw const SyncCryptoFailure('远端同步元数据格式损坏');
    }
    final Map<String, dynamic> json = Map<String, dynamic>.from(decoded);
    if (json['version'] != envelopeVersion) {
      throw const SyncCryptoFailure('不支持的同步元数据版本');
    }
    final int iterations = (json['iterations'] as num?)?.toInt() ?? 0;
    final String? saltB64 = json['kdfSalt'] as String?;
    final String? wrappedB64 = json['wrappedDek'] as String?;
    if (iterations <= 0 || saltB64 == null || wrappedB64 == null) {
      throw const SyncCryptoFailure('远端同步元数据缺少密钥参数');
    }
    final List<int> salt = base64Decode(saltB64);
    final List<int> wrapped = base64Decode(wrappedB64);
    final List<int> kek = await _deriveKek(passphrase, salt, iterations);
    final List<int> dek = await _decryptWithKey(
      wrapped,
      keyBytes: kek,
      expectedKind: SyncEnvelopeKind.meta,
      scopeId: scopeId,
      objectId: 'dek',
    );
    if (dek.length != _keyLength) {
      throw const SyncCryptoFailure('解包后的同步数据密钥长度无效');
    }
    return (
      keys: SyncKeyMaterial(
        scopeId: scopeId,
        dekBytes: dek,
        kdfSalt: salt,
        iterations: iterations,
      ),
      meta: json,
    );
  }

  /// 修改口令时仅重新包裹现有 DEK，无需重传历史对象。
  Future<List<int>> rewrapPassphrase({
    required SyncKeyMaterial currentKeys,
    required String scopeKind,
    required String name,
    required String newPassphrase,
    required int updatedMs,
  }) async {
    if (newPassphrase.isEmpty) {
      throw const SyncCryptoFailure('新同步口令不能为空');
    }
    final SyncKeyMaterial nextKeys = SyncKeyMaterial(
      scopeId: currentKeys.scopeId,
      dekBytes: currentKeys.dekBytes,
      kdfSalt: randomBytes(32),
      iterations: defaultIterations,
    );
    return _sealMeta(
      keys: nextKeys,
      scopeKind: scopeKind,
      name: name,
      passphrase: newPassphrase,
      createdMs: updatedMs,
    );
  }

  Future<Uint8List> encrypt({
    required SyncKeyMaterial keys,
    required SyncEnvelopeKind kind,
    required String objectId,
    required List<int> plainBytes,
  }) => _encryptWithKey(
    plainBytes,
    keyBytes: keys.dekBytes,
    kind: kind,
    scopeId: keys.scopeId,
    objectId: objectId,
  );

  Future<List<int>> decrypt({
    required SyncKeyMaterial keys,
    required SyncEnvelopeKind expectedKind,
    required String objectId,
    required List<int> cipherBytes,
  }) => _decryptWithKey(
    cipherBytes,
    keyBytes: keys.dekBytes,
    expectedKind: expectedKind,
    scopeId: keys.scopeId,
    objectId: objectId,
  );

  Future<List<int>> _sealMeta({
    required SyncKeyMaterial keys,
    required String scopeKind,
    required String name,
    required String passphrase,
    required int createdMs,
  }) async {
    final List<int> kek = await _deriveKek(
      passphrase,
      keys.kdfSalt,
      keys.iterations,
    );
    final Uint8List wrappedDek = await _encryptWithKey(
      keys.dekBytes,
      keyBytes: kek,
      kind: SyncEnvelopeKind.meta,
      scopeId: keys.scopeId,
      objectId: 'dek',
    );
    return utf8.encode(
      jsonEncode(<String, dynamic>{
        'version': envelopeVersion,
        'scopeId': keys.scopeId,
        'scopeKind': scopeKind,
        'name': name,
        'kdf': 'pbkdf2-sha256',
        'iterations': keys.iterations,
        'kdfSalt': base64Encode(keys.kdfSalt),
        'wrappedDek': base64Encode(wrappedDek),
        'createdMs': createdMs,
      }),
    );
  }

  Future<List<int>> _deriveKek(
    String passphrase,
    List<int> salt,
    int iterations,
  ) async {
    final Pbkdf2 pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations,
      bits: _keyLength * 8,
    );
    final SecretKey derived = await pbkdf2.deriveKeyFromPassword(
      password: passphrase,
      nonce: salt,
    );
    return derived.extractBytes();
  }

  List<int> _aad(SyncEnvelopeKind kind, String scopeId, String objectId) =>
      utf8.encode('$envelopeVersion|${kind.wireCode}|$scopeId|$objectId');

  Future<Uint8List> _encryptWithKey(
    List<int> plainBytes, {
    required List<int> keyBytes,
    required SyncEnvelopeKind kind,
    required String scopeId,
    required String objectId,
  }) async {
    final List<int> nonce = _aesGcm.newNonce();
    final SecretBox box = await _aesGcm.encrypt(
      plainBytes,
      secretKey: SecretKey(keyBytes),
      nonce: nonce,
      aad: _aad(kind, scopeId, objectId),
    );
    final BytesBuilder builder = BytesBuilder(copy: false)
      ..addByte(envelopeVersion)
      ..addByte(kind.wireCode)
      ..add(nonce)
      ..add(box.cipherText)
      ..add(box.mac.bytes);
    return builder.toBytes();
  }

  Future<List<int>> _decryptWithKey(
    List<int> cipherBytes, {
    required List<int> keyBytes,
    required SyncEnvelopeKind expectedKind,
    required String scopeId,
    required String objectId,
  }) async {
    if (cipherBytes.length <= 2 + _nonceLength + _macLength) {
      throw const SyncCryptoFailure('同步密文长度无效');
    }
    final int version = cipherBytes[0];
    final int kindCode = cipherBytes[1];
    if (version != envelopeVersion || kindCode != expectedKind.wireCode) {
      throw const SyncCryptoFailure('同步密文头校验失败');
    }
    final int bodyStart = 2 + _nonceLength;
    final int macStart = cipherBytes.length - _macLength;
    final SecretBox box = SecretBox(
      cipherBytes.sublist(bodyStart, macStart),
      nonce: cipherBytes.sublist(2, bodyStart),
      mac: Mac(cipherBytes.sublist(macStart)),
    );
    try {
      return await _aesGcm.decrypt(
        box,
        secretKey: SecretKey(keyBytes),
        aad: _aad(expectedKind, scopeId, objectId),
      );
    } on SecretBoxAuthenticationError catch (error) {
      throw SyncCryptoFailure('同步口令错误或密文已被篡改', cause: error);
    }
  }
}
