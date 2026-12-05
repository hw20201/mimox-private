import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

/// MimoX backup encryption, byte-compatible with `core/tools/seal.go`:
///
///     magic "MIMOXBK1" | t u32 | m KiB u32 | p u8 | salt 16 | nonce 12 | ciphertext+tag
///
/// AES-256-GCM with a key derived from the passphrase by Argon2id. The header
/// is authenticated as additional data, so the parameters cannot be swapped
/// without failing the tag check.
class BackupSeal {
  BackupSeal._();

  static final List<int> _magic = ascii.encode('MIMOXBK1');

  /// OWASP's 19 MiB / t=2 / p=1 baseline, as the Go core uses.
  static const _time = 2;
  static const _memoryKiB = 19 * 1024;
  static const _threads = 1;
  static const _saltLength = 16;
  static const _nonceLength = 12;
  static const _headerLength = 8 + 4 + 4 + 1 + 16 + 12;

  /// True when [data] starts with the backup header.
  static bool isSealed(List<int> data) {
    if (data.length < _headerLength + 16) return false;
    for (var i = 0; i < _magic.length; i++) {
      if (data[i] != _magic[i]) return false;
    }
    return true;
  }

  /// Encrypts [plain] with [passphrase].
  static Uint8List seal(List<int> plain, String passphrase) {
    if (passphrase.isEmpty) throw const FormatException('passphrase is empty');
    final header = Uint8List(_headerLength);
    header.setRange(0, 8, _magic);
    header.setRange(8, 12, _u32(_time));
    header.setRange(12, 16, _u32(_memoryKiB));
    header[16] = _threads;
    header.setRange(17, 17 + _saltLength, _randomBytes(_saltLength));
    header.setRange(17 + _saltLength, _headerLength, _randomBytes(_nonceLength));
    final gcm = _gcm(header, passphrase, forSeal: true);
    final body = gcm.process(Uint8List.fromList(plain));
    return Uint8List(header.length + body.length)
      ..setRange(0, header.length, header)
      ..setRange(header.length, header.length + body.length, body);
  }

  /// Decrypts what [seal] produced. Throws on a wrong passphrase or damage.
  static Uint8List open(List<int> sealed, String passphrase) {
    if (!isSealed(sealed)) throw const FormatException('not an encrypted MimoX backup');
    final header = Uint8List.fromList(sealed.sublist(0, _headerLength));
    final t = _readU32(header, 8);
    final m = _readU32(header, 12);
    final p = header[16];
    if (t == 0 || t > 16 || m < 8 * 1024 || m > 1024 * 1024 || p == 0 || p > 16) {
      throw const FormatException('unsupported backup parameters');
    }
    final gcm = _gcm(header, passphrase, forSeal: false);
    try {
      return Uint8List.fromList(gcm.process(Uint8List.fromList(sealed.sublist(_headerLength))));
    } on InvalidCipherTextException {
      throw const FormatException('wrong passphrase or damaged backup');
    }
  }

  static GCMBlockCipher _gcm(Uint8List header, String passphrase, {required bool forSeal}) {
    final key = _argon2id(
      passphrase,
      header.sublist(17, 17 + _saltLength),
      _readU32(header, 8),
      _readU32(header, 12),
      header[16],
    );
    final gcm = GCMBlockCipher(AESEngine());
    gcm.init(
      forSeal,
      AEADParameters<KeyParameter>(
        KeyParameter(key),
        128,
        header.sublist(17 + _saltLength),
        header,
      ),
    );
    return gcm;
  }

  static Uint8List _argon2id(String passphrase, List<int> salt, int t, int mKiB, int p) {
    final params = Argon2Parameters(
      Argon2Parameters.ARGON2_id,
      Uint8List.fromList(salt),
      desiredKeyLength: 32,
      iterations: t,
      memory: mKiB,
      lanes: p,
      version: Argon2Parameters.ARGON2_VERSION_13,
    );
    final generator = Argon2BytesGenerator()..init(params);
    return generator.process(Uint8List.fromList(utf8.encode(passphrase)));
  }

  static final Random _random = Random.secure();

  static Uint8List _randomBytes(int length) =>
      Uint8List.fromList(List<int>.generate(length, (_) => _random.nextInt(256)));

  static List<int> _u32(int value) =>
      [value >> 24 & 0xff, value >> 16 & 0xff, value >> 8 & 0xff, value & 0xff];

  static int _readU32(List<int> data, int offset) =>
      data[offset] << 24 | data[offset + 1] << 16 | data[offset + 2] << 8 | data[offset + 3];
}
