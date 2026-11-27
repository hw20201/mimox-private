/// Maps Xray's XHTTP `extra` JSON (from a vless:// link) to mihomo xhttp-opts.
/// Port of parseXHTTPExtra in mihomo v1.19.34 common/convert/v.go.
void applyXhttpExtra(Map<String, Object?> extra, Map<String, Object?> opts) {
  void str(String src, String dst) {
    final v = extra[src];
    if (v is String && v.isNotEmpty) opts[dst] = v;
  }

  void integer(String src, String dst) {
    final v = extra[src];
    if (v is num) opts[dst] = v.toInt();
  }

  final headers = extra['headers'];
  if (headers is Map && headers.isNotEmpty) opts['headers'] = Map<String, Object?>.from(headers);
  if (extra['noGRPCHeader'] == true) opts['no-grpc-header'] = true;
  str('xPaddingBytes', 'x-padding-bytes');
  if (extra['xPaddingObfsMode'] is bool) opts['x-padding-obfs-mode'] = extra['xPaddingObfsMode'];
  str('xPaddingKey', 'x-padding-key');
  str('xPaddingHeader', 'x-padding-header');
  str('xPaddingPlacement', 'x-padding-placement');
  str('xPaddingMethod', 'x-padding-method');
  str('uplinkHTTPMethod', 'uplink-http-method');
  if (extra['sessionIDPlacement'] is String && (extra['sessionIDPlacement'] as String).isNotEmpty) {
    opts['session-placement'] = extra['sessionIDPlacement'];
  } else {
    str('sessionPlacement', 'session-placement');
  }
  if (extra['sessionIDKey'] is String && (extra['sessionIDKey'] as String).isNotEmpty) {
    opts['session-key'] = extra['sessionIDKey'];
  } else {
    str('sessionKey', 'session-key');
  }
  str('sessionIDTable', 'session-table');
  final len = extra['sessionIDLength'];
  if (len is String && len.isNotEmpty) {
    opts['session-length'] = len;
  } else if (len is num) {
    opts['session-length'] = len.toInt().toString();
  }
  str('seqPlacement', 'seq-placement');
  str('seqKey', 'seq-key');
  str('uplinkDataPlacement', 'uplink-data-placement');
  str('uplinkDataKey', 'uplink-data-key');
  integer('uplinkChunkSize', 'uplink-chunk-size');
  integer('scMaxEachPostBytes', 'sc-max-each-post-bytes');
  integer('scMinPostsIntervalMs', 'sc-min-posts-interval-ms');

  final xmux = extra['xmux'];
  if (xmux is Map && xmux.isNotEmpty) {
    final reuse = _xmuxToReuse(Map<String, Object?>.from(xmux));
    if (reuse.isNotEmpty) opts['reuse-settings'] = reuse;
  }

  final ds = extra['downloadSettings'];
  if (ds is Map) {
    final out = _downloadSettings(Map<String, Object?>.from(ds));
    if (out.isNotEmpty) opts['download-settings'] = out;
  }
}

Map<String, Object?> _xmuxToReuse(Map<String, Object?> xmux) {
  final reuse = <String, Object?>{};
  void set(String src, String dst) {
    final v = xmux[src];
    if (v is String && v.isNotEmpty) reuse[dst] = v;
    if (v is num) reuse[dst] = v.toInt().toString();
  }

  set('maxConnections', 'max-connections');
  set('maxConcurrency', 'max-concurrency');
  set('cMaxReuseTimes', 'c-max-reuse-times');
  set('hMaxRequestTimes', 'h-max-request-times');
  set('hMaxReusableSecs', 'h-max-reusable-secs');
  final ka = xmux['hKeepAlivePeriod'];
  if (ka is num) reuse['h-keep-alive-period'] = ka.toInt();
  return reuse;
}

Map<String, Object?> _downloadSettings(Map<String, Object?> d) {
  final ds = <String, Object?>{};
  final addr = d['address'];
  if (addr is String && addr.isNotEmpty) ds['server'] = addr;
  final port = d['port'];
  if (port is num) ds['port'] = port.toInt();

  final sec = (d['security'] is String) ? (d['security'] as String).toLowerCase() : '';
  if (sec == 'tls' || sec == 'reality') {
    ds['tls'] = true;
    final t = d['tlsSettings'];
    if (t is Map) {
      if (t['serverName'] is String && (t['serverName'] as String).isNotEmpty) ds['servername'] = t['serverName'];
      if (t['fingerprint'] is String && (t['fingerprint'] as String).isNotEmpty) {
        ds['client-fingerprint'] = t['fingerprint'];
      }
      final alpn = t['alpn'];
      if (alpn is List && alpn.isNotEmpty) ds['alpn'] = alpn.whereType<String>().toList();
      if (t['allowInsecure'] == true) ds['skip-cert-verify'] = true;
    }
    if (sec == 'reality') {
      final r = d['realitySettings'];
      if (r is Map) {
        final ro = <String, Object?>{};
        if (r['publicKey'] is String && (r['publicKey'] as String).isNotEmpty) ro['public-key'] = r['publicKey'];
        if (r['shortId'] is String && (r['shortId'] as String).isNotEmpty) ro['short-id'] = r['shortId'];
        if (ro.isNotEmpty) ds['reality-opts'] = ro;
      }
    }
  }

  final x = d['xhttpSettings'];
  if (x is Map) {
    if (x['path'] is String && (x['path'] as String).isNotEmpty) ds['path'] = x['path'];
    if (x['host'] is String && (x['host'] as String).isNotEmpty) ds['host'] = x['host'];
    final h = x['headers'];
    if (h is Map && h.isNotEmpty) ds['headers'] = Map<String, Object?>.from(h);
    final e = x['extra'];
    if (e is Map && e['xmux'] is Map) {
      final reuse = _xmuxToReuse(Map<String, Object?>.from(e['xmux'] as Map));
      if (reuse.isNotEmpty) ds['reuse-settings'] = reuse;
    }
  }
  return ds;
}
