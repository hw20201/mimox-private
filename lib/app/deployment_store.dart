import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'runtime_facts.dart';

/// Durable deployment record persisted to `<dataDir>/session/active-deployment.json`
/// so process restarts and crashes can prove or recover exact takeover state (P1-01).
class PersistedDeploymentRecord {
  const PersistedDeploymentRecord({
    this.version = currentVersion,
    required this.deploymentId,
    this.planId,
    required this.profileId,
    this.soloNode,
    required this.phase,
    required this.configVersion,
    required this.contentHash,
    this.configRelPath,
    this.coreInstanceId,
    this.catalogEpoch,
    required this.mixedPort,
    this.sysproxyRequested = false,
    this.sysproxyPort,
    this.sysproxyPreTakeover,
    this.tunMode = 'none',
    this.tunStack,
    this.tunIpv6 = false,
    this.tunOwner,
    this.tunLeaseId,
    this.processFilterEnabled = false,
    this.processFilterRuleCount = 0,
    this.processFilterHash,
    required this.deployedAtMs,
    required this.updatedAtMs,
    this.recoveryEvidence = const {},
    this.deploymentSnapshot,
  });

  static const currentVersion = 2;

  final int version;
  final String deploymentId;
  final String? planId;
  final int profileId;
  final int? soloNode;
  final DeploymentPhase phase;
  final int configVersion;
  final String contentHash;
  final String? configRelPath;
  final String? coreInstanceId;
  final String? catalogEpoch;
  final int mixedPort;
  final bool sysproxyRequested;
  final int? sysproxyPort;
  final Map<String, Object?>? sysproxyPreTakeover;

  /// 'none' | 'tun' | 'proxify'
  final String tunMode;
  final String? tunStack;
  final bool tunIpv6;
  final String? tunOwner;
  final String? tunLeaseId;
  final bool processFilterEnabled;
  final int processFilterRuleCount;
  final String? processFilterHash;
  final int deployedAtMs;
  final int updatedAtMs;
  final Map<String, Object?> recoveryEvidence;
  final ImmutableDeploymentSnapshot? deploymentSnapshot;

  PersistedDeploymentRecord copyWith({
    DeploymentPhase? phase,
    String? coreInstanceId,
    bool? sysproxyRequested,
    int? sysproxyPort,
    bool clearSysproxyPort = false,
    Map<String, Object?>? sysproxyPreTakeover,
    String? tunMode,
    String? tunStack,
    bool? tunIpv6,
    String? tunOwner,
    String? tunLeaseId,
    bool? processFilterEnabled,
    int? processFilterRuleCount,
    String? processFilterHash,
    int? updatedAtMs,
    Map<String, Object?>? recoveryEvidence,
    ImmutableDeploymentSnapshot? deploymentSnapshot,
  }) =>
      PersistedDeploymentRecord(
        version: version,
        deploymentId: deploymentId,
        planId: planId,
        profileId: profileId,
        soloNode: soloNode,
        phase: phase ?? this.phase,
        configVersion: configVersion,
        contentHash: contentHash,
        configRelPath: configRelPath,
        coreInstanceId: coreInstanceId ?? this.coreInstanceId,
        catalogEpoch: catalogEpoch,
        mixedPort: mixedPort,
        sysproxyRequested: sysproxyRequested ?? this.sysproxyRequested,
        sysproxyPort: clearSysproxyPort ? null : (sysproxyPort ?? this.sysproxyPort),
        sysproxyPreTakeover: sysproxyPreTakeover ?? this.sysproxyPreTakeover,
        tunMode: tunMode ?? this.tunMode,
        tunStack: tunStack ?? this.tunStack,
        tunIpv6: tunIpv6 ?? this.tunIpv6,
        tunOwner: tunOwner ?? this.tunOwner,
        tunLeaseId: tunLeaseId ?? this.tunLeaseId,
        processFilterEnabled: processFilterEnabled ?? this.processFilterEnabled,
        processFilterRuleCount: processFilterRuleCount ?? this.processFilterRuleCount,
        processFilterHash: processFilterHash ?? this.processFilterHash,
        deployedAtMs: deployedAtMs,
        updatedAtMs: updatedAtMs ?? DateTime.now().millisecondsSinceEpoch,
        recoveryEvidence: recoveryEvidence ?? this.recoveryEvidence,
        deploymentSnapshot: deploymentSnapshot ?? this.deploymentSnapshot,
      );

  Map<String, Object?> _canonicalBody() => {
        'version': version,
        'deploymentId': deploymentId,
        if (planId != null) 'planId': planId,
        'profileId': profileId,
        if (soloNode != null) 'soloNode': soloNode,
        'phase': phase.name,
        'configVersion': configVersion,
        'contentHash': contentHash,
        if (configRelPath != null) 'configRelPath': configRelPath,
        if (coreInstanceId != null) 'coreInstanceId': coreInstanceId,
        if (catalogEpoch != null) 'catalogEpoch': catalogEpoch,
        'mixedPort': mixedPort,
        'sysproxyRequested': sysproxyRequested,
        if (sysproxyPort != null) 'sysproxyPort': sysproxyPort,
        if (sysproxyPreTakeover != null) 'sysproxyPreTakeover': _canonicalize(sysproxyPreTakeover),
        'tunMode': tunMode,
        if (tunStack != null) 'tunStack': tunStack,
        'tunIpv6': tunIpv6,
        if (tunOwner != null) 'tunOwner': tunOwner,
        if (tunLeaseId != null) 'tunLeaseId': tunLeaseId,
        'processFilterEnabled': processFilterEnabled,
        'processFilterRuleCount': processFilterRuleCount,
        if (processFilterHash != null) 'processFilterHash': processFilterHash,
        'deployedAtMs': deployedAtMs,
        'updatedAtMs': updatedAtMs,
        'recoveryEvidence': _canonicalize(recoveryEvidence),
        if (deploymentSnapshot != null) 'deploymentSnapshot': _canonicalize(deploymentSnapshot!.toJson()),
      };

  Map<String, Object?> toJson() {
    final body = _canonicalBody();
    final checksum = sha256.convert(utf8.encode(jsonEncode(body))).toString();
    return {
      ...body,
      'checksum': checksum,
    };
  }

  static PersistedDeploymentRecord? tryParseVerified(String rawText) {
    final Object? decoded;
    try {
      decoded = jsonDecode(rawText);
    } catch (_) {
      return null;
    }
    if (decoded is! Map) return null;
    final m = Map<String, Object?>.from(decoded);
    final ver = m['version'];
    final deploymentId = m['deploymentId'];
    final profileId = m['profileId'];
    final phaseName = m['phase'];
    final configVersion = m['configVersion'];
    final contentHash = m['contentHash'];
    final mixedPort = m['mixedPort'];
    final deployedAtMs = m['deployedAtMs'];
    final updatedAtMs = m['updatedAtMs'];
    final checksum = m['checksum'];
    if (ver is! int ||
        ver < 1 ||
        ver > currentVersion ||
        deploymentId is! String ||
        deploymentId.isEmpty ||
        profileId is! int ||
        phaseName is! String ||
        configVersion is! int ||
        contentHash is! String ||
        contentHash.isEmpty ||
        mixedPort is! int ||
        deployedAtMs is! num ||
        updatedAtMs is! num ||
        checksum is! String ||
        checksum.isEmpty) {
      return null;
    }
    final phase = DeploymentPhase.values.where((p) => p.name == phaseName).firstOrNull;
    if (phase == null) return null;
    final rawSnap = m['deploymentSnapshot'];
    final parsedSnap = rawSnap == null ? null : ImmutableDeploymentSnapshot.tryParse(rawSnap);
    if (rawSnap != null && parsedSnap == null) {
      return null;
    }
    final rec = PersistedDeploymentRecord(
      version: ver,
      deploymentId: deploymentId,
      planId: m['planId'] as String?,
      profileId: profileId,
      soloNode: (m['soloNode'] as num?)?.toInt(),
      phase: phase,
      configVersion: configVersion,
      contentHash: contentHash,
      configRelPath: m['configRelPath'] as String?,
      coreInstanceId: m['coreInstanceId'] as String?,
      catalogEpoch: m['catalogEpoch'] as String?,
      mixedPort: mixedPort,
      sysproxyRequested: m['sysproxyRequested'] == true,
      sysproxyPort: (m['sysproxyPort'] as num?)?.toInt(),
      sysproxyPreTakeover: m['sysproxyPreTakeover'] is Map
          ? Map<String, Object?>.from(m['sysproxyPreTakeover'] as Map)
          : null,
      tunMode: m['tunMode'] is String ? m['tunMode'] as String : 'none',
      tunStack: m['tunStack'] as String?,
      tunIpv6: m['tunIpv6'] == true,
      tunOwner: m['tunOwner'] as String?,
      tunLeaseId: m['tunLeaseId'] as String?,
      processFilterEnabled: m['processFilterEnabled'] == true,
      processFilterRuleCount: (m['processFilterRuleCount'] as num?)?.toInt() ?? 0,
      processFilterHash: m['processFilterHash'] as String?,
      deployedAtMs: deployedAtMs.toInt(),
      updatedAtMs: updatedAtMs.toInt(),
      recoveryEvidence: m['recoveryEvidence'] is Map
          ? Map<String, Object?>.from(m['recoveryEvidence'] as Map)
          : const {},
      deploymentSnapshot: parsedSnap,
    );
    final expected = sha256.convert(utf8.encode(jsonEncode(rec._canonicalBody()))).toString();
    if (expected != checksum) return null;
    return rec;
  }
}

enum DeploymentLoadStatus { missing, valid, corrupt }

class DeploymentLoadResult {
  const DeploymentLoadResult._(this.status, {this.record, this.error, this.filePath});

  const DeploymentLoadResult.missing() : this._(DeploymentLoadStatus.missing);
  const DeploymentLoadResult.valid(PersistedDeploymentRecord record)
      : this._(DeploymentLoadStatus.valid, record: record);
  const DeploymentLoadResult.corrupt(String error, String filePath)
      : this._(DeploymentLoadStatus.corrupt, error: error, filePath: filePath);

  final DeploymentLoadStatus status;
  final PersistedDeploymentRecord? record;
  final String? error;
  final String? filePath;
}

/// Atomic on-disk store for [PersistedDeploymentRecord] (P1-01).
class DeploymentStore {
  DeploymentStore(this.dataDir)
      : file = File(
            '${dataDir.path}${Platform.pathSeparator}session${Platform.pathSeparator}active-deployment.json');

  final Directory dataDir;
  final File file;

  Future<DeploymentLoadResult> read() async {
    if (!await file.exists()) return const DeploymentLoadResult.missing();
    try {
      final raw = await file.readAsString();
      final rec = PersistedDeploymentRecord.tryParseVerified(raw);
      if (rec == null) {
        return DeploymentLoadResult.corrupt(
          'persisted active deployment record failed schema or checksum verification',
          file.path,
        );
      }
      return DeploymentLoadResult.valid(rec);
    } catch (e) {
      return DeploymentLoadResult.corrupt('failed to read active deployment record: $e', file.path);
    }
  }

  Future<void> save(PersistedDeploymentRecord record) async {
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp.${DateTime.now().microsecondsSinceEpoch}');
    await tmp.writeAsString(jsonEncode(record.toJson()), flush: true);
    await tmp.rename(file.path);
  }

  Future<void> clear() async {
    if (await file.exists()) {
      await file.delete();
    }
  }
}

Object? _canonicalize(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((k) => '$k').toList()..sort();
    return {for (final k in keys) k: _canonicalize(value[k])};
  }
  if (value is List) {
    return [for (final item in value) _canonicalize(item)];
  }
  return value;
}
