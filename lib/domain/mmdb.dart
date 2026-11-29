import 'dart:convert';
import 'dart:io' show InternetAddress, InternetAddressType;
import 'dart:typed_data';

/// Minimal MaxMind DB reader, enough for mihomo's `geoip.metadb`
/// (database type `Meta-geoip0`): IP → country code(s). Used by Earth mode
/// to place nodes whose names say nothing about their location.
class MmdbReader {
  MmdbReader._(this._b, this._nodeCount, this._recordSize, this._ipVersion, this._dataStart);

  factory MmdbReader(Uint8List bytes) {
    final m = _lastIndexOf(bytes, Uint8List.fromList([0xAB, 0xCD, 0xEF, ...utf8.encode('MaxMind.com')]));
    if (m < 0) throw const FormatException('not a MaxMind DB');
    final meta = _Decoder(bytes, m + 14, m + 14).decode(m + 14).$1 as Map<String, Object?>;
    final nodes = (meta['node_count'] as num).toInt();
    final rs = (meta['record_size'] as num).toInt();
    final ipv = (meta['ip_version'] as num).toInt();
    final treeSize = (rs * 2 ~/ 8) * nodes;
    return MmdbReader._(bytes, nodes, rs, ipv, treeSize + 16);
  }

  final Uint8List _b;
  final int _nodeCount, _recordSize, _ipVersion, _dataStart;
  int? _ipv4Start;

  /// The record stored for [ip], or null when the address is not covered.
  Object? lookup(String ip) {
    final addr = InternetAddress.tryParse(ip);
    if (addr == null) return null;
    if (addr.type == InternetAddressType.IPv6 && _ipVersion == 4) return null;
    final raw = addr.rawAddress;
    var node = 0;
    var bits = raw.length * 8;
    if (addr.type == InternetAddressType.IPv4 && _ipVersion == 6) {
      node = _ipv4StartNode();
    }
    for (var i = 0; i < bits && node < _nodeCount; i++) {
      final bit = (raw[i >> 3] >> (7 - (i & 7))) & 1;
      node = _record(node, bit);
    }
    if (node == _nodeCount) return null; // empty
    if (node < _nodeCount) return null;
    final offset = node - _nodeCount - 16 + _dataStart;
    return _Decoder(_b, _dataStart, _dataStart).decode(offset).$1;
  }

  /// First 2-letter country code in the record ("US"), if any.
  String? country(String ip) {
    Object? v = lookup(ip);
    if (v is Map) v = (v['country'] is Map ? (v['country'] as Map)['iso_code'] : null) ?? v['iso_code'];
    if (v is List) v = v.firstWhere((e) => e is String && e.length == 2, orElse: () => null);
    return v is String && v.length == 2 ? v.toUpperCase() : null;
  }

  int _ipv4StartNode() {
    if (_ipv4Start != null) return _ipv4Start!;
    var node = 0;
    for (var i = 0; i < 96 && node < _nodeCount; i++) {
      node = _record(node, 0);
    }
    return _ipv4Start = node;
  }

  int _record(int node, int bit) {
    final b = _b;
    switch (_recordSize) {
      case 24:
        final o = node * 6 + bit * 3;
        return (b[o] << 16) | (b[o + 1] << 8) | b[o + 2];
      case 28:
        final o = node * 7;
        if (bit == 0) return ((b[o + 3] & 0xF0) << 20) | (b[o] << 16) | (b[o + 1] << 8) | b[o + 2];
        return ((b[o + 3] & 0x0F) << 24) | (b[o + 4] << 16) | (b[o + 5] << 8) | b[o + 6];
      case 32:
        final o = node * 8 + bit * 4;
        return (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];
    }
    throw FormatException('record size $_recordSize');
  }

  static int _lastIndexOf(Uint8List hay, Uint8List needle) {
    outer:
    for (var i = hay.length - needle.length; i >= 0; i--) {
      for (var j = 0; j < needle.length; j++) {
        if (hay[i + j] != needle[j]) continue outer;
      }
      return i;
    }
    return -1;
  }
}

class _Decoder {
  _Decoder(this.b, this.base, this.pointerBase);
  final Uint8List b;
  final int base, pointerBase;

  /// Returns (value, next offset).
  (Object?, int) decode(int o) {
    final ctrl = b[o++];
    var type = ctrl >> 5;
    if (type == 1) {
      // pointer
      final ss = (ctrl >> 3) & 3;
      final vvv = ctrl & 7;
      int p;
      switch (ss) {
        case 0:
          p = (vvv << 8) | b[o];
          o += 1;
        case 1:
          p = ((vvv << 16) | (b[o] << 8) | b[o + 1]) + 2048;
          o += 2;
        case 2:
          p = ((vvv << 24) | (b[o] << 16) | (b[o + 1] << 8) | b[o + 2]) + 526336;
          o += 3;
        default:
          p = (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];
          o += 4;
      }
      return (decode(pointerBase + p).$1, o);
    }
    if (type == 0) {
      type = b[o++] + 7;
    }
    var size = ctrl & 0x1F;
    if (size == 29) {
      size = 29 + b[o++];
    } else if (size == 30) {
      size = 285 + ((b[o] << 8) | b[o + 1]);
      o += 2;
    } else if (size == 31) {
      size = 65821 + ((b[o] << 16) | (b[o + 1] << 8) | b[o + 2]);
      o += 3;
    }
    switch (type) {
      case 2: // utf8 string
        return (utf8.decode(b.sublist(o, o + size), allowMalformed: true), o + size);
      case 3: // double
        return (ByteData.sublistView(b, o, o + 8).getFloat64(0), o + 8);
      case 4: // bytes
        return (b.sublist(o, o + size), o + size);
      case 5 || 6 || 9 || 10: // uint16 / uint32 / uint64 / uint128
        var v = 0;
        for (var i = 0; i < size; i++) {
          v = (v << 8) | b[o + i];
        }
        return (v, o + size);
      case 7: // map
        final m = <String, Object?>{};
        for (var i = 0; i < size; i++) {
          final (k, o1) = decode(o);
          final (v, o2) = decode(o1);
          m['$k'] = v;
          o = o2;
        }
        return (m, o);
      case 8: // int32
        var v = 0;
        for (var i = 0; i < size; i++) {
          v = (v << 8) | b[o + i];
        }
        return (v.toSigned(32), o + size);
      case 11: // array
        final l = <Object?>[];
        for (var i = 0; i < size; i++) {
          final (v, o1) = decode(o);
          l.add(v);
          o = o1;
        }
        return (l, o);
      case 14: // bool
        return (size != 0, o);
      case 15: // float
        return (ByteData.sublistView(b, o, o + 4).getFloat32(0), o + 4);
    }
    throw FormatException('mmdb type $type');
  }
}
