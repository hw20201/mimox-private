import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/app/dns_guard.dart';
import 'package:mimox/data/db.dart';
import 'package:mimox/domain/generator.dart' show DnsPreset;

Node _node({
  int id = 1,
  String name = 'TestNode',
  String type = 'vless',
  Map<String, Object?>? spec,
  Map<String, Object?>? userPatch,
}) =>
    Node(
      id: id,
      ownerProfile: 1,
      source: 'manual',
      type: type,
      upstreamName: name,
      fpFull: 'fp-full-$id',
      fpCore: 'fp-core-$id',
      mihomoSpec: jsonEncode(spec ?? {'name': name, 'type': type, 'server': 'node.example.com', 'port': 443}),
      userPatch: userPatch == null ? null : jsonEncode(userPatch),
      caps: 1,
      engine: 'auto',
      favorite: false,
      hidden: false,
      stale: false,
      needsReview: false,
      sortOrder: 0,
    );

void main() {
  test('bareDomainHostForNode skips IP literals, LAN hosts, and already-chained nodes', () {
    expect(bareDomainHostForNode(_node(spec: {'server': 'mo-mfm.prod.surfshark.com'})), 'mo-mfm.prod.surfshark.com');
    expect(bareDomainHostForNode(_node(spec: {'server': '62.197.154.42'})), isNull);
    expect(bareDomainHostForNode(_node(spec: {'server': 'router.local'})), isNull);
    expect(
      bareDomainHostForNode(_node(spec: {'server': 'mo-mfm.prod.surfshark.com', 'dialer-proxy': 'HK-01'})),
      isNull,
    );
    expect(
      bareDomainHostForNode(_node(spec: {
        'type': 'wireguard',
        'peers': [
          {'server': 'wg-peer.example.com', 'port': 51820},
        ],
      })),
      'wg-peer.example.com',
    );
  });

  test('UDP/53 hijack auto-switches to cnDoh when verified delay > 0', () async {
    final applied = <DnsPreset?>[];
    final node = _node(name: 'HK-01', type: 'vless', spec: {'server': 'hk.airport.example'});
    final outcome = await runDnsGuard(
      nodeName: 'HK-01',
      node: node,
      host: 'hk.airport.example',
      canAutoSwitchPreset: true,
      usingCustomCnDoh: false,
      hasFrontCandidates: true,
      recentLogLines: const ['dns query hk.airport.example failed: i/o timeout'],
      probe: (_) async => const DnsProbeResult(
        host: 'hk.airport.example',
        systemIps: [],
        systemError: true,
        cnDohIps: ['1.2.3.4'],
        overseasDohIps: [],
        overseasDohReachable: false,
      ),
      applyPreset: (p) async {
        applied.add(p);
        return true;
      },
      delay: (_) async => 85,
    );

    expect(applied, [DnsPreset.cnDoh]);
    expect(outcome.switchedPreset, DnsPreset.cnDoh);
    expect(outcome.delayMs, 85);
    expect(outcome.advisory, isNull);
  });

  test('auto-switch rolls back cleanly if cnDoh does not recover an ordinary dead node', () async {
    final applied = <DnsPreset?>[];
    final node = _node(name: 'Dead-SS', type: 'ss', spec: {'server': 'dead.airport.example'});
    final outcome = await runDnsGuard(
      nodeName: 'Dead-SS',
      node: node,
      host: 'dead.airport.example',
      canAutoSwitchPreset: true,
      usingCustomCnDoh: false,
      hasFrontCandidates: false,
      recentLogLines: const [],
      probe: (_) async => const DnsProbeResult(
        host: 'dead.airport.example',
        systemIps: [],
        systemError: true,
        cnDohIps: ['9.9.9.9'],
        overseasDohIps: [],
        overseasDohReachable: false,
      ),
      applyPreset: (p) async {
        applied.add(p);
        return true;
      },
      delay: (_) async => -1,
    );

    // Tried cnDoh, failed verification, rolled back to null (system), no false popup.
    expect(applied, [DnsPreset.cnDoh, null]);
    expect(outcome.switchedPreset, isNull);
    expect(outcome.advisory, isNull);
  });

  test('flipped router with poisoned static OS DNS auto-switches to overseasDoh', () async {
    final applied = <DnsPreset?>[];
    final node = _node(
      id: 7,
      name: 'WG-Surfshark',
      type: 'wireguard',
      spec: {'server': 'mo-mfm.prod.surfshark.com'},
    );
    final outcome = await runDnsGuard(
      nodeName: 'WG-Surfshark',
      node: node,
      host: 'mo-mfm.prod.surfshark.com',
      canAutoSwitchPreset: true,
      usingCustomCnDoh: false,
      hasFrontCandidates: false,
      recentLogLines: const [],
      probe: (_) async => const DnsProbeResult(
        host: 'mo-mfm.prod.surfshark.com',
        systemIps: ['128.242.240.91'], // poisoned static ISP DNS on PC
        systemError: false,
        cnDohIps: ['128.242.240.91'],
        overseasDohIps: ['62.197.154.42'],
        overseasDohReachable: true,
      ),
      applyPreset: (p) async {
        applied.add(p);
        return true;
      },
      delay: (_) async => 142,
    );

    expect(applied, [DnsPreset.overseasDoh]);
    expect(outcome.switchedPreset, DnsPreset.overseasDoh);
    expect(outcome.delayMs, 142);
    expect(outcome.advisory, isNull);
  });

  test('bare WireGuard Surfshark in unflipped CN rolls back trial and advises chained proxy', () async {
    final applied = <DnsPreset?>[];
    final node = _node(
      id: 9,
      name: 'WG-Surfshark',
      type: 'wireguard',
      spec: {'server': 'mo-mfm.prod.surfshark.com'},
    );
    final outcome = await runDnsGuard(
      nodeName: 'WG-Surfshark',
      node: node,
      host: 'mo-mfm.prod.surfshark.com',
      canAutoSwitchPreset: true,
      usingCustomCnDoh: false,
      hasFrontCandidates: true,
      recentLogLines: const [],
      probe: (_) async => const DnsProbeResult(
        host: 'mo-mfm.prod.surfshark.com',
        systemIps: ['199.59.148.20'],
        systemError: false,
        cnDohIps: ['128.242.240.91'],
        overseasDohIps: [],
        overseasDohReachable: false,
      ),
      applyPreset: (p) async {
        applied.add(p);
        return true;
      },
      delay: (_) async => -1,
    );

    expect(applied, [DnsPreset.cnDoh, null]);
    expect(outcome.switchedPreset, isNull);
    expect(outcome.advisory, isNotNull);
    expect(outcome.advisory!.kind, DnsAdvisoryKind.needsChainedProxy);
    expect(outcome.advisory!.nodeId, 9);
    expect(outcome.advisory!.host, 'mo-mfm.prod.surfshark.com');
    expect(outcome.advisory!.hasFrontCandidates, isTrue);
  });

  test('custom mainland DoH on flipped router emits customDnsPoisoned advisory', () async {
    final node = _node(
      id: 11,
      name: 'WG-Surfshark',
      type: 'wireguard',
      spec: {'server': 'mo-mfm.prod.surfshark.com'},
    );
    final outcome = await runDnsGuard(
      nodeName: 'WG-Surfshark',
      node: node,
      host: 'mo-mfm.prod.surfshark.com',
      canAutoSwitchPreset: false,
      usingCustomCnDoh: true,
      hasFrontCandidates: false,
      recentLogLines: const [],
      probe: (_) async => const DnsProbeResult(
        host: 'mo-mfm.prod.surfshark.com',
        systemIps: ['62.197.154.42'],
        systemError: false,
        cnDohIps: ['128.242.240.91'],
        overseasDohIps: ['62.197.154.42'],
        overseasDohReachable: true,
      ),
      applyPreset: (_) async => true,
      delay: (_) async => -1,
    );

    expect(outcome.switchedPreset, isNull);
    expect(outcome.advisory?.kind, DnsAdvisoryKind.customDnsPoisoned);
  });

  test('logsShowDnsError matches target host failures only', () {
    expect(
      logsShowDnsError(['[DNS] lookup hk.example.com: all DNS questions failed'], 'hk.example.com'),
      isTrue,
    );
    expect(
      logsShowDnsError(['[DNS] lookup other.example.com: all DNS questions failed'], 'hk.example.com'),
      isFalse,
    );
  });

  test('AAAA-only node with healthy IPv6 system DNS does not falsely trigger DNS switch', () async {
    final applied = <DnsPreset?>[];
    final node = _node(name: 'US-v6', type: 'vless', spec: {'server': 'v6only.example.com'});
    final outcome = await runDnsGuard(
      nodeName: 'US-v6',
      node: node,
      host: 'v6only.example.com',
      canAutoSwitchPreset: true,
      usingCustomCnDoh: false,
      hasFrontCandidates: false,
      recentLogLines: const [],
      probe: (_) async => const DnsProbeResult(
        host: 'v6only.example.com',
        systemIps: [],
        systemError: true, // No A record on IPv6-only host
        systemIpsV6: ['2001:db8::42'],
        systemErrorV6: false,
        cnDohIps: [],
        cnDohIpsV6: ['2001:db8::42'],
        overseasDohIps: [],
        overseasDohReachable: true,
        overseasDohIpsV6: ['2001:db8::42'],
        overseasDohReachableV6: true,
      ),
      applyPreset: (p) async {
        applied.add(p);
        return true;
      },
      delay: (_) async => -1,
    );

    expect(applied, isEmpty);
    expect(outcome.switchedPreset, isNull);
    expect(outcome.advisory, isNull);
  });

  test('AAAA-only node with poisoned IPv6 system DNS auto-switches to overseasDoh', () async {
    final applied = <DnsPreset?>[];
    final node = _node(name: 'US-v6', type: 'vless', spec: {'server': 'v6only.example.com'});
    final outcome = await runDnsGuard(
      nodeName: 'US-v6',
      node: node,
      host: 'v6only.example.com',
      canAutoSwitchPreset: true,
      usingCustomCnDoh: false,
      hasFrontCandidates: false,
      recentLogLines: const [],
      probe: (_) async => const DnsProbeResult(
        host: 'v6only.example.com',
        systemIps: [],
        systemError: true,
        systemIpsV6: ['2001:db8:bad::1'],
        systemErrorV6: false,
        cnDohIps: [],
        cnDohIpsV6: ['2001:db8:bad::1'],
        overseasDohIps: [],
        overseasDohReachable: false,
        overseasDohIpsV6: ['2001:db8:good::42'],
        overseasDohReachableV6: true,
      ),
      applyPreset: (p) async {
        applied.add(p);
        return true;
      },
      delay: (_) async => 120,
    );

    expect(applied, [DnsPreset.overseasDoh]);
    expect(outcome.switchedPreset, DnsPreset.overseasDoh);
    expect(outcome.delayMs, 120);
  });
}
