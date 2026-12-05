import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/core_bridge/backup_seal.dart';

/// The sealed fixture comes from the Go core (`core/tools.Seal`), so a backup
/// written before the core changed still opens.
const _goPassphrase = 'correct horse battery staple';
const _goPlainHex = '6d696d6f78206261636b757020666978747572653a2030783030203078303120e695b0e68dae';
const _goSealedHex =
    '4d494d4f58424b310000000200004c00015f2c142c0b468fe3fe9e691f8963b74f06af1d245399bf11580f73432a2b9c76b0c003e460383da9e5e5f40207d8d4590865074cc78e13b2b0bc3e88e7ae4fb547a89cfc1725292d82401f01cbb7db79311e';

List<int> _hex(String s) => [
      for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16),
    ];

String _toHex(List<int> data) =>
    [for (final b in data) b.toRadixString(16).padLeft(2, '0')].join();

void main() {
  test('opens a backup the Go core sealed', () {
    final plain = BackupSeal.open(_hex(_goSealedHex), _goPassphrase);
    expect(_toHex(plain), _goPlainHex);
    expect(utf8.decode(plain), contains('mimox backup fixture'));
  });

  test('a wrong passphrase and a damaged file are refused', () {
    expect(() => BackupSeal.open(_hex(_goSealedHex), 'wrong'), throwsFormatException);
    final damaged = _hex(_goSealedHex)..[40] ^= 0xff;
    expect(() => BackupSeal.open(damaged, _goPassphrase), throwsFormatException);
  });

  test('seals what it opens back', () {
    final plain = utf8.encode('round trip: 0x00 二进制');
    final sealed = BackupSeal.seal(plain, 'pässphrase');
    expect(BackupSeal.isSealed(sealed), isTrue);
    expect(BackupSeal.open(sealed, 'pässphrase'), plain);
    expect(() => BackupSeal.open(sealed, 'other'), throwsFormatException);
  });
}
