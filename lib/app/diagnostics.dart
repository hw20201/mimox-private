import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';

import '../core_bridge/mihomo_api.dart' show LogLine;
import '../core_bridge/tun_service.dart';
import '../data/db.dart';
import '../domain/import_analyzer.dart' show redact;
import 'version.dart';

final _secretYamlLine = RegExp(
  r'^(\s*(?:-\s*)?(?:password|uuid|private-key|pre-shared-key|obfs-password|auth-str|auth|psk|token|secret|authentication|public-key|peer-public-key|short-id|id|pass|user|username|publicKey|shortId|privateKey|preSharedKey|obfsPassword|mldsa65Verify|secretKey|private-key-passphrase|socksPass|socksUser|tls-auth|tls-crypt|tls-crypt-v2)\s*:\s*)(.+)$',
  multiLine: true,
);

final _secretJsonPair = RegExp(
  r'("(?:password|pass|uuid|id|privateKey|preSharedKey|secretKey|secret|token|auth|user|username|obfsPassword|publicKey|shortId|mldsa65Verify|socksPass|socksUser|key|cert|ca|tls-auth|tls-crypt|tls-crypt-v2)"\s*:\s*")([^"]*)(")',
  caseSensitive: false,
);

final _pemBlock = RegExp(
  r'-----BEGIN [A-Za-z0-9 -]+-----[\s\S]*?-----END [A-Za-z0-9 -]+-----',
);

/// Masks passwords, keys, UUIDs, tokens, PEM blocks and credential URLs in YAML
/// / embedded JSON config text (SPEC F-OVR-5 / F-SET-10).
String redactYamlSecrets(String yaml) {
  var out = yaml.replaceAll(_pemBlock, '******');
  out = out.replaceAllMapped(_secretYamlLine, (m) => '${m[1]}******');
  out = out.replaceAllMapped(_secretJsonPair, (m) => '${m[1]}******${m[3]}');
  return redact(out);
}

Object? _redactValue(Object? v) {
  if (v is String) return redactYamlSecrets(v);
  if (v is List) return [for (final item in v) _redactValue(item)];
  if (v is Map) return {for (final e in v.entries) '${e.key}': _redactValue(e.value)};
  return v;
}

/// Builds a redacted diagnostics ZIP archive (SPEC F-SET-10, coding-standards §5)
/// containing device & runtime info, redacted running config, recent apply
/// records, and recent core logs. Recursively redacts all strings in [deviceInfo]
/// so credentials, tokens, or PEM keys can never leak into `device-info.json`.
List<int> buildDiagnosticsBundle({
  required Map<String, Object?> deviceInfo,
  String? runningConfigYaml,
  List<AppliedConfig> recentApplies = const [],
  List<LogLine> recentLogs = const [],
  TunStatus? tunStatus,
  String? windowsUpdateLog,
}) {
  final archive = Archive();
  void addUtf8(String name, String text) {
    final bytes = utf8.encode(text);
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  final sanitizedDeviceInfo = _redactValue(deviceInfo) as Map<String, Object?>;
  final info = <String, Object?>{
    'appVersion': appVersion,
    'exportedAt': DateTime.now().toUtc().toIso8601String(),
    'platform': {
      'os': Platform.operatingSystem,
      'osVersion': Platform.operatingSystemVersion,
      'processors': Platform.numberOfProcessors,
      'locale': Platform.localeName,
    },
    ...sanitizedDeviceInfo,
    if (tunStatus != null)
      'windowsService': {
        'installed': tunStatus.installed,
        'protocolVersion': tunStatus.version,
        'buildVersion': tunStatus.build,
        'outdated': tunStatus.outdated,
        'running': tunStatus.running,
        'proxify': tunStatus.proxify,
        'only': tunStatus.only,
        'engine': tunStatus.engine,
        'ndis': tunStatus.ndis,
        'rules': tunStatus.rules,
        'stats': tunStatus.stats,
        'ownershipProvable': tunStatus.ownershipProvable,
        if (tunStatus.owner != null) 'owner': tunStatus.owner,
        if (tunStatus.leaseId != null) 'leaseId': tunStatus.leaseId,
        if (tunStatus.deploymentId != null) 'deploymentId': tunStatus.deploymentId,
        if (tunStatus.capabilities.isNotEmpty) 'capabilities': tunStatus.capabilities,
        if (tunStatus.stopped != null) 'stopped': tunStatus.stopped,
        if (tunStatus.error != null) 'error': redact(tunStatus.error!),
      },
  };
  addUtf8('device-info.json', const JsonEncoder.withIndent('  ').convert(info));

  if (runningConfigYaml != null && runningConfigYaml.trim().isNotEmpty) {
    addUtf8('running-config.yaml', redactYamlSecrets(runningConfigYaml));
  }

  final applies = [
    for (final a in recentApplies)
      {
        'id': a.id,
        'profileId': a.profileId,
        'createdAt': DateTime.fromMillisecondsSinceEpoch(a.createdAt, isUtc: true).toIso8601String(),
        'status': a.status,
        'contentHash': a.contentHash,
        if (a.error != null) 'error': redact(a.error!),
      },
  ];
  addUtf8('recent-applies.json', const JsonEncoder.withIndent('  ').convert(applies));

  final logText = recentLogs.isEmpty
      ? '(no buffered core logs)\n'
      : '${[
          for (final l in recentLogs)
            '${l.time.toUtc().toIso8601String()} [${l.level}] ${redact(l.payload)}',
        ].join('\n')}\n';
  addUtf8('core-logs.txt', logText);

  if (windowsUpdateLog != null && windowsUpdateLog.trim().isNotEmpty) {
    addUtf8('windows-update.log', redact(windowsUpdateLog));
  }

  return ZipEncoder().encode(archive);
}
