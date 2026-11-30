import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../data/db.dart';
import '../domain/generator.dart' show DnsPreset, normalizePublicDomain;
import '../domain/merge_patch.dart' show mergePatch;
import '../domain/xray.dart' show xraySummary;
import 'host_resolver.dart' show HostResolver;

/// Well-known commercial VPN endpoint domain suffixes whose plaintext DNS is
/// commonly poisoned in mainland China when dialed bare without a front proxy.
const _knownCommercialVpnSuffixes = <String>[
  'surfshark.com',
  'nordvpn.com',
  'mullvad.net',
  'protonvpn.net',
  'protonvpn.com',
  'expressvpn.com',
  'cloudflareclient.com',
  'ivpn.net',
  'windscribe.com',
  'privateinternetaccess.com',
  'pia-dns.net',
  'cyberghostvpn.com',
  'azirevpn.net',
  'airvpn.org',
  'torguard.net',
  'astrill.com',
  'vyprvpn.com',
  'hidemyass.com',
  'ipvanish.com',
  'purevpn.com',
];

bool isLikelyCommercialVpnHost(String host) {
  final h = host.trim().toLowerCase();
  for (final s in _knownCommercialVpnSuffixes) {
    if (h == s || h.endsWith('.$s')) return true;
  }
  return false;
}

/// Snapshot of direct (non-proxied) DNS health for a failing node's host.
class DnsProbeResult {
  const DnsProbeResult({
    required this.host,
    required this.systemIps,
    required this.systemError,
    required this.cnDohIps,
    required this.overseasDohIps,
    required this.overseasDohReachable,
  });

  final String host;
  final List<String> systemIps;
  final bool systemError;
  final List<String> cnDohIps;
  final List<String> overseasDohIps;
  final bool overseasDohReachable;
}

typedef DnsProbeFn = Future<DnsProbeResult> Function(String host);

enum DnsAdvisoryKind {
  /// Bare WireGuard / OpenVPN or commercial VPN domain on a network that cannot
  /// reach overseas DoH directly: advise configuring a chained front proxy
  /// (`dialer-proxy`) or replacing the endpoint with a verified IP.
  needsChainedProxy,

  /// Overseas DoH IS directly reachable and disagrees with the user's custom
  /// DNS (e.g. an older manual config pointing at mainland DoH): advise
  /// switching back to System / Overseas DoH in DNS settings.
  customDnsPoisoned,
}

class DnsAdvisory {
  const DnsAdvisory({
    required this.kind,
    required this.nodeId,
    required this.nodeName,
    required this.protocol,
    required this.host,
    required this.hasFrontCandidates,
  });

  final DnsAdvisoryKind kind;
  final int nodeId;
  final String nodeName;
  final String protocol;
  final String host;
  final bool hasFrontCandidates;
}

class DnsRemediationPlan {
  const DnsRemediationPlan({
    this.trialPresets = const [],
    this.advisory,
  });

  final List<DnsPreset> trialPresets;
  final DnsAdvisory? advisory;
}

class DnsGuardOutcome {
  const DnsGuardOutcome._({this.switchedPreset, this.delayMs, this.advisory});

  const DnsGuardOutcome.none() : this._();
  const DnsGuardOutcome.switched(DnsPreset preset, int delayMs)
      : this._(switchedPreset: preset, delayMs: delayMs);
  const DnsGuardOutcome.advisory(DnsAdvisory advisory) : this._(advisory: advisory);

  final DnsPreset? switchedPreset;
  final int? delayMs;
  final DnsAdvisory? advisory;
}

/// Inspects recent mihomo log lines for DNS lookup failures matching [host].
bool logsShowDnsError(List<String> recentLogLines, String host) {
  final target = host.trim().toLowerCase();
  if (target.isEmpty) return false;
  for (final raw in recentLogLines.reversed.take(120)) {
    final line = raw.toLowerCase();
    if (!line.contains(target)) continue;
    if (line.contains('all dns questions failed') ||
        line.contains('no such host') ||
        line.contains('dns') && (line.contains('i/o timeout') || line.contains('server misbehaving') || line.contains('connection refused') || line.contains('failed'))) {
      return true;
    }
  }
  return false;
}

bool _hasOverlap(List<String> a, List<String> b) {
  if (a.isEmpty || b.isEmpty) return false;
  final set = b.toSet();
  return a.any(set.contains);
}

/// Extracts the primary public domain hostname from a node's effective spec
/// (returns null for IP literals, LAN hostnames, or nodes already using a
/// `dialer-proxy`).
String? bareDomainHostForNode(Node node) {
  try {
    final Map<String, Object?> spec;
    if (node.mihomoSpec != null) {
      final base = Map<String, Object?>.from(jsonDecode(node.mihomoSpec!) as Map);
      final patch = node.userPatch == null ? null : Map<String, Object?>.from(jsonDecode(node.userPatch!) as Map);
      spec = mergePatch(base, patch);
    } else if (node.xrayOutbound != null) {
      final x = Map<String, Object?>.from(jsonDecode(node.xrayOutbound!) as Map);
      spec = xraySummary(x, name: node.upstreamName);
    } else {
      return null;
    }
    final dialer = (spec['dialer-proxy'] is String) ? (spec['dialer-proxy'] as String).trim() : '';
    if (dialer.isNotEmpty && dialer != 'DIRECT') return null;
    final direct = normalizePublicDomain(spec['server']);
    if (direct != null) return direct;
    final peers = spec['peers'];
    if (peers is List) {
      for (final p in peers) {
        if (p is Map) {
          final ph = normalizePublicDomain(p['server']);
          if (ph != null) return ph;
        }
      }
    }
    return null;
  } catch (_) {
    return null;
  }
}

/// Pure decision logic for [runDnsGuard]: determines which DNS preset(s) to
/// trial-verify (and roll back if ineffective), and which user-facing advisory
/// to show if automatic remediation cannot resolve the issue.
DnsRemediationPlan planDnsRemediation({
  required String nodeName,
  required Node node,
  required String host,
  required DnsProbeResult probe,
  required List<String> recentLogLines,
  required bool canAutoSwitchPreset,
  required bool usingCustomCnDoh,
  required bool hasFrontCandidates,
}) {
  final proto = node.type.trim().toLowerCase();
  final isTunnelVpn = proto == 'wireguard' || proto == 'openvpn';
  final isCommercial = isLikelyCommercialVpnHost(host);
  final logDnsErr = logsShowDnsError(recentLogLines, host);

  final trials = <DnsPreset>[];
  if (canAutoSwitchPreset) {
    // Case A: Direct overseas DoH works (flipped router / overseas network),
    // but system DNS errored or returned a conflicting IP (e.g. static ISP DNS).
    final overseasDisagrees = probe.overseasDohReachable &&
        probe.overseasDohIps.isNotEmpty &&
        (probe.systemError ||
            logDnsErr ||
            (probe.systemIps.isNotEmpty && !_hasOverlap(probe.systemIps, probe.overseasDohIps)));
    if (overseasDisagrees) {
      trials.add(DnsPreset.overseasDoh);
    }

    // Case B: Direct overseas DoH is blocked/unreachable (mainland China),
    // while AliDNS DoH returned valid IPs and system UDP/53 failed, errored,
    // or disagreed (classic ISP / campus UDP/53 hijack or outage).
    final cnDohMightFix = !probe.overseasDohReachable &&
        probe.cnDohIps.isNotEmpty &&
        (probe.systemError ||
            logDnsErr ||
            probe.systemIps.isEmpty ||
            !_hasOverlap(probe.systemIps, probe.cnDohIps));
    if (cnDohMightFix) {
      trials.add(DnsPreset.cnDoh);
    }
  }

  // Advisory when automatic remediation cannot fix the node:
  DnsAdvisory? advisory;
  if (!probe.overseasDohReachable && (isTunnelVpn || isCommercial)) {
    advisory = DnsAdvisory(
      kind: DnsAdvisoryKind.needsChainedProxy,
      nodeId: node.id,
      nodeName: nodeName,
      protocol: proto,
      host: host,
      hasFrontCandidates: hasFrontCandidates,
    );
  } else if (probe.overseasDohReachable &&
      usingCustomCnDoh &&
      probe.overseasDohIps.isNotEmpty &&
      probe.cnDohIps.isNotEmpty &&
      !_hasOverlap(probe.overseasDohIps, probe.cnDohIps)) {
    advisory = DnsAdvisory(
      kind: DnsAdvisoryKind.customDnsPoisoned,
      nodeId: node.id,
      nodeName: nodeName,
      protocol: proto,
      host: host,
      hasFrontCandidates: hasFrontCandidates,
    );
  }

  return DnsRemediationPlan(trialPresets: trials, advisory: advisory);
}

/// Runs probe -> trial preset(s) with mandatory verification & rollback ->
/// fallback advisory.
Future<DnsGuardOutcome> runDnsGuard({
  required String nodeName,
  required Node node,
  required String host,
  required bool canAutoSwitchPreset,
  required bool usingCustomCnDoh,
  required bool hasFrontCandidates,
  required List<String> recentLogLines,
  required DnsProbeFn probe,
  required Future<bool> Function(DnsPreset? preset) applyPreset,
  required Future<int?> Function(String name) delay,
}) async {
  final snapshot = await probe(host);
  final plan = planDnsRemediation(
    nodeName: nodeName,
    node: node,
    host: host,
    probe: snapshot,
    recentLogLines: recentLogLines,
    canAutoSwitchPreset: canAutoSwitchPreset,
    usingCustomCnDoh: usingCustomCnDoh,
    hasFrontCandidates: hasFrontCandidates,
  );

  for (final preset in plan.trialPresets) {
    final applied = await applyPreset(preset);
    if (!applied) continue;
    final d = await delay(nodeName);
    if ((d ?? -1) > 0) {
      return DnsGuardOutcome.switched(preset, d!);
    }
    // Did not recover the node -> always roll back cleanly to default system DNS.
    await applyPreset(null);
  }

  if (plan.advisory != null) {
    return DnsGuardOutcome.advisory(plan.advisory!);
  }
  return const DnsGuardOutcome.none();
}

/// Performs lightweight direct (non-proxied) DNS health probes against:
/// 1. OS / router DNS (`InternetAddress.lookup`)
/// 2. Mainland China DoH (`223.5.5.5` / `223.6.6.6`)
/// 3. Overseas DoH (`1.1.1.1` / `8.8.8.8`)
Future<DnsProbeResult> probeDnsHealth(String host) async {
  final sysFuture = _lookupSystemDirect(host);
  final cnFuture = _lookupDohDirect(host, const [
    ('223.5.5.5', '/resolve'),
    ('223.6.6.6', '/resolve'),
  ]);
  final overseasFuture = _lookupDohDirect(host, const [
    ('1.1.1.1', '/dns-query'),
    ('8.8.8.8', '/resolve'),
  ]);

  final results = await Future.wait([sysFuture, cnFuture, overseasFuture]);
  final sys = results[0] as ({List<String> ips, bool error});
  final cn = results[1] as ({List<String> ips, bool reachable});
  final ov = results[2] as ({List<String> ips, bool reachable});

  return DnsProbeResult(
    host: host,
    systemIps: sys.ips,
    systemError: sys.error,
    cnDohIps: cn.ips,
    overseasDohIps: ov.ips,
    overseasDohReachable: ov.reachable,
  );
}

Future<({List<String> ips, bool error})> _lookupSystemDirect(String host) async {
  try {
    final addrs = await InternetAddress.lookup(host, type: InternetAddressType.IPv4)
        .timeout(const Duration(seconds: 2));
    final real = <String>[];
    var sawFakeIp = false;
    for (final a in addrs) {
      if (HostResolver.isUsableRealIp(a)) {
        if (!real.contains(a.address)) real.add(a.address);
      } else if (a.type == InternetAddressType.IPv4 &&
          a.rawAddress.length == 4 &&
          a.rawAddress[0] == 198 &&
          (a.rawAddress[1] == 18 || a.rawAddress[1] == 19)) {
        sawFakeIp = true;
      }
    }
    // If TUN fake-ip intercepted OS lookup, don't falsely mark system DNS as errored.
    return (ips: real, error: real.isEmpty && !sawFakeIp);
  } catch (_) {
    return (ips: const <String>[], error: true);
  }
}

Future<({List<String> ips, bool reachable})> _lookupDohDirect(
  String host,
  List<(String, String)> endpoints,
) async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 2)
    ..findProxy = (_) => 'DIRECT';
  try {
    for (final (ip, path) in endpoints) {
      try {
        final uri = Uri.https(ip, path, {'name': host, 'type': 'A'});
        final req = await client.getUrl(uri).timeout(const Duration(seconds: 2));
        req.headers.set(HttpHeaders.acceptHeader, 'application/dns-json');
        final resp = await req.close().timeout(const Duration(seconds: 2));
        if (resp.statusCode != 200) {
          await resp.drain<void>();
          continue;
        }
        final body = await resp.transform(utf8.decoder).join().timeout(const Duration(seconds: 2));
        final map = jsonDecode(body);
        if (map is! Map) return (ips: const <String>[], reachable: true);
        final ans = map['Answer'];
        final ips = <String>[];
        if (ans is List) {
          for (final a in ans) {
            if (a is Map && a['type'] == 1 && a['data'] is String) {
              final parsed = InternetAddress.tryParse(a['data'] as String);
              if (parsed != null && HostResolver.isUsableRealIp(parsed) && !ips.contains(parsed.address)) {
                ips.add(parsed.address);
              }
            }
          }
        }
        return (ips: ips, reachable: true);
      } catch (_) {
        // Try next DoH endpoint.
      }
    }
    return (ips: const <String>[], reachable: false);
  } finally {
    client.close(force: true);
  }
}
