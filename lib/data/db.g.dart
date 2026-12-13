// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'db.dart';

// ignore_for_file: type=lint
class $ProfilesTable extends Profiles with TableInfo<$ProfilesTable, Profile> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $ProfilesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _kindMeta = const VerificationMeta('kind');
  @override
  late final GeneratedColumn<String> kind = GeneratedColumn<String>(
    'kind',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _nameMeta = const VerificationMeta('name');
  @override
  late final GeneratedColumn<String> name = GeneratedColumn<String>(
    'name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _urlMeta = const VerificationMeta('url');
  @override
  late final GeneratedColumn<String> url = GeneratedColumn<String>(
    'url',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _userAgentMeta = const VerificationMeta(
    'userAgent',
  );
  @override
  late final GeneratedColumn<String> userAgent = GeneratedColumn<String>(
    'user_agent',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _updateIntervalMinMeta = const VerificationMeta(
    'updateIntervalMin',
  );
  @override
  late final GeneratedColumn<int> updateIntervalMin = GeneratedColumn<int>(
    'update_interval_min',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _autoUpdateMeta = const VerificationMeta(
    'autoUpdate',
  );
  @override
  late final GeneratedColumn<bool> autoUpdate = GeneratedColumn<bool>(
    'auto_update',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("auto_update" IN (0, 1))',
    ),
    defaultValue: const Constant(true),
  );
  static const VerificationMeta _useProxyUpdateMeta = const VerificationMeta(
    'useProxyUpdate',
  );
  @override
  late final GeneratedColumn<bool> useProxyUpdate = GeneratedColumn<bool>(
    'use_proxy_update',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("use_proxy_update" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _lastUpdatedAtMeta = const VerificationMeta(
    'lastUpdatedAt',
  );
  @override
  late final GeneratedColumn<int> lastUpdatedAt = GeneratedColumn<int>(
    'last_updated_at',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _lastErrorMeta = const VerificationMeta(
    'lastError',
  );
  @override
  late final GeneratedColumn<String> lastError = GeneratedColumn<String>(
    'last_error',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _sourceFormatMeta = const VerificationMeta(
    'sourceFormat',
  );
  @override
  late final GeneratedColumn<String> sourceFormat = GeneratedColumn<String>(
    'source_format',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _rawRelPathMeta = const VerificationMeta(
    'rawRelPath',
  );
  @override
  late final GeneratedColumn<String> rawRelPath = GeneratedColumn<String>(
    'raw_rel_path',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _baseExtraJsonMeta = const VerificationMeta(
    'baseExtraJson',
  );
  @override
  late final GeneratedColumn<String> baseExtraJson = GeneratedColumn<String>(
    'base_extra_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('{}'),
  );
  static const VerificationMeta _infoUploadMeta = const VerificationMeta(
    'infoUpload',
  );
  @override
  late final GeneratedColumn<int> infoUpload = GeneratedColumn<int>(
    'info_upload',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _infoDownloadMeta = const VerificationMeta(
    'infoDownload',
  );
  @override
  late final GeneratedColumn<int> infoDownload = GeneratedColumn<int>(
    'info_download',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _infoTotalMeta = const VerificationMeta(
    'infoTotal',
  );
  @override
  late final GeneratedColumn<int> infoTotal = GeneratedColumn<int>(
    'info_total',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _infoExpireMeta = const VerificationMeta(
    'infoExpire',
  );
  @override
  late final GeneratedColumn<int> infoExpire = GeneratedColumn<int>(
    'info_expire',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _webPageUrlMeta = const VerificationMeta(
    'webPageUrl',
  );
  @override
  late final GeneratedColumn<String> webPageUrl = GeneratedColumn<String>(
    'web_page_url',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _ruleSourceMeta = const VerificationMeta(
    'ruleSource',
  );
  @override
  late final GeneratedColumn<String> ruleSource = GeneratedColumn<String>(
    'rule_source',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _primaryGroupMeta = const VerificationMeta(
    'primaryGroup',
  );
  @override
  late final GeneratedColumn<String> primaryGroup = GeneratedColumn<String>(
    'primary_group',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _sortOrderMeta = const VerificationMeta(
    'sortOrder',
  );
  @override
  late final GeneratedColumn<int> sortOrder = GeneratedColumn<int>(
    'sort_order',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _isActiveMeta = const VerificationMeta(
    'isActive',
  );
  @override
  late final GeneratedColumn<bool> isActive = GeneratedColumn<bool>(
    'is_active',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("is_active" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _soloNodeMeta = const VerificationMeta(
    'soloNode',
  );
  @override
  late final GeneratedColumn<int> soloNode = GeneratedColumn<int>(
    'solo_node',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    kind,
    name,
    url,
    userAgent,
    updateIntervalMin,
    autoUpdate,
    useProxyUpdate,
    lastUpdatedAt,
    lastError,
    sourceFormat,
    rawRelPath,
    baseExtraJson,
    infoUpload,
    infoDownload,
    infoTotal,
    infoExpire,
    webPageUrl,
    ruleSource,
    primaryGroup,
    sortOrder,
    isActive,
    soloNode,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'profiles';
  @override
  VerificationContext validateIntegrity(
    Insertable<Profile> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('kind')) {
      context.handle(
        _kindMeta,
        kind.isAcceptableOrUnknown(data['kind']!, _kindMeta),
      );
    } else if (isInserting) {
      context.missing(_kindMeta);
    }
    if (data.containsKey('name')) {
      context.handle(
        _nameMeta,
        name.isAcceptableOrUnknown(data['name']!, _nameMeta),
      );
    } else if (isInserting) {
      context.missing(_nameMeta);
    }
    if (data.containsKey('url')) {
      context.handle(
        _urlMeta,
        url.isAcceptableOrUnknown(data['url']!, _urlMeta),
      );
    }
    if (data.containsKey('user_agent')) {
      context.handle(
        _userAgentMeta,
        userAgent.isAcceptableOrUnknown(data['user_agent']!, _userAgentMeta),
      );
    }
    if (data.containsKey('update_interval_min')) {
      context.handle(
        _updateIntervalMinMeta,
        updateIntervalMin.isAcceptableOrUnknown(
          data['update_interval_min']!,
          _updateIntervalMinMeta,
        ),
      );
    }
    if (data.containsKey('auto_update')) {
      context.handle(
        _autoUpdateMeta,
        autoUpdate.isAcceptableOrUnknown(data['auto_update']!, _autoUpdateMeta),
      );
    }
    if (data.containsKey('use_proxy_update')) {
      context.handle(
        _useProxyUpdateMeta,
        useProxyUpdate.isAcceptableOrUnknown(
          data['use_proxy_update']!,
          _useProxyUpdateMeta,
        ),
      );
    }
    if (data.containsKey('last_updated_at')) {
      context.handle(
        _lastUpdatedAtMeta,
        lastUpdatedAt.isAcceptableOrUnknown(
          data['last_updated_at']!,
          _lastUpdatedAtMeta,
        ),
      );
    }
    if (data.containsKey('last_error')) {
      context.handle(
        _lastErrorMeta,
        lastError.isAcceptableOrUnknown(data['last_error']!, _lastErrorMeta),
      );
    }
    if (data.containsKey('source_format')) {
      context.handle(
        _sourceFormatMeta,
        sourceFormat.isAcceptableOrUnknown(
          data['source_format']!,
          _sourceFormatMeta,
        ),
      );
    }
    if (data.containsKey('raw_rel_path')) {
      context.handle(
        _rawRelPathMeta,
        rawRelPath.isAcceptableOrUnknown(
          data['raw_rel_path']!,
          _rawRelPathMeta,
        ),
      );
    }
    if (data.containsKey('base_extra_json')) {
      context.handle(
        _baseExtraJsonMeta,
        baseExtraJson.isAcceptableOrUnknown(
          data['base_extra_json']!,
          _baseExtraJsonMeta,
        ),
      );
    }
    if (data.containsKey('info_upload')) {
      context.handle(
        _infoUploadMeta,
        infoUpload.isAcceptableOrUnknown(data['info_upload']!, _infoUploadMeta),
      );
    }
    if (data.containsKey('info_download')) {
      context.handle(
        _infoDownloadMeta,
        infoDownload.isAcceptableOrUnknown(
          data['info_download']!,
          _infoDownloadMeta,
        ),
      );
    }
    if (data.containsKey('info_total')) {
      context.handle(
        _infoTotalMeta,
        infoTotal.isAcceptableOrUnknown(data['info_total']!, _infoTotalMeta),
      );
    }
    if (data.containsKey('info_expire')) {
      context.handle(
        _infoExpireMeta,
        infoExpire.isAcceptableOrUnknown(data['info_expire']!, _infoExpireMeta),
      );
    }
    if (data.containsKey('web_page_url')) {
      context.handle(
        _webPageUrlMeta,
        webPageUrl.isAcceptableOrUnknown(
          data['web_page_url']!,
          _webPageUrlMeta,
        ),
      );
    }
    if (data.containsKey('rule_source')) {
      context.handle(
        _ruleSourceMeta,
        ruleSource.isAcceptableOrUnknown(data['rule_source']!, _ruleSourceMeta),
      );
    }
    if (data.containsKey('primary_group')) {
      context.handle(
        _primaryGroupMeta,
        primaryGroup.isAcceptableOrUnknown(
          data['primary_group']!,
          _primaryGroupMeta,
        ),
      );
    }
    if (data.containsKey('sort_order')) {
      context.handle(
        _sortOrderMeta,
        sortOrder.isAcceptableOrUnknown(data['sort_order']!, _sortOrderMeta),
      );
    }
    if (data.containsKey('is_active')) {
      context.handle(
        _isActiveMeta,
        isActive.isAcceptableOrUnknown(data['is_active']!, _isActiveMeta),
      );
    }
    if (data.containsKey('solo_node')) {
      context.handle(
        _soloNodeMeta,
        soloNode.isAcceptableOrUnknown(data['solo_node']!, _soloNodeMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  Profile map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return Profile(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      kind: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}kind'],
      )!,
      name: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}name'],
      )!,
      url: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}url'],
      ),
      userAgent: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}user_agent'],
      ),
      updateIntervalMin: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}update_interval_min'],
      ),
      autoUpdate: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}auto_update'],
      )!,
      useProxyUpdate: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}use_proxy_update'],
      )!,
      lastUpdatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}last_updated_at'],
      ),
      lastError: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}last_error'],
      ),
      sourceFormat: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}source_format'],
      ),
      rawRelPath: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}raw_rel_path'],
      ),
      baseExtraJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}base_extra_json'],
      )!,
      infoUpload: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}info_upload'],
      ),
      infoDownload: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}info_download'],
      ),
      infoTotal: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}info_total'],
      ),
      infoExpire: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}info_expire'],
      ),
      webPageUrl: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}web_page_url'],
      ),
      ruleSource: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}rule_source'],
      ),
      primaryGroup: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}primary_group'],
      ),
      sortOrder: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}sort_order'],
      )!,
      isActive: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}is_active'],
      )!,
      soloNode: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}solo_node'],
      ),
    );
  }

  @override
  $ProfilesTable createAlias(String alias) {
    return $ProfilesTable(attachedDatabase, alias);
  }
}

class Profile extends DataClass implements Insertable<Profile> {
  final int id;
  final String kind;
  final String name;
  final String? url;
  final String? userAgent;
  final int? updateIntervalMin;
  final bool autoUpdate;
  final bool useProxyUpdate;
  final int? lastUpdatedAt;
  final String? lastError;
  final String? sourceFormat;
  final String? rawRelPath;
  final String baseExtraJson;
  final int? infoUpload;
  final int? infoDownload;
  final int? infoTotal;
  final int? infoExpire;
  final String? webPageUrl;

  /// Pure-node sources only: 'template:bypass_cn' | 'template:global' | 'borrow:ID'
  final String? ruleSource;
  final String? primaryGroup;
  final int sortOrder;
  final bool isActive;

  /// Library only (docs/M3.3.md R6): run just this own node instead of the
  /// whole library. Not a foreign key: a deleted node simply stops matching.
  final int? soloNode;
  const Profile({
    required this.id,
    required this.kind,
    required this.name,
    this.url,
    this.userAgent,
    this.updateIntervalMin,
    required this.autoUpdate,
    required this.useProxyUpdate,
    this.lastUpdatedAt,
    this.lastError,
    this.sourceFormat,
    this.rawRelPath,
    required this.baseExtraJson,
    this.infoUpload,
    this.infoDownload,
    this.infoTotal,
    this.infoExpire,
    this.webPageUrl,
    this.ruleSource,
    this.primaryGroup,
    required this.sortOrder,
    required this.isActive,
    this.soloNode,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['kind'] = Variable<String>(kind);
    map['name'] = Variable<String>(name);
    if (!nullToAbsent || url != null) {
      map['url'] = Variable<String>(url);
    }
    if (!nullToAbsent || userAgent != null) {
      map['user_agent'] = Variable<String>(userAgent);
    }
    if (!nullToAbsent || updateIntervalMin != null) {
      map['update_interval_min'] = Variable<int>(updateIntervalMin);
    }
    map['auto_update'] = Variable<bool>(autoUpdate);
    map['use_proxy_update'] = Variable<bool>(useProxyUpdate);
    if (!nullToAbsent || lastUpdatedAt != null) {
      map['last_updated_at'] = Variable<int>(lastUpdatedAt);
    }
    if (!nullToAbsent || lastError != null) {
      map['last_error'] = Variable<String>(lastError);
    }
    if (!nullToAbsent || sourceFormat != null) {
      map['source_format'] = Variable<String>(sourceFormat);
    }
    if (!nullToAbsent || rawRelPath != null) {
      map['raw_rel_path'] = Variable<String>(rawRelPath);
    }
    map['base_extra_json'] = Variable<String>(baseExtraJson);
    if (!nullToAbsent || infoUpload != null) {
      map['info_upload'] = Variable<int>(infoUpload);
    }
    if (!nullToAbsent || infoDownload != null) {
      map['info_download'] = Variable<int>(infoDownload);
    }
    if (!nullToAbsent || infoTotal != null) {
      map['info_total'] = Variable<int>(infoTotal);
    }
    if (!nullToAbsent || infoExpire != null) {
      map['info_expire'] = Variable<int>(infoExpire);
    }
    if (!nullToAbsent || webPageUrl != null) {
      map['web_page_url'] = Variable<String>(webPageUrl);
    }
    if (!nullToAbsent || ruleSource != null) {
      map['rule_source'] = Variable<String>(ruleSource);
    }
    if (!nullToAbsent || primaryGroup != null) {
      map['primary_group'] = Variable<String>(primaryGroup);
    }
    map['sort_order'] = Variable<int>(sortOrder);
    map['is_active'] = Variable<bool>(isActive);
    if (!nullToAbsent || soloNode != null) {
      map['solo_node'] = Variable<int>(soloNode);
    }
    return map;
  }

  ProfilesCompanion toCompanion(bool nullToAbsent) {
    return ProfilesCompanion(
      id: Value(id),
      kind: Value(kind),
      name: Value(name),
      url: url == null && nullToAbsent ? const Value.absent() : Value(url),
      userAgent: userAgent == null && nullToAbsent
          ? const Value.absent()
          : Value(userAgent),
      updateIntervalMin: updateIntervalMin == null && nullToAbsent
          ? const Value.absent()
          : Value(updateIntervalMin),
      autoUpdate: Value(autoUpdate),
      useProxyUpdate: Value(useProxyUpdate),
      lastUpdatedAt: lastUpdatedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(lastUpdatedAt),
      lastError: lastError == null && nullToAbsent
          ? const Value.absent()
          : Value(lastError),
      sourceFormat: sourceFormat == null && nullToAbsent
          ? const Value.absent()
          : Value(sourceFormat),
      rawRelPath: rawRelPath == null && nullToAbsent
          ? const Value.absent()
          : Value(rawRelPath),
      baseExtraJson: Value(baseExtraJson),
      infoUpload: infoUpload == null && nullToAbsent
          ? const Value.absent()
          : Value(infoUpload),
      infoDownload: infoDownload == null && nullToAbsent
          ? const Value.absent()
          : Value(infoDownload),
      infoTotal: infoTotal == null && nullToAbsent
          ? const Value.absent()
          : Value(infoTotal),
      infoExpire: infoExpire == null && nullToAbsent
          ? const Value.absent()
          : Value(infoExpire),
      webPageUrl: webPageUrl == null && nullToAbsent
          ? const Value.absent()
          : Value(webPageUrl),
      ruleSource: ruleSource == null && nullToAbsent
          ? const Value.absent()
          : Value(ruleSource),
      primaryGroup: primaryGroup == null && nullToAbsent
          ? const Value.absent()
          : Value(primaryGroup),
      sortOrder: Value(sortOrder),
      isActive: Value(isActive),
      soloNode: soloNode == null && nullToAbsent
          ? const Value.absent()
          : Value(soloNode),
    );
  }

  factory Profile.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return Profile(
      id: serializer.fromJson<int>(json['id']),
      kind: serializer.fromJson<String>(json['kind']),
      name: serializer.fromJson<String>(json['name']),
      url: serializer.fromJson<String?>(json['url']),
      userAgent: serializer.fromJson<String?>(json['userAgent']),
      updateIntervalMin: serializer.fromJson<int?>(json['updateIntervalMin']),
      autoUpdate: serializer.fromJson<bool>(json['autoUpdate']),
      useProxyUpdate: serializer.fromJson<bool>(json['useProxyUpdate']),
      lastUpdatedAt: serializer.fromJson<int?>(json['lastUpdatedAt']),
      lastError: serializer.fromJson<String?>(json['lastError']),
      sourceFormat: serializer.fromJson<String?>(json['sourceFormat']),
      rawRelPath: serializer.fromJson<String?>(json['rawRelPath']),
      baseExtraJson: serializer.fromJson<String>(json['baseExtraJson']),
      infoUpload: serializer.fromJson<int?>(json['infoUpload']),
      infoDownload: serializer.fromJson<int?>(json['infoDownload']),
      infoTotal: serializer.fromJson<int?>(json['infoTotal']),
      infoExpire: serializer.fromJson<int?>(json['infoExpire']),
      webPageUrl: serializer.fromJson<String?>(json['webPageUrl']),
      ruleSource: serializer.fromJson<String?>(json['ruleSource']),
      primaryGroup: serializer.fromJson<String?>(json['primaryGroup']),
      sortOrder: serializer.fromJson<int>(json['sortOrder']),
      isActive: serializer.fromJson<bool>(json['isActive']),
      soloNode: serializer.fromJson<int?>(json['soloNode']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'kind': serializer.toJson<String>(kind),
      'name': serializer.toJson<String>(name),
      'url': serializer.toJson<String?>(url),
      'userAgent': serializer.toJson<String?>(userAgent),
      'updateIntervalMin': serializer.toJson<int?>(updateIntervalMin),
      'autoUpdate': serializer.toJson<bool>(autoUpdate),
      'useProxyUpdate': serializer.toJson<bool>(useProxyUpdate),
      'lastUpdatedAt': serializer.toJson<int?>(lastUpdatedAt),
      'lastError': serializer.toJson<String?>(lastError),
      'sourceFormat': serializer.toJson<String?>(sourceFormat),
      'rawRelPath': serializer.toJson<String?>(rawRelPath),
      'baseExtraJson': serializer.toJson<String>(baseExtraJson),
      'infoUpload': serializer.toJson<int?>(infoUpload),
      'infoDownload': serializer.toJson<int?>(infoDownload),
      'infoTotal': serializer.toJson<int?>(infoTotal),
      'infoExpire': serializer.toJson<int?>(infoExpire),
      'webPageUrl': serializer.toJson<String?>(webPageUrl),
      'ruleSource': serializer.toJson<String?>(ruleSource),
      'primaryGroup': serializer.toJson<String?>(primaryGroup),
      'sortOrder': serializer.toJson<int>(sortOrder),
      'isActive': serializer.toJson<bool>(isActive),
      'soloNode': serializer.toJson<int?>(soloNode),
    };
  }

  Profile copyWith({
    int? id,
    String? kind,
    String? name,
    Value<String?> url = const Value.absent(),
    Value<String?> userAgent = const Value.absent(),
    Value<int?> updateIntervalMin = const Value.absent(),
    bool? autoUpdate,
    bool? useProxyUpdate,
    Value<int?> lastUpdatedAt = const Value.absent(),
    Value<String?> lastError = const Value.absent(),
    Value<String?> sourceFormat = const Value.absent(),
    Value<String?> rawRelPath = const Value.absent(),
    String? baseExtraJson,
    Value<int?> infoUpload = const Value.absent(),
    Value<int?> infoDownload = const Value.absent(),
    Value<int?> infoTotal = const Value.absent(),
    Value<int?> infoExpire = const Value.absent(),
    Value<String?> webPageUrl = const Value.absent(),
    Value<String?> ruleSource = const Value.absent(),
    Value<String?> primaryGroup = const Value.absent(),
    int? sortOrder,
    bool? isActive,
    Value<int?> soloNode = const Value.absent(),
  }) => Profile(
    id: id ?? this.id,
    kind: kind ?? this.kind,
    name: name ?? this.name,
    url: url.present ? url.value : this.url,
    userAgent: userAgent.present ? userAgent.value : this.userAgent,
    updateIntervalMin: updateIntervalMin.present
        ? updateIntervalMin.value
        : this.updateIntervalMin,
    autoUpdate: autoUpdate ?? this.autoUpdate,
    useProxyUpdate: useProxyUpdate ?? this.useProxyUpdate,
    lastUpdatedAt: lastUpdatedAt.present
        ? lastUpdatedAt.value
        : this.lastUpdatedAt,
    lastError: lastError.present ? lastError.value : this.lastError,
    sourceFormat: sourceFormat.present ? sourceFormat.value : this.sourceFormat,
    rawRelPath: rawRelPath.present ? rawRelPath.value : this.rawRelPath,
    baseExtraJson: baseExtraJson ?? this.baseExtraJson,
    infoUpload: infoUpload.present ? infoUpload.value : this.infoUpload,
    infoDownload: infoDownload.present ? infoDownload.value : this.infoDownload,
    infoTotal: infoTotal.present ? infoTotal.value : this.infoTotal,
    infoExpire: infoExpire.present ? infoExpire.value : this.infoExpire,
    webPageUrl: webPageUrl.present ? webPageUrl.value : this.webPageUrl,
    ruleSource: ruleSource.present ? ruleSource.value : this.ruleSource,
    primaryGroup: primaryGroup.present ? primaryGroup.value : this.primaryGroup,
    sortOrder: sortOrder ?? this.sortOrder,
    isActive: isActive ?? this.isActive,
    soloNode: soloNode.present ? soloNode.value : this.soloNode,
  );
  Profile copyWithCompanion(ProfilesCompanion data) {
    return Profile(
      id: data.id.present ? data.id.value : this.id,
      kind: data.kind.present ? data.kind.value : this.kind,
      name: data.name.present ? data.name.value : this.name,
      url: data.url.present ? data.url.value : this.url,
      userAgent: data.userAgent.present ? data.userAgent.value : this.userAgent,
      updateIntervalMin: data.updateIntervalMin.present
          ? data.updateIntervalMin.value
          : this.updateIntervalMin,
      autoUpdate: data.autoUpdate.present
          ? data.autoUpdate.value
          : this.autoUpdate,
      useProxyUpdate: data.useProxyUpdate.present
          ? data.useProxyUpdate.value
          : this.useProxyUpdate,
      lastUpdatedAt: data.lastUpdatedAt.present
          ? data.lastUpdatedAt.value
          : this.lastUpdatedAt,
      lastError: data.lastError.present ? data.lastError.value : this.lastError,
      sourceFormat: data.sourceFormat.present
          ? data.sourceFormat.value
          : this.sourceFormat,
      rawRelPath: data.rawRelPath.present
          ? data.rawRelPath.value
          : this.rawRelPath,
      baseExtraJson: data.baseExtraJson.present
          ? data.baseExtraJson.value
          : this.baseExtraJson,
      infoUpload: data.infoUpload.present
          ? data.infoUpload.value
          : this.infoUpload,
      infoDownload: data.infoDownload.present
          ? data.infoDownload.value
          : this.infoDownload,
      infoTotal: data.infoTotal.present ? data.infoTotal.value : this.infoTotal,
      infoExpire: data.infoExpire.present
          ? data.infoExpire.value
          : this.infoExpire,
      webPageUrl: data.webPageUrl.present
          ? data.webPageUrl.value
          : this.webPageUrl,
      ruleSource: data.ruleSource.present
          ? data.ruleSource.value
          : this.ruleSource,
      primaryGroup: data.primaryGroup.present
          ? data.primaryGroup.value
          : this.primaryGroup,
      sortOrder: data.sortOrder.present ? data.sortOrder.value : this.sortOrder,
      isActive: data.isActive.present ? data.isActive.value : this.isActive,
      soloNode: data.soloNode.present ? data.soloNode.value : this.soloNode,
    );
  }

  @override
  String toString() {
    return (StringBuffer('Profile(')
          ..write('id: $id, ')
          ..write('kind: $kind, ')
          ..write('name: $name, ')
          ..write('url: $url, ')
          ..write('userAgent: $userAgent, ')
          ..write('updateIntervalMin: $updateIntervalMin, ')
          ..write('autoUpdate: $autoUpdate, ')
          ..write('useProxyUpdate: $useProxyUpdate, ')
          ..write('lastUpdatedAt: $lastUpdatedAt, ')
          ..write('lastError: $lastError, ')
          ..write('sourceFormat: $sourceFormat, ')
          ..write('rawRelPath: $rawRelPath, ')
          ..write('baseExtraJson: $baseExtraJson, ')
          ..write('infoUpload: $infoUpload, ')
          ..write('infoDownload: $infoDownload, ')
          ..write('infoTotal: $infoTotal, ')
          ..write('infoExpire: $infoExpire, ')
          ..write('webPageUrl: $webPageUrl, ')
          ..write('ruleSource: $ruleSource, ')
          ..write('primaryGroup: $primaryGroup, ')
          ..write('sortOrder: $sortOrder, ')
          ..write('isActive: $isActive, ')
          ..write('soloNode: $soloNode')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hashAll([
    id,
    kind,
    name,
    url,
    userAgent,
    updateIntervalMin,
    autoUpdate,
    useProxyUpdate,
    lastUpdatedAt,
    lastError,
    sourceFormat,
    rawRelPath,
    baseExtraJson,
    infoUpload,
    infoDownload,
    infoTotal,
    infoExpire,
    webPageUrl,
    ruleSource,
    primaryGroup,
    sortOrder,
    isActive,
    soloNode,
  ]);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is Profile &&
          other.id == this.id &&
          other.kind == this.kind &&
          other.name == this.name &&
          other.url == this.url &&
          other.userAgent == this.userAgent &&
          other.updateIntervalMin == this.updateIntervalMin &&
          other.autoUpdate == this.autoUpdate &&
          other.useProxyUpdate == this.useProxyUpdate &&
          other.lastUpdatedAt == this.lastUpdatedAt &&
          other.lastError == this.lastError &&
          other.sourceFormat == this.sourceFormat &&
          other.rawRelPath == this.rawRelPath &&
          other.baseExtraJson == this.baseExtraJson &&
          other.infoUpload == this.infoUpload &&
          other.infoDownload == this.infoDownload &&
          other.infoTotal == this.infoTotal &&
          other.infoExpire == this.infoExpire &&
          other.webPageUrl == this.webPageUrl &&
          other.ruleSource == this.ruleSource &&
          other.primaryGroup == this.primaryGroup &&
          other.sortOrder == this.sortOrder &&
          other.isActive == this.isActive &&
          other.soloNode == this.soloNode);
}

class ProfilesCompanion extends UpdateCompanion<Profile> {
  final Value<int> id;
  final Value<String> kind;
  final Value<String> name;
  final Value<String?> url;
  final Value<String?> userAgent;
  final Value<int?> updateIntervalMin;
  final Value<bool> autoUpdate;
  final Value<bool> useProxyUpdate;
  final Value<int?> lastUpdatedAt;
  final Value<String?> lastError;
  final Value<String?> sourceFormat;
  final Value<String?> rawRelPath;
  final Value<String> baseExtraJson;
  final Value<int?> infoUpload;
  final Value<int?> infoDownload;
  final Value<int?> infoTotal;
  final Value<int?> infoExpire;
  final Value<String?> webPageUrl;
  final Value<String?> ruleSource;
  final Value<String?> primaryGroup;
  final Value<int> sortOrder;
  final Value<bool> isActive;
  final Value<int?> soloNode;
  const ProfilesCompanion({
    this.id = const Value.absent(),
    this.kind = const Value.absent(),
    this.name = const Value.absent(),
    this.url = const Value.absent(),
    this.userAgent = const Value.absent(),
    this.updateIntervalMin = const Value.absent(),
    this.autoUpdate = const Value.absent(),
    this.useProxyUpdate = const Value.absent(),
    this.lastUpdatedAt = const Value.absent(),
    this.lastError = const Value.absent(),
    this.sourceFormat = const Value.absent(),
    this.rawRelPath = const Value.absent(),
    this.baseExtraJson = const Value.absent(),
    this.infoUpload = const Value.absent(),
    this.infoDownload = const Value.absent(),
    this.infoTotal = const Value.absent(),
    this.infoExpire = const Value.absent(),
    this.webPageUrl = const Value.absent(),
    this.ruleSource = const Value.absent(),
    this.primaryGroup = const Value.absent(),
    this.sortOrder = const Value.absent(),
    this.isActive = const Value.absent(),
    this.soloNode = const Value.absent(),
  });
  ProfilesCompanion.insert({
    this.id = const Value.absent(),
    required String kind,
    required String name,
    this.url = const Value.absent(),
    this.userAgent = const Value.absent(),
    this.updateIntervalMin = const Value.absent(),
    this.autoUpdate = const Value.absent(),
    this.useProxyUpdate = const Value.absent(),
    this.lastUpdatedAt = const Value.absent(),
    this.lastError = const Value.absent(),
    this.sourceFormat = const Value.absent(),
    this.rawRelPath = const Value.absent(),
    this.baseExtraJson = const Value.absent(),
    this.infoUpload = const Value.absent(),
    this.infoDownload = const Value.absent(),
    this.infoTotal = const Value.absent(),
    this.infoExpire = const Value.absent(),
    this.webPageUrl = const Value.absent(),
    this.ruleSource = const Value.absent(),
    this.primaryGroup = const Value.absent(),
    this.sortOrder = const Value.absent(),
    this.isActive = const Value.absent(),
    this.soloNode = const Value.absent(),
  }) : kind = Value(kind),
       name = Value(name);
  static Insertable<Profile> custom({
    Expression<int>? id,
    Expression<String>? kind,
    Expression<String>? name,
    Expression<String>? url,
    Expression<String>? userAgent,
    Expression<int>? updateIntervalMin,
    Expression<bool>? autoUpdate,
    Expression<bool>? useProxyUpdate,
    Expression<int>? lastUpdatedAt,
    Expression<String>? lastError,
    Expression<String>? sourceFormat,
    Expression<String>? rawRelPath,
    Expression<String>? baseExtraJson,
    Expression<int>? infoUpload,
    Expression<int>? infoDownload,
    Expression<int>? infoTotal,
    Expression<int>? infoExpire,
    Expression<String>? webPageUrl,
    Expression<String>? ruleSource,
    Expression<String>? primaryGroup,
    Expression<int>? sortOrder,
    Expression<bool>? isActive,
    Expression<int>? soloNode,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (kind != null) 'kind': kind,
      if (name != null) 'name': name,
      if (url != null) 'url': url,
      if (userAgent != null) 'user_agent': userAgent,
      if (updateIntervalMin != null) 'update_interval_min': updateIntervalMin,
      if (autoUpdate != null) 'auto_update': autoUpdate,
      if (useProxyUpdate != null) 'use_proxy_update': useProxyUpdate,
      if (lastUpdatedAt != null) 'last_updated_at': lastUpdatedAt,
      if (lastError != null) 'last_error': lastError,
      if (sourceFormat != null) 'source_format': sourceFormat,
      if (rawRelPath != null) 'raw_rel_path': rawRelPath,
      if (baseExtraJson != null) 'base_extra_json': baseExtraJson,
      if (infoUpload != null) 'info_upload': infoUpload,
      if (infoDownload != null) 'info_download': infoDownload,
      if (infoTotal != null) 'info_total': infoTotal,
      if (infoExpire != null) 'info_expire': infoExpire,
      if (webPageUrl != null) 'web_page_url': webPageUrl,
      if (ruleSource != null) 'rule_source': ruleSource,
      if (primaryGroup != null) 'primary_group': primaryGroup,
      if (sortOrder != null) 'sort_order': sortOrder,
      if (isActive != null) 'is_active': isActive,
      if (soloNode != null) 'solo_node': soloNode,
    });
  }

  ProfilesCompanion copyWith({
    Value<int>? id,
    Value<String>? kind,
    Value<String>? name,
    Value<String?>? url,
    Value<String?>? userAgent,
    Value<int?>? updateIntervalMin,
    Value<bool>? autoUpdate,
    Value<bool>? useProxyUpdate,
    Value<int?>? lastUpdatedAt,
    Value<String?>? lastError,
    Value<String?>? sourceFormat,
    Value<String?>? rawRelPath,
    Value<String>? baseExtraJson,
    Value<int?>? infoUpload,
    Value<int?>? infoDownload,
    Value<int?>? infoTotal,
    Value<int?>? infoExpire,
    Value<String?>? webPageUrl,
    Value<String?>? ruleSource,
    Value<String?>? primaryGroup,
    Value<int>? sortOrder,
    Value<bool>? isActive,
    Value<int?>? soloNode,
  }) {
    return ProfilesCompanion(
      id: id ?? this.id,
      kind: kind ?? this.kind,
      name: name ?? this.name,
      url: url ?? this.url,
      userAgent: userAgent ?? this.userAgent,
      updateIntervalMin: updateIntervalMin ?? this.updateIntervalMin,
      autoUpdate: autoUpdate ?? this.autoUpdate,
      useProxyUpdate: useProxyUpdate ?? this.useProxyUpdate,
      lastUpdatedAt: lastUpdatedAt ?? this.lastUpdatedAt,
      lastError: lastError ?? this.lastError,
      sourceFormat: sourceFormat ?? this.sourceFormat,
      rawRelPath: rawRelPath ?? this.rawRelPath,
      baseExtraJson: baseExtraJson ?? this.baseExtraJson,
      infoUpload: infoUpload ?? this.infoUpload,
      infoDownload: infoDownload ?? this.infoDownload,
      infoTotal: infoTotal ?? this.infoTotal,
      infoExpire: infoExpire ?? this.infoExpire,
      webPageUrl: webPageUrl ?? this.webPageUrl,
      ruleSource: ruleSource ?? this.ruleSource,
      primaryGroup: primaryGroup ?? this.primaryGroup,
      sortOrder: sortOrder ?? this.sortOrder,
      isActive: isActive ?? this.isActive,
      soloNode: soloNode ?? this.soloNode,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (kind.present) {
      map['kind'] = Variable<String>(kind.value);
    }
    if (name.present) {
      map['name'] = Variable<String>(name.value);
    }
    if (url.present) {
      map['url'] = Variable<String>(url.value);
    }
    if (userAgent.present) {
      map['user_agent'] = Variable<String>(userAgent.value);
    }
    if (updateIntervalMin.present) {
      map['update_interval_min'] = Variable<int>(updateIntervalMin.value);
    }
    if (autoUpdate.present) {
      map['auto_update'] = Variable<bool>(autoUpdate.value);
    }
    if (useProxyUpdate.present) {
      map['use_proxy_update'] = Variable<bool>(useProxyUpdate.value);
    }
    if (lastUpdatedAt.present) {
      map['last_updated_at'] = Variable<int>(lastUpdatedAt.value);
    }
    if (lastError.present) {
      map['last_error'] = Variable<String>(lastError.value);
    }
    if (sourceFormat.present) {
      map['source_format'] = Variable<String>(sourceFormat.value);
    }
    if (rawRelPath.present) {
      map['raw_rel_path'] = Variable<String>(rawRelPath.value);
    }
    if (baseExtraJson.present) {
      map['base_extra_json'] = Variable<String>(baseExtraJson.value);
    }
    if (infoUpload.present) {
      map['info_upload'] = Variable<int>(infoUpload.value);
    }
    if (infoDownload.present) {
      map['info_download'] = Variable<int>(infoDownload.value);
    }
    if (infoTotal.present) {
      map['info_total'] = Variable<int>(infoTotal.value);
    }
    if (infoExpire.present) {
      map['info_expire'] = Variable<int>(infoExpire.value);
    }
    if (webPageUrl.present) {
      map['web_page_url'] = Variable<String>(webPageUrl.value);
    }
    if (ruleSource.present) {
      map['rule_source'] = Variable<String>(ruleSource.value);
    }
    if (primaryGroup.present) {
      map['primary_group'] = Variable<String>(primaryGroup.value);
    }
    if (sortOrder.present) {
      map['sort_order'] = Variable<int>(sortOrder.value);
    }
    if (isActive.present) {
      map['is_active'] = Variable<bool>(isActive.value);
    }
    if (soloNode.present) {
      map['solo_node'] = Variable<int>(soloNode.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('ProfilesCompanion(')
          ..write('id: $id, ')
          ..write('kind: $kind, ')
          ..write('name: $name, ')
          ..write('url: $url, ')
          ..write('userAgent: $userAgent, ')
          ..write('updateIntervalMin: $updateIntervalMin, ')
          ..write('autoUpdate: $autoUpdate, ')
          ..write('useProxyUpdate: $useProxyUpdate, ')
          ..write('lastUpdatedAt: $lastUpdatedAt, ')
          ..write('lastError: $lastError, ')
          ..write('sourceFormat: $sourceFormat, ')
          ..write('rawRelPath: $rawRelPath, ')
          ..write('baseExtraJson: $baseExtraJson, ')
          ..write('infoUpload: $infoUpload, ')
          ..write('infoDownload: $infoDownload, ')
          ..write('infoTotal: $infoTotal, ')
          ..write('infoExpire: $infoExpire, ')
          ..write('webPageUrl: $webPageUrl, ')
          ..write('ruleSource: $ruleSource, ')
          ..write('primaryGroup: $primaryGroup, ')
          ..write('sortOrder: $sortOrder, ')
          ..write('isActive: $isActive, ')
          ..write('soloNode: $soloNode')
          ..write(')'))
        .toString();
  }
}

class $NodesTable extends Nodes with TableInfo<$NodesTable, Node> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $NodesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _ownerProfileMeta = const VerificationMeta(
    'ownerProfile',
  );
  @override
  late final GeneratedColumn<int> ownerProfile = GeneratedColumn<int>(
    'owner_profile',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES profiles (id) ON DELETE CASCADE',
    ),
  );
  static const VerificationMeta _sourceMeta = const VerificationMeta('source');
  @override
  late final GeneratedColumn<String> source = GeneratedColumn<String>(
    'source',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _typeMeta = const VerificationMeta('type');
  @override
  late final GeneratedColumn<String> type = GeneratedColumn<String>(
    'type',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _upstreamNameMeta = const VerificationMeta(
    'upstreamName',
  );
  @override
  late final GeneratedColumn<String> upstreamName = GeneratedColumn<String>(
    'upstream_name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _upstreamIdMeta = const VerificationMeta(
    'upstreamId',
  );
  @override
  late final GeneratedColumn<String> upstreamId = GeneratedColumn<String>(
    'upstream_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _fpFullMeta = const VerificationMeta('fpFull');
  @override
  late final GeneratedColumn<String> fpFull = GeneratedColumn<String>(
    'fp_full',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _fpCoreMeta = const VerificationMeta('fpCore');
  @override
  late final GeneratedColumn<String> fpCore = GeneratedColumn<String>(
    'fp_core',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _mihomoSpecMeta = const VerificationMeta(
    'mihomoSpec',
  );
  @override
  late final GeneratedColumn<String> mihomoSpec = GeneratedColumn<String>(
    'mihomo_spec',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _xrayOutboundMeta = const VerificationMeta(
    'xrayOutbound',
  );
  @override
  late final GeneratedColumn<String> xrayOutbound = GeneratedColumn<String>(
    'xray_outbound',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _sourceRawMeta = const VerificationMeta(
    'sourceRaw',
  );
  @override
  late final GeneratedColumn<String> sourceRaw = GeneratedColumn<String>(
    'source_raw',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _capsMeta = const VerificationMeta('caps');
  @override
  late final GeneratedColumn<int> caps = GeneratedColumn<int>(
    'caps',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _engineMeta = const VerificationMeta('engine');
  @override
  late final GeneratedColumn<String> engine = GeneratedColumn<String>(
    'engine',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('mihomo'),
  );
  static const VerificationMeta _userPatchMeta = const VerificationMeta(
    'userPatch',
  );
  @override
  late final GeneratedColumn<String> userPatch = GeneratedColumn<String>(
    'user_patch',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _remarkMeta = const VerificationMeta('remark');
  @override
  late final GeneratedColumn<String> remark = GeneratedColumn<String>(
    'remark',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _favoriteMeta = const VerificationMeta(
    'favorite',
  );
  @override
  late final GeneratedColumn<bool> favorite = GeneratedColumn<bool>(
    'favorite',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("favorite" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _hiddenMeta = const VerificationMeta('hidden');
  @override
  late final GeneratedColumn<bool> hidden = GeneratedColumn<bool>(
    'hidden',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("hidden" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _staleMeta = const VerificationMeta('stale');
  @override
  late final GeneratedColumn<bool> stale = GeneratedColumn<bool>(
    'stale',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("stale" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _needsReviewMeta = const VerificationMeta(
    'needsReview',
  );
  @override
  late final GeneratedColumn<bool> needsReview = GeneratedColumn<bool>(
    'needs_review',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("needs_review" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _sortOrderMeta = const VerificationMeta(
    'sortOrder',
  );
  @override
  late final GeneratedColumn<int> sortOrder = GeneratedColumn<int>(
    'sort_order',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _lastDelayMsMeta = const VerificationMeta(
    'lastDelayMs',
  );
  @override
  late final GeneratedColumn<int> lastDelayMs = GeneratedColumn<int>(
    'last_delay_ms',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _lastTestedAtMeta = const VerificationMeta(
    'lastTestedAt',
  );
  @override
  late final GeneratedColumn<int> lastTestedAt = GeneratedColumn<int>(
    'last_tested_at',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    ownerProfile,
    source,
    type,
    upstreamName,
    upstreamId,
    fpFull,
    fpCore,
    mihomoSpec,
    xrayOutbound,
    sourceRaw,
    caps,
    engine,
    userPatch,
    remark,
    favorite,
    hidden,
    stale,
    needsReview,
    sortOrder,
    lastDelayMs,
    lastTestedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'nodes';
  @override
  VerificationContext validateIntegrity(
    Insertable<Node> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('owner_profile')) {
      context.handle(
        _ownerProfileMeta,
        ownerProfile.isAcceptableOrUnknown(
          data['owner_profile']!,
          _ownerProfileMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_ownerProfileMeta);
    }
    if (data.containsKey('source')) {
      context.handle(
        _sourceMeta,
        source.isAcceptableOrUnknown(data['source']!, _sourceMeta),
      );
    } else if (isInserting) {
      context.missing(_sourceMeta);
    }
    if (data.containsKey('type')) {
      context.handle(
        _typeMeta,
        type.isAcceptableOrUnknown(data['type']!, _typeMeta),
      );
    } else if (isInserting) {
      context.missing(_typeMeta);
    }
    if (data.containsKey('upstream_name')) {
      context.handle(
        _upstreamNameMeta,
        upstreamName.isAcceptableOrUnknown(
          data['upstream_name']!,
          _upstreamNameMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_upstreamNameMeta);
    }
    if (data.containsKey('upstream_id')) {
      context.handle(
        _upstreamIdMeta,
        upstreamId.isAcceptableOrUnknown(data['upstream_id']!, _upstreamIdMeta),
      );
    }
    if (data.containsKey('fp_full')) {
      context.handle(
        _fpFullMeta,
        fpFull.isAcceptableOrUnknown(data['fp_full']!, _fpFullMeta),
      );
    } else if (isInserting) {
      context.missing(_fpFullMeta);
    }
    if (data.containsKey('fp_core')) {
      context.handle(
        _fpCoreMeta,
        fpCore.isAcceptableOrUnknown(data['fp_core']!, _fpCoreMeta),
      );
    } else if (isInserting) {
      context.missing(_fpCoreMeta);
    }
    if (data.containsKey('mihomo_spec')) {
      context.handle(
        _mihomoSpecMeta,
        mihomoSpec.isAcceptableOrUnknown(data['mihomo_spec']!, _mihomoSpecMeta),
      );
    }
    if (data.containsKey('xray_outbound')) {
      context.handle(
        _xrayOutboundMeta,
        xrayOutbound.isAcceptableOrUnknown(
          data['xray_outbound']!,
          _xrayOutboundMeta,
        ),
      );
    }
    if (data.containsKey('source_raw')) {
      context.handle(
        _sourceRawMeta,
        sourceRaw.isAcceptableOrUnknown(data['source_raw']!, _sourceRawMeta),
      );
    }
    if (data.containsKey('caps')) {
      context.handle(
        _capsMeta,
        caps.isAcceptableOrUnknown(data['caps']!, _capsMeta),
      );
    }
    if (data.containsKey('engine')) {
      context.handle(
        _engineMeta,
        engine.isAcceptableOrUnknown(data['engine']!, _engineMeta),
      );
    }
    if (data.containsKey('user_patch')) {
      context.handle(
        _userPatchMeta,
        userPatch.isAcceptableOrUnknown(data['user_patch']!, _userPatchMeta),
      );
    }
    if (data.containsKey('remark')) {
      context.handle(
        _remarkMeta,
        remark.isAcceptableOrUnknown(data['remark']!, _remarkMeta),
      );
    }
    if (data.containsKey('favorite')) {
      context.handle(
        _favoriteMeta,
        favorite.isAcceptableOrUnknown(data['favorite']!, _favoriteMeta),
      );
    }
    if (data.containsKey('hidden')) {
      context.handle(
        _hiddenMeta,
        hidden.isAcceptableOrUnknown(data['hidden']!, _hiddenMeta),
      );
    }
    if (data.containsKey('stale')) {
      context.handle(
        _staleMeta,
        stale.isAcceptableOrUnknown(data['stale']!, _staleMeta),
      );
    }
    if (data.containsKey('needs_review')) {
      context.handle(
        _needsReviewMeta,
        needsReview.isAcceptableOrUnknown(
          data['needs_review']!,
          _needsReviewMeta,
        ),
      );
    }
    if (data.containsKey('sort_order')) {
      context.handle(
        _sortOrderMeta,
        sortOrder.isAcceptableOrUnknown(data['sort_order']!, _sortOrderMeta),
      );
    }
    if (data.containsKey('last_delay_ms')) {
      context.handle(
        _lastDelayMsMeta,
        lastDelayMs.isAcceptableOrUnknown(
          data['last_delay_ms']!,
          _lastDelayMsMeta,
        ),
      );
    }
    if (data.containsKey('last_tested_at')) {
      context.handle(
        _lastTestedAtMeta,
        lastTestedAt.isAcceptableOrUnknown(
          data['last_tested_at']!,
          _lastTestedAtMeta,
        ),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  Node map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return Node(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      ownerProfile: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}owner_profile'],
      )!,
      source: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}source'],
      )!,
      type: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}type'],
      )!,
      upstreamName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}upstream_name'],
      )!,
      upstreamId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}upstream_id'],
      ),
      fpFull: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}fp_full'],
      )!,
      fpCore: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}fp_core'],
      )!,
      mihomoSpec: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}mihomo_spec'],
      ),
      xrayOutbound: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}xray_outbound'],
      ),
      sourceRaw: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}source_raw'],
      ),
      caps: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}caps'],
      )!,
      engine: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}engine'],
      )!,
      userPatch: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}user_patch'],
      ),
      remark: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}remark'],
      ),
      favorite: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}favorite'],
      )!,
      hidden: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}hidden'],
      )!,
      stale: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}stale'],
      )!,
      needsReview: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}needs_review'],
      )!,
      sortOrder: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}sort_order'],
      )!,
      lastDelayMs: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}last_delay_ms'],
      ),
      lastTestedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}last_tested_at'],
      ),
    );
  }

  @override
  $NodesTable createAlias(String alias) {
    return $NodesTable(attachedDatabase, alias);
  }
}

class Node extends DataClass implements Insertable<Node> {
  final int id;
  final int ownerProfile;
  final String source;
  final String type;
  final String upstreamName;
  final String? upstreamId;
  final String fpFull;
  final String fpCore;
  final String? mihomoSpec;
  final String? xrayOutbound;
  final String? sourceRaw;
  final int caps;
  final String engine;
  final String? userPatch;
  final String? remark;
  final bool favorite;
  final bool hidden;
  final bool stale;
  final bool needsReview;
  final int sortOrder;
  final int? lastDelayMs;
  final int? lastTestedAt;
  const Node({
    required this.id,
    required this.ownerProfile,
    required this.source,
    required this.type,
    required this.upstreamName,
    this.upstreamId,
    required this.fpFull,
    required this.fpCore,
    this.mihomoSpec,
    this.xrayOutbound,
    this.sourceRaw,
    required this.caps,
    required this.engine,
    this.userPatch,
    this.remark,
    required this.favorite,
    required this.hidden,
    required this.stale,
    required this.needsReview,
    required this.sortOrder,
    this.lastDelayMs,
    this.lastTestedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['owner_profile'] = Variable<int>(ownerProfile);
    map['source'] = Variable<String>(source);
    map['type'] = Variable<String>(type);
    map['upstream_name'] = Variable<String>(upstreamName);
    if (!nullToAbsent || upstreamId != null) {
      map['upstream_id'] = Variable<String>(upstreamId);
    }
    map['fp_full'] = Variable<String>(fpFull);
    map['fp_core'] = Variable<String>(fpCore);
    if (!nullToAbsent || mihomoSpec != null) {
      map['mihomo_spec'] = Variable<String>(mihomoSpec);
    }
    if (!nullToAbsent || xrayOutbound != null) {
      map['xray_outbound'] = Variable<String>(xrayOutbound);
    }
    if (!nullToAbsent || sourceRaw != null) {
      map['source_raw'] = Variable<String>(sourceRaw);
    }
    map['caps'] = Variable<int>(caps);
    map['engine'] = Variable<String>(engine);
    if (!nullToAbsent || userPatch != null) {
      map['user_patch'] = Variable<String>(userPatch);
    }
    if (!nullToAbsent || remark != null) {
      map['remark'] = Variable<String>(remark);
    }
    map['favorite'] = Variable<bool>(favorite);
    map['hidden'] = Variable<bool>(hidden);
    map['stale'] = Variable<bool>(stale);
    map['needs_review'] = Variable<bool>(needsReview);
    map['sort_order'] = Variable<int>(sortOrder);
    if (!nullToAbsent || lastDelayMs != null) {
      map['last_delay_ms'] = Variable<int>(lastDelayMs);
    }
    if (!nullToAbsent || lastTestedAt != null) {
      map['last_tested_at'] = Variable<int>(lastTestedAt);
    }
    return map;
  }

  NodesCompanion toCompanion(bool nullToAbsent) {
    return NodesCompanion(
      id: Value(id),
      ownerProfile: Value(ownerProfile),
      source: Value(source),
      type: Value(type),
      upstreamName: Value(upstreamName),
      upstreamId: upstreamId == null && nullToAbsent
          ? const Value.absent()
          : Value(upstreamId),
      fpFull: Value(fpFull),
      fpCore: Value(fpCore),
      mihomoSpec: mihomoSpec == null && nullToAbsent
          ? const Value.absent()
          : Value(mihomoSpec),
      xrayOutbound: xrayOutbound == null && nullToAbsent
          ? const Value.absent()
          : Value(xrayOutbound),
      sourceRaw: sourceRaw == null && nullToAbsent
          ? const Value.absent()
          : Value(sourceRaw),
      caps: Value(caps),
      engine: Value(engine),
      userPatch: userPatch == null && nullToAbsent
          ? const Value.absent()
          : Value(userPatch),
      remark: remark == null && nullToAbsent
          ? const Value.absent()
          : Value(remark),
      favorite: Value(favorite),
      hidden: Value(hidden),
      stale: Value(stale),
      needsReview: Value(needsReview),
      sortOrder: Value(sortOrder),
      lastDelayMs: lastDelayMs == null && nullToAbsent
          ? const Value.absent()
          : Value(lastDelayMs),
      lastTestedAt: lastTestedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(lastTestedAt),
    );
  }

  factory Node.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return Node(
      id: serializer.fromJson<int>(json['id']),
      ownerProfile: serializer.fromJson<int>(json['ownerProfile']),
      source: serializer.fromJson<String>(json['source']),
      type: serializer.fromJson<String>(json['type']),
      upstreamName: serializer.fromJson<String>(json['upstreamName']),
      upstreamId: serializer.fromJson<String?>(json['upstreamId']),
      fpFull: serializer.fromJson<String>(json['fpFull']),
      fpCore: serializer.fromJson<String>(json['fpCore']),
      mihomoSpec: serializer.fromJson<String?>(json['mihomoSpec']),
      xrayOutbound: serializer.fromJson<String?>(json['xrayOutbound']),
      sourceRaw: serializer.fromJson<String?>(json['sourceRaw']),
      caps: serializer.fromJson<int>(json['caps']),
      engine: serializer.fromJson<String>(json['engine']),
      userPatch: serializer.fromJson<String?>(json['userPatch']),
      remark: serializer.fromJson<String?>(json['remark']),
      favorite: serializer.fromJson<bool>(json['favorite']),
      hidden: serializer.fromJson<bool>(json['hidden']),
      stale: serializer.fromJson<bool>(json['stale']),
      needsReview: serializer.fromJson<bool>(json['needsReview']),
      sortOrder: serializer.fromJson<int>(json['sortOrder']),
      lastDelayMs: serializer.fromJson<int?>(json['lastDelayMs']),
      lastTestedAt: serializer.fromJson<int?>(json['lastTestedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'ownerProfile': serializer.toJson<int>(ownerProfile),
      'source': serializer.toJson<String>(source),
      'type': serializer.toJson<String>(type),
      'upstreamName': serializer.toJson<String>(upstreamName),
      'upstreamId': serializer.toJson<String?>(upstreamId),
      'fpFull': serializer.toJson<String>(fpFull),
      'fpCore': serializer.toJson<String>(fpCore),
      'mihomoSpec': serializer.toJson<String?>(mihomoSpec),
      'xrayOutbound': serializer.toJson<String?>(xrayOutbound),
      'sourceRaw': serializer.toJson<String?>(sourceRaw),
      'caps': serializer.toJson<int>(caps),
      'engine': serializer.toJson<String>(engine),
      'userPatch': serializer.toJson<String?>(userPatch),
      'remark': serializer.toJson<String?>(remark),
      'favorite': serializer.toJson<bool>(favorite),
      'hidden': serializer.toJson<bool>(hidden),
      'stale': serializer.toJson<bool>(stale),
      'needsReview': serializer.toJson<bool>(needsReview),
      'sortOrder': serializer.toJson<int>(sortOrder),
      'lastDelayMs': serializer.toJson<int?>(lastDelayMs),
      'lastTestedAt': serializer.toJson<int?>(lastTestedAt),
    };
  }

  Node copyWith({
    int? id,
    int? ownerProfile,
    String? source,
    String? type,
    String? upstreamName,
    Value<String?> upstreamId = const Value.absent(),
    String? fpFull,
    String? fpCore,
    Value<String?> mihomoSpec = const Value.absent(),
    Value<String?> xrayOutbound = const Value.absent(),
    Value<String?> sourceRaw = const Value.absent(),
    int? caps,
    String? engine,
    Value<String?> userPatch = const Value.absent(),
    Value<String?> remark = const Value.absent(),
    bool? favorite,
    bool? hidden,
    bool? stale,
    bool? needsReview,
    int? sortOrder,
    Value<int?> lastDelayMs = const Value.absent(),
    Value<int?> lastTestedAt = const Value.absent(),
  }) => Node(
    id: id ?? this.id,
    ownerProfile: ownerProfile ?? this.ownerProfile,
    source: source ?? this.source,
    type: type ?? this.type,
    upstreamName: upstreamName ?? this.upstreamName,
    upstreamId: upstreamId.present ? upstreamId.value : this.upstreamId,
    fpFull: fpFull ?? this.fpFull,
    fpCore: fpCore ?? this.fpCore,
    mihomoSpec: mihomoSpec.present ? mihomoSpec.value : this.mihomoSpec,
    xrayOutbound: xrayOutbound.present ? xrayOutbound.value : this.xrayOutbound,
    sourceRaw: sourceRaw.present ? sourceRaw.value : this.sourceRaw,
    caps: caps ?? this.caps,
    engine: engine ?? this.engine,
    userPatch: userPatch.present ? userPatch.value : this.userPatch,
    remark: remark.present ? remark.value : this.remark,
    favorite: favorite ?? this.favorite,
    hidden: hidden ?? this.hidden,
    stale: stale ?? this.stale,
    needsReview: needsReview ?? this.needsReview,
    sortOrder: sortOrder ?? this.sortOrder,
    lastDelayMs: lastDelayMs.present ? lastDelayMs.value : this.lastDelayMs,
    lastTestedAt: lastTestedAt.present ? lastTestedAt.value : this.lastTestedAt,
  );
  Node copyWithCompanion(NodesCompanion data) {
    return Node(
      id: data.id.present ? data.id.value : this.id,
      ownerProfile: data.ownerProfile.present
          ? data.ownerProfile.value
          : this.ownerProfile,
      source: data.source.present ? data.source.value : this.source,
      type: data.type.present ? data.type.value : this.type,
      upstreamName: data.upstreamName.present
          ? data.upstreamName.value
          : this.upstreamName,
      upstreamId: data.upstreamId.present
          ? data.upstreamId.value
          : this.upstreamId,
      fpFull: data.fpFull.present ? data.fpFull.value : this.fpFull,
      fpCore: data.fpCore.present ? data.fpCore.value : this.fpCore,
      mihomoSpec: data.mihomoSpec.present
          ? data.mihomoSpec.value
          : this.mihomoSpec,
      xrayOutbound: data.xrayOutbound.present
          ? data.xrayOutbound.value
          : this.xrayOutbound,
      sourceRaw: data.sourceRaw.present ? data.sourceRaw.value : this.sourceRaw,
      caps: data.caps.present ? data.caps.value : this.caps,
      engine: data.engine.present ? data.engine.value : this.engine,
      userPatch: data.userPatch.present ? data.userPatch.value : this.userPatch,
      remark: data.remark.present ? data.remark.value : this.remark,
      favorite: data.favorite.present ? data.favorite.value : this.favorite,
      hidden: data.hidden.present ? data.hidden.value : this.hidden,
      stale: data.stale.present ? data.stale.value : this.stale,
      needsReview: data.needsReview.present
          ? data.needsReview.value
          : this.needsReview,
      sortOrder: data.sortOrder.present ? data.sortOrder.value : this.sortOrder,
      lastDelayMs: data.lastDelayMs.present
          ? data.lastDelayMs.value
          : this.lastDelayMs,
      lastTestedAt: data.lastTestedAt.present
          ? data.lastTestedAt.value
          : this.lastTestedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('Node(')
          ..write('id: $id, ')
          ..write('ownerProfile: $ownerProfile, ')
          ..write('source: $source, ')
          ..write('type: $type, ')
          ..write('upstreamName: $upstreamName, ')
          ..write('upstreamId: $upstreamId, ')
          ..write('fpFull: $fpFull, ')
          ..write('fpCore: $fpCore, ')
          ..write('mihomoSpec: $mihomoSpec, ')
          ..write('xrayOutbound: $xrayOutbound, ')
          ..write('sourceRaw: $sourceRaw, ')
          ..write('caps: $caps, ')
          ..write('engine: $engine, ')
          ..write('userPatch: $userPatch, ')
          ..write('remark: $remark, ')
          ..write('favorite: $favorite, ')
          ..write('hidden: $hidden, ')
          ..write('stale: $stale, ')
          ..write('needsReview: $needsReview, ')
          ..write('sortOrder: $sortOrder, ')
          ..write('lastDelayMs: $lastDelayMs, ')
          ..write('lastTestedAt: $lastTestedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hashAll([
    id,
    ownerProfile,
    source,
    type,
    upstreamName,
    upstreamId,
    fpFull,
    fpCore,
    mihomoSpec,
    xrayOutbound,
    sourceRaw,
    caps,
    engine,
    userPatch,
    remark,
    favorite,
    hidden,
    stale,
    needsReview,
    sortOrder,
    lastDelayMs,
    lastTestedAt,
  ]);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is Node &&
          other.id == this.id &&
          other.ownerProfile == this.ownerProfile &&
          other.source == this.source &&
          other.type == this.type &&
          other.upstreamName == this.upstreamName &&
          other.upstreamId == this.upstreamId &&
          other.fpFull == this.fpFull &&
          other.fpCore == this.fpCore &&
          other.mihomoSpec == this.mihomoSpec &&
          other.xrayOutbound == this.xrayOutbound &&
          other.sourceRaw == this.sourceRaw &&
          other.caps == this.caps &&
          other.engine == this.engine &&
          other.userPatch == this.userPatch &&
          other.remark == this.remark &&
          other.favorite == this.favorite &&
          other.hidden == this.hidden &&
          other.stale == this.stale &&
          other.needsReview == this.needsReview &&
          other.sortOrder == this.sortOrder &&
          other.lastDelayMs == this.lastDelayMs &&
          other.lastTestedAt == this.lastTestedAt);
}

class NodesCompanion extends UpdateCompanion<Node> {
  final Value<int> id;
  final Value<int> ownerProfile;
  final Value<String> source;
  final Value<String> type;
  final Value<String> upstreamName;
  final Value<String?> upstreamId;
  final Value<String> fpFull;
  final Value<String> fpCore;
  final Value<String?> mihomoSpec;
  final Value<String?> xrayOutbound;
  final Value<String?> sourceRaw;
  final Value<int> caps;
  final Value<String> engine;
  final Value<String?> userPatch;
  final Value<String?> remark;
  final Value<bool> favorite;
  final Value<bool> hidden;
  final Value<bool> stale;
  final Value<bool> needsReview;
  final Value<int> sortOrder;
  final Value<int?> lastDelayMs;
  final Value<int?> lastTestedAt;
  const NodesCompanion({
    this.id = const Value.absent(),
    this.ownerProfile = const Value.absent(),
    this.source = const Value.absent(),
    this.type = const Value.absent(),
    this.upstreamName = const Value.absent(),
    this.upstreamId = const Value.absent(),
    this.fpFull = const Value.absent(),
    this.fpCore = const Value.absent(),
    this.mihomoSpec = const Value.absent(),
    this.xrayOutbound = const Value.absent(),
    this.sourceRaw = const Value.absent(),
    this.caps = const Value.absent(),
    this.engine = const Value.absent(),
    this.userPatch = const Value.absent(),
    this.remark = const Value.absent(),
    this.favorite = const Value.absent(),
    this.hidden = const Value.absent(),
    this.stale = const Value.absent(),
    this.needsReview = const Value.absent(),
    this.sortOrder = const Value.absent(),
    this.lastDelayMs = const Value.absent(),
    this.lastTestedAt = const Value.absent(),
  });
  NodesCompanion.insert({
    this.id = const Value.absent(),
    required int ownerProfile,
    required String source,
    required String type,
    required String upstreamName,
    this.upstreamId = const Value.absent(),
    required String fpFull,
    required String fpCore,
    this.mihomoSpec = const Value.absent(),
    this.xrayOutbound = const Value.absent(),
    this.sourceRaw = const Value.absent(),
    this.caps = const Value.absent(),
    this.engine = const Value.absent(),
    this.userPatch = const Value.absent(),
    this.remark = const Value.absent(),
    this.favorite = const Value.absent(),
    this.hidden = const Value.absent(),
    this.stale = const Value.absent(),
    this.needsReview = const Value.absent(),
    this.sortOrder = const Value.absent(),
    this.lastDelayMs = const Value.absent(),
    this.lastTestedAt = const Value.absent(),
  }) : ownerProfile = Value(ownerProfile),
       source = Value(source),
       type = Value(type),
       upstreamName = Value(upstreamName),
       fpFull = Value(fpFull),
       fpCore = Value(fpCore);
  static Insertable<Node> custom({
    Expression<int>? id,
    Expression<int>? ownerProfile,
    Expression<String>? source,
    Expression<String>? type,
    Expression<String>? upstreamName,
    Expression<String>? upstreamId,
    Expression<String>? fpFull,
    Expression<String>? fpCore,
    Expression<String>? mihomoSpec,
    Expression<String>? xrayOutbound,
    Expression<String>? sourceRaw,
    Expression<int>? caps,
    Expression<String>? engine,
    Expression<String>? userPatch,
    Expression<String>? remark,
    Expression<bool>? favorite,
    Expression<bool>? hidden,
    Expression<bool>? stale,
    Expression<bool>? needsReview,
    Expression<int>? sortOrder,
    Expression<int>? lastDelayMs,
    Expression<int>? lastTestedAt,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (ownerProfile != null) 'owner_profile': ownerProfile,
      if (source != null) 'source': source,
      if (type != null) 'type': type,
      if (upstreamName != null) 'upstream_name': upstreamName,
      if (upstreamId != null) 'upstream_id': upstreamId,
      if (fpFull != null) 'fp_full': fpFull,
      if (fpCore != null) 'fp_core': fpCore,
      if (mihomoSpec != null) 'mihomo_spec': mihomoSpec,
      if (xrayOutbound != null) 'xray_outbound': xrayOutbound,
      if (sourceRaw != null) 'source_raw': sourceRaw,
      if (caps != null) 'caps': caps,
      if (engine != null) 'engine': engine,
      if (userPatch != null) 'user_patch': userPatch,
      if (remark != null) 'remark': remark,
      if (favorite != null) 'favorite': favorite,
      if (hidden != null) 'hidden': hidden,
      if (stale != null) 'stale': stale,
      if (needsReview != null) 'needs_review': needsReview,
      if (sortOrder != null) 'sort_order': sortOrder,
      if (lastDelayMs != null) 'last_delay_ms': lastDelayMs,
      if (lastTestedAt != null) 'last_tested_at': lastTestedAt,
    });
  }

  NodesCompanion copyWith({
    Value<int>? id,
    Value<int>? ownerProfile,
    Value<String>? source,
    Value<String>? type,
    Value<String>? upstreamName,
    Value<String?>? upstreamId,
    Value<String>? fpFull,
    Value<String>? fpCore,
    Value<String?>? mihomoSpec,
    Value<String?>? xrayOutbound,
    Value<String?>? sourceRaw,
    Value<int>? caps,
    Value<String>? engine,
    Value<String?>? userPatch,
    Value<String?>? remark,
    Value<bool>? favorite,
    Value<bool>? hidden,
    Value<bool>? stale,
    Value<bool>? needsReview,
    Value<int>? sortOrder,
    Value<int?>? lastDelayMs,
    Value<int?>? lastTestedAt,
  }) {
    return NodesCompanion(
      id: id ?? this.id,
      ownerProfile: ownerProfile ?? this.ownerProfile,
      source: source ?? this.source,
      type: type ?? this.type,
      upstreamName: upstreamName ?? this.upstreamName,
      upstreamId: upstreamId ?? this.upstreamId,
      fpFull: fpFull ?? this.fpFull,
      fpCore: fpCore ?? this.fpCore,
      mihomoSpec: mihomoSpec ?? this.mihomoSpec,
      xrayOutbound: xrayOutbound ?? this.xrayOutbound,
      sourceRaw: sourceRaw ?? this.sourceRaw,
      caps: caps ?? this.caps,
      engine: engine ?? this.engine,
      userPatch: userPatch ?? this.userPatch,
      remark: remark ?? this.remark,
      favorite: favorite ?? this.favorite,
      hidden: hidden ?? this.hidden,
      stale: stale ?? this.stale,
      needsReview: needsReview ?? this.needsReview,
      sortOrder: sortOrder ?? this.sortOrder,
      lastDelayMs: lastDelayMs ?? this.lastDelayMs,
      lastTestedAt: lastTestedAt ?? this.lastTestedAt,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (ownerProfile.present) {
      map['owner_profile'] = Variable<int>(ownerProfile.value);
    }
    if (source.present) {
      map['source'] = Variable<String>(source.value);
    }
    if (type.present) {
      map['type'] = Variable<String>(type.value);
    }
    if (upstreamName.present) {
      map['upstream_name'] = Variable<String>(upstreamName.value);
    }
    if (upstreamId.present) {
      map['upstream_id'] = Variable<String>(upstreamId.value);
    }
    if (fpFull.present) {
      map['fp_full'] = Variable<String>(fpFull.value);
    }
    if (fpCore.present) {
      map['fp_core'] = Variable<String>(fpCore.value);
    }
    if (mihomoSpec.present) {
      map['mihomo_spec'] = Variable<String>(mihomoSpec.value);
    }
    if (xrayOutbound.present) {
      map['xray_outbound'] = Variable<String>(xrayOutbound.value);
    }
    if (sourceRaw.present) {
      map['source_raw'] = Variable<String>(sourceRaw.value);
    }
    if (caps.present) {
      map['caps'] = Variable<int>(caps.value);
    }
    if (engine.present) {
      map['engine'] = Variable<String>(engine.value);
    }
    if (userPatch.present) {
      map['user_patch'] = Variable<String>(userPatch.value);
    }
    if (remark.present) {
      map['remark'] = Variable<String>(remark.value);
    }
    if (favorite.present) {
      map['favorite'] = Variable<bool>(favorite.value);
    }
    if (hidden.present) {
      map['hidden'] = Variable<bool>(hidden.value);
    }
    if (stale.present) {
      map['stale'] = Variable<bool>(stale.value);
    }
    if (needsReview.present) {
      map['needs_review'] = Variable<bool>(needsReview.value);
    }
    if (sortOrder.present) {
      map['sort_order'] = Variable<int>(sortOrder.value);
    }
    if (lastDelayMs.present) {
      map['last_delay_ms'] = Variable<int>(lastDelayMs.value);
    }
    if (lastTestedAt.present) {
      map['last_tested_at'] = Variable<int>(lastTestedAt.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('NodesCompanion(')
          ..write('id: $id, ')
          ..write('ownerProfile: $ownerProfile, ')
          ..write('source: $source, ')
          ..write('type: $type, ')
          ..write('upstreamName: $upstreamName, ')
          ..write('upstreamId: $upstreamId, ')
          ..write('fpFull: $fpFull, ')
          ..write('fpCore: $fpCore, ')
          ..write('mihomoSpec: $mihomoSpec, ')
          ..write('xrayOutbound: $xrayOutbound, ')
          ..write('sourceRaw: $sourceRaw, ')
          ..write('caps: $caps, ')
          ..write('engine: $engine, ')
          ..write('userPatch: $userPatch, ')
          ..write('remark: $remark, ')
          ..write('favorite: $favorite, ')
          ..write('hidden: $hidden, ')
          ..write('stale: $stale, ')
          ..write('needsReview: $needsReview, ')
          ..write('sortOrder: $sortOrder, ')
          ..write('lastDelayMs: $lastDelayMs, ')
          ..write('lastTestedAt: $lastTestedAt')
          ..write(')'))
        .toString();
  }
}

class $GroupsTable extends Groups with TableInfo<$GroupsTable, GroupRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $GroupsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _profileIdMeta = const VerificationMeta(
    'profileId',
  );
  @override
  late final GeneratedColumn<int> profileId = GeneratedColumn<int>(
    'profile_id',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES profiles (id) ON DELETE CASCADE',
    ),
  );
  static const VerificationMeta _sourceMeta = const VerificationMeta('source');
  @override
  late final GeneratedColumn<String> source = GeneratedColumn<String>(
    'source',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _nameMeta = const VerificationMeta('name');
  @override
  late final GeneratedColumn<String> name = GeneratedColumn<String>(
    'name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _specJsonMeta = const VerificationMeta(
    'specJson',
  );
  @override
  late final GeneratedColumn<String> specJson = GeneratedColumn<String>(
    'spec_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _membersJsonMeta = const VerificationMeta(
    'membersJson',
  );
  @override
  late final GeneratedColumn<String> membersJson = GeneratedColumn<String>(
    'members_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _hiddenMeta = const VerificationMeta('hidden');
  @override
  late final GeneratedColumn<bool> hidden = GeneratedColumn<bool>(
    'hidden',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("hidden" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _sortOrderMeta = const VerificationMeta(
    'sortOrder',
  );
  @override
  late final GeneratedColumn<int> sortOrder = GeneratedColumn<int>(
    'sort_order',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    profileId,
    source,
    name,
    specJson,
    membersJson,
    hidden,
    sortOrder,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'groups';
  @override
  VerificationContext validateIntegrity(
    Insertable<GroupRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('profile_id')) {
      context.handle(
        _profileIdMeta,
        profileId.isAcceptableOrUnknown(data['profile_id']!, _profileIdMeta),
      );
    } else if (isInserting) {
      context.missing(_profileIdMeta);
    }
    if (data.containsKey('source')) {
      context.handle(
        _sourceMeta,
        source.isAcceptableOrUnknown(data['source']!, _sourceMeta),
      );
    } else if (isInserting) {
      context.missing(_sourceMeta);
    }
    if (data.containsKey('name')) {
      context.handle(
        _nameMeta,
        name.isAcceptableOrUnknown(data['name']!, _nameMeta),
      );
    } else if (isInserting) {
      context.missing(_nameMeta);
    }
    if (data.containsKey('spec_json')) {
      context.handle(
        _specJsonMeta,
        specJson.isAcceptableOrUnknown(data['spec_json']!, _specJsonMeta),
      );
    } else if (isInserting) {
      context.missing(_specJsonMeta);
    }
    if (data.containsKey('members_json')) {
      context.handle(
        _membersJsonMeta,
        membersJson.isAcceptableOrUnknown(
          data['members_json']!,
          _membersJsonMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_membersJsonMeta);
    }
    if (data.containsKey('hidden')) {
      context.handle(
        _hiddenMeta,
        hidden.isAcceptableOrUnknown(data['hidden']!, _hiddenMeta),
      );
    }
    if (data.containsKey('sort_order')) {
      context.handle(
        _sortOrderMeta,
        sortOrder.isAcceptableOrUnknown(data['sort_order']!, _sortOrderMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  GroupRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return GroupRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      profileId: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}profile_id'],
      )!,
      source: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}source'],
      )!,
      name: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}name'],
      )!,
      specJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}spec_json'],
      )!,
      membersJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}members_json'],
      )!,
      hidden: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}hidden'],
      )!,
      sortOrder: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}sort_order'],
      )!,
    );
  }

  @override
  $GroupsTable createAlias(String alias) {
    return $GroupsTable(attachedDatabase, alias);
  }
}

class GroupRow extends DataClass implements Insertable<GroupRow> {
  final int id;
  final int profileId;
  final String source;
  final String name;
  final String specJson;
  final String membersJson;
  final bool hidden;
  final int sortOrder;
  const GroupRow({
    required this.id,
    required this.profileId,
    required this.source,
    required this.name,
    required this.specJson,
    required this.membersJson,
    required this.hidden,
    required this.sortOrder,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['profile_id'] = Variable<int>(profileId);
    map['source'] = Variable<String>(source);
    map['name'] = Variable<String>(name);
    map['spec_json'] = Variable<String>(specJson);
    map['members_json'] = Variable<String>(membersJson);
    map['hidden'] = Variable<bool>(hidden);
    map['sort_order'] = Variable<int>(sortOrder);
    return map;
  }

  GroupsCompanion toCompanion(bool nullToAbsent) {
    return GroupsCompanion(
      id: Value(id),
      profileId: Value(profileId),
      source: Value(source),
      name: Value(name),
      specJson: Value(specJson),
      membersJson: Value(membersJson),
      hidden: Value(hidden),
      sortOrder: Value(sortOrder),
    );
  }

  factory GroupRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return GroupRow(
      id: serializer.fromJson<int>(json['id']),
      profileId: serializer.fromJson<int>(json['profileId']),
      source: serializer.fromJson<String>(json['source']),
      name: serializer.fromJson<String>(json['name']),
      specJson: serializer.fromJson<String>(json['specJson']),
      membersJson: serializer.fromJson<String>(json['membersJson']),
      hidden: serializer.fromJson<bool>(json['hidden']),
      sortOrder: serializer.fromJson<int>(json['sortOrder']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'profileId': serializer.toJson<int>(profileId),
      'source': serializer.toJson<String>(source),
      'name': serializer.toJson<String>(name),
      'specJson': serializer.toJson<String>(specJson),
      'membersJson': serializer.toJson<String>(membersJson),
      'hidden': serializer.toJson<bool>(hidden),
      'sortOrder': serializer.toJson<int>(sortOrder),
    };
  }

  GroupRow copyWith({
    int? id,
    int? profileId,
    String? source,
    String? name,
    String? specJson,
    String? membersJson,
    bool? hidden,
    int? sortOrder,
  }) => GroupRow(
    id: id ?? this.id,
    profileId: profileId ?? this.profileId,
    source: source ?? this.source,
    name: name ?? this.name,
    specJson: specJson ?? this.specJson,
    membersJson: membersJson ?? this.membersJson,
    hidden: hidden ?? this.hidden,
    sortOrder: sortOrder ?? this.sortOrder,
  );
  GroupRow copyWithCompanion(GroupsCompanion data) {
    return GroupRow(
      id: data.id.present ? data.id.value : this.id,
      profileId: data.profileId.present ? data.profileId.value : this.profileId,
      source: data.source.present ? data.source.value : this.source,
      name: data.name.present ? data.name.value : this.name,
      specJson: data.specJson.present ? data.specJson.value : this.specJson,
      membersJson: data.membersJson.present
          ? data.membersJson.value
          : this.membersJson,
      hidden: data.hidden.present ? data.hidden.value : this.hidden,
      sortOrder: data.sortOrder.present ? data.sortOrder.value : this.sortOrder,
    );
  }

  @override
  String toString() {
    return (StringBuffer('GroupRow(')
          ..write('id: $id, ')
          ..write('profileId: $profileId, ')
          ..write('source: $source, ')
          ..write('name: $name, ')
          ..write('specJson: $specJson, ')
          ..write('membersJson: $membersJson, ')
          ..write('hidden: $hidden, ')
          ..write('sortOrder: $sortOrder')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    profileId,
    source,
    name,
    specJson,
    membersJson,
    hidden,
    sortOrder,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is GroupRow &&
          other.id == this.id &&
          other.profileId == this.profileId &&
          other.source == this.source &&
          other.name == this.name &&
          other.specJson == this.specJson &&
          other.membersJson == this.membersJson &&
          other.hidden == this.hidden &&
          other.sortOrder == this.sortOrder);
}

class GroupsCompanion extends UpdateCompanion<GroupRow> {
  final Value<int> id;
  final Value<int> profileId;
  final Value<String> source;
  final Value<String> name;
  final Value<String> specJson;
  final Value<String> membersJson;
  final Value<bool> hidden;
  final Value<int> sortOrder;
  const GroupsCompanion({
    this.id = const Value.absent(),
    this.profileId = const Value.absent(),
    this.source = const Value.absent(),
    this.name = const Value.absent(),
    this.specJson = const Value.absent(),
    this.membersJson = const Value.absent(),
    this.hidden = const Value.absent(),
    this.sortOrder = const Value.absent(),
  });
  GroupsCompanion.insert({
    this.id = const Value.absent(),
    required int profileId,
    required String source,
    required String name,
    required String specJson,
    required String membersJson,
    this.hidden = const Value.absent(),
    this.sortOrder = const Value.absent(),
  }) : profileId = Value(profileId),
       source = Value(source),
       name = Value(name),
       specJson = Value(specJson),
       membersJson = Value(membersJson);
  static Insertable<GroupRow> custom({
    Expression<int>? id,
    Expression<int>? profileId,
    Expression<String>? source,
    Expression<String>? name,
    Expression<String>? specJson,
    Expression<String>? membersJson,
    Expression<bool>? hidden,
    Expression<int>? sortOrder,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (profileId != null) 'profile_id': profileId,
      if (source != null) 'source': source,
      if (name != null) 'name': name,
      if (specJson != null) 'spec_json': specJson,
      if (membersJson != null) 'members_json': membersJson,
      if (hidden != null) 'hidden': hidden,
      if (sortOrder != null) 'sort_order': sortOrder,
    });
  }

  GroupsCompanion copyWith({
    Value<int>? id,
    Value<int>? profileId,
    Value<String>? source,
    Value<String>? name,
    Value<String>? specJson,
    Value<String>? membersJson,
    Value<bool>? hidden,
    Value<int>? sortOrder,
  }) {
    return GroupsCompanion(
      id: id ?? this.id,
      profileId: profileId ?? this.profileId,
      source: source ?? this.source,
      name: name ?? this.name,
      specJson: specJson ?? this.specJson,
      membersJson: membersJson ?? this.membersJson,
      hidden: hidden ?? this.hidden,
      sortOrder: sortOrder ?? this.sortOrder,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (profileId.present) {
      map['profile_id'] = Variable<int>(profileId.value);
    }
    if (source.present) {
      map['source'] = Variable<String>(source.value);
    }
    if (name.present) {
      map['name'] = Variable<String>(name.value);
    }
    if (specJson.present) {
      map['spec_json'] = Variable<String>(specJson.value);
    }
    if (membersJson.present) {
      map['members_json'] = Variable<String>(membersJson.value);
    }
    if (hidden.present) {
      map['hidden'] = Variable<bool>(hidden.value);
    }
    if (sortOrder.present) {
      map['sort_order'] = Variable<int>(sortOrder.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('GroupsCompanion(')
          ..write('id: $id, ')
          ..write('profileId: $profileId, ')
          ..write('source: $source, ')
          ..write('name: $name, ')
          ..write('specJson: $specJson, ')
          ..write('membersJson: $membersJson, ')
          ..write('hidden: $hidden, ')
          ..write('sortOrder: $sortOrder')
          ..write(')'))
        .toString();
  }
}

class $GroupAdditionsTable extends GroupAdditions
    with TableInfo<$GroupAdditionsTable, GroupAddition> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $GroupAdditionsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _profileIdMeta = const VerificationMeta(
    'profileId',
  );
  @override
  late final GeneratedColumn<int> profileId = GeneratedColumn<int>(
    'profile_id',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES profiles (id) ON DELETE CASCADE',
    ),
  );
  static const VerificationMeta _groupNameMeta = const VerificationMeta(
    'groupName',
  );
  @override
  late final GeneratedColumn<String> groupName = GeneratedColumn<String>(
    'group_name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _memberMeta = const VerificationMeta('member');
  @override
  late final GeneratedColumn<String> member = GeneratedColumn<String>(
    'member',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _positionMeta = const VerificationMeta(
    'position',
  );
  @override
  late final GeneratedColumn<String> position = GeneratedColumn<String>(
    'position',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('tail'),
  );
  static const VerificationMeta _orphanedMeta = const VerificationMeta(
    'orphaned',
  );
  @override
  late final GeneratedColumn<bool> orphaned = GeneratedColumn<bool>(
    'orphaned',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("orphaned" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    profileId,
    groupName,
    member,
    position,
    orphaned,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'group_additions';
  @override
  VerificationContext validateIntegrity(
    Insertable<GroupAddition> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('profile_id')) {
      context.handle(
        _profileIdMeta,
        profileId.isAcceptableOrUnknown(data['profile_id']!, _profileIdMeta),
      );
    } else if (isInserting) {
      context.missing(_profileIdMeta);
    }
    if (data.containsKey('group_name')) {
      context.handle(
        _groupNameMeta,
        groupName.isAcceptableOrUnknown(data['group_name']!, _groupNameMeta),
      );
    } else if (isInserting) {
      context.missing(_groupNameMeta);
    }
    if (data.containsKey('member')) {
      context.handle(
        _memberMeta,
        member.isAcceptableOrUnknown(data['member']!, _memberMeta),
      );
    } else if (isInserting) {
      context.missing(_memberMeta);
    }
    if (data.containsKey('position')) {
      context.handle(
        _positionMeta,
        position.isAcceptableOrUnknown(data['position']!, _positionMeta),
      );
    }
    if (data.containsKey('orphaned')) {
      context.handle(
        _orphanedMeta,
        orphaned.isAcceptableOrUnknown(data['orphaned']!, _orphanedMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  GroupAddition map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return GroupAddition(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      profileId: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}profile_id'],
      )!,
      groupName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}group_name'],
      )!,
      member: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}member'],
      )!,
      position: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}position'],
      )!,
      orphaned: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}orphaned'],
      )!,
    );
  }

  @override
  $GroupAdditionsTable createAlias(String alias) {
    return $GroupAdditionsTable(attachedDatabase, alias);
  }
}

class GroupAddition extends DataClass implements Insertable<GroupAddition> {
  final int id;
  final int profileId;
  final String groupName;
  final String member;
  final String position;
  final bool orphaned;
  const GroupAddition({
    required this.id,
    required this.profileId,
    required this.groupName,
    required this.member,
    required this.position,
    required this.orphaned,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['profile_id'] = Variable<int>(profileId);
    map['group_name'] = Variable<String>(groupName);
    map['member'] = Variable<String>(member);
    map['position'] = Variable<String>(position);
    map['orphaned'] = Variable<bool>(orphaned);
    return map;
  }

  GroupAdditionsCompanion toCompanion(bool nullToAbsent) {
    return GroupAdditionsCompanion(
      id: Value(id),
      profileId: Value(profileId),
      groupName: Value(groupName),
      member: Value(member),
      position: Value(position),
      orphaned: Value(orphaned),
    );
  }

  factory GroupAddition.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return GroupAddition(
      id: serializer.fromJson<int>(json['id']),
      profileId: serializer.fromJson<int>(json['profileId']),
      groupName: serializer.fromJson<String>(json['groupName']),
      member: serializer.fromJson<String>(json['member']),
      position: serializer.fromJson<String>(json['position']),
      orphaned: serializer.fromJson<bool>(json['orphaned']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'profileId': serializer.toJson<int>(profileId),
      'groupName': serializer.toJson<String>(groupName),
      'member': serializer.toJson<String>(member),
      'position': serializer.toJson<String>(position),
      'orphaned': serializer.toJson<bool>(orphaned),
    };
  }

  GroupAddition copyWith({
    int? id,
    int? profileId,
    String? groupName,
    String? member,
    String? position,
    bool? orphaned,
  }) => GroupAddition(
    id: id ?? this.id,
    profileId: profileId ?? this.profileId,
    groupName: groupName ?? this.groupName,
    member: member ?? this.member,
    position: position ?? this.position,
    orphaned: orphaned ?? this.orphaned,
  );
  GroupAddition copyWithCompanion(GroupAdditionsCompanion data) {
    return GroupAddition(
      id: data.id.present ? data.id.value : this.id,
      profileId: data.profileId.present ? data.profileId.value : this.profileId,
      groupName: data.groupName.present ? data.groupName.value : this.groupName,
      member: data.member.present ? data.member.value : this.member,
      position: data.position.present ? data.position.value : this.position,
      orphaned: data.orphaned.present ? data.orphaned.value : this.orphaned,
    );
  }

  @override
  String toString() {
    return (StringBuffer('GroupAddition(')
          ..write('id: $id, ')
          ..write('profileId: $profileId, ')
          ..write('groupName: $groupName, ')
          ..write('member: $member, ')
          ..write('position: $position, ')
          ..write('orphaned: $orphaned')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(id, profileId, groupName, member, position, orphaned);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is GroupAddition &&
          other.id == this.id &&
          other.profileId == this.profileId &&
          other.groupName == this.groupName &&
          other.member == this.member &&
          other.position == this.position &&
          other.orphaned == this.orphaned);
}

class GroupAdditionsCompanion extends UpdateCompanion<GroupAddition> {
  final Value<int> id;
  final Value<int> profileId;
  final Value<String> groupName;
  final Value<String> member;
  final Value<String> position;
  final Value<bool> orphaned;
  const GroupAdditionsCompanion({
    this.id = const Value.absent(),
    this.profileId = const Value.absent(),
    this.groupName = const Value.absent(),
    this.member = const Value.absent(),
    this.position = const Value.absent(),
    this.orphaned = const Value.absent(),
  });
  GroupAdditionsCompanion.insert({
    this.id = const Value.absent(),
    required int profileId,
    required String groupName,
    required String member,
    this.position = const Value.absent(),
    this.orphaned = const Value.absent(),
  }) : profileId = Value(profileId),
       groupName = Value(groupName),
       member = Value(member);
  static Insertable<GroupAddition> custom({
    Expression<int>? id,
    Expression<int>? profileId,
    Expression<String>? groupName,
    Expression<String>? member,
    Expression<String>? position,
    Expression<bool>? orphaned,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (profileId != null) 'profile_id': profileId,
      if (groupName != null) 'group_name': groupName,
      if (member != null) 'member': member,
      if (position != null) 'position': position,
      if (orphaned != null) 'orphaned': orphaned,
    });
  }

  GroupAdditionsCompanion copyWith({
    Value<int>? id,
    Value<int>? profileId,
    Value<String>? groupName,
    Value<String>? member,
    Value<String>? position,
    Value<bool>? orphaned,
  }) {
    return GroupAdditionsCompanion(
      id: id ?? this.id,
      profileId: profileId ?? this.profileId,
      groupName: groupName ?? this.groupName,
      member: member ?? this.member,
      position: position ?? this.position,
      orphaned: orphaned ?? this.orphaned,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (profileId.present) {
      map['profile_id'] = Variable<int>(profileId.value);
    }
    if (groupName.present) {
      map['group_name'] = Variable<String>(groupName.value);
    }
    if (member.present) {
      map['member'] = Variable<String>(member.value);
    }
    if (position.present) {
      map['position'] = Variable<String>(position.value);
    }
    if (orphaned.present) {
      map['orphaned'] = Variable<bool>(orphaned.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('GroupAdditionsCompanion(')
          ..write('id: $id, ')
          ..write('profileId: $profileId, ')
          ..write('groupName: $groupName, ')
          ..write('member: $member, ')
          ..write('position: $position, ')
          ..write('orphaned: $orphaned')
          ..write(')'))
        .toString();
  }
}

class $SelectionsTable extends Selections
    with TableInfo<$SelectionsTable, Selection> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $SelectionsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _profileIdMeta = const VerificationMeta(
    'profileId',
  );
  @override
  late final GeneratedColumn<int> profileId = GeneratedColumn<int>(
    'profile_id',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES profiles (id) ON DELETE CASCADE',
    ),
  );
  static const VerificationMeta _groupNameMeta = const VerificationMeta(
    'groupName',
  );
  @override
  late final GeneratedColumn<String> groupName = GeneratedColumn<String>(
    'group_name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _memberMeta = const VerificationMeta('member');
  @override
  late final GeneratedColumn<String> member = GeneratedColumn<String>(
    'member',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _fixedMeta = const VerificationMeta('fixed');
  @override
  late final GeneratedColumn<bool> fixed = GeneratedColumn<bool>(
    'fixed',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("fixed" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  @override
  List<GeneratedColumn> get $columns => [profileId, groupName, member, fixed];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'selections';
  @override
  VerificationContext validateIntegrity(
    Insertable<Selection> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('profile_id')) {
      context.handle(
        _profileIdMeta,
        profileId.isAcceptableOrUnknown(data['profile_id']!, _profileIdMeta),
      );
    } else if (isInserting) {
      context.missing(_profileIdMeta);
    }
    if (data.containsKey('group_name')) {
      context.handle(
        _groupNameMeta,
        groupName.isAcceptableOrUnknown(data['group_name']!, _groupNameMeta),
      );
    } else if (isInserting) {
      context.missing(_groupNameMeta);
    }
    if (data.containsKey('member')) {
      context.handle(
        _memberMeta,
        member.isAcceptableOrUnknown(data['member']!, _memberMeta),
      );
    } else if (isInserting) {
      context.missing(_memberMeta);
    }
    if (data.containsKey('fixed')) {
      context.handle(
        _fixedMeta,
        fixed.isAcceptableOrUnknown(data['fixed']!, _fixedMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {profileId, groupName};
  @override
  Selection map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return Selection(
      profileId: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}profile_id'],
      )!,
      groupName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}group_name'],
      )!,
      member: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}member'],
      )!,
      fixed: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}fixed'],
      )!,
    );
  }

  @override
  $SelectionsTable createAlias(String alias) {
    return $SelectionsTable(attachedDatabase, alias);
  }
}

class Selection extends DataClass implements Insertable<Selection> {
  final int profileId;
  final String groupName;
  final String member;
  final bool fixed;
  const Selection({
    required this.profileId,
    required this.groupName,
    required this.member,
    required this.fixed,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['profile_id'] = Variable<int>(profileId);
    map['group_name'] = Variable<String>(groupName);
    map['member'] = Variable<String>(member);
    map['fixed'] = Variable<bool>(fixed);
    return map;
  }

  SelectionsCompanion toCompanion(bool nullToAbsent) {
    return SelectionsCompanion(
      profileId: Value(profileId),
      groupName: Value(groupName),
      member: Value(member),
      fixed: Value(fixed),
    );
  }

  factory Selection.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return Selection(
      profileId: serializer.fromJson<int>(json['profileId']),
      groupName: serializer.fromJson<String>(json['groupName']),
      member: serializer.fromJson<String>(json['member']),
      fixed: serializer.fromJson<bool>(json['fixed']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'profileId': serializer.toJson<int>(profileId),
      'groupName': serializer.toJson<String>(groupName),
      'member': serializer.toJson<String>(member),
      'fixed': serializer.toJson<bool>(fixed),
    };
  }

  Selection copyWith({
    int? profileId,
    String? groupName,
    String? member,
    bool? fixed,
  }) => Selection(
    profileId: profileId ?? this.profileId,
    groupName: groupName ?? this.groupName,
    member: member ?? this.member,
    fixed: fixed ?? this.fixed,
  );
  Selection copyWithCompanion(SelectionsCompanion data) {
    return Selection(
      profileId: data.profileId.present ? data.profileId.value : this.profileId,
      groupName: data.groupName.present ? data.groupName.value : this.groupName,
      member: data.member.present ? data.member.value : this.member,
      fixed: data.fixed.present ? data.fixed.value : this.fixed,
    );
  }

  @override
  String toString() {
    return (StringBuffer('Selection(')
          ..write('profileId: $profileId, ')
          ..write('groupName: $groupName, ')
          ..write('member: $member, ')
          ..write('fixed: $fixed')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(profileId, groupName, member, fixed);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is Selection &&
          other.profileId == this.profileId &&
          other.groupName == this.groupName &&
          other.member == this.member &&
          other.fixed == this.fixed);
}

class SelectionsCompanion extends UpdateCompanion<Selection> {
  final Value<int> profileId;
  final Value<String> groupName;
  final Value<String> member;
  final Value<bool> fixed;
  final Value<int> rowid;
  const SelectionsCompanion({
    this.profileId = const Value.absent(),
    this.groupName = const Value.absent(),
    this.member = const Value.absent(),
    this.fixed = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  SelectionsCompanion.insert({
    required int profileId,
    required String groupName,
    required String member,
    this.fixed = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : profileId = Value(profileId),
       groupName = Value(groupName),
       member = Value(member);
  static Insertable<Selection> custom({
    Expression<int>? profileId,
    Expression<String>? groupName,
    Expression<String>? member,
    Expression<bool>? fixed,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (profileId != null) 'profile_id': profileId,
      if (groupName != null) 'group_name': groupName,
      if (member != null) 'member': member,
      if (fixed != null) 'fixed': fixed,
      if (rowid != null) 'rowid': rowid,
    });
  }

  SelectionsCompanion copyWith({
    Value<int>? profileId,
    Value<String>? groupName,
    Value<String>? member,
    Value<bool>? fixed,
    Value<int>? rowid,
  }) {
    return SelectionsCompanion(
      profileId: profileId ?? this.profileId,
      groupName: groupName ?? this.groupName,
      member: member ?? this.member,
      fixed: fixed ?? this.fixed,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (profileId.present) {
      map['profile_id'] = Variable<int>(profileId.value);
    }
    if (groupName.present) {
      map['group_name'] = Variable<String>(groupName.value);
    }
    if (member.present) {
      map['member'] = Variable<String>(member.value);
    }
    if (fixed.present) {
      map['fixed'] = Variable<bool>(fixed.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('SelectionsCompanion(')
          ..write('profileId: $profileId, ')
          ..write('groupName: $groupName, ')
          ..write('member: $member, ')
          ..write('fixed: $fixed, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $RulesTable extends Rules with TableInfo<$RulesTable, Rule> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $RulesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _profileIdMeta = const VerificationMeta(
    'profileId',
  );
  @override
  late final GeneratedColumn<int> profileId = GeneratedColumn<int>(
    'profile_id',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES profiles (id) ON DELETE CASCADE',
    ),
  );
  static const VerificationMeta _sourceMeta = const VerificationMeta('source');
  @override
  late final GeneratedColumn<String> source = GeneratedColumn<String>(
    'source',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _positionMeta = const VerificationMeta(
    'position',
  );
  @override
  late final GeneratedColumn<String> position = GeneratedColumn<String>(
    'position',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _sortOrderMeta = const VerificationMeta(
    'sortOrder',
  );
  @override
  late final GeneratedColumn<int> sortOrder = GeneratedColumn<int>(
    'sort_order',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _rawMeta = const VerificationMeta('raw');
  @override
  late final GeneratedColumn<String> raw = GeneratedColumn<String>(
    'raw',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _enabledMeta = const VerificationMeta(
    'enabled',
  );
  @override
  late final GeneratedColumn<bool> enabled = GeneratedColumn<bool>(
    'enabled',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("enabled" IN (0, 1))',
    ),
    defaultValue: const Constant(true),
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    profileId,
    source,
    position,
    sortOrder,
    raw,
    enabled,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'rules';
  @override
  VerificationContext validateIntegrity(
    Insertable<Rule> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('profile_id')) {
      context.handle(
        _profileIdMeta,
        profileId.isAcceptableOrUnknown(data['profile_id']!, _profileIdMeta),
      );
    }
    if (data.containsKey('source')) {
      context.handle(
        _sourceMeta,
        source.isAcceptableOrUnknown(data['source']!, _sourceMeta),
      );
    } else if (isInserting) {
      context.missing(_sourceMeta);
    }
    if (data.containsKey('position')) {
      context.handle(
        _positionMeta,
        position.isAcceptableOrUnknown(data['position']!, _positionMeta),
      );
    } else if (isInserting) {
      context.missing(_positionMeta);
    }
    if (data.containsKey('sort_order')) {
      context.handle(
        _sortOrderMeta,
        sortOrder.isAcceptableOrUnknown(data['sort_order']!, _sortOrderMeta),
      );
    } else if (isInserting) {
      context.missing(_sortOrderMeta);
    }
    if (data.containsKey('raw')) {
      context.handle(
        _rawMeta,
        raw.isAcceptableOrUnknown(data['raw']!, _rawMeta),
      );
    } else if (isInserting) {
      context.missing(_rawMeta);
    }
    if (data.containsKey('enabled')) {
      context.handle(
        _enabledMeta,
        enabled.isAcceptableOrUnknown(data['enabled']!, _enabledMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  Rule map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return Rule(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      profileId: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}profile_id'],
      ),
      source: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}source'],
      )!,
      position: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}position'],
      )!,
      sortOrder: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}sort_order'],
      )!,
      raw: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}raw'],
      )!,
      enabled: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}enabled'],
      )!,
    );
  }

  @override
  $RulesTable createAlias(String alias) {
    return $RulesTable(attachedDatabase, alias);
  }
}

class Rule extends DataClass implements Insertable<Rule> {
  final int id;
  final int? profileId;
  final String source;
  final String position;
  final int sortOrder;
  final String raw;
  final bool enabled;
  const Rule({
    required this.id,
    this.profileId,
    required this.source,
    required this.position,
    required this.sortOrder,
    required this.raw,
    required this.enabled,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    if (!nullToAbsent || profileId != null) {
      map['profile_id'] = Variable<int>(profileId);
    }
    map['source'] = Variable<String>(source);
    map['position'] = Variable<String>(position);
    map['sort_order'] = Variable<int>(sortOrder);
    map['raw'] = Variable<String>(raw);
    map['enabled'] = Variable<bool>(enabled);
    return map;
  }

  RulesCompanion toCompanion(bool nullToAbsent) {
    return RulesCompanion(
      id: Value(id),
      profileId: profileId == null && nullToAbsent
          ? const Value.absent()
          : Value(profileId),
      source: Value(source),
      position: Value(position),
      sortOrder: Value(sortOrder),
      raw: Value(raw),
      enabled: Value(enabled),
    );
  }

  factory Rule.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return Rule(
      id: serializer.fromJson<int>(json['id']),
      profileId: serializer.fromJson<int?>(json['profileId']),
      source: serializer.fromJson<String>(json['source']),
      position: serializer.fromJson<String>(json['position']),
      sortOrder: serializer.fromJson<int>(json['sortOrder']),
      raw: serializer.fromJson<String>(json['raw']),
      enabled: serializer.fromJson<bool>(json['enabled']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'profileId': serializer.toJson<int?>(profileId),
      'source': serializer.toJson<String>(source),
      'position': serializer.toJson<String>(position),
      'sortOrder': serializer.toJson<int>(sortOrder),
      'raw': serializer.toJson<String>(raw),
      'enabled': serializer.toJson<bool>(enabled),
    };
  }

  Rule copyWith({
    int? id,
    Value<int?> profileId = const Value.absent(),
    String? source,
    String? position,
    int? sortOrder,
    String? raw,
    bool? enabled,
  }) => Rule(
    id: id ?? this.id,
    profileId: profileId.present ? profileId.value : this.profileId,
    source: source ?? this.source,
    position: position ?? this.position,
    sortOrder: sortOrder ?? this.sortOrder,
    raw: raw ?? this.raw,
    enabled: enabled ?? this.enabled,
  );
  Rule copyWithCompanion(RulesCompanion data) {
    return Rule(
      id: data.id.present ? data.id.value : this.id,
      profileId: data.profileId.present ? data.profileId.value : this.profileId,
      source: data.source.present ? data.source.value : this.source,
      position: data.position.present ? data.position.value : this.position,
      sortOrder: data.sortOrder.present ? data.sortOrder.value : this.sortOrder,
      raw: data.raw.present ? data.raw.value : this.raw,
      enabled: data.enabled.present ? data.enabled.value : this.enabled,
    );
  }

  @override
  String toString() {
    return (StringBuffer('Rule(')
          ..write('id: $id, ')
          ..write('profileId: $profileId, ')
          ..write('source: $source, ')
          ..write('position: $position, ')
          ..write('sortOrder: $sortOrder, ')
          ..write('raw: $raw, ')
          ..write('enabled: $enabled')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(id, profileId, source, position, sortOrder, raw, enabled);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is Rule &&
          other.id == this.id &&
          other.profileId == this.profileId &&
          other.source == this.source &&
          other.position == this.position &&
          other.sortOrder == this.sortOrder &&
          other.raw == this.raw &&
          other.enabled == this.enabled);
}

class RulesCompanion extends UpdateCompanion<Rule> {
  final Value<int> id;
  final Value<int?> profileId;
  final Value<String> source;
  final Value<String> position;
  final Value<int> sortOrder;
  final Value<String> raw;
  final Value<bool> enabled;
  const RulesCompanion({
    this.id = const Value.absent(),
    this.profileId = const Value.absent(),
    this.source = const Value.absent(),
    this.position = const Value.absent(),
    this.sortOrder = const Value.absent(),
    this.raw = const Value.absent(),
    this.enabled = const Value.absent(),
  });
  RulesCompanion.insert({
    this.id = const Value.absent(),
    this.profileId = const Value.absent(),
    required String source,
    required String position,
    required int sortOrder,
    required String raw,
    this.enabled = const Value.absent(),
  }) : source = Value(source),
       position = Value(position),
       sortOrder = Value(sortOrder),
       raw = Value(raw);
  static Insertable<Rule> custom({
    Expression<int>? id,
    Expression<int>? profileId,
    Expression<String>? source,
    Expression<String>? position,
    Expression<int>? sortOrder,
    Expression<String>? raw,
    Expression<bool>? enabled,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (profileId != null) 'profile_id': profileId,
      if (source != null) 'source': source,
      if (position != null) 'position': position,
      if (sortOrder != null) 'sort_order': sortOrder,
      if (raw != null) 'raw': raw,
      if (enabled != null) 'enabled': enabled,
    });
  }

  RulesCompanion copyWith({
    Value<int>? id,
    Value<int?>? profileId,
    Value<String>? source,
    Value<String>? position,
    Value<int>? sortOrder,
    Value<String>? raw,
    Value<bool>? enabled,
  }) {
    return RulesCompanion(
      id: id ?? this.id,
      profileId: profileId ?? this.profileId,
      source: source ?? this.source,
      position: position ?? this.position,
      sortOrder: sortOrder ?? this.sortOrder,
      raw: raw ?? this.raw,
      enabled: enabled ?? this.enabled,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (profileId.present) {
      map['profile_id'] = Variable<int>(profileId.value);
    }
    if (source.present) {
      map['source'] = Variable<String>(source.value);
    }
    if (position.present) {
      map['position'] = Variable<String>(position.value);
    }
    if (sortOrder.present) {
      map['sort_order'] = Variable<int>(sortOrder.value);
    }
    if (raw.present) {
      map['raw'] = Variable<String>(raw.value);
    }
    if (enabled.present) {
      map['enabled'] = Variable<bool>(enabled.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('RulesCompanion(')
          ..write('id: $id, ')
          ..write('profileId: $profileId, ')
          ..write('source: $source, ')
          ..write('position: $position, ')
          ..write('sortOrder: $sortOrder, ')
          ..write('raw: $raw, ')
          ..write('enabled: $enabled')
          ..write(')'))
        .toString();
  }
}

class $ProvidersTable extends Providers
    with TableInfo<$ProvidersTable, Provider> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $ProvidersTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _profileIdMeta = const VerificationMeta(
    'profileId',
  );
  @override
  late final GeneratedColumn<int> profileId = GeneratedColumn<int>(
    'profile_id',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES profiles (id) ON DELETE CASCADE',
    ),
  );
  static const VerificationMeta _kindMeta = const VerificationMeta('kind');
  @override
  late final GeneratedColumn<String> kind = GeneratedColumn<String>(
    'kind',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _nameMeta = const VerificationMeta('name');
  @override
  late final GeneratedColumn<String> name = GeneratedColumn<String>(
    'name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _specJsonMeta = const VerificationMeta(
    'specJson',
  );
  @override
  late final GeneratedColumn<String> specJson = GeneratedColumn<String>(
    'spec_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _sourceMeta = const VerificationMeta('source');
  @override
  late final GeneratedColumn<String> source = GeneratedColumn<String>(
    'source',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _cacheRelPathMeta = const VerificationMeta(
    'cacheRelPath',
  );
  @override
  late final GeneratedColumn<String> cacheRelPath = GeneratedColumn<String>(
    'cache_rel_path',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    profileId,
    kind,
    name,
    specJson,
    source,
    cacheRelPath,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'providers';
  @override
  VerificationContext validateIntegrity(
    Insertable<Provider> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('profile_id')) {
      context.handle(
        _profileIdMeta,
        profileId.isAcceptableOrUnknown(data['profile_id']!, _profileIdMeta),
      );
    }
    if (data.containsKey('kind')) {
      context.handle(
        _kindMeta,
        kind.isAcceptableOrUnknown(data['kind']!, _kindMeta),
      );
    } else if (isInserting) {
      context.missing(_kindMeta);
    }
    if (data.containsKey('name')) {
      context.handle(
        _nameMeta,
        name.isAcceptableOrUnknown(data['name']!, _nameMeta),
      );
    } else if (isInserting) {
      context.missing(_nameMeta);
    }
    if (data.containsKey('spec_json')) {
      context.handle(
        _specJsonMeta,
        specJson.isAcceptableOrUnknown(data['spec_json']!, _specJsonMeta),
      );
    } else if (isInserting) {
      context.missing(_specJsonMeta);
    }
    if (data.containsKey('source')) {
      context.handle(
        _sourceMeta,
        source.isAcceptableOrUnknown(data['source']!, _sourceMeta),
      );
    } else if (isInserting) {
      context.missing(_sourceMeta);
    }
    if (data.containsKey('cache_rel_path')) {
      context.handle(
        _cacheRelPathMeta,
        cacheRelPath.isAcceptableOrUnknown(
          data['cache_rel_path']!,
          _cacheRelPathMeta,
        ),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  Provider map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return Provider(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      profileId: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}profile_id'],
      ),
      kind: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}kind'],
      )!,
      name: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}name'],
      )!,
      specJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}spec_json'],
      )!,
      source: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}source'],
      )!,
      cacheRelPath: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}cache_rel_path'],
      ),
    );
  }

  @override
  $ProvidersTable createAlias(String alias) {
    return $ProvidersTable(attachedDatabase, alias);
  }
}

class Provider extends DataClass implements Insertable<Provider> {
  final int id;
  final int? profileId;
  final String kind;
  final String name;
  final String specJson;
  final String source;
  final String? cacheRelPath;
  const Provider({
    required this.id,
    this.profileId,
    required this.kind,
    required this.name,
    required this.specJson,
    required this.source,
    this.cacheRelPath,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    if (!nullToAbsent || profileId != null) {
      map['profile_id'] = Variable<int>(profileId);
    }
    map['kind'] = Variable<String>(kind);
    map['name'] = Variable<String>(name);
    map['spec_json'] = Variable<String>(specJson);
    map['source'] = Variable<String>(source);
    if (!nullToAbsent || cacheRelPath != null) {
      map['cache_rel_path'] = Variable<String>(cacheRelPath);
    }
    return map;
  }

  ProvidersCompanion toCompanion(bool nullToAbsent) {
    return ProvidersCompanion(
      id: Value(id),
      profileId: profileId == null && nullToAbsent
          ? const Value.absent()
          : Value(profileId),
      kind: Value(kind),
      name: Value(name),
      specJson: Value(specJson),
      source: Value(source),
      cacheRelPath: cacheRelPath == null && nullToAbsent
          ? const Value.absent()
          : Value(cacheRelPath),
    );
  }

  factory Provider.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return Provider(
      id: serializer.fromJson<int>(json['id']),
      profileId: serializer.fromJson<int?>(json['profileId']),
      kind: serializer.fromJson<String>(json['kind']),
      name: serializer.fromJson<String>(json['name']),
      specJson: serializer.fromJson<String>(json['specJson']),
      source: serializer.fromJson<String>(json['source']),
      cacheRelPath: serializer.fromJson<String?>(json['cacheRelPath']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'profileId': serializer.toJson<int?>(profileId),
      'kind': serializer.toJson<String>(kind),
      'name': serializer.toJson<String>(name),
      'specJson': serializer.toJson<String>(specJson),
      'source': serializer.toJson<String>(source),
      'cacheRelPath': serializer.toJson<String?>(cacheRelPath),
    };
  }

  Provider copyWith({
    int? id,
    Value<int?> profileId = const Value.absent(),
    String? kind,
    String? name,
    String? specJson,
    String? source,
    Value<String?> cacheRelPath = const Value.absent(),
  }) => Provider(
    id: id ?? this.id,
    profileId: profileId.present ? profileId.value : this.profileId,
    kind: kind ?? this.kind,
    name: name ?? this.name,
    specJson: specJson ?? this.specJson,
    source: source ?? this.source,
    cacheRelPath: cacheRelPath.present ? cacheRelPath.value : this.cacheRelPath,
  );
  Provider copyWithCompanion(ProvidersCompanion data) {
    return Provider(
      id: data.id.present ? data.id.value : this.id,
      profileId: data.profileId.present ? data.profileId.value : this.profileId,
      kind: data.kind.present ? data.kind.value : this.kind,
      name: data.name.present ? data.name.value : this.name,
      specJson: data.specJson.present ? data.specJson.value : this.specJson,
      source: data.source.present ? data.source.value : this.source,
      cacheRelPath: data.cacheRelPath.present
          ? data.cacheRelPath.value
          : this.cacheRelPath,
    );
  }

  @override
  String toString() {
    return (StringBuffer('Provider(')
          ..write('id: $id, ')
          ..write('profileId: $profileId, ')
          ..write('kind: $kind, ')
          ..write('name: $name, ')
          ..write('specJson: $specJson, ')
          ..write('source: $source, ')
          ..write('cacheRelPath: $cacheRelPath')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(id, profileId, kind, name, specJson, source, cacheRelPath);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is Provider &&
          other.id == this.id &&
          other.profileId == this.profileId &&
          other.kind == this.kind &&
          other.name == this.name &&
          other.specJson == this.specJson &&
          other.source == this.source &&
          other.cacheRelPath == this.cacheRelPath);
}

class ProvidersCompanion extends UpdateCompanion<Provider> {
  final Value<int> id;
  final Value<int?> profileId;
  final Value<String> kind;
  final Value<String> name;
  final Value<String> specJson;
  final Value<String> source;
  final Value<String?> cacheRelPath;
  const ProvidersCompanion({
    this.id = const Value.absent(),
    this.profileId = const Value.absent(),
    this.kind = const Value.absent(),
    this.name = const Value.absent(),
    this.specJson = const Value.absent(),
    this.source = const Value.absent(),
    this.cacheRelPath = const Value.absent(),
  });
  ProvidersCompanion.insert({
    this.id = const Value.absent(),
    this.profileId = const Value.absent(),
    required String kind,
    required String name,
    required String specJson,
    required String source,
    this.cacheRelPath = const Value.absent(),
  }) : kind = Value(kind),
       name = Value(name),
       specJson = Value(specJson),
       source = Value(source);
  static Insertable<Provider> custom({
    Expression<int>? id,
    Expression<int>? profileId,
    Expression<String>? kind,
    Expression<String>? name,
    Expression<String>? specJson,
    Expression<String>? source,
    Expression<String>? cacheRelPath,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (profileId != null) 'profile_id': profileId,
      if (kind != null) 'kind': kind,
      if (name != null) 'name': name,
      if (specJson != null) 'spec_json': specJson,
      if (source != null) 'source': source,
      if (cacheRelPath != null) 'cache_rel_path': cacheRelPath,
    });
  }

  ProvidersCompanion copyWith({
    Value<int>? id,
    Value<int?>? profileId,
    Value<String>? kind,
    Value<String>? name,
    Value<String>? specJson,
    Value<String>? source,
    Value<String?>? cacheRelPath,
  }) {
    return ProvidersCompanion(
      id: id ?? this.id,
      profileId: profileId ?? this.profileId,
      kind: kind ?? this.kind,
      name: name ?? this.name,
      specJson: specJson ?? this.specJson,
      source: source ?? this.source,
      cacheRelPath: cacheRelPath ?? this.cacheRelPath,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (profileId.present) {
      map['profile_id'] = Variable<int>(profileId.value);
    }
    if (kind.present) {
      map['kind'] = Variable<String>(kind.value);
    }
    if (name.present) {
      map['name'] = Variable<String>(name.value);
    }
    if (specJson.present) {
      map['spec_json'] = Variable<String>(specJson.value);
    }
    if (source.present) {
      map['source'] = Variable<String>(source.value);
    }
    if (cacheRelPath.present) {
      map['cache_rel_path'] = Variable<String>(cacheRelPath.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('ProvidersCompanion(')
          ..write('id: $id, ')
          ..write('profileId: $profileId, ')
          ..write('kind: $kind, ')
          ..write('name: $name, ')
          ..write('specJson: $specJson, ')
          ..write('source: $source, ')
          ..write('cacheRelPath: $cacheRelPath')
          ..write(')'))
        .toString();
  }
}

class $OverridesTable extends Overrides
    with TableInfo<$OverridesTable, Override> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $OverridesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _nameMeta = const VerificationMeta('name');
  @override
  late final GeneratedColumn<String> name = GeneratedColumn<String>(
    'name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _scopeMeta = const VerificationMeta('scope');
  @override
  late final GeneratedColumn<String> scope = GeneratedColumn<String>(
    'scope',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _profileIdMeta = const VerificationMeta(
    'profileId',
  );
  @override
  late final GeneratedColumn<int> profileId = GeneratedColumn<int>(
    'profile_id',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES profiles (id) ON DELETE CASCADE',
    ),
  );
  static const VerificationMeta _kindMeta = const VerificationMeta('kind');
  @override
  late final GeneratedColumn<String> kind = GeneratedColumn<String>(
    'kind',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _contentMeta = const VerificationMeta(
    'content',
  );
  @override
  late final GeneratedColumn<String> content = GeneratedColumn<String>(
    'content',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _enabledMeta = const VerificationMeta(
    'enabled',
  );
  @override
  late final GeneratedColumn<bool> enabled = GeneratedColumn<bool>(
    'enabled',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("enabled" IN (0, 1))',
    ),
    defaultValue: const Constant(true),
  );
  static const VerificationMeta _priorityMeta = const VerificationMeta(
    'priority',
  );
  @override
  late final GeneratedColumn<int> priority = GeneratedColumn<int>(
    'priority',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    name,
    scope,
    profileId,
    kind,
    content,
    enabled,
    priority,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'overrides';
  @override
  VerificationContext validateIntegrity(
    Insertable<Override> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('name')) {
      context.handle(
        _nameMeta,
        name.isAcceptableOrUnknown(data['name']!, _nameMeta),
      );
    } else if (isInserting) {
      context.missing(_nameMeta);
    }
    if (data.containsKey('scope')) {
      context.handle(
        _scopeMeta,
        scope.isAcceptableOrUnknown(data['scope']!, _scopeMeta),
      );
    } else if (isInserting) {
      context.missing(_scopeMeta);
    }
    if (data.containsKey('profile_id')) {
      context.handle(
        _profileIdMeta,
        profileId.isAcceptableOrUnknown(data['profile_id']!, _profileIdMeta),
      );
    }
    if (data.containsKey('kind')) {
      context.handle(
        _kindMeta,
        kind.isAcceptableOrUnknown(data['kind']!, _kindMeta),
      );
    } else if (isInserting) {
      context.missing(_kindMeta);
    }
    if (data.containsKey('content')) {
      context.handle(
        _contentMeta,
        content.isAcceptableOrUnknown(data['content']!, _contentMeta),
      );
    } else if (isInserting) {
      context.missing(_contentMeta);
    }
    if (data.containsKey('enabled')) {
      context.handle(
        _enabledMeta,
        enabled.isAcceptableOrUnknown(data['enabled']!, _enabledMeta),
      );
    }
    if (data.containsKey('priority')) {
      context.handle(
        _priorityMeta,
        priority.isAcceptableOrUnknown(data['priority']!, _priorityMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  Override map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return Override(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      name: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}name'],
      )!,
      scope: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}scope'],
      )!,
      profileId: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}profile_id'],
      ),
      kind: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}kind'],
      )!,
      content: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}content'],
      )!,
      enabled: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}enabled'],
      )!,
      priority: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}priority'],
      )!,
    );
  }

  @override
  $OverridesTable createAlias(String alias) {
    return $OverridesTable(attachedDatabase, alias);
  }
}

class Override extends DataClass implements Insertable<Override> {
  final int id;
  final String name;
  final String scope;
  final int? profileId;
  final String kind;
  final String content;
  final bool enabled;
  final int priority;
  const Override({
    required this.id,
    required this.name,
    required this.scope,
    this.profileId,
    required this.kind,
    required this.content,
    required this.enabled,
    required this.priority,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['name'] = Variable<String>(name);
    map['scope'] = Variable<String>(scope);
    if (!nullToAbsent || profileId != null) {
      map['profile_id'] = Variable<int>(profileId);
    }
    map['kind'] = Variable<String>(kind);
    map['content'] = Variable<String>(content);
    map['enabled'] = Variable<bool>(enabled);
    map['priority'] = Variable<int>(priority);
    return map;
  }

  OverridesCompanion toCompanion(bool nullToAbsent) {
    return OverridesCompanion(
      id: Value(id),
      name: Value(name),
      scope: Value(scope),
      profileId: profileId == null && nullToAbsent
          ? const Value.absent()
          : Value(profileId),
      kind: Value(kind),
      content: Value(content),
      enabled: Value(enabled),
      priority: Value(priority),
    );
  }

  factory Override.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return Override(
      id: serializer.fromJson<int>(json['id']),
      name: serializer.fromJson<String>(json['name']),
      scope: serializer.fromJson<String>(json['scope']),
      profileId: serializer.fromJson<int?>(json['profileId']),
      kind: serializer.fromJson<String>(json['kind']),
      content: serializer.fromJson<String>(json['content']),
      enabled: serializer.fromJson<bool>(json['enabled']),
      priority: serializer.fromJson<int>(json['priority']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'name': serializer.toJson<String>(name),
      'scope': serializer.toJson<String>(scope),
      'profileId': serializer.toJson<int?>(profileId),
      'kind': serializer.toJson<String>(kind),
      'content': serializer.toJson<String>(content),
      'enabled': serializer.toJson<bool>(enabled),
      'priority': serializer.toJson<int>(priority),
    };
  }

  Override copyWith({
    int? id,
    String? name,
    String? scope,
    Value<int?> profileId = const Value.absent(),
    String? kind,
    String? content,
    bool? enabled,
    int? priority,
  }) => Override(
    id: id ?? this.id,
    name: name ?? this.name,
    scope: scope ?? this.scope,
    profileId: profileId.present ? profileId.value : this.profileId,
    kind: kind ?? this.kind,
    content: content ?? this.content,
    enabled: enabled ?? this.enabled,
    priority: priority ?? this.priority,
  );
  Override copyWithCompanion(OverridesCompanion data) {
    return Override(
      id: data.id.present ? data.id.value : this.id,
      name: data.name.present ? data.name.value : this.name,
      scope: data.scope.present ? data.scope.value : this.scope,
      profileId: data.profileId.present ? data.profileId.value : this.profileId,
      kind: data.kind.present ? data.kind.value : this.kind,
      content: data.content.present ? data.content.value : this.content,
      enabled: data.enabled.present ? data.enabled.value : this.enabled,
      priority: data.priority.present ? data.priority.value : this.priority,
    );
  }

  @override
  String toString() {
    return (StringBuffer('Override(')
          ..write('id: $id, ')
          ..write('name: $name, ')
          ..write('scope: $scope, ')
          ..write('profileId: $profileId, ')
          ..write('kind: $kind, ')
          ..write('content: $content, ')
          ..write('enabled: $enabled, ')
          ..write('priority: $priority')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(id, name, scope, profileId, kind, content, enabled, priority);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is Override &&
          other.id == this.id &&
          other.name == this.name &&
          other.scope == this.scope &&
          other.profileId == this.profileId &&
          other.kind == this.kind &&
          other.content == this.content &&
          other.enabled == this.enabled &&
          other.priority == this.priority);
}

class OverridesCompanion extends UpdateCompanion<Override> {
  final Value<int> id;
  final Value<String> name;
  final Value<String> scope;
  final Value<int?> profileId;
  final Value<String> kind;
  final Value<String> content;
  final Value<bool> enabled;
  final Value<int> priority;
  const OverridesCompanion({
    this.id = const Value.absent(),
    this.name = const Value.absent(),
    this.scope = const Value.absent(),
    this.profileId = const Value.absent(),
    this.kind = const Value.absent(),
    this.content = const Value.absent(),
    this.enabled = const Value.absent(),
    this.priority = const Value.absent(),
  });
  OverridesCompanion.insert({
    this.id = const Value.absent(),
    required String name,
    required String scope,
    this.profileId = const Value.absent(),
    required String kind,
    required String content,
    this.enabled = const Value.absent(),
    this.priority = const Value.absent(),
  }) : name = Value(name),
       scope = Value(scope),
       kind = Value(kind),
       content = Value(content);
  static Insertable<Override> custom({
    Expression<int>? id,
    Expression<String>? name,
    Expression<String>? scope,
    Expression<int>? profileId,
    Expression<String>? kind,
    Expression<String>? content,
    Expression<bool>? enabled,
    Expression<int>? priority,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (name != null) 'name': name,
      if (scope != null) 'scope': scope,
      if (profileId != null) 'profile_id': profileId,
      if (kind != null) 'kind': kind,
      if (content != null) 'content': content,
      if (enabled != null) 'enabled': enabled,
      if (priority != null) 'priority': priority,
    });
  }

  OverridesCompanion copyWith({
    Value<int>? id,
    Value<String>? name,
    Value<String>? scope,
    Value<int?>? profileId,
    Value<String>? kind,
    Value<String>? content,
    Value<bool>? enabled,
    Value<int>? priority,
  }) {
    return OverridesCompanion(
      id: id ?? this.id,
      name: name ?? this.name,
      scope: scope ?? this.scope,
      profileId: profileId ?? this.profileId,
      kind: kind ?? this.kind,
      content: content ?? this.content,
      enabled: enabled ?? this.enabled,
      priority: priority ?? this.priority,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (name.present) {
      map['name'] = Variable<String>(name.value);
    }
    if (scope.present) {
      map['scope'] = Variable<String>(scope.value);
    }
    if (profileId.present) {
      map['profile_id'] = Variable<int>(profileId.value);
    }
    if (kind.present) {
      map['kind'] = Variable<String>(kind.value);
    }
    if (content.present) {
      map['content'] = Variable<String>(content.value);
    }
    if (enabled.present) {
      map['enabled'] = Variable<bool>(enabled.value);
    }
    if (priority.present) {
      map['priority'] = Variable<int>(priority.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('OverridesCompanion(')
          ..write('id: $id, ')
          ..write('name: $name, ')
          ..write('scope: $scope, ')
          ..write('profileId: $profileId, ')
          ..write('kind: $kind, ')
          ..write('content: $content, ')
          ..write('enabled: $enabled, ')
          ..write('priority: $priority')
          ..write(')'))
        .toString();
  }
}

class $BorrowGroupMapTable extends BorrowGroupMap
    with TableInfo<$BorrowGroupMapTable, BorrowGroupMapData> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $BorrowGroupMapTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _profileIdMeta = const VerificationMeta(
    'profileId',
  );
  @override
  late final GeneratedColumn<int> profileId = GeneratedColumn<int>(
    'profile_id',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES profiles (id) ON DELETE CASCADE',
    ),
  );
  static const VerificationMeta _sourceProfileIdMeta = const VerificationMeta(
    'sourceProfileId',
  );
  @override
  late final GeneratedColumn<int> sourceProfileId = GeneratedColumn<int>(
    'source_profile_id',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES profiles (id) ON DELETE CASCADE',
    ),
  );
  static const VerificationMeta _groupNameMeta = const VerificationMeta(
    'groupName',
  );
  @override
  late final GeneratedColumn<String> groupName = GeneratedColumn<String>(
    'group_name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _modeMeta = const VerificationMeta('mode');
  @override
  late final GeneratedColumn<String> mode = GeneratedColumn<String>(
    'mode',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _memberIdsJsonMeta = const VerificationMeta(
    'memberIdsJson',
  );
  @override
  late final GeneratedColumn<String> memberIdsJson = GeneratedColumn<String>(
    'member_ids_json',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _userSetMeta = const VerificationMeta(
    'userSet',
  );
  @override
  late final GeneratedColumn<bool> userSet = GeneratedColumn<bool>(
    'user_set',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("user_set" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  @override
  List<GeneratedColumn> get $columns => [
    profileId,
    sourceProfileId,
    groupName,
    mode,
    memberIdsJson,
    userSet,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'borrow_group_map';
  @override
  VerificationContext validateIntegrity(
    Insertable<BorrowGroupMapData> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('profile_id')) {
      context.handle(
        _profileIdMeta,
        profileId.isAcceptableOrUnknown(data['profile_id']!, _profileIdMeta),
      );
    } else if (isInserting) {
      context.missing(_profileIdMeta);
    }
    if (data.containsKey('source_profile_id')) {
      context.handle(
        _sourceProfileIdMeta,
        sourceProfileId.isAcceptableOrUnknown(
          data['source_profile_id']!,
          _sourceProfileIdMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_sourceProfileIdMeta);
    }
    if (data.containsKey('group_name')) {
      context.handle(
        _groupNameMeta,
        groupName.isAcceptableOrUnknown(data['group_name']!, _groupNameMeta),
      );
    } else if (isInserting) {
      context.missing(_groupNameMeta);
    }
    if (data.containsKey('mode')) {
      context.handle(
        _modeMeta,
        mode.isAcceptableOrUnknown(data['mode']!, _modeMeta),
      );
    } else if (isInserting) {
      context.missing(_modeMeta);
    }
    if (data.containsKey('member_ids_json')) {
      context.handle(
        _memberIdsJsonMeta,
        memberIdsJson.isAcceptableOrUnknown(
          data['member_ids_json']!,
          _memberIdsJsonMeta,
        ),
      );
    }
    if (data.containsKey('user_set')) {
      context.handle(
        _userSetMeta,
        userSet.isAcceptableOrUnknown(data['user_set']!, _userSetMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {profileId, groupName};
  @override
  BorrowGroupMapData map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return BorrowGroupMapData(
      profileId: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}profile_id'],
      )!,
      sourceProfileId: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}source_profile_id'],
      )!,
      groupName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}group_name'],
      )!,
      mode: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}mode'],
      )!,
      memberIdsJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}member_ids_json'],
      ),
      userSet: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}user_set'],
      )!,
    );
  }

  @override
  $BorrowGroupMapTable createAlias(String alias) {
    return $BorrowGroupMapTable(attachedDatabase, alias);
  }
}

class BorrowGroupMapData extends DataClass
    implements Insertable<BorrowGroupMapData> {
  final int profileId;
  final int sourceProfileId;
  final String groupName;
  final String mode;
  final String? memberIdsJson;
  final bool userSet;
  const BorrowGroupMapData({
    required this.profileId,
    required this.sourceProfileId,
    required this.groupName,
    required this.mode,
    this.memberIdsJson,
    required this.userSet,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['profile_id'] = Variable<int>(profileId);
    map['source_profile_id'] = Variable<int>(sourceProfileId);
    map['group_name'] = Variable<String>(groupName);
    map['mode'] = Variable<String>(mode);
    if (!nullToAbsent || memberIdsJson != null) {
      map['member_ids_json'] = Variable<String>(memberIdsJson);
    }
    map['user_set'] = Variable<bool>(userSet);
    return map;
  }

  BorrowGroupMapCompanion toCompanion(bool nullToAbsent) {
    return BorrowGroupMapCompanion(
      profileId: Value(profileId),
      sourceProfileId: Value(sourceProfileId),
      groupName: Value(groupName),
      mode: Value(mode),
      memberIdsJson: memberIdsJson == null && nullToAbsent
          ? const Value.absent()
          : Value(memberIdsJson),
      userSet: Value(userSet),
    );
  }

  factory BorrowGroupMapData.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return BorrowGroupMapData(
      profileId: serializer.fromJson<int>(json['profileId']),
      sourceProfileId: serializer.fromJson<int>(json['sourceProfileId']),
      groupName: serializer.fromJson<String>(json['groupName']),
      mode: serializer.fromJson<String>(json['mode']),
      memberIdsJson: serializer.fromJson<String?>(json['memberIdsJson']),
      userSet: serializer.fromJson<bool>(json['userSet']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'profileId': serializer.toJson<int>(profileId),
      'sourceProfileId': serializer.toJson<int>(sourceProfileId),
      'groupName': serializer.toJson<String>(groupName),
      'mode': serializer.toJson<String>(mode),
      'memberIdsJson': serializer.toJson<String?>(memberIdsJson),
      'userSet': serializer.toJson<bool>(userSet),
    };
  }

  BorrowGroupMapData copyWith({
    int? profileId,
    int? sourceProfileId,
    String? groupName,
    String? mode,
    Value<String?> memberIdsJson = const Value.absent(),
    bool? userSet,
  }) => BorrowGroupMapData(
    profileId: profileId ?? this.profileId,
    sourceProfileId: sourceProfileId ?? this.sourceProfileId,
    groupName: groupName ?? this.groupName,
    mode: mode ?? this.mode,
    memberIdsJson: memberIdsJson.present
        ? memberIdsJson.value
        : this.memberIdsJson,
    userSet: userSet ?? this.userSet,
  );
  BorrowGroupMapData copyWithCompanion(BorrowGroupMapCompanion data) {
    return BorrowGroupMapData(
      profileId: data.profileId.present ? data.profileId.value : this.profileId,
      sourceProfileId: data.sourceProfileId.present
          ? data.sourceProfileId.value
          : this.sourceProfileId,
      groupName: data.groupName.present ? data.groupName.value : this.groupName,
      mode: data.mode.present ? data.mode.value : this.mode,
      memberIdsJson: data.memberIdsJson.present
          ? data.memberIdsJson.value
          : this.memberIdsJson,
      userSet: data.userSet.present ? data.userSet.value : this.userSet,
    );
  }

  @override
  String toString() {
    return (StringBuffer('BorrowGroupMapData(')
          ..write('profileId: $profileId, ')
          ..write('sourceProfileId: $sourceProfileId, ')
          ..write('groupName: $groupName, ')
          ..write('mode: $mode, ')
          ..write('memberIdsJson: $memberIdsJson, ')
          ..write('userSet: $userSet')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    profileId,
    sourceProfileId,
    groupName,
    mode,
    memberIdsJson,
    userSet,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is BorrowGroupMapData &&
          other.profileId == this.profileId &&
          other.sourceProfileId == this.sourceProfileId &&
          other.groupName == this.groupName &&
          other.mode == this.mode &&
          other.memberIdsJson == this.memberIdsJson &&
          other.userSet == this.userSet);
}

class BorrowGroupMapCompanion extends UpdateCompanion<BorrowGroupMapData> {
  final Value<int> profileId;
  final Value<int> sourceProfileId;
  final Value<String> groupName;
  final Value<String> mode;
  final Value<String?> memberIdsJson;
  final Value<bool> userSet;
  final Value<int> rowid;
  const BorrowGroupMapCompanion({
    this.profileId = const Value.absent(),
    this.sourceProfileId = const Value.absent(),
    this.groupName = const Value.absent(),
    this.mode = const Value.absent(),
    this.memberIdsJson = const Value.absent(),
    this.userSet = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  BorrowGroupMapCompanion.insert({
    required int profileId,
    required int sourceProfileId,
    required String groupName,
    required String mode,
    this.memberIdsJson = const Value.absent(),
    this.userSet = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : profileId = Value(profileId),
       sourceProfileId = Value(sourceProfileId),
       groupName = Value(groupName),
       mode = Value(mode);
  static Insertable<BorrowGroupMapData> custom({
    Expression<int>? profileId,
    Expression<int>? sourceProfileId,
    Expression<String>? groupName,
    Expression<String>? mode,
    Expression<String>? memberIdsJson,
    Expression<bool>? userSet,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (profileId != null) 'profile_id': profileId,
      if (sourceProfileId != null) 'source_profile_id': sourceProfileId,
      if (groupName != null) 'group_name': groupName,
      if (mode != null) 'mode': mode,
      if (memberIdsJson != null) 'member_ids_json': memberIdsJson,
      if (userSet != null) 'user_set': userSet,
      if (rowid != null) 'rowid': rowid,
    });
  }

  BorrowGroupMapCompanion copyWith({
    Value<int>? profileId,
    Value<int>? sourceProfileId,
    Value<String>? groupName,
    Value<String>? mode,
    Value<String?>? memberIdsJson,
    Value<bool>? userSet,
    Value<int>? rowid,
  }) {
    return BorrowGroupMapCompanion(
      profileId: profileId ?? this.profileId,
      sourceProfileId: sourceProfileId ?? this.sourceProfileId,
      groupName: groupName ?? this.groupName,
      mode: mode ?? this.mode,
      memberIdsJson: memberIdsJson ?? this.memberIdsJson,
      userSet: userSet ?? this.userSet,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (profileId.present) {
      map['profile_id'] = Variable<int>(profileId.value);
    }
    if (sourceProfileId.present) {
      map['source_profile_id'] = Variable<int>(sourceProfileId.value);
    }
    if (groupName.present) {
      map['group_name'] = Variable<String>(groupName.value);
    }
    if (mode.present) {
      map['mode'] = Variable<String>(mode.value);
    }
    if (memberIdsJson.present) {
      map['member_ids_json'] = Variable<String>(memberIdsJson.value);
    }
    if (userSet.present) {
      map['user_set'] = Variable<bool>(userSet.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('BorrowGroupMapCompanion(')
          ..write('profileId: $profileId, ')
          ..write('sourceProfileId: $sourceProfileId, ')
          ..write('groupName: $groupName, ')
          ..write('mode: $mode, ')
          ..write('memberIdsJson: $memberIdsJson, ')
          ..write('userSet: $userSet, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $AppliedConfigsTable extends AppliedConfigs
    with TableInfo<$AppliedConfigsTable, AppliedConfig> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $AppliedConfigsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _profileIdMeta = const VerificationMeta(
    'profileId',
  );
  @override
  late final GeneratedColumn<int> profileId = GeneratedColumn<int>(
    'profile_id',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES profiles (id) ON DELETE CASCADE',
    ),
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<int> createdAt = GeneratedColumn<int>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _contentHashMeta = const VerificationMeta(
    'contentHash',
  );
  @override
  late final GeneratedColumn<String> contentHash = GeneratedColumn<String>(
    'content_hash',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _relPathMeta = const VerificationMeta(
    'relPath',
  );
  @override
  late final GeneratedColumn<String> relPath = GeneratedColumn<String>(
    'rel_path',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _statusMeta = const VerificationMeta('status');
  @override
  late final GeneratedColumn<String> status = GeneratedColumn<String>(
    'status',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _errorMeta = const VerificationMeta('error');
  @override
  late final GeneratedColumn<String> error = GeneratedColumn<String>(
    'error',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    profileId,
    createdAt,
    contentHash,
    relPath,
    status,
    error,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'applied_configs';
  @override
  VerificationContext validateIntegrity(
    Insertable<AppliedConfig> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('profile_id')) {
      context.handle(
        _profileIdMeta,
        profileId.isAcceptableOrUnknown(data['profile_id']!, _profileIdMeta),
      );
    } else if (isInserting) {
      context.missing(_profileIdMeta);
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('content_hash')) {
      context.handle(
        _contentHashMeta,
        contentHash.isAcceptableOrUnknown(
          data['content_hash']!,
          _contentHashMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_contentHashMeta);
    }
    if (data.containsKey('rel_path')) {
      context.handle(
        _relPathMeta,
        relPath.isAcceptableOrUnknown(data['rel_path']!, _relPathMeta),
      );
    } else if (isInserting) {
      context.missing(_relPathMeta);
    }
    if (data.containsKey('status')) {
      context.handle(
        _statusMeta,
        status.isAcceptableOrUnknown(data['status']!, _statusMeta),
      );
    } else if (isInserting) {
      context.missing(_statusMeta);
    }
    if (data.containsKey('error')) {
      context.handle(
        _errorMeta,
        error.isAcceptableOrUnknown(data['error']!, _errorMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  AppliedConfig map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return AppliedConfig(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      profileId: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}profile_id'],
      )!,
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}created_at'],
      )!,
      contentHash: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}content_hash'],
      )!,
      relPath: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}rel_path'],
      )!,
      status: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}status'],
      )!,
      error: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}error'],
      ),
    );
  }

  @override
  $AppliedConfigsTable createAlias(String alias) {
    return $AppliedConfigsTable(attachedDatabase, alias);
  }
}

class AppliedConfig extends DataClass implements Insertable<AppliedConfig> {
  final int id;
  final int profileId;
  final int createdAt;
  final String contentHash;
  final String relPath;
  final String status;
  final String? error;
  const AppliedConfig({
    required this.id,
    required this.profileId,
    required this.createdAt,
    required this.contentHash,
    required this.relPath,
    required this.status,
    this.error,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['profile_id'] = Variable<int>(profileId);
    map['created_at'] = Variable<int>(createdAt);
    map['content_hash'] = Variable<String>(contentHash);
    map['rel_path'] = Variable<String>(relPath);
    map['status'] = Variable<String>(status);
    if (!nullToAbsent || error != null) {
      map['error'] = Variable<String>(error);
    }
    return map;
  }

  AppliedConfigsCompanion toCompanion(bool nullToAbsent) {
    return AppliedConfigsCompanion(
      id: Value(id),
      profileId: Value(profileId),
      createdAt: Value(createdAt),
      contentHash: Value(contentHash),
      relPath: Value(relPath),
      status: Value(status),
      error: error == null && nullToAbsent
          ? const Value.absent()
          : Value(error),
    );
  }

  factory AppliedConfig.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return AppliedConfig(
      id: serializer.fromJson<int>(json['id']),
      profileId: serializer.fromJson<int>(json['profileId']),
      createdAt: serializer.fromJson<int>(json['createdAt']),
      contentHash: serializer.fromJson<String>(json['contentHash']),
      relPath: serializer.fromJson<String>(json['relPath']),
      status: serializer.fromJson<String>(json['status']),
      error: serializer.fromJson<String?>(json['error']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'profileId': serializer.toJson<int>(profileId),
      'createdAt': serializer.toJson<int>(createdAt),
      'contentHash': serializer.toJson<String>(contentHash),
      'relPath': serializer.toJson<String>(relPath),
      'status': serializer.toJson<String>(status),
      'error': serializer.toJson<String?>(error),
    };
  }

  AppliedConfig copyWith({
    int? id,
    int? profileId,
    int? createdAt,
    String? contentHash,
    String? relPath,
    String? status,
    Value<String?> error = const Value.absent(),
  }) => AppliedConfig(
    id: id ?? this.id,
    profileId: profileId ?? this.profileId,
    createdAt: createdAt ?? this.createdAt,
    contentHash: contentHash ?? this.contentHash,
    relPath: relPath ?? this.relPath,
    status: status ?? this.status,
    error: error.present ? error.value : this.error,
  );
  AppliedConfig copyWithCompanion(AppliedConfigsCompanion data) {
    return AppliedConfig(
      id: data.id.present ? data.id.value : this.id,
      profileId: data.profileId.present ? data.profileId.value : this.profileId,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      contentHash: data.contentHash.present
          ? data.contentHash.value
          : this.contentHash,
      relPath: data.relPath.present ? data.relPath.value : this.relPath,
      status: data.status.present ? data.status.value : this.status,
      error: data.error.present ? data.error.value : this.error,
    );
  }

  @override
  String toString() {
    return (StringBuffer('AppliedConfig(')
          ..write('id: $id, ')
          ..write('profileId: $profileId, ')
          ..write('createdAt: $createdAt, ')
          ..write('contentHash: $contentHash, ')
          ..write('relPath: $relPath, ')
          ..write('status: $status, ')
          ..write('error: $error')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    profileId,
    createdAt,
    contentHash,
    relPath,
    status,
    error,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is AppliedConfig &&
          other.id == this.id &&
          other.profileId == this.profileId &&
          other.createdAt == this.createdAt &&
          other.contentHash == this.contentHash &&
          other.relPath == this.relPath &&
          other.status == this.status &&
          other.error == this.error);
}

class AppliedConfigsCompanion extends UpdateCompanion<AppliedConfig> {
  final Value<int> id;
  final Value<int> profileId;
  final Value<int> createdAt;
  final Value<String> contentHash;
  final Value<String> relPath;
  final Value<String> status;
  final Value<String?> error;
  const AppliedConfigsCompanion({
    this.id = const Value.absent(),
    this.profileId = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.contentHash = const Value.absent(),
    this.relPath = const Value.absent(),
    this.status = const Value.absent(),
    this.error = const Value.absent(),
  });
  AppliedConfigsCompanion.insert({
    this.id = const Value.absent(),
    required int profileId,
    required int createdAt,
    required String contentHash,
    required String relPath,
    required String status,
    this.error = const Value.absent(),
  }) : profileId = Value(profileId),
       createdAt = Value(createdAt),
       contentHash = Value(contentHash),
       relPath = Value(relPath),
       status = Value(status);
  static Insertable<AppliedConfig> custom({
    Expression<int>? id,
    Expression<int>? profileId,
    Expression<int>? createdAt,
    Expression<String>? contentHash,
    Expression<String>? relPath,
    Expression<String>? status,
    Expression<String>? error,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (profileId != null) 'profile_id': profileId,
      if (createdAt != null) 'created_at': createdAt,
      if (contentHash != null) 'content_hash': contentHash,
      if (relPath != null) 'rel_path': relPath,
      if (status != null) 'status': status,
      if (error != null) 'error': error,
    });
  }

  AppliedConfigsCompanion copyWith({
    Value<int>? id,
    Value<int>? profileId,
    Value<int>? createdAt,
    Value<String>? contentHash,
    Value<String>? relPath,
    Value<String>? status,
    Value<String?>? error,
  }) {
    return AppliedConfigsCompanion(
      id: id ?? this.id,
      profileId: profileId ?? this.profileId,
      createdAt: createdAt ?? this.createdAt,
      contentHash: contentHash ?? this.contentHash,
      relPath: relPath ?? this.relPath,
      status: status ?? this.status,
      error: error ?? this.error,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (profileId.present) {
      map['profile_id'] = Variable<int>(profileId.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<int>(createdAt.value);
    }
    if (contentHash.present) {
      map['content_hash'] = Variable<String>(contentHash.value);
    }
    if (relPath.present) {
      map['rel_path'] = Variable<String>(relPath.value);
    }
    if (status.present) {
      map['status'] = Variable<String>(status.value);
    }
    if (error.present) {
      map['error'] = Variable<String>(error.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('AppliedConfigsCompanion(')
          ..write('id: $id, ')
          ..write('profileId: $profileId, ')
          ..write('createdAt: $createdAt, ')
          ..write('contentHash: $contentHash, ')
          ..write('relPath: $relPath, ')
          ..write('status: $status, ')
          ..write('error: $error')
          ..write(')'))
        .toString();
  }
}

class $LibraryPicksTable extends LibraryPicks
    with TableInfo<$LibraryPicksTable, LibraryPick> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $LibraryPicksTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _nodeIdMeta = const VerificationMeta('nodeId');
  @override
  late final GeneratedColumn<int> nodeId = GeneratedColumn<int>(
    'node_id',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES nodes (id) ON DELETE CASCADE',
    ),
  );
  static const VerificationMeta _sortOrderMeta = const VerificationMeta(
    'sortOrder',
  );
  @override
  late final GeneratedColumn<int> sortOrder = GeneratedColumn<int>(
    'sort_order',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  @override
  List<GeneratedColumn> get $columns => [nodeId, sortOrder];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'library_picks';
  @override
  VerificationContext validateIntegrity(
    Insertable<LibraryPick> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('node_id')) {
      context.handle(
        _nodeIdMeta,
        nodeId.isAcceptableOrUnknown(data['node_id']!, _nodeIdMeta),
      );
    }
    if (data.containsKey('sort_order')) {
      context.handle(
        _sortOrderMeta,
        sortOrder.isAcceptableOrUnknown(data['sort_order']!, _sortOrderMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {nodeId};
  @override
  LibraryPick map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return LibraryPick(
      nodeId: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}node_id'],
      )!,
      sortOrder: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}sort_order'],
      )!,
    );
  }

  @override
  $LibraryPicksTable createAlias(String alias) {
    return $LibraryPicksTable(attachedDatabase, alias);
  }
}

class LibraryPick extends DataClass implements Insertable<LibraryPick> {
  final int nodeId;
  final int sortOrder;
  const LibraryPick({required this.nodeId, required this.sortOrder});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['node_id'] = Variable<int>(nodeId);
    map['sort_order'] = Variable<int>(sortOrder);
    return map;
  }

  LibraryPicksCompanion toCompanion(bool nullToAbsent) {
    return LibraryPicksCompanion(
      nodeId: Value(nodeId),
      sortOrder: Value(sortOrder),
    );
  }

  factory LibraryPick.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return LibraryPick(
      nodeId: serializer.fromJson<int>(json['nodeId']),
      sortOrder: serializer.fromJson<int>(json['sortOrder']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'nodeId': serializer.toJson<int>(nodeId),
      'sortOrder': serializer.toJson<int>(sortOrder),
    };
  }

  LibraryPick copyWith({int? nodeId, int? sortOrder}) => LibraryPick(
    nodeId: nodeId ?? this.nodeId,
    sortOrder: sortOrder ?? this.sortOrder,
  );
  LibraryPick copyWithCompanion(LibraryPicksCompanion data) {
    return LibraryPick(
      nodeId: data.nodeId.present ? data.nodeId.value : this.nodeId,
      sortOrder: data.sortOrder.present ? data.sortOrder.value : this.sortOrder,
    );
  }

  @override
  String toString() {
    return (StringBuffer('LibraryPick(')
          ..write('nodeId: $nodeId, ')
          ..write('sortOrder: $sortOrder')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(nodeId, sortOrder);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is LibraryPick &&
          other.nodeId == this.nodeId &&
          other.sortOrder == this.sortOrder);
}

class LibraryPicksCompanion extends UpdateCompanion<LibraryPick> {
  final Value<int> nodeId;
  final Value<int> sortOrder;
  const LibraryPicksCompanion({
    this.nodeId = const Value.absent(),
    this.sortOrder = const Value.absent(),
  });
  LibraryPicksCompanion.insert({
    this.nodeId = const Value.absent(),
    this.sortOrder = const Value.absent(),
  });
  static Insertable<LibraryPick> custom({
    Expression<int>? nodeId,
    Expression<int>? sortOrder,
  }) {
    return RawValuesInsertable({
      if (nodeId != null) 'node_id': nodeId,
      if (sortOrder != null) 'sort_order': sortOrder,
    });
  }

  LibraryPicksCompanion copyWith({Value<int>? nodeId, Value<int>? sortOrder}) {
    return LibraryPicksCompanion(
      nodeId: nodeId ?? this.nodeId,
      sortOrder: sortOrder ?? this.sortOrder,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (nodeId.present) {
      map['node_id'] = Variable<int>(nodeId.value);
    }
    if (sortOrder.present) {
      map['sort_order'] = Variable<int>(sortOrder.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('LibraryPicksCompanion(')
          ..write('nodeId: $nodeId, ')
          ..write('sortOrder: $sortOrder')
          ..write(')'))
        .toString();
  }
}

class $ProxifierRulesTable extends ProxifierRules
    with TableInfo<$ProxifierRulesTable, ProxifierRule> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $ProxifierRulesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _nameMeta = const VerificationMeta('name');
  @override
  late final GeneratedColumn<String> name = GeneratedColumn<String>(
    'name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _matchKindMeta = const VerificationMeta(
    'matchKind',
  );
  @override
  late final GeneratedColumn<String> matchKind = GeneratedColumn<String>(
    'match_kind',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _patternMeta = const VerificationMeta(
    'pattern',
  );
  @override
  late final GeneratedColumn<String> pattern = GeneratedColumn<String>(
    'pattern',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _childrenMeta = const VerificationMeta(
    'children',
  );
  @override
  late final GeneratedColumn<bool> children = GeneratedColumn<bool>(
    'children',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("children" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _protocolsMeta = const VerificationMeta(
    'protocols',
  );
  @override
  late final GeneratedColumn<String> protocols = GeneratedColumn<String>(
    'protocols',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('tcp,udp'),
  );
  static const VerificationMeta _actionMeta = const VerificationMeta('action');
  @override
  late final GeneratedColumn<String> action = GeneratedColumn<String>(
    'action',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _targetProfileIdMeta = const VerificationMeta(
    'targetProfileId',
  );
  @override
  late final GeneratedColumn<int> targetProfileId = GeneratedColumn<int>(
    'target_profile_id',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES profiles (id) ON DELETE SET NULL',
    ),
  );
  static const VerificationMeta _targetGroupMeta = const VerificationMeta(
    'targetGroup',
  );
  @override
  late final GeneratedColumn<String> targetGroup = GeneratedColumn<String>(
    'target_group',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _enabledMeta = const VerificationMeta(
    'enabled',
  );
  @override
  late final GeneratedColumn<bool> enabled = GeneratedColumn<bool>(
    'enabled',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("enabled" IN (0, 1))',
    ),
    defaultValue: const Constant(true),
  );
  static const VerificationMeta _sortOrderMeta = const VerificationMeta(
    'sortOrder',
  );
  @override
  late final GeneratedColumn<int> sortOrder = GeneratedColumn<int>(
    'sort_order',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    name,
    matchKind,
    pattern,
    children,
    protocols,
    action,
    targetProfileId,
    targetGroup,
    enabled,
    sortOrder,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'proxifier_rules';
  @override
  VerificationContext validateIntegrity(
    Insertable<ProxifierRule> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('name')) {
      context.handle(
        _nameMeta,
        name.isAcceptableOrUnknown(data['name']!, _nameMeta),
      );
    }
    if (data.containsKey('match_kind')) {
      context.handle(
        _matchKindMeta,
        matchKind.isAcceptableOrUnknown(data['match_kind']!, _matchKindMeta),
      );
    } else if (isInserting) {
      context.missing(_matchKindMeta);
    }
    if (data.containsKey('pattern')) {
      context.handle(
        _patternMeta,
        pattern.isAcceptableOrUnknown(data['pattern']!, _patternMeta),
      );
    } else if (isInserting) {
      context.missing(_patternMeta);
    }
    if (data.containsKey('children')) {
      context.handle(
        _childrenMeta,
        children.isAcceptableOrUnknown(data['children']!, _childrenMeta),
      );
    }
    if (data.containsKey('protocols')) {
      context.handle(
        _protocolsMeta,
        protocols.isAcceptableOrUnknown(data['protocols']!, _protocolsMeta),
      );
    }
    if (data.containsKey('action')) {
      context.handle(
        _actionMeta,
        action.isAcceptableOrUnknown(data['action']!, _actionMeta),
      );
    } else if (isInserting) {
      context.missing(_actionMeta);
    }
    if (data.containsKey('target_profile_id')) {
      context.handle(
        _targetProfileIdMeta,
        targetProfileId.isAcceptableOrUnknown(
          data['target_profile_id']!,
          _targetProfileIdMeta,
        ),
      );
    }
    if (data.containsKey('target_group')) {
      context.handle(
        _targetGroupMeta,
        targetGroup.isAcceptableOrUnknown(
          data['target_group']!,
          _targetGroupMeta,
        ),
      );
    }
    if (data.containsKey('enabled')) {
      context.handle(
        _enabledMeta,
        enabled.isAcceptableOrUnknown(data['enabled']!, _enabledMeta),
      );
    }
    if (data.containsKey('sort_order')) {
      context.handle(
        _sortOrderMeta,
        sortOrder.isAcceptableOrUnknown(data['sort_order']!, _sortOrderMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  ProxifierRule map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return ProxifierRule(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      name: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}name'],
      )!,
      matchKind: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}match_kind'],
      )!,
      pattern: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}pattern'],
      )!,
      children: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}children'],
      )!,
      protocols: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}protocols'],
      )!,
      action: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}action'],
      )!,
      targetProfileId: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}target_profile_id'],
      ),
      targetGroup: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}target_group'],
      ),
      enabled: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}enabled'],
      )!,
      sortOrder: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}sort_order'],
      )!,
    );
  }

  @override
  $ProxifierRulesTable createAlias(String alias) {
    return $ProxifierRulesTable(attachedDatabase, alias);
  }
}

class ProxifierRule extends DataClass implements Insertable<ProxifierRule> {
  final int id;
  final String name;
  final String matchKind;
  final String pattern;
  final bool children;
  final String protocols;
  final String action;
  final int? targetProfileId;
  final String? targetGroup;
  final bool enabled;
  final int sortOrder;
  const ProxifierRule({
    required this.id,
    required this.name,
    required this.matchKind,
    required this.pattern,
    required this.children,
    required this.protocols,
    required this.action,
    this.targetProfileId,
    this.targetGroup,
    required this.enabled,
    required this.sortOrder,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['name'] = Variable<String>(name);
    map['match_kind'] = Variable<String>(matchKind);
    map['pattern'] = Variable<String>(pattern);
    map['children'] = Variable<bool>(children);
    map['protocols'] = Variable<String>(protocols);
    map['action'] = Variable<String>(action);
    if (!nullToAbsent || targetProfileId != null) {
      map['target_profile_id'] = Variable<int>(targetProfileId);
    }
    if (!nullToAbsent || targetGroup != null) {
      map['target_group'] = Variable<String>(targetGroup);
    }
    map['enabled'] = Variable<bool>(enabled);
    map['sort_order'] = Variable<int>(sortOrder);
    return map;
  }

  ProxifierRulesCompanion toCompanion(bool nullToAbsent) {
    return ProxifierRulesCompanion(
      id: Value(id),
      name: Value(name),
      matchKind: Value(matchKind),
      pattern: Value(pattern),
      children: Value(children),
      protocols: Value(protocols),
      action: Value(action),
      targetProfileId: targetProfileId == null && nullToAbsent
          ? const Value.absent()
          : Value(targetProfileId),
      targetGroup: targetGroup == null && nullToAbsent
          ? const Value.absent()
          : Value(targetGroup),
      enabled: Value(enabled),
      sortOrder: Value(sortOrder),
    );
  }

  factory ProxifierRule.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return ProxifierRule(
      id: serializer.fromJson<int>(json['id']),
      name: serializer.fromJson<String>(json['name']),
      matchKind: serializer.fromJson<String>(json['matchKind']),
      pattern: serializer.fromJson<String>(json['pattern']),
      children: serializer.fromJson<bool>(json['children']),
      protocols: serializer.fromJson<String>(json['protocols']),
      action: serializer.fromJson<String>(json['action']),
      targetProfileId: serializer.fromJson<int?>(json['targetProfileId']),
      targetGroup: serializer.fromJson<String?>(json['targetGroup']),
      enabled: serializer.fromJson<bool>(json['enabled']),
      sortOrder: serializer.fromJson<int>(json['sortOrder']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'name': serializer.toJson<String>(name),
      'matchKind': serializer.toJson<String>(matchKind),
      'pattern': serializer.toJson<String>(pattern),
      'children': serializer.toJson<bool>(children),
      'protocols': serializer.toJson<String>(protocols),
      'action': serializer.toJson<String>(action),
      'targetProfileId': serializer.toJson<int?>(targetProfileId),
      'targetGroup': serializer.toJson<String?>(targetGroup),
      'enabled': serializer.toJson<bool>(enabled),
      'sortOrder': serializer.toJson<int>(sortOrder),
    };
  }

  ProxifierRule copyWith({
    int? id,
    String? name,
    String? matchKind,
    String? pattern,
    bool? children,
    String? protocols,
    String? action,
    Value<int?> targetProfileId = const Value.absent(),
    Value<String?> targetGroup = const Value.absent(),
    bool? enabled,
    int? sortOrder,
  }) => ProxifierRule(
    id: id ?? this.id,
    name: name ?? this.name,
    matchKind: matchKind ?? this.matchKind,
    pattern: pattern ?? this.pattern,
    children: children ?? this.children,
    protocols: protocols ?? this.protocols,
    action: action ?? this.action,
    targetProfileId: targetProfileId.present
        ? targetProfileId.value
        : this.targetProfileId,
    targetGroup: targetGroup.present ? targetGroup.value : this.targetGroup,
    enabled: enabled ?? this.enabled,
    sortOrder: sortOrder ?? this.sortOrder,
  );
  ProxifierRule copyWithCompanion(ProxifierRulesCompanion data) {
    return ProxifierRule(
      id: data.id.present ? data.id.value : this.id,
      name: data.name.present ? data.name.value : this.name,
      matchKind: data.matchKind.present ? data.matchKind.value : this.matchKind,
      pattern: data.pattern.present ? data.pattern.value : this.pattern,
      children: data.children.present ? data.children.value : this.children,
      protocols: data.protocols.present ? data.protocols.value : this.protocols,
      action: data.action.present ? data.action.value : this.action,
      targetProfileId: data.targetProfileId.present
          ? data.targetProfileId.value
          : this.targetProfileId,
      targetGroup: data.targetGroup.present
          ? data.targetGroup.value
          : this.targetGroup,
      enabled: data.enabled.present ? data.enabled.value : this.enabled,
      sortOrder: data.sortOrder.present ? data.sortOrder.value : this.sortOrder,
    );
  }

  @override
  String toString() {
    return (StringBuffer('ProxifierRule(')
          ..write('id: $id, ')
          ..write('name: $name, ')
          ..write('matchKind: $matchKind, ')
          ..write('pattern: $pattern, ')
          ..write('children: $children, ')
          ..write('protocols: $protocols, ')
          ..write('action: $action, ')
          ..write('targetProfileId: $targetProfileId, ')
          ..write('targetGroup: $targetGroup, ')
          ..write('enabled: $enabled, ')
          ..write('sortOrder: $sortOrder')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    name,
    matchKind,
    pattern,
    children,
    protocols,
    action,
    targetProfileId,
    targetGroup,
    enabled,
    sortOrder,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ProxifierRule &&
          other.id == this.id &&
          other.name == this.name &&
          other.matchKind == this.matchKind &&
          other.pattern == this.pattern &&
          other.children == this.children &&
          other.protocols == this.protocols &&
          other.action == this.action &&
          other.targetProfileId == this.targetProfileId &&
          other.targetGroup == this.targetGroup &&
          other.enabled == this.enabled &&
          other.sortOrder == this.sortOrder);
}

class ProxifierRulesCompanion extends UpdateCompanion<ProxifierRule> {
  final Value<int> id;
  final Value<String> name;
  final Value<String> matchKind;
  final Value<String> pattern;
  final Value<bool> children;
  final Value<String> protocols;
  final Value<String> action;
  final Value<int?> targetProfileId;
  final Value<String?> targetGroup;
  final Value<bool> enabled;
  final Value<int> sortOrder;
  const ProxifierRulesCompanion({
    this.id = const Value.absent(),
    this.name = const Value.absent(),
    this.matchKind = const Value.absent(),
    this.pattern = const Value.absent(),
    this.children = const Value.absent(),
    this.protocols = const Value.absent(),
    this.action = const Value.absent(),
    this.targetProfileId = const Value.absent(),
    this.targetGroup = const Value.absent(),
    this.enabled = const Value.absent(),
    this.sortOrder = const Value.absent(),
  });
  ProxifierRulesCompanion.insert({
    this.id = const Value.absent(),
    this.name = const Value.absent(),
    required String matchKind,
    required String pattern,
    this.children = const Value.absent(),
    this.protocols = const Value.absent(),
    required String action,
    this.targetProfileId = const Value.absent(),
    this.targetGroup = const Value.absent(),
    this.enabled = const Value.absent(),
    this.sortOrder = const Value.absent(),
  }) : matchKind = Value(matchKind),
       pattern = Value(pattern),
       action = Value(action);
  static Insertable<ProxifierRule> custom({
    Expression<int>? id,
    Expression<String>? name,
    Expression<String>? matchKind,
    Expression<String>? pattern,
    Expression<bool>? children,
    Expression<String>? protocols,
    Expression<String>? action,
    Expression<int>? targetProfileId,
    Expression<String>? targetGroup,
    Expression<bool>? enabled,
    Expression<int>? sortOrder,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (name != null) 'name': name,
      if (matchKind != null) 'match_kind': matchKind,
      if (pattern != null) 'pattern': pattern,
      if (children != null) 'children': children,
      if (protocols != null) 'protocols': protocols,
      if (action != null) 'action': action,
      if (targetProfileId != null) 'target_profile_id': targetProfileId,
      if (targetGroup != null) 'target_group': targetGroup,
      if (enabled != null) 'enabled': enabled,
      if (sortOrder != null) 'sort_order': sortOrder,
    });
  }

  ProxifierRulesCompanion copyWith({
    Value<int>? id,
    Value<String>? name,
    Value<String>? matchKind,
    Value<String>? pattern,
    Value<bool>? children,
    Value<String>? protocols,
    Value<String>? action,
    Value<int?>? targetProfileId,
    Value<String?>? targetGroup,
    Value<bool>? enabled,
    Value<int>? sortOrder,
  }) {
    return ProxifierRulesCompanion(
      id: id ?? this.id,
      name: name ?? this.name,
      matchKind: matchKind ?? this.matchKind,
      pattern: pattern ?? this.pattern,
      children: children ?? this.children,
      protocols: protocols ?? this.protocols,
      action: action ?? this.action,
      targetProfileId: targetProfileId ?? this.targetProfileId,
      targetGroup: targetGroup ?? this.targetGroup,
      enabled: enabled ?? this.enabled,
      sortOrder: sortOrder ?? this.sortOrder,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (name.present) {
      map['name'] = Variable<String>(name.value);
    }
    if (matchKind.present) {
      map['match_kind'] = Variable<String>(matchKind.value);
    }
    if (pattern.present) {
      map['pattern'] = Variable<String>(pattern.value);
    }
    if (children.present) {
      map['children'] = Variable<bool>(children.value);
    }
    if (protocols.present) {
      map['protocols'] = Variable<String>(protocols.value);
    }
    if (action.present) {
      map['action'] = Variable<String>(action.value);
    }
    if (targetProfileId.present) {
      map['target_profile_id'] = Variable<int>(targetProfileId.value);
    }
    if (targetGroup.present) {
      map['target_group'] = Variable<String>(targetGroup.value);
    }
    if (enabled.present) {
      map['enabled'] = Variable<bool>(enabled.value);
    }
    if (sortOrder.present) {
      map['sort_order'] = Variable<int>(sortOrder.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('ProxifierRulesCompanion(')
          ..write('id: $id, ')
          ..write('name: $name, ')
          ..write('matchKind: $matchKind, ')
          ..write('pattern: $pattern, ')
          ..write('children: $children, ')
          ..write('protocols: $protocols, ')
          ..write('action: $action, ')
          ..write('targetProfileId: $targetProfileId, ')
          ..write('targetGroup: $targetGroup, ')
          ..write('enabled: $enabled, ')
          ..write('sortOrder: $sortOrder')
          ..write(')'))
        .toString();
  }
}

class $TrafficUsageHoursTable extends TrafficUsageHours
    with TableInfo<$TrafficUsageHoursTable, TrafficUsageHour> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $TrafficUsageHoursTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _dayMeta = const VerificationMeta('day');
  @override
  late final GeneratedColumn<String> day = GeneratedColumn<String>(
    'day',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _hourMeta = const VerificationMeta('hour');
  @override
  late final GeneratedColumn<int> hour = GeneratedColumn<int>(
    'hour',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _uploadMeta = const VerificationMeta('upload');
  @override
  late final GeneratedColumn<int> upload = GeneratedColumn<int>(
    'upload',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _downloadMeta = const VerificationMeta(
    'download',
  );
  @override
  late final GeneratedColumn<int> download = GeneratedColumn<int>(
    'download',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  @override
  List<GeneratedColumn> get $columns => [day, hour, upload, download];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'traffic_usage_hours';
  @override
  VerificationContext validateIntegrity(
    Insertable<TrafficUsageHour> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('day')) {
      context.handle(
        _dayMeta,
        day.isAcceptableOrUnknown(data['day']!, _dayMeta),
      );
    } else if (isInserting) {
      context.missing(_dayMeta);
    }
    if (data.containsKey('hour')) {
      context.handle(
        _hourMeta,
        hour.isAcceptableOrUnknown(data['hour']!, _hourMeta),
      );
    } else if (isInserting) {
      context.missing(_hourMeta);
    }
    if (data.containsKey('upload')) {
      context.handle(
        _uploadMeta,
        upload.isAcceptableOrUnknown(data['upload']!, _uploadMeta),
      );
    }
    if (data.containsKey('download')) {
      context.handle(
        _downloadMeta,
        download.isAcceptableOrUnknown(data['download']!, _downloadMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {day, hour};
  @override
  TrafficUsageHour map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return TrafficUsageHour(
      day: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}day'],
      )!,
      hour: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}hour'],
      )!,
      upload: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}upload'],
      )!,
      download: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}download'],
      )!,
    );
  }

  @override
  $TrafficUsageHoursTable createAlias(String alias) {
    return $TrafficUsageHoursTable(attachedDatabase, alias);
  }
}

class TrafficUsageHour extends DataClass
    implements Insertable<TrafficUsageHour> {
  final String day;
  final int hour;
  final int upload;
  final int download;
  const TrafficUsageHour({
    required this.day,
    required this.hour,
    required this.upload,
    required this.download,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['day'] = Variable<String>(day);
    map['hour'] = Variable<int>(hour);
    map['upload'] = Variable<int>(upload);
    map['download'] = Variable<int>(download);
    return map;
  }

  TrafficUsageHoursCompanion toCompanion(bool nullToAbsent) {
    return TrafficUsageHoursCompanion(
      day: Value(day),
      hour: Value(hour),
      upload: Value(upload),
      download: Value(download),
    );
  }

  factory TrafficUsageHour.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return TrafficUsageHour(
      day: serializer.fromJson<String>(json['day']),
      hour: serializer.fromJson<int>(json['hour']),
      upload: serializer.fromJson<int>(json['upload']),
      download: serializer.fromJson<int>(json['download']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'day': serializer.toJson<String>(day),
      'hour': serializer.toJson<int>(hour),
      'upload': serializer.toJson<int>(upload),
      'download': serializer.toJson<int>(download),
    };
  }

  TrafficUsageHour copyWith({
    String? day,
    int? hour,
    int? upload,
    int? download,
  }) => TrafficUsageHour(
    day: day ?? this.day,
    hour: hour ?? this.hour,
    upload: upload ?? this.upload,
    download: download ?? this.download,
  );
  TrafficUsageHour copyWithCompanion(TrafficUsageHoursCompanion data) {
    return TrafficUsageHour(
      day: data.day.present ? data.day.value : this.day,
      hour: data.hour.present ? data.hour.value : this.hour,
      upload: data.upload.present ? data.upload.value : this.upload,
      download: data.download.present ? data.download.value : this.download,
    );
  }

  @override
  String toString() {
    return (StringBuffer('TrafficUsageHour(')
          ..write('day: $day, ')
          ..write('hour: $hour, ')
          ..write('upload: $upload, ')
          ..write('download: $download')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(day, hour, upload, download);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is TrafficUsageHour &&
          other.day == this.day &&
          other.hour == this.hour &&
          other.upload == this.upload &&
          other.download == this.download);
}

class TrafficUsageHoursCompanion extends UpdateCompanion<TrafficUsageHour> {
  final Value<String> day;
  final Value<int> hour;
  final Value<int> upload;
  final Value<int> download;
  final Value<int> rowid;
  const TrafficUsageHoursCompanion({
    this.day = const Value.absent(),
    this.hour = const Value.absent(),
    this.upload = const Value.absent(),
    this.download = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  TrafficUsageHoursCompanion.insert({
    required String day,
    required int hour,
    this.upload = const Value.absent(),
    this.download = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : day = Value(day),
       hour = Value(hour);
  static Insertable<TrafficUsageHour> custom({
    Expression<String>? day,
    Expression<int>? hour,
    Expression<int>? upload,
    Expression<int>? download,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (day != null) 'day': day,
      if (hour != null) 'hour': hour,
      if (upload != null) 'upload': upload,
      if (download != null) 'download': download,
      if (rowid != null) 'rowid': rowid,
    });
  }

  TrafficUsageHoursCompanion copyWith({
    Value<String>? day,
    Value<int>? hour,
    Value<int>? upload,
    Value<int>? download,
    Value<int>? rowid,
  }) {
    return TrafficUsageHoursCompanion(
      day: day ?? this.day,
      hour: hour ?? this.hour,
      upload: upload ?? this.upload,
      download: download ?? this.download,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (day.present) {
      map['day'] = Variable<String>(day.value);
    }
    if (hour.present) {
      map['hour'] = Variable<int>(hour.value);
    }
    if (upload.present) {
      map['upload'] = Variable<int>(upload.value);
    }
    if (download.present) {
      map['download'] = Variable<int>(download.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('TrafficUsageHoursCompanion(')
          ..write('day: $day, ')
          ..write('hour: $hour, ')
          ..write('upload: $upload, ')
          ..write('download: $download, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $TrafficUsageStateTable extends TrafficUsageState
    with TableInfo<$TrafficUsageStateTable, TrafficUsageStateData> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $TrafficUsageStateTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(1),
  );
  static const VerificationMeta _uploadMeta = const VerificationMeta('upload');
  @override
  late final GeneratedColumn<int> upload = GeneratedColumn<int>(
    'upload',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _downloadMeta = const VerificationMeta(
    'download',
  );
  @override
  late final GeneratedColumn<int> download = GeneratedColumn<int>(
    'download',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [id, upload, download];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'traffic_usage_state';
  @override
  VerificationContext validateIntegrity(
    Insertable<TrafficUsageStateData> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('upload')) {
      context.handle(
        _uploadMeta,
        upload.isAcceptableOrUnknown(data['upload']!, _uploadMeta),
      );
    } else if (isInserting) {
      context.missing(_uploadMeta);
    }
    if (data.containsKey('download')) {
      context.handle(
        _downloadMeta,
        download.isAcceptableOrUnknown(data['download']!, _downloadMeta),
      );
    } else if (isInserting) {
      context.missing(_downloadMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  TrafficUsageStateData map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return TrafficUsageStateData(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      upload: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}upload'],
      )!,
      download: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}download'],
      )!,
    );
  }

  @override
  $TrafficUsageStateTable createAlias(String alias) {
    return $TrafficUsageStateTable(attachedDatabase, alias);
  }
}

class TrafficUsageStateData extends DataClass
    implements Insertable<TrafficUsageStateData> {
  final int id;
  final int upload;
  final int download;
  const TrafficUsageStateData({
    required this.id,
    required this.upload,
    required this.download,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['upload'] = Variable<int>(upload);
    map['download'] = Variable<int>(download);
    return map;
  }

  TrafficUsageStateCompanion toCompanion(bool nullToAbsent) {
    return TrafficUsageStateCompanion(
      id: Value(id),
      upload: Value(upload),
      download: Value(download),
    );
  }

  factory TrafficUsageStateData.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return TrafficUsageStateData(
      id: serializer.fromJson<int>(json['id']),
      upload: serializer.fromJson<int>(json['upload']),
      download: serializer.fromJson<int>(json['download']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'upload': serializer.toJson<int>(upload),
      'download': serializer.toJson<int>(download),
    };
  }

  TrafficUsageStateData copyWith({int? id, int? upload, int? download}) =>
      TrafficUsageStateData(
        id: id ?? this.id,
        upload: upload ?? this.upload,
        download: download ?? this.download,
      );
  TrafficUsageStateData copyWithCompanion(TrafficUsageStateCompanion data) {
    return TrafficUsageStateData(
      id: data.id.present ? data.id.value : this.id,
      upload: data.upload.present ? data.upload.value : this.upload,
      download: data.download.present ? data.download.value : this.download,
    );
  }

  @override
  String toString() {
    return (StringBuffer('TrafficUsageStateData(')
          ..write('id: $id, ')
          ..write('upload: $upload, ')
          ..write('download: $download')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(id, upload, download);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is TrafficUsageStateData &&
          other.id == this.id &&
          other.upload == this.upload &&
          other.download == this.download);
}

class TrafficUsageStateCompanion
    extends UpdateCompanion<TrafficUsageStateData> {
  final Value<int> id;
  final Value<int> upload;
  final Value<int> download;
  const TrafficUsageStateCompanion({
    this.id = const Value.absent(),
    this.upload = const Value.absent(),
    this.download = const Value.absent(),
  });
  TrafficUsageStateCompanion.insert({
    this.id = const Value.absent(),
    required int upload,
    required int download,
  }) : upload = Value(upload),
       download = Value(download);
  static Insertable<TrafficUsageStateData> custom({
    Expression<int>? id,
    Expression<int>? upload,
    Expression<int>? download,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (upload != null) 'upload': upload,
      if (download != null) 'download': download,
    });
  }

  TrafficUsageStateCompanion copyWith({
    Value<int>? id,
    Value<int>? upload,
    Value<int>? download,
  }) {
    return TrafficUsageStateCompanion(
      id: id ?? this.id,
      upload: upload ?? this.upload,
      download: download ?? this.download,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (upload.present) {
      map['upload'] = Variable<int>(upload.value);
    }
    if (download.present) {
      map['download'] = Variable<int>(download.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('TrafficUsageStateCompanion(')
          ..write('id: $id, ')
          ..write('upload: $upload, ')
          ..write('download: $download')
          ..write(')'))
        .toString();
  }
}

abstract class _$AppDb extends GeneratedDatabase {
  _$AppDb(QueryExecutor e) : super(e);
  $AppDbManager get managers => $AppDbManager(this);
  late final $ProfilesTable profiles = $ProfilesTable(this);
  late final $NodesTable nodes = $NodesTable(this);
  late final $GroupsTable groups = $GroupsTable(this);
  late final $GroupAdditionsTable groupAdditions = $GroupAdditionsTable(this);
  late final $SelectionsTable selections = $SelectionsTable(this);
  late final $RulesTable rules = $RulesTable(this);
  late final $ProvidersTable providers = $ProvidersTable(this);
  late final $OverridesTable overrides = $OverridesTable(this);
  late final $BorrowGroupMapTable borrowGroupMap = $BorrowGroupMapTable(this);
  late final $AppliedConfigsTable appliedConfigs = $AppliedConfigsTable(this);
  late final $LibraryPicksTable libraryPicks = $LibraryPicksTable(this);
  late final $ProxifierRulesTable proxifierRules = $ProxifierRulesTable(this);
  late final $TrafficUsageHoursTable trafficUsageHours =
      $TrafficUsageHoursTable(this);
  late final $TrafficUsageStateTable trafficUsageState =
      $TrafficUsageStateTable(this);
  @override
  Iterable<TableInfo<Table, Object?>> get allTables =>
      allSchemaEntities.whereType<TableInfo<Table, Object?>>();
  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => [
    profiles,
    nodes,
    groups,
    groupAdditions,
    selections,
    rules,
    providers,
    overrides,
    borrowGroupMap,
    appliedConfigs,
    libraryPicks,
    proxifierRules,
    trafficUsageHours,
    trafficUsageState,
  ];
  @override
  StreamQueryUpdateRules get streamUpdateRules => const StreamQueryUpdateRules([
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'profiles',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('nodes', kind: UpdateKind.delete)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'profiles',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('groups', kind: UpdateKind.delete)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'profiles',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('group_additions', kind: UpdateKind.delete)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'profiles',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('selections', kind: UpdateKind.delete)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'profiles',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('rules', kind: UpdateKind.delete)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'profiles',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('providers', kind: UpdateKind.delete)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'profiles',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('overrides', kind: UpdateKind.delete)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'profiles',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('borrow_group_map', kind: UpdateKind.delete)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'profiles',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('borrow_group_map', kind: UpdateKind.delete)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'profiles',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('applied_configs', kind: UpdateKind.delete)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'nodes',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('library_picks', kind: UpdateKind.delete)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'profiles',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('proxifier_rules', kind: UpdateKind.update)],
    ),
  ]);
}

typedef $$ProfilesTableCreateCompanionBuilder = ProfilesCompanion Function({
  Value<int> id,
  required String kind,
  required String name,
  Value<String?> url,
  Value<String?> userAgent,
  Value<int?> updateIntervalMin,
  Value<bool> autoUpdate,
  Value<bool> useProxyUpdate,
  Value<int?> lastUpdatedAt,
  Value<String?> lastError,
  Value<String?> sourceFormat,
  Value<String?> rawRelPath,
  Value<String> baseExtraJson,
  Value<int?> infoUpload,
  Value<int?> infoDownload,
  Value<int?> infoTotal,
  Value<int?> infoExpire,
  Value<String?> webPageUrl,
  Value<String?> ruleSource,
  Value<String?> primaryGroup,
  Value<int> sortOrder,
  Value<bool> isActive,
  Value<int?> soloNode,
});
typedef $$ProfilesTableUpdateCompanionBuilder = ProfilesCompanion Function({
  Value<int> id,
  Value<String> kind,
  Value<String> name,
  Value<String?> url,
  Value<String?> userAgent,
  Value<int?> updateIntervalMin,
  Value<bool> autoUpdate,
  Value<bool> useProxyUpdate,
  Value<int?> lastUpdatedAt,
  Value<String?> lastError,
  Value<String?> sourceFormat,
  Value<String?> rawRelPath,
  Value<String> baseExtraJson,
  Value<int?> infoUpload,
  Value<int?> infoDownload,
  Value<int?> infoTotal,
  Value<int?> infoExpire,
  Value<String?> webPageUrl,
  Value<String?> ruleSource,
  Value<String?> primaryGroup,
  Value<int> sortOrder,
  Value<bool> isActive,
  Value<int?> soloNode,
});

final class $$ProfilesTableReferences
    extends BaseReferences<_$AppDb, $ProfilesTable, Profile> {
  $$ProfilesTableReferences(super.$_db, super.$_table, super.$_typedResult);

  static MultiTypedResultKey<$NodesTable, List<Node>> _nodesRefsTable(
    _$AppDb db,
  ) => MultiTypedResultKey.fromTable(
    db.nodes,
    aliasName: 'profiles__id__nodes__owner_profile',
  );

  $$NodesTableProcessedTableManager get nodesRefs {
    final manager = $$NodesTableTableManager(
      $_db,
      $_db.nodes,
    ).filter((f) => f.ownerProfile.id.sqlEquals($_itemColumn<int>('id')!));

    final cache = $_typedResult.readTableOrNull(_nodesRefsTable($_db));
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }

  static MultiTypedResultKey<$GroupsTable, List<GroupRow>> _groupsRefsTable(
    _$AppDb db,
  ) => MultiTypedResultKey.fromTable(
    db.groups,
    aliasName: 'profiles__id__groups__profile_id',
  );

  $$GroupsTableProcessedTableManager get groupsRefs {
    final manager = $$GroupsTableTableManager(
      $_db,
      $_db.groups,
    ).filter((f) => f.profileId.id.sqlEquals($_itemColumn<int>('id')!));

    final cache = $_typedResult.readTableOrNull(_groupsRefsTable($_db));
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }

  static MultiTypedResultKey<$GroupAdditionsTable, List<GroupAddition>>
  _groupAdditionsRefsTable(_$AppDb db) => MultiTypedResultKey.fromTable(
    db.groupAdditions,
    aliasName: 'profiles__id__group_additions__profile_id',
  );

  $$GroupAdditionsTableProcessedTableManager get groupAdditionsRefs {
    final manager = $$GroupAdditionsTableTableManager(
      $_db,
      $_db.groupAdditions,
    ).filter((f) => f.profileId.id.sqlEquals($_itemColumn<int>('id')!));

    final cache = $_typedResult.readTableOrNull(_groupAdditionsRefsTable($_db));
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }

  static MultiTypedResultKey<$SelectionsTable, List<Selection>>
  _selectionsRefsTable(_$AppDb db) => MultiTypedResultKey.fromTable(
    db.selections,
    aliasName: 'profiles__id__selections__profile_id',
  );

  $$SelectionsTableProcessedTableManager get selectionsRefs {
    final manager = $$SelectionsTableTableManager(
      $_db,
      $_db.selections,
    ).filter((f) => f.profileId.id.sqlEquals($_itemColumn<int>('id')!));

    final cache = $_typedResult.readTableOrNull(_selectionsRefsTable($_db));
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }

  static MultiTypedResultKey<$RulesTable, List<Rule>> _rulesRefsTable(
    _$AppDb db,
  ) => MultiTypedResultKey.fromTable(
    db.rules,
    aliasName: 'profiles__id__rules__profile_id',
  );

  $$RulesTableProcessedTableManager get rulesRefs {
    final manager = $$RulesTableTableManager(
      $_db,
      $_db.rules,
    ).filter((f) => f.profileId.id.sqlEquals($_itemColumn<int>('id')!));

    final cache = $_typedResult.readTableOrNull(_rulesRefsTable($_db));
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }

  static MultiTypedResultKey<$ProvidersTable, List<Provider>>
  _providersRefsTable(_$AppDb db) => MultiTypedResultKey.fromTable(
    db.providers,
    aliasName: 'profiles__id__providers__profile_id',
  );

  $$ProvidersTableProcessedTableManager get providersRefs {
    final manager = $$ProvidersTableTableManager(
      $_db,
      $_db.providers,
    ).filter((f) => f.profileId.id.sqlEquals($_itemColumn<int>('id')!));

    final cache = $_typedResult.readTableOrNull(_providersRefsTable($_db));
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }

  static MultiTypedResultKey<$OverridesTable, List<Override>>
  _overridesRefsTable(_$AppDb db) => MultiTypedResultKey.fromTable(
    db.overrides,
    aliasName: 'profiles__id__overrides__profile_id',
  );

  $$OverridesTableProcessedTableManager get overridesRefs {
    final manager = $$OverridesTableTableManager(
      $_db,
      $_db.overrides,
    ).filter((f) => f.profileId.id.sqlEquals($_itemColumn<int>('id')!));

    final cache = $_typedResult.readTableOrNull(_overridesRefsTable($_db));
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }

  static MultiTypedResultKey<$BorrowGroupMapTable, List<BorrowGroupMapData>>
  _borrowerMapsTable(_$AppDb db) => MultiTypedResultKey.fromTable(
    db.borrowGroupMap,
    aliasName: 'profiles__id__borrow_group_map__profile_id',
  );

  $$BorrowGroupMapTableProcessedTableManager get borrowerMaps {
    final manager = $$BorrowGroupMapTableTableManager(
      $_db,
      $_db.borrowGroupMap,
    ).filter((f) => f.profileId.id.sqlEquals($_itemColumn<int>('id')!));

    final cache = $_typedResult.readTableOrNull(_borrowerMapsTable($_db));
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }

  static MultiTypedResultKey<$BorrowGroupMapTable, List<BorrowGroupMapData>>
  _lenderMapsTable(_$AppDb db) => MultiTypedResultKey.fromTable(
    db.borrowGroupMap,
    aliasName: 'profiles__id__borrow_group_map__source_profile_id',
  );

  $$BorrowGroupMapTableProcessedTableManager get lenderMaps {
    final manager = $$BorrowGroupMapTableTableManager(
      $_db,
      $_db.borrowGroupMap,
    ).filter((f) => f.sourceProfileId.id.sqlEquals($_itemColumn<int>('id')!));

    final cache = $_typedResult.readTableOrNull(_lenderMapsTable($_db));
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }

  static MultiTypedResultKey<$AppliedConfigsTable, List<AppliedConfig>>
  _appliedConfigsRefsTable(_$AppDb db) => MultiTypedResultKey.fromTable(
    db.appliedConfigs,
    aliasName: 'profiles__id__applied_configs__profile_id',
  );

  $$AppliedConfigsTableProcessedTableManager get appliedConfigsRefs {
    final manager = $$AppliedConfigsTableTableManager(
      $_db,
      $_db.appliedConfigs,
    ).filter((f) => f.profileId.id.sqlEquals($_itemColumn<int>('id')!));

    final cache = $_typedResult.readTableOrNull(_appliedConfigsRefsTable($_db));
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }

  static MultiTypedResultKey<$ProxifierRulesTable, List<ProxifierRule>>
  _proxifierRulesRefsTable(_$AppDb db) => MultiTypedResultKey.fromTable(
    db.proxifierRules,
    aliasName: 'profiles__id__proxifier_rules__target_profile_id',
  );

  $$ProxifierRulesTableProcessedTableManager get proxifierRulesRefs {
    final manager = $$ProxifierRulesTableTableManager(
      $_db,
      $_db.proxifierRules,
    ).filter((f) => f.targetProfileId.id.sqlEquals($_itemColumn<int>('id')!));

    final cache = $_typedResult.readTableOrNull(_proxifierRulesRefsTable($_db));
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }
}

class $$ProfilesTableFilterComposer extends Composer<_$AppDb, $ProfilesTable> {
  $$ProfilesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get kind => $composableBuilder(
    column: $table.kind,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get url => $composableBuilder(
    column: $table.url,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get userAgent => $composableBuilder(
    column: $table.userAgent,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get updateIntervalMin => $composableBuilder(
    column: $table.updateIntervalMin,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get autoUpdate => $composableBuilder(
    column: $table.autoUpdate,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get useProxyUpdate => $composableBuilder(
    column: $table.useProxyUpdate,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get lastUpdatedAt => $composableBuilder(
    column: $table.lastUpdatedAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get lastError => $composableBuilder(
    column: $table.lastError,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get sourceFormat => $composableBuilder(
    column: $table.sourceFormat,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get rawRelPath => $composableBuilder(
    column: $table.rawRelPath,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get baseExtraJson => $composableBuilder(
    column: $table.baseExtraJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get infoUpload => $composableBuilder(
    column: $table.infoUpload,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get infoDownload => $composableBuilder(
    column: $table.infoDownload,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get infoTotal => $composableBuilder(
    column: $table.infoTotal,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get infoExpire => $composableBuilder(
    column: $table.infoExpire,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get webPageUrl => $composableBuilder(
    column: $table.webPageUrl,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get ruleSource => $composableBuilder(
    column: $table.ruleSource,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get primaryGroup => $composableBuilder(
    column: $table.primaryGroup,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get sortOrder => $composableBuilder(
    column: $table.sortOrder,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get isActive => $composableBuilder(
    column: $table.isActive,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get soloNode => $composableBuilder(
    column: $table.soloNode,
    builder: (column) => ColumnFilters(column),
  );

  Expression<bool> nodesRefs(
    Expression<bool> Function($$NodesTableFilterComposer f) f,
  ) {
    final $$NodesTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.nodes,
      getReferencedColumn: (t) => t.ownerProfile,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$NodesTableFilterComposer(
            $db: $db,
            $table: $db.nodes,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<bool> groupsRefs(
    Expression<bool> Function($$GroupsTableFilterComposer f) f,
  ) {
    final $$GroupsTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.groups,
      getReferencedColumn: (t) => t.profileId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$GroupsTableFilterComposer(
            $db: $db,
            $table: $db.groups,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<bool> groupAdditionsRefs(
    Expression<bool> Function($$GroupAdditionsTableFilterComposer f) f,
  ) {
    final $$GroupAdditionsTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.groupAdditions,
      getReferencedColumn: (t) => t.profileId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$GroupAdditionsTableFilterComposer(
            $db: $db,
            $table: $db.groupAdditions,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<bool> selectionsRefs(
    Expression<bool> Function($$SelectionsTableFilterComposer f) f,
  ) {
    final $$SelectionsTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.selections,
      getReferencedColumn: (t) => t.profileId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$SelectionsTableFilterComposer(
            $db: $db,
            $table: $db.selections,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<bool> rulesRefs(
    Expression<bool> Function($$RulesTableFilterComposer f) f,
  ) {
    final $$RulesTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.rules,
      getReferencedColumn: (t) => t.profileId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$RulesTableFilterComposer(
            $db: $db,
            $table: $db.rules,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<bool> providersRefs(
    Expression<bool> Function($$ProvidersTableFilterComposer f) f,
  ) {
    final $$ProvidersTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.providers,
      getReferencedColumn: (t) => t.profileId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProvidersTableFilterComposer(
            $db: $db,
            $table: $db.providers,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<bool> overridesRefs(
    Expression<bool> Function($$OverridesTableFilterComposer f) f,
  ) {
    final $$OverridesTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.overrides,
      getReferencedColumn: (t) => t.profileId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$OverridesTableFilterComposer(
            $db: $db,
            $table: $db.overrides,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<bool> borrowerMaps(
    Expression<bool> Function($$BorrowGroupMapTableFilterComposer f) f,
  ) {
    final $$BorrowGroupMapTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.borrowGroupMap,
      getReferencedColumn: (t) => t.profileId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$BorrowGroupMapTableFilterComposer(
            $db: $db,
            $table: $db.borrowGroupMap,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<bool> lenderMaps(
    Expression<bool> Function($$BorrowGroupMapTableFilterComposer f) f,
  ) {
    final $$BorrowGroupMapTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.borrowGroupMap,
      getReferencedColumn: (t) => t.sourceProfileId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$BorrowGroupMapTableFilterComposer(
            $db: $db,
            $table: $db.borrowGroupMap,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<bool> appliedConfigsRefs(
    Expression<bool> Function($$AppliedConfigsTableFilterComposer f) f,
  ) {
    final $$AppliedConfigsTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.appliedConfigs,
      getReferencedColumn: (t) => t.profileId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$AppliedConfigsTableFilterComposer(
            $db: $db,
            $table: $db.appliedConfigs,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<bool> proxifierRulesRefs(
    Expression<bool> Function($$ProxifierRulesTableFilterComposer f) f,
  ) {
    final $$ProxifierRulesTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.proxifierRules,
      getReferencedColumn: (t) => t.targetProfileId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProxifierRulesTableFilterComposer(
            $db: $db,
            $table: $db.proxifierRules,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }
}

class $$ProfilesTableOrderingComposer
    extends Composer<_$AppDb, $ProfilesTable> {
  $$ProfilesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get kind => $composableBuilder(
    column: $table.kind,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get url => $composableBuilder(
    column: $table.url,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get userAgent => $composableBuilder(
    column: $table.userAgent,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get updateIntervalMin => $composableBuilder(
    column: $table.updateIntervalMin,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get autoUpdate => $composableBuilder(
    column: $table.autoUpdate,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get useProxyUpdate => $composableBuilder(
    column: $table.useProxyUpdate,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get lastUpdatedAt => $composableBuilder(
    column: $table.lastUpdatedAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get lastError => $composableBuilder(
    column: $table.lastError,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get sourceFormat => $composableBuilder(
    column: $table.sourceFormat,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get rawRelPath => $composableBuilder(
    column: $table.rawRelPath,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get baseExtraJson => $composableBuilder(
    column: $table.baseExtraJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get infoUpload => $composableBuilder(
    column: $table.infoUpload,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get infoDownload => $composableBuilder(
    column: $table.infoDownload,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get infoTotal => $composableBuilder(
    column: $table.infoTotal,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get infoExpire => $composableBuilder(
    column: $table.infoExpire,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get webPageUrl => $composableBuilder(
    column: $table.webPageUrl,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get ruleSource => $composableBuilder(
    column: $table.ruleSource,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get primaryGroup => $composableBuilder(
    column: $table.primaryGroup,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get sortOrder => $composableBuilder(
    column: $table.sortOrder,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get isActive => $composableBuilder(
    column: $table.isActive,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get soloNode => $composableBuilder(
    column: $table.soloNode,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$ProfilesTableAnnotationComposer
    extends Composer<_$AppDb, $ProfilesTable> {
  $$ProfilesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get kind =>
      $composableBuilder(column: $table.kind, builder: (column) => column);

  GeneratedColumn<String> get name =>
      $composableBuilder(column: $table.name, builder: (column) => column);

  GeneratedColumn<String> get url =>
      $composableBuilder(column: $table.url, builder: (column) => column);

  GeneratedColumn<String> get userAgent =>
      $composableBuilder(column: $table.userAgent, builder: (column) => column);

  GeneratedColumn<int> get updateIntervalMin => $composableBuilder(
    column: $table.updateIntervalMin,
    builder: (column) => column,
  );

  GeneratedColumn<bool> get autoUpdate => $composableBuilder(
    column: $table.autoUpdate,
    builder: (column) => column,
  );

  GeneratedColumn<bool> get useProxyUpdate => $composableBuilder(
    column: $table.useProxyUpdate,
    builder: (column) => column,
  );

  GeneratedColumn<int> get lastUpdatedAt => $composableBuilder(
    column: $table.lastUpdatedAt,
    builder: (column) => column,
  );

  GeneratedColumn<String> get lastError =>
      $composableBuilder(column: $table.lastError, builder: (column) => column);

  GeneratedColumn<String> get sourceFormat => $composableBuilder(
    column: $table.sourceFormat,
    builder: (column) => column,
  );

  GeneratedColumn<String> get rawRelPath => $composableBuilder(
    column: $table.rawRelPath,
    builder: (column) => column,
  );

  GeneratedColumn<String> get baseExtraJson => $composableBuilder(
    column: $table.baseExtraJson,
    builder: (column) => column,
  );

  GeneratedColumn<int> get infoUpload => $composableBuilder(
    column: $table.infoUpload,
    builder: (column) => column,
  );

  GeneratedColumn<int> get infoDownload => $composableBuilder(
    column: $table.infoDownload,
    builder: (column) => column,
  );

  GeneratedColumn<int> get infoTotal =>
      $composableBuilder(column: $table.infoTotal, builder: (column) => column);

  GeneratedColumn<int> get infoExpire => $composableBuilder(
    column: $table.infoExpire,
    builder: (column) => column,
  );

  GeneratedColumn<String> get webPageUrl => $composableBuilder(
    column: $table.webPageUrl,
    builder: (column) => column,
  );

  GeneratedColumn<String> get ruleSource => $composableBuilder(
    column: $table.ruleSource,
    builder: (column) => column,
  );

  GeneratedColumn<String> get primaryGroup => $composableBuilder(
    column: $table.primaryGroup,
    builder: (column) => column,
  );

  GeneratedColumn<int> get sortOrder =>
      $composableBuilder(column: $table.sortOrder, builder: (column) => column);

  GeneratedColumn<bool> get isActive =>
      $composableBuilder(column: $table.isActive, builder: (column) => column);

  GeneratedColumn<int> get soloNode =>
      $composableBuilder(column: $table.soloNode, builder: (column) => column);

  Expression<T> nodesRefs<T extends Object>(
    Expression<T> Function($$NodesTableAnnotationComposer a) f,
  ) {
    final $$NodesTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.nodes,
      getReferencedColumn: (t) => t.ownerProfile,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$NodesTableAnnotationComposer(
            $db: $db,
            $table: $db.nodes,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<T> groupsRefs<T extends Object>(
    Expression<T> Function($$GroupsTableAnnotationComposer a) f,
  ) {
    final $$GroupsTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.groups,
      getReferencedColumn: (t) => t.profileId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$GroupsTableAnnotationComposer(
            $db: $db,
            $table: $db.groups,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<T> groupAdditionsRefs<T extends Object>(
    Expression<T> Function($$GroupAdditionsTableAnnotationComposer a) f,
  ) {
    final $$GroupAdditionsTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.groupAdditions,
      getReferencedColumn: (t) => t.profileId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$GroupAdditionsTableAnnotationComposer(
            $db: $db,
            $table: $db.groupAdditions,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<T> selectionsRefs<T extends Object>(
    Expression<T> Function($$SelectionsTableAnnotationComposer a) f,
  ) {
    final $$SelectionsTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.selections,
      getReferencedColumn: (t) => t.profileId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$SelectionsTableAnnotationComposer(
            $db: $db,
            $table: $db.selections,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<T> rulesRefs<T extends Object>(
    Expression<T> Function($$RulesTableAnnotationComposer a) f,
  ) {
    final $$RulesTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.rules,
      getReferencedColumn: (t) => t.profileId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$RulesTableAnnotationComposer(
            $db: $db,
            $table: $db.rules,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<T> providersRefs<T extends Object>(
    Expression<T> Function($$ProvidersTableAnnotationComposer a) f,
  ) {
    final $$ProvidersTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.providers,
      getReferencedColumn: (t) => t.profileId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProvidersTableAnnotationComposer(
            $db: $db,
            $table: $db.providers,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<T> overridesRefs<T extends Object>(
    Expression<T> Function($$OverridesTableAnnotationComposer a) f,
  ) {
    final $$OverridesTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.overrides,
      getReferencedColumn: (t) => t.profileId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$OverridesTableAnnotationComposer(
            $db: $db,
            $table: $db.overrides,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<T> borrowerMaps<T extends Object>(
    Expression<T> Function($$BorrowGroupMapTableAnnotationComposer a) f,
  ) {
    final $$BorrowGroupMapTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.borrowGroupMap,
      getReferencedColumn: (t) => t.profileId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$BorrowGroupMapTableAnnotationComposer(
            $db: $db,
            $table: $db.borrowGroupMap,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<T> lenderMaps<T extends Object>(
    Expression<T> Function($$BorrowGroupMapTableAnnotationComposer a) f,
  ) {
    final $$BorrowGroupMapTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.borrowGroupMap,
      getReferencedColumn: (t) => t.sourceProfileId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$BorrowGroupMapTableAnnotationComposer(
            $db: $db,
            $table: $db.borrowGroupMap,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<T> appliedConfigsRefs<T extends Object>(
    Expression<T> Function($$AppliedConfigsTableAnnotationComposer a) f,
  ) {
    final $$AppliedConfigsTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.appliedConfigs,
      getReferencedColumn: (t) => t.profileId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$AppliedConfigsTableAnnotationComposer(
            $db: $db,
            $table: $db.appliedConfigs,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<T> proxifierRulesRefs<T extends Object>(
    Expression<T> Function($$ProxifierRulesTableAnnotationComposer a) f,
  ) {
    final $$ProxifierRulesTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.proxifierRules,
      getReferencedColumn: (t) => t.targetProfileId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProxifierRulesTableAnnotationComposer(
            $db: $db,
            $table: $db.proxifierRules,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }
}

class $$ProfilesTableTableManager
    extends
        RootTableManager<
          _$AppDb,
          $ProfilesTable,
          Profile,
          $$ProfilesTableFilterComposer,
          $$ProfilesTableOrderingComposer,
          $$ProfilesTableAnnotationComposer,
          $$ProfilesTableCreateCompanionBuilder,
          $$ProfilesTableUpdateCompanionBuilder,
          (Profile, $$ProfilesTableReferences),
          Profile,
          PrefetchHooks Function({
            bool nodesRefs,
            bool groupsRefs,
            bool groupAdditionsRefs,
            bool selectionsRefs,
            bool rulesRefs,
            bool providersRefs,
            bool overridesRefs,
            bool borrowerMaps,
            bool lenderMaps,
            bool appliedConfigsRefs,
            bool proxifierRulesRefs,
          })
        > {
  $$ProfilesTableTableManager(_$AppDb db, $ProfilesTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$ProfilesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$ProfilesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$ProfilesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<String> kind = const Value.absent(),
                Value<String> name = const Value.absent(),
                Value<String?> url = const Value.absent(),
                Value<String?> userAgent = const Value.absent(),
                Value<int?> updateIntervalMin = const Value.absent(),
                Value<bool> autoUpdate = const Value.absent(),
                Value<bool> useProxyUpdate = const Value.absent(),
                Value<int?> lastUpdatedAt = const Value.absent(),
                Value<String?> lastError = const Value.absent(),
                Value<String?> sourceFormat = const Value.absent(),
                Value<String?> rawRelPath = const Value.absent(),
                Value<String> baseExtraJson = const Value.absent(),
                Value<int?> infoUpload = const Value.absent(),
                Value<int?> infoDownload = const Value.absent(),
                Value<int?> infoTotal = const Value.absent(),
                Value<int?> infoExpire = const Value.absent(),
                Value<String?> webPageUrl = const Value.absent(),
                Value<String?> ruleSource = const Value.absent(),
                Value<String?> primaryGroup = const Value.absent(),
                Value<int> sortOrder = const Value.absent(),
                Value<bool> isActive = const Value.absent(),
                Value<int?> soloNode = const Value.absent(),
              }) => ProfilesCompanion(
                id: id,
                kind: kind,
                name: name,
                url: url,
                userAgent: userAgent,
                updateIntervalMin: updateIntervalMin,
                autoUpdate: autoUpdate,
                useProxyUpdate: useProxyUpdate,
                lastUpdatedAt: lastUpdatedAt,
                lastError: lastError,
                sourceFormat: sourceFormat,
                rawRelPath: rawRelPath,
                baseExtraJson: baseExtraJson,
                infoUpload: infoUpload,
                infoDownload: infoDownload,
                infoTotal: infoTotal,
                infoExpire: infoExpire,
                webPageUrl: webPageUrl,
                ruleSource: ruleSource,
                primaryGroup: primaryGroup,
                sortOrder: sortOrder,
                isActive: isActive,
                soloNode: soloNode,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required String kind,
                required String name,
                Value<String?> url = const Value.absent(),
                Value<String?> userAgent = const Value.absent(),
                Value<int?> updateIntervalMin = const Value.absent(),
                Value<bool> autoUpdate = const Value.absent(),
                Value<bool> useProxyUpdate = const Value.absent(),
                Value<int?> lastUpdatedAt = const Value.absent(),
                Value<String?> lastError = const Value.absent(),
                Value<String?> sourceFormat = const Value.absent(),
                Value<String?> rawRelPath = const Value.absent(),
                Value<String> baseExtraJson = const Value.absent(),
                Value<int?> infoUpload = const Value.absent(),
                Value<int?> infoDownload = const Value.absent(),
                Value<int?> infoTotal = const Value.absent(),
                Value<int?> infoExpire = const Value.absent(),
                Value<String?> webPageUrl = const Value.absent(),
                Value<String?> ruleSource = const Value.absent(),
                Value<String?> primaryGroup = const Value.absent(),
                Value<int> sortOrder = const Value.absent(),
                Value<bool> isActive = const Value.absent(),
                Value<int?> soloNode = const Value.absent(),
              }) => ProfilesCompanion.insert(
                id: id,
                kind: kind,
                name: name,
                url: url,
                userAgent: userAgent,
                updateIntervalMin: updateIntervalMin,
                autoUpdate: autoUpdate,
                useProxyUpdate: useProxyUpdate,
                lastUpdatedAt: lastUpdatedAt,
                lastError: lastError,
                sourceFormat: sourceFormat,
                rawRelPath: rawRelPath,
                baseExtraJson: baseExtraJson,
                infoUpload: infoUpload,
                infoDownload: infoDownload,
                infoTotal: infoTotal,
                infoExpire: infoExpire,
                webPageUrl: webPageUrl,
                ruleSource: ruleSource,
                primaryGroup: primaryGroup,
                sortOrder: sortOrder,
                isActive: isActive,
                soloNode: soloNode,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$ProfilesTable, Profile>(table),
                  $$ProfilesTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback:
              ({
                nodesRefs = false,
                groupsRefs = false,
                groupAdditionsRefs = false,
                selectionsRefs = false,
                rulesRefs = false,
                providersRefs = false,
                overridesRefs = false,
                borrowerMaps = false,
                lenderMaps = false,
                appliedConfigsRefs = false,
                proxifierRulesRefs = false,
              }) {
                return PrefetchHooks(
                  db: db,
                  explicitlyWatchedTables: [
                    if (nodesRefs) db.nodes,
                    if (groupsRefs) db.groups,
                    if (groupAdditionsRefs) db.groupAdditions,
                    if (selectionsRefs) db.selections,
                    if (rulesRefs) db.rules,
                    if (providersRefs) db.providers,
                    if (overridesRefs) db.overrides,
                    if (borrowerMaps) db.borrowGroupMap,
                    if (lenderMaps) db.borrowGroupMap,
                    if (appliedConfigsRefs) db.appliedConfigs,
                    if (proxifierRulesRefs) db.proxifierRules,
                  ],
                  addJoins: null,
                  getPrefetchedDataCallback: (items) async {
                    return [
                      if (nodesRefs)
                        await $_getPrefetchedDataByColumns<
                          Profile,
                          $ProfilesTable,
                          Node,
                          $NodesTable
                        >(
                          currentTable: table,
                          referencedTable: $$ProfilesTableReferences
                              ._nodesRefsTable(db),
                          managerFromTypedResult: (p0) =>
                              $$ProfilesTableReferences(
                                db,
                                table,
                                p0,
                              ).nodesRefs,
                          currentColumn: 'id',
                          referencedColumn: 'owner_profile',
                          typedResults: items,
                        ),
                      if (groupsRefs)
                        await $_getPrefetchedDataByColumns<
                          Profile,
                          $ProfilesTable,
                          GroupRow,
                          $GroupsTable
                        >(
                          currentTable: table,
                          referencedTable: $$ProfilesTableReferences
                              ._groupsRefsTable(db),
                          managerFromTypedResult: (p0) =>
                              $$ProfilesTableReferences(
                                db,
                                table,
                                p0,
                              ).groupsRefs,
                          currentColumn: 'id',
                          referencedColumn: 'profile_id',
                          typedResults: items,
                        ),
                      if (groupAdditionsRefs)
                        await $_getPrefetchedDataByColumns<
                          Profile,
                          $ProfilesTable,
                          GroupAddition,
                          $GroupAdditionsTable
                        >(
                          currentTable: table,
                          referencedTable: $$ProfilesTableReferences
                              ._groupAdditionsRefsTable(db),
                          managerFromTypedResult: (p0) =>
                              $$ProfilesTableReferences(
                                db,
                                table,
                                p0,
                              ).groupAdditionsRefs,
                          currentColumn: 'id',
                          referencedColumn: 'profile_id',
                          typedResults: items,
                        ),
                      if (selectionsRefs)
                        await $_getPrefetchedDataByColumns<
                          Profile,
                          $ProfilesTable,
                          Selection,
                          $SelectionsTable
                        >(
                          currentTable: table,
                          referencedTable: $$ProfilesTableReferences
                              ._selectionsRefsTable(db),
                          managerFromTypedResult: (p0) =>
                              $$ProfilesTableReferences(
                                db,
                                table,
                                p0,
                              ).selectionsRefs,
                          currentColumn: 'id',
                          referencedColumn: 'profile_id',
                          typedResults: items,
                        ),
                      if (rulesRefs)
                        await $_getPrefetchedDataByColumns<
                          Profile,
                          $ProfilesTable,
                          Rule,
                          $RulesTable
                        >(
                          currentTable: table,
                          referencedTable: $$ProfilesTableReferences
                              ._rulesRefsTable(db),
                          managerFromTypedResult: (p0) =>
                              $$ProfilesTableReferences(
                                db,
                                table,
                                p0,
                              ).rulesRefs,
                          currentColumn: 'id',
                          referencedColumn: 'profile_id',
                          typedResults: items,
                        ),
                      if (providersRefs)
                        await $_getPrefetchedDataByColumns<
                          Profile,
                          $ProfilesTable,
                          Provider,
                          $ProvidersTable
                        >(
                          currentTable: table,
                          referencedTable: $$ProfilesTableReferences
                              ._providersRefsTable(db),
                          managerFromTypedResult: (p0) =>
                              $$ProfilesTableReferences(
                                db,
                                table,
                                p0,
                              ).providersRefs,
                          currentColumn: 'id',
                          referencedColumn: 'profile_id',
                          typedResults: items,
                        ),
                      if (overridesRefs)
                        await $_getPrefetchedDataByColumns<
                          Profile,
                          $ProfilesTable,
                          Override,
                          $OverridesTable
                        >(
                          currentTable: table,
                          referencedTable: $$ProfilesTableReferences
                              ._overridesRefsTable(db),
                          managerFromTypedResult: (p0) =>
                              $$ProfilesTableReferences(
                                db,
                                table,
                                p0,
                              ).overridesRefs,
                          currentColumn: 'id',
                          referencedColumn: 'profile_id',
                          typedResults: items,
                        ),
                      if (borrowerMaps)
                        await $_getPrefetchedDataByColumns<
                          Profile,
                          $ProfilesTable,
                          BorrowGroupMapData,
                          $BorrowGroupMapTable
                        >(
                          currentTable: table,
                          referencedTable: $$ProfilesTableReferences
                              ._borrowerMapsTable(db),
                          managerFromTypedResult: (p0) =>
                              $$ProfilesTableReferences(
                                db,
                                table,
                                p0,
                              ).borrowerMaps,
                          currentColumn: 'id',
                          referencedColumn: 'profile_id',
                          typedResults: items,
                        ),
                      if (lenderMaps)
                        await $_getPrefetchedDataByColumns<
                          Profile,
                          $ProfilesTable,
                          BorrowGroupMapData,
                          $BorrowGroupMapTable
                        >(
                          currentTable: table,
                          referencedTable: $$ProfilesTableReferences
                              ._lenderMapsTable(db),
                          managerFromTypedResult: (p0) =>
                              $$ProfilesTableReferences(
                                db,
                                table,
                                p0,
                              ).lenderMaps,
                          currentColumn: 'id',
                          referencedColumn: 'source_profile_id',
                          typedResults: items,
                        ),
                      if (appliedConfigsRefs)
                        await $_getPrefetchedDataByColumns<
                          Profile,
                          $ProfilesTable,
                          AppliedConfig,
                          $AppliedConfigsTable
                        >(
                          currentTable: table,
                          referencedTable: $$ProfilesTableReferences
                              ._appliedConfigsRefsTable(db),
                          managerFromTypedResult: (p0) =>
                              $$ProfilesTableReferences(
                                db,
                                table,
                                p0,
                              ).appliedConfigsRefs,
                          currentColumn: 'id',
                          referencedColumn: 'profile_id',
                          typedResults: items,
                        ),
                      if (proxifierRulesRefs)
                        await $_getPrefetchedDataByColumns<
                          Profile,
                          $ProfilesTable,
                          ProxifierRule,
                          $ProxifierRulesTable
                        >(
                          currentTable: table,
                          referencedTable: $$ProfilesTableReferences
                              ._proxifierRulesRefsTable(db),
                          managerFromTypedResult: (p0) =>
                              $$ProfilesTableReferences(
                                db,
                                table,
                                p0,
                              ).proxifierRulesRefs,
                          currentColumn: 'id',
                          referencedColumn: 'target_profile_id',
                          typedResults: items,
                        ),
                    ];
                  },
                );
              },
        ),
      );
}

typedef $$ProfilesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDb,
      $ProfilesTable,
      Profile,
      $$ProfilesTableFilterComposer,
      $$ProfilesTableOrderingComposer,
      $$ProfilesTableAnnotationComposer,
      $$ProfilesTableCreateCompanionBuilder,
      $$ProfilesTableUpdateCompanionBuilder,
      (Profile, $$ProfilesTableReferences),
      Profile,
      PrefetchHooks Function({
        bool nodesRefs,
        bool groupsRefs,
        bool groupAdditionsRefs,
        bool selectionsRefs,
        bool rulesRefs,
        bool providersRefs,
        bool overridesRefs,
        bool borrowerMaps,
        bool lenderMaps,
        bool appliedConfigsRefs,
        bool proxifierRulesRefs,
      })
    >;
typedef $$NodesTableCreateCompanionBuilder = NodesCompanion Function({
  Value<int> id,
  required int ownerProfile,
  required String source,
  required String type,
  required String upstreamName,
  Value<String?> upstreamId,
  required String fpFull,
  required String fpCore,
  Value<String?> mihomoSpec,
  Value<String?> xrayOutbound,
  Value<String?> sourceRaw,
  Value<int> caps,
  Value<String> engine,
  Value<String?> userPatch,
  Value<String?> remark,
  Value<bool> favorite,
  Value<bool> hidden,
  Value<bool> stale,
  Value<bool> needsReview,
  Value<int> sortOrder,
  Value<int?> lastDelayMs,
  Value<int?> lastTestedAt,
});
typedef $$NodesTableUpdateCompanionBuilder = NodesCompanion Function({
  Value<int> id,
  Value<int> ownerProfile,
  Value<String> source,
  Value<String> type,
  Value<String> upstreamName,
  Value<String?> upstreamId,
  Value<String> fpFull,
  Value<String> fpCore,
  Value<String?> mihomoSpec,
  Value<String?> xrayOutbound,
  Value<String?> sourceRaw,
  Value<int> caps,
  Value<String> engine,
  Value<String?> userPatch,
  Value<String?> remark,
  Value<bool> favorite,
  Value<bool> hidden,
  Value<bool> stale,
  Value<bool> needsReview,
  Value<int> sortOrder,
  Value<int?> lastDelayMs,
  Value<int?> lastTestedAt,
});

final class $$NodesTableReferences
    extends BaseReferences<_$AppDb, $NodesTable, Node> {
  $$NodesTableReferences(super.$_db, super.$_table, super.$_typedResult);

  static $ProfilesTable _ownerProfileTable(_$AppDb db) =>
      db.profiles.createAlias('nodes__owner_profile__profiles__id');

  $$ProfilesTableProcessedTableManager get ownerProfile {
    final $_column = $_itemColumn<int>('owner_profile')!;

    final manager = $$ProfilesTableTableManager(
      $_db,
      $_db.profiles,
    ).filter((f) => f.id.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_ownerProfileTable($_db));
    if (item == null) return manager;
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }

  static MultiTypedResultKey<$LibraryPicksTable, List<LibraryPick>>
  _libraryPicksRefsTable(_$AppDb db) => MultiTypedResultKey.fromTable(
    db.libraryPicks,
    aliasName: 'nodes__id__library_picks__node_id',
  );

  $$LibraryPicksTableProcessedTableManager get libraryPicksRefs {
    final manager = $$LibraryPicksTableTableManager(
      $_db,
      $_db.libraryPicks,
    ).filter((f) => f.nodeId.id.sqlEquals($_itemColumn<int>('id')!));

    final cache = $_typedResult.readTableOrNull(_libraryPicksRefsTable($_db));
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }
}

class $$NodesTableFilterComposer extends Composer<_$AppDb, $NodesTable> {
  $$NodesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get source => $composableBuilder(
    column: $table.source,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get type => $composableBuilder(
    column: $table.type,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get upstreamName => $composableBuilder(
    column: $table.upstreamName,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get upstreamId => $composableBuilder(
    column: $table.upstreamId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get fpFull => $composableBuilder(
    column: $table.fpFull,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get fpCore => $composableBuilder(
    column: $table.fpCore,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get mihomoSpec => $composableBuilder(
    column: $table.mihomoSpec,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get xrayOutbound => $composableBuilder(
    column: $table.xrayOutbound,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get sourceRaw => $composableBuilder(
    column: $table.sourceRaw,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get caps => $composableBuilder(
    column: $table.caps,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get engine => $composableBuilder(
    column: $table.engine,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get userPatch => $composableBuilder(
    column: $table.userPatch,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get remark => $composableBuilder(
    column: $table.remark,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get favorite => $composableBuilder(
    column: $table.favorite,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get hidden => $composableBuilder(
    column: $table.hidden,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get stale => $composableBuilder(
    column: $table.stale,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get needsReview => $composableBuilder(
    column: $table.needsReview,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get sortOrder => $composableBuilder(
    column: $table.sortOrder,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get lastDelayMs => $composableBuilder(
    column: $table.lastDelayMs,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get lastTestedAt => $composableBuilder(
    column: $table.lastTestedAt,
    builder: (column) => ColumnFilters(column),
  );

  $$ProfilesTableFilterComposer get ownerProfile {
    final $$ProfilesTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.ownerProfile,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableFilterComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }

  Expression<bool> libraryPicksRefs(
    Expression<bool> Function($$LibraryPicksTableFilterComposer f) f,
  ) {
    final $$LibraryPicksTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.libraryPicks,
      getReferencedColumn: (t) => t.nodeId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$LibraryPicksTableFilterComposer(
            $db: $db,
            $table: $db.libraryPicks,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }
}

class $$NodesTableOrderingComposer extends Composer<_$AppDb, $NodesTable> {
  $$NodesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get source => $composableBuilder(
    column: $table.source,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get type => $composableBuilder(
    column: $table.type,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get upstreamName => $composableBuilder(
    column: $table.upstreamName,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get upstreamId => $composableBuilder(
    column: $table.upstreamId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get fpFull => $composableBuilder(
    column: $table.fpFull,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get fpCore => $composableBuilder(
    column: $table.fpCore,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get mihomoSpec => $composableBuilder(
    column: $table.mihomoSpec,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get xrayOutbound => $composableBuilder(
    column: $table.xrayOutbound,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get sourceRaw => $composableBuilder(
    column: $table.sourceRaw,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get caps => $composableBuilder(
    column: $table.caps,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get engine => $composableBuilder(
    column: $table.engine,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get userPatch => $composableBuilder(
    column: $table.userPatch,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get remark => $composableBuilder(
    column: $table.remark,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get favorite => $composableBuilder(
    column: $table.favorite,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get hidden => $composableBuilder(
    column: $table.hidden,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get stale => $composableBuilder(
    column: $table.stale,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get needsReview => $composableBuilder(
    column: $table.needsReview,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get sortOrder => $composableBuilder(
    column: $table.sortOrder,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get lastDelayMs => $composableBuilder(
    column: $table.lastDelayMs,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get lastTestedAt => $composableBuilder(
    column: $table.lastTestedAt,
    builder: (column) => ColumnOrderings(column),
  );

  $$ProfilesTableOrderingComposer get ownerProfile {
    final $$ProfilesTableOrderingComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.ownerProfile,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableOrderingComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$NodesTableAnnotationComposer extends Composer<_$AppDb, $NodesTable> {
  $$NodesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get source =>
      $composableBuilder(column: $table.source, builder: (column) => column);

  GeneratedColumn<String> get type =>
      $composableBuilder(column: $table.type, builder: (column) => column);

  GeneratedColumn<String> get upstreamName => $composableBuilder(
    column: $table.upstreamName,
    builder: (column) => column,
  );

  GeneratedColumn<String> get upstreamId => $composableBuilder(
    column: $table.upstreamId,
    builder: (column) => column,
  );

  GeneratedColumn<String> get fpFull =>
      $composableBuilder(column: $table.fpFull, builder: (column) => column);

  GeneratedColumn<String> get fpCore =>
      $composableBuilder(column: $table.fpCore, builder: (column) => column);

  GeneratedColumn<String> get mihomoSpec => $composableBuilder(
    column: $table.mihomoSpec,
    builder: (column) => column,
  );

  GeneratedColumn<String> get xrayOutbound => $composableBuilder(
    column: $table.xrayOutbound,
    builder: (column) => column,
  );

  GeneratedColumn<String> get sourceRaw =>
      $composableBuilder(column: $table.sourceRaw, builder: (column) => column);

  GeneratedColumn<int> get caps =>
      $composableBuilder(column: $table.caps, builder: (column) => column);

  GeneratedColumn<String> get engine =>
      $composableBuilder(column: $table.engine, builder: (column) => column);

  GeneratedColumn<String> get userPatch =>
      $composableBuilder(column: $table.userPatch, builder: (column) => column);

  GeneratedColumn<String> get remark =>
      $composableBuilder(column: $table.remark, builder: (column) => column);

  GeneratedColumn<bool> get favorite =>
      $composableBuilder(column: $table.favorite, builder: (column) => column);

  GeneratedColumn<bool> get hidden =>
      $composableBuilder(column: $table.hidden, builder: (column) => column);

  GeneratedColumn<bool> get stale =>
      $composableBuilder(column: $table.stale, builder: (column) => column);

  GeneratedColumn<bool> get needsReview => $composableBuilder(
    column: $table.needsReview,
    builder: (column) => column,
  );

  GeneratedColumn<int> get sortOrder =>
      $composableBuilder(column: $table.sortOrder, builder: (column) => column);

  GeneratedColumn<int> get lastDelayMs => $composableBuilder(
    column: $table.lastDelayMs,
    builder: (column) => column,
  );

  GeneratedColumn<int> get lastTestedAt => $composableBuilder(
    column: $table.lastTestedAt,
    builder: (column) => column,
  );

  $$ProfilesTableAnnotationComposer get ownerProfile {
    final $$ProfilesTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.ownerProfile,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableAnnotationComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }

  Expression<T> libraryPicksRefs<T extends Object>(
    Expression<T> Function($$LibraryPicksTableAnnotationComposer a) f,
  ) {
    final $$LibraryPicksTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.libraryPicks,
      getReferencedColumn: (t) => t.nodeId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$LibraryPicksTableAnnotationComposer(
            $db: $db,
            $table: $db.libraryPicks,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }
}

class $$NodesTableTableManager
    extends
        RootTableManager<
          _$AppDb,
          $NodesTable,
          Node,
          $$NodesTableFilterComposer,
          $$NodesTableOrderingComposer,
          $$NodesTableAnnotationComposer,
          $$NodesTableCreateCompanionBuilder,
          $$NodesTableUpdateCompanionBuilder,
          (Node, $$NodesTableReferences),
          Node,
          PrefetchHooks Function({bool ownerProfile, bool libraryPicksRefs})
        > {
  $$NodesTableTableManager(_$AppDb db, $NodesTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$NodesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$NodesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$NodesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<int> ownerProfile = const Value.absent(),
                Value<String> source = const Value.absent(),
                Value<String> type = const Value.absent(),
                Value<String> upstreamName = const Value.absent(),
                Value<String?> upstreamId = const Value.absent(),
                Value<String> fpFull = const Value.absent(),
                Value<String> fpCore = const Value.absent(),
                Value<String?> mihomoSpec = const Value.absent(),
                Value<String?> xrayOutbound = const Value.absent(),
                Value<String?> sourceRaw = const Value.absent(),
                Value<int> caps = const Value.absent(),
                Value<String> engine = const Value.absent(),
                Value<String?> userPatch = const Value.absent(),
                Value<String?> remark = const Value.absent(),
                Value<bool> favorite = const Value.absent(),
                Value<bool> hidden = const Value.absent(),
                Value<bool> stale = const Value.absent(),
                Value<bool> needsReview = const Value.absent(),
                Value<int> sortOrder = const Value.absent(),
                Value<int?> lastDelayMs = const Value.absent(),
                Value<int?> lastTestedAt = const Value.absent(),
              }) => NodesCompanion(
                id: id,
                ownerProfile: ownerProfile,
                source: source,
                type: type,
                upstreamName: upstreamName,
                upstreamId: upstreamId,
                fpFull: fpFull,
                fpCore: fpCore,
                mihomoSpec: mihomoSpec,
                xrayOutbound: xrayOutbound,
                sourceRaw: sourceRaw,
                caps: caps,
                engine: engine,
                userPatch: userPatch,
                remark: remark,
                favorite: favorite,
                hidden: hidden,
                stale: stale,
                needsReview: needsReview,
                sortOrder: sortOrder,
                lastDelayMs: lastDelayMs,
                lastTestedAt: lastTestedAt,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required int ownerProfile,
                required String source,
                required String type,
                required String upstreamName,
                Value<String?> upstreamId = const Value.absent(),
                required String fpFull,
                required String fpCore,
                Value<String?> mihomoSpec = const Value.absent(),
                Value<String?> xrayOutbound = const Value.absent(),
                Value<String?> sourceRaw = const Value.absent(),
                Value<int> caps = const Value.absent(),
                Value<String> engine = const Value.absent(),
                Value<String?> userPatch = const Value.absent(),
                Value<String?> remark = const Value.absent(),
                Value<bool> favorite = const Value.absent(),
                Value<bool> hidden = const Value.absent(),
                Value<bool> stale = const Value.absent(),
                Value<bool> needsReview = const Value.absent(),
                Value<int> sortOrder = const Value.absent(),
                Value<int?> lastDelayMs = const Value.absent(),
                Value<int?> lastTestedAt = const Value.absent(),
              }) => NodesCompanion.insert(
                id: id,
                ownerProfile: ownerProfile,
                source: source,
                type: type,
                upstreamName: upstreamName,
                upstreamId: upstreamId,
                fpFull: fpFull,
                fpCore: fpCore,
                mihomoSpec: mihomoSpec,
                xrayOutbound: xrayOutbound,
                sourceRaw: sourceRaw,
                caps: caps,
                engine: engine,
                userPatch: userPatch,
                remark: remark,
                favorite: favorite,
                hidden: hidden,
                stale: stale,
                needsReview: needsReview,
                sortOrder: sortOrder,
                lastDelayMs: lastDelayMs,
                lastTestedAt: lastTestedAt,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$NodesTable, Node>(table),
                  $$NodesTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback:
              ({ownerProfile = false, libraryPicksRefs = false}) {
                return PrefetchHooks(
                  db: db,
                  explicitlyWatchedTables: [
                    if (libraryPicksRefs) db.libraryPicks,
                  ],
                  addJoins:
                      <
                        T extends TableManagerState<
                          dynamic,
                          dynamic,
                          dynamic,
                          dynamic,
                          dynamic,
                          dynamic,
                          dynamic,
                          dynamic,
                          dynamic,
                          dynamic,
                          dynamic
                        >
                      >(state) {
                        if (ownerProfile) {
                          state = state.withJoin(
                            currentTable: table,
                            currentColumn: table.ownerProfile,
                            referencedTable: $$NodesTableReferences
                                ._ownerProfileTable(db),
                            referencedColumn: $$NodesTableReferences
                                ._ownerProfileTable(db)
                                .id,
                          ) as T;
                        }

                        return state;
                      },
                  getPrefetchedDataCallback: (items) async {
                    return [
                      if (libraryPicksRefs)
                        await $_getPrefetchedDataByColumns<
                          Node,
                          $NodesTable,
                          LibraryPick,
                          $LibraryPicksTable
                        >(
                          currentTable: table,
                          referencedTable: $$NodesTableReferences
                              ._libraryPicksRefsTable(db),
                          managerFromTypedResult: (p0) =>
                              $$NodesTableReferences(
                                db,
                                table,
                                p0,
                              ).libraryPicksRefs,
                          currentColumn: 'id',
                          referencedColumn: 'node_id',
                          typedResults: items,
                        ),
                    ];
                  },
                );
              },
        ),
      );
}

typedef $$NodesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDb,
      $NodesTable,
      Node,
      $$NodesTableFilterComposer,
      $$NodesTableOrderingComposer,
      $$NodesTableAnnotationComposer,
      $$NodesTableCreateCompanionBuilder,
      $$NodesTableUpdateCompanionBuilder,
      (Node, $$NodesTableReferences),
      Node,
      PrefetchHooks Function({bool ownerProfile, bool libraryPicksRefs})
    >;
typedef $$GroupsTableCreateCompanionBuilder = GroupsCompanion Function({
  Value<int> id,
  required int profileId,
  required String source,
  required String name,
  required String specJson,
  required String membersJson,
  Value<bool> hidden,
  Value<int> sortOrder,
});
typedef $$GroupsTableUpdateCompanionBuilder = GroupsCompanion Function({
  Value<int> id,
  Value<int> profileId,
  Value<String> source,
  Value<String> name,
  Value<String> specJson,
  Value<String> membersJson,
  Value<bool> hidden,
  Value<int> sortOrder,
});

final class $$GroupsTableReferences
    extends BaseReferences<_$AppDb, $GroupsTable, GroupRow> {
  $$GroupsTableReferences(super.$_db, super.$_table, super.$_typedResult);

  static $ProfilesTable _profileIdTable(_$AppDb db) =>
      db.profiles.createAlias('groups__profile_id__profiles__id');

  $$ProfilesTableProcessedTableManager get profileId {
    final $_column = $_itemColumn<int>('profile_id')!;

    final manager = $$ProfilesTableTableManager(
      $_db,
      $_db.profiles,
    ).filter((f) => f.id.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_profileIdTable($_db));
    if (item == null) return manager;
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }
}

class $$GroupsTableFilterComposer extends Composer<_$AppDb, $GroupsTable> {
  $$GroupsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get source => $composableBuilder(
    column: $table.source,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get specJson => $composableBuilder(
    column: $table.specJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get membersJson => $composableBuilder(
    column: $table.membersJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get hidden => $composableBuilder(
    column: $table.hidden,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get sortOrder => $composableBuilder(
    column: $table.sortOrder,
    builder: (column) => ColumnFilters(column),
  );

  $$ProfilesTableFilterComposer get profileId {
    final $$ProfilesTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableFilterComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$GroupsTableOrderingComposer extends Composer<_$AppDb, $GroupsTable> {
  $$GroupsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get source => $composableBuilder(
    column: $table.source,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get specJson => $composableBuilder(
    column: $table.specJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get membersJson => $composableBuilder(
    column: $table.membersJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get hidden => $composableBuilder(
    column: $table.hidden,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get sortOrder => $composableBuilder(
    column: $table.sortOrder,
    builder: (column) => ColumnOrderings(column),
  );

  $$ProfilesTableOrderingComposer get profileId {
    final $$ProfilesTableOrderingComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableOrderingComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$GroupsTableAnnotationComposer extends Composer<_$AppDb, $GroupsTable> {
  $$GroupsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get source =>
      $composableBuilder(column: $table.source, builder: (column) => column);

  GeneratedColumn<String> get name =>
      $composableBuilder(column: $table.name, builder: (column) => column);

  GeneratedColumn<String> get specJson =>
      $composableBuilder(column: $table.specJson, builder: (column) => column);

  GeneratedColumn<String> get membersJson => $composableBuilder(
    column: $table.membersJson,
    builder: (column) => column,
  );

  GeneratedColumn<bool> get hidden =>
      $composableBuilder(column: $table.hidden, builder: (column) => column);

  GeneratedColumn<int> get sortOrder =>
      $composableBuilder(column: $table.sortOrder, builder: (column) => column);

  $$ProfilesTableAnnotationComposer get profileId {
    final $$ProfilesTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableAnnotationComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$GroupsTableTableManager
    extends
        RootTableManager<
          _$AppDb,
          $GroupsTable,
          GroupRow,
          $$GroupsTableFilterComposer,
          $$GroupsTableOrderingComposer,
          $$GroupsTableAnnotationComposer,
          $$GroupsTableCreateCompanionBuilder,
          $$GroupsTableUpdateCompanionBuilder,
          (GroupRow, $$GroupsTableReferences),
          GroupRow,
          PrefetchHooks Function({bool profileId})
        > {
  $$GroupsTableTableManager(_$AppDb db, $GroupsTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$GroupsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$GroupsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$GroupsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<int> profileId = const Value.absent(),
                Value<String> source = const Value.absent(),
                Value<String> name = const Value.absent(),
                Value<String> specJson = const Value.absent(),
                Value<String> membersJson = const Value.absent(),
                Value<bool> hidden = const Value.absent(),
                Value<int> sortOrder = const Value.absent(),
              }) => GroupsCompanion(
                id: id,
                profileId: profileId,
                source: source,
                name: name,
                specJson: specJson,
                membersJson: membersJson,
                hidden: hidden,
                sortOrder: sortOrder,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required int profileId,
                required String source,
                required String name,
                required String specJson,
                required String membersJson,
                Value<bool> hidden = const Value.absent(),
                Value<int> sortOrder = const Value.absent(),
              }) => GroupsCompanion.insert(
                id: id,
                profileId: profileId,
                source: source,
                name: name,
                specJson: specJson,
                membersJson: membersJson,
                hidden: hidden,
                sortOrder: sortOrder,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$GroupsTable, GroupRow>(table),
                  $$GroupsTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: ({profileId = false}) {
            return PrefetchHooks(
              db: db,
              explicitlyWatchedTables: [],
              addJoins:
                  <
                    T extends TableManagerState<
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic
                    >
                  >(state) {
                    if (profileId) {
                      state = state.withJoin(
                        currentTable: table,
                        currentColumn: table.profileId,
                        referencedTable: $$GroupsTableReferences
                            ._profileIdTable(db),
                        referencedColumn: $$GroupsTableReferences
                            ._profileIdTable(db)
                            .id,
                      ) as T;
                    }

                    return state;
                  },
              getPrefetchedDataCallback: (items) async {
                return [];
              },
            );
          },
        ),
      );
}

typedef $$GroupsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDb,
      $GroupsTable,
      GroupRow,
      $$GroupsTableFilterComposer,
      $$GroupsTableOrderingComposer,
      $$GroupsTableAnnotationComposer,
      $$GroupsTableCreateCompanionBuilder,
      $$GroupsTableUpdateCompanionBuilder,
      (GroupRow, $$GroupsTableReferences),
      GroupRow,
      PrefetchHooks Function({bool profileId})
    >;
typedef $$GroupAdditionsTableCreateCompanionBuilder =
    GroupAdditionsCompanion Function({
      Value<int> id,
      required int profileId,
      required String groupName,
      required String member,
      Value<String> position,
      Value<bool> orphaned,
    });
typedef $$GroupAdditionsTableUpdateCompanionBuilder =
    GroupAdditionsCompanion Function({
      Value<int> id,
      Value<int> profileId,
      Value<String> groupName,
      Value<String> member,
      Value<String> position,
      Value<bool> orphaned,
    });

final class $$GroupAdditionsTableReferences
    extends BaseReferences<_$AppDb, $GroupAdditionsTable, GroupAddition> {
  $$GroupAdditionsTableReferences(
    super.$_db,
    super.$_table,
    super.$_typedResult,
  );

  static $ProfilesTable _profileIdTable(_$AppDb db) =>
      db.profiles.createAlias('group_additions__profile_id__profiles__id');

  $$ProfilesTableProcessedTableManager get profileId {
    final $_column = $_itemColumn<int>('profile_id')!;

    final manager = $$ProfilesTableTableManager(
      $_db,
      $_db.profiles,
    ).filter((f) => f.id.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_profileIdTable($_db));
    if (item == null) return manager;
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }
}

class $$GroupAdditionsTableFilterComposer
    extends Composer<_$AppDb, $GroupAdditionsTable> {
  $$GroupAdditionsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get groupName => $composableBuilder(
    column: $table.groupName,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get member => $composableBuilder(
    column: $table.member,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get position => $composableBuilder(
    column: $table.position,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get orphaned => $composableBuilder(
    column: $table.orphaned,
    builder: (column) => ColumnFilters(column),
  );

  $$ProfilesTableFilterComposer get profileId {
    final $$ProfilesTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableFilterComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$GroupAdditionsTableOrderingComposer
    extends Composer<_$AppDb, $GroupAdditionsTable> {
  $$GroupAdditionsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get groupName => $composableBuilder(
    column: $table.groupName,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get member => $composableBuilder(
    column: $table.member,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get position => $composableBuilder(
    column: $table.position,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get orphaned => $composableBuilder(
    column: $table.orphaned,
    builder: (column) => ColumnOrderings(column),
  );

  $$ProfilesTableOrderingComposer get profileId {
    final $$ProfilesTableOrderingComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableOrderingComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$GroupAdditionsTableAnnotationComposer
    extends Composer<_$AppDb, $GroupAdditionsTable> {
  $$GroupAdditionsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get groupName =>
      $composableBuilder(column: $table.groupName, builder: (column) => column);

  GeneratedColumn<String> get member =>
      $composableBuilder(column: $table.member, builder: (column) => column);

  GeneratedColumn<String> get position =>
      $composableBuilder(column: $table.position, builder: (column) => column);

  GeneratedColumn<bool> get orphaned =>
      $composableBuilder(column: $table.orphaned, builder: (column) => column);

  $$ProfilesTableAnnotationComposer get profileId {
    final $$ProfilesTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableAnnotationComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$GroupAdditionsTableTableManager
    extends
        RootTableManager<
          _$AppDb,
          $GroupAdditionsTable,
          GroupAddition,
          $$GroupAdditionsTableFilterComposer,
          $$GroupAdditionsTableOrderingComposer,
          $$GroupAdditionsTableAnnotationComposer,
          $$GroupAdditionsTableCreateCompanionBuilder,
          $$GroupAdditionsTableUpdateCompanionBuilder,
          (GroupAddition, $$GroupAdditionsTableReferences),
          GroupAddition,
          PrefetchHooks Function({bool profileId})
        > {
  $$GroupAdditionsTableTableManager(_$AppDb db, $GroupAdditionsTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$GroupAdditionsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$GroupAdditionsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$GroupAdditionsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<int> profileId = const Value.absent(),
                Value<String> groupName = const Value.absent(),
                Value<String> member = const Value.absent(),
                Value<String> position = const Value.absent(),
                Value<bool> orphaned = const Value.absent(),
              }) => GroupAdditionsCompanion(
                id: id,
                profileId: profileId,
                groupName: groupName,
                member: member,
                position: position,
                orphaned: orphaned,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required int profileId,
                required String groupName,
                required String member,
                Value<String> position = const Value.absent(),
                Value<bool> orphaned = const Value.absent(),
              }) => GroupAdditionsCompanion.insert(
                id: id,
                profileId: profileId,
                groupName: groupName,
                member: member,
                position: position,
                orphaned: orphaned,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$GroupAdditionsTable, GroupAddition>(table),
                  $$GroupAdditionsTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: ({profileId = false}) {
            return PrefetchHooks(
              db: db,
              explicitlyWatchedTables: [],
              addJoins:
                  <
                    T extends TableManagerState<
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic
                    >
                  >(state) {
                    if (profileId) {
                      state = state.withJoin(
                        currentTable: table,
                        currentColumn: table.profileId,
                        referencedTable: $$GroupAdditionsTableReferences
                            ._profileIdTable(db),
                        referencedColumn: $$GroupAdditionsTableReferences
                            ._profileIdTable(db)
                            .id,
                      ) as T;
                    }

                    return state;
                  },
              getPrefetchedDataCallback: (items) async {
                return [];
              },
            );
          },
        ),
      );
}

typedef $$GroupAdditionsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDb,
      $GroupAdditionsTable,
      GroupAddition,
      $$GroupAdditionsTableFilterComposer,
      $$GroupAdditionsTableOrderingComposer,
      $$GroupAdditionsTableAnnotationComposer,
      $$GroupAdditionsTableCreateCompanionBuilder,
      $$GroupAdditionsTableUpdateCompanionBuilder,
      (GroupAddition, $$GroupAdditionsTableReferences),
      GroupAddition,
      PrefetchHooks Function({bool profileId})
    >;
typedef $$SelectionsTableCreateCompanionBuilder = SelectionsCompanion Function({
  required int profileId,
  required String groupName,
  required String member,
  Value<bool> fixed,
  Value<int> rowid,
});
typedef $$SelectionsTableUpdateCompanionBuilder = SelectionsCompanion Function({
  Value<int> profileId,
  Value<String> groupName,
  Value<String> member,
  Value<bool> fixed,
  Value<int> rowid,
});

final class $$SelectionsTableReferences
    extends BaseReferences<_$AppDb, $SelectionsTable, Selection> {
  $$SelectionsTableReferences(super.$_db, super.$_table, super.$_typedResult);

  static $ProfilesTable _profileIdTable(_$AppDb db) =>
      db.profiles.createAlias('selections__profile_id__profiles__id');

  $$ProfilesTableProcessedTableManager get profileId {
    final $_column = $_itemColumn<int>('profile_id')!;

    final manager = $$ProfilesTableTableManager(
      $_db,
      $_db.profiles,
    ).filter((f) => f.id.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_profileIdTable($_db));
    if (item == null) return manager;
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }
}

class $$SelectionsTableFilterComposer
    extends Composer<_$AppDb, $SelectionsTable> {
  $$SelectionsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get groupName => $composableBuilder(
    column: $table.groupName,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get member => $composableBuilder(
    column: $table.member,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get fixed => $composableBuilder(
    column: $table.fixed,
    builder: (column) => ColumnFilters(column),
  );

  $$ProfilesTableFilterComposer get profileId {
    final $$ProfilesTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableFilterComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$SelectionsTableOrderingComposer
    extends Composer<_$AppDb, $SelectionsTable> {
  $$SelectionsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get groupName => $composableBuilder(
    column: $table.groupName,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get member => $composableBuilder(
    column: $table.member,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get fixed => $composableBuilder(
    column: $table.fixed,
    builder: (column) => ColumnOrderings(column),
  );

  $$ProfilesTableOrderingComposer get profileId {
    final $$ProfilesTableOrderingComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableOrderingComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$SelectionsTableAnnotationComposer
    extends Composer<_$AppDb, $SelectionsTable> {
  $$SelectionsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get groupName =>
      $composableBuilder(column: $table.groupName, builder: (column) => column);

  GeneratedColumn<String> get member =>
      $composableBuilder(column: $table.member, builder: (column) => column);

  GeneratedColumn<bool> get fixed =>
      $composableBuilder(column: $table.fixed, builder: (column) => column);

  $$ProfilesTableAnnotationComposer get profileId {
    final $$ProfilesTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableAnnotationComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$SelectionsTableTableManager
    extends
        RootTableManager<
          _$AppDb,
          $SelectionsTable,
          Selection,
          $$SelectionsTableFilterComposer,
          $$SelectionsTableOrderingComposer,
          $$SelectionsTableAnnotationComposer,
          $$SelectionsTableCreateCompanionBuilder,
          $$SelectionsTableUpdateCompanionBuilder,
          (Selection, $$SelectionsTableReferences),
          Selection,
          PrefetchHooks Function({bool profileId})
        > {
  $$SelectionsTableTableManager(_$AppDb db, $SelectionsTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$SelectionsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$SelectionsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$SelectionsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> profileId = const Value.absent(),
                Value<String> groupName = const Value.absent(),
                Value<String> member = const Value.absent(),
                Value<bool> fixed = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => SelectionsCompanion(
                profileId: profileId,
                groupName: groupName,
                member: member,
                fixed: fixed,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required int profileId,
                required String groupName,
                required String member,
                Value<bool> fixed = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => SelectionsCompanion.insert(
                profileId: profileId,
                groupName: groupName,
                member: member,
                fixed: fixed,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$SelectionsTable, Selection>(table),
                  $$SelectionsTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: ({profileId = false}) {
            return PrefetchHooks(
              db: db,
              explicitlyWatchedTables: [],
              addJoins:
                  <
                    T extends TableManagerState<
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic
                    >
                  >(state) {
                    if (profileId) {
                      state = state.withJoin(
                        currentTable: table,
                        currentColumn: table.profileId,
                        referencedTable: $$SelectionsTableReferences
                            ._profileIdTable(db),
                        referencedColumn: $$SelectionsTableReferences
                            ._profileIdTable(db)
                            .id,
                      ) as T;
                    }

                    return state;
                  },
              getPrefetchedDataCallback: (items) async {
                return [];
              },
            );
          },
        ),
      );
}

typedef $$SelectionsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDb,
      $SelectionsTable,
      Selection,
      $$SelectionsTableFilterComposer,
      $$SelectionsTableOrderingComposer,
      $$SelectionsTableAnnotationComposer,
      $$SelectionsTableCreateCompanionBuilder,
      $$SelectionsTableUpdateCompanionBuilder,
      (Selection, $$SelectionsTableReferences),
      Selection,
      PrefetchHooks Function({bool profileId})
    >;
typedef $$RulesTableCreateCompanionBuilder = RulesCompanion Function({
  Value<int> id,
  Value<int?> profileId,
  required String source,
  required String position,
  required int sortOrder,
  required String raw,
  Value<bool> enabled,
});
typedef $$RulesTableUpdateCompanionBuilder = RulesCompanion Function({
  Value<int> id,
  Value<int?> profileId,
  Value<String> source,
  Value<String> position,
  Value<int> sortOrder,
  Value<String> raw,
  Value<bool> enabled,
});

final class $$RulesTableReferences
    extends BaseReferences<_$AppDb, $RulesTable, Rule> {
  $$RulesTableReferences(super.$_db, super.$_table, super.$_typedResult);

  static $ProfilesTable _profileIdTable(_$AppDb db) =>
      db.profiles.createAlias('rules__profile_id__profiles__id');

  $$ProfilesTableProcessedTableManager? get profileId {
    final $_column = $_itemColumn<int>('profile_id');
    if ($_column == null) return null;
    final manager = $$ProfilesTableTableManager(
      $_db,
      $_db.profiles,
    ).filter((f) => f.id.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_profileIdTable($_db));
    if (item == null) return manager;
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }
}

class $$RulesTableFilterComposer extends Composer<_$AppDb, $RulesTable> {
  $$RulesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get source => $composableBuilder(
    column: $table.source,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get position => $composableBuilder(
    column: $table.position,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get sortOrder => $composableBuilder(
    column: $table.sortOrder,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get raw => $composableBuilder(
    column: $table.raw,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get enabled => $composableBuilder(
    column: $table.enabled,
    builder: (column) => ColumnFilters(column),
  );

  $$ProfilesTableFilterComposer get profileId {
    final $$ProfilesTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableFilterComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$RulesTableOrderingComposer extends Composer<_$AppDb, $RulesTable> {
  $$RulesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get source => $composableBuilder(
    column: $table.source,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get position => $composableBuilder(
    column: $table.position,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get sortOrder => $composableBuilder(
    column: $table.sortOrder,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get raw => $composableBuilder(
    column: $table.raw,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get enabled => $composableBuilder(
    column: $table.enabled,
    builder: (column) => ColumnOrderings(column),
  );

  $$ProfilesTableOrderingComposer get profileId {
    final $$ProfilesTableOrderingComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableOrderingComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$RulesTableAnnotationComposer extends Composer<_$AppDb, $RulesTable> {
  $$RulesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get source =>
      $composableBuilder(column: $table.source, builder: (column) => column);

  GeneratedColumn<String> get position =>
      $composableBuilder(column: $table.position, builder: (column) => column);

  GeneratedColumn<int> get sortOrder =>
      $composableBuilder(column: $table.sortOrder, builder: (column) => column);

  GeneratedColumn<String> get raw =>
      $composableBuilder(column: $table.raw, builder: (column) => column);

  GeneratedColumn<bool> get enabled =>
      $composableBuilder(column: $table.enabled, builder: (column) => column);

  $$ProfilesTableAnnotationComposer get profileId {
    final $$ProfilesTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableAnnotationComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$RulesTableTableManager
    extends
        RootTableManager<
          _$AppDb,
          $RulesTable,
          Rule,
          $$RulesTableFilterComposer,
          $$RulesTableOrderingComposer,
          $$RulesTableAnnotationComposer,
          $$RulesTableCreateCompanionBuilder,
          $$RulesTableUpdateCompanionBuilder,
          (Rule, $$RulesTableReferences),
          Rule,
          PrefetchHooks Function({bool profileId})
        > {
  $$RulesTableTableManager(_$AppDb db, $RulesTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$RulesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$RulesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$RulesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<int?> profileId = const Value.absent(),
                Value<String> source = const Value.absent(),
                Value<String> position = const Value.absent(),
                Value<int> sortOrder = const Value.absent(),
                Value<String> raw = const Value.absent(),
                Value<bool> enabled = const Value.absent(),
              }) => RulesCompanion(
                id: id,
                profileId: profileId,
                source: source,
                position: position,
                sortOrder: sortOrder,
                raw: raw,
                enabled: enabled,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<int?> profileId = const Value.absent(),
                required String source,
                required String position,
                required int sortOrder,
                required String raw,
                Value<bool> enabled = const Value.absent(),
              }) => RulesCompanion.insert(
                id: id,
                profileId: profileId,
                source: source,
                position: position,
                sortOrder: sortOrder,
                raw: raw,
                enabled: enabled,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$RulesTable, Rule>(table),
                  $$RulesTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: ({profileId = false}) {
            return PrefetchHooks(
              db: db,
              explicitlyWatchedTables: [],
              addJoins:
                  <
                    T extends TableManagerState<
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic
                    >
                  >(state) {
                    if (profileId) {
                      state = state.withJoin(
                        currentTable: table,
                        currentColumn: table.profileId,
                        referencedTable: $$RulesTableReferences._profileIdTable(
                          db,
                        ),
                        referencedColumn: $$RulesTableReferences
                            ._profileIdTable(db)
                            .id,
                      ) as T;
                    }

                    return state;
                  },
              getPrefetchedDataCallback: (items) async {
                return [];
              },
            );
          },
        ),
      );
}

typedef $$RulesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDb,
      $RulesTable,
      Rule,
      $$RulesTableFilterComposer,
      $$RulesTableOrderingComposer,
      $$RulesTableAnnotationComposer,
      $$RulesTableCreateCompanionBuilder,
      $$RulesTableUpdateCompanionBuilder,
      (Rule, $$RulesTableReferences),
      Rule,
      PrefetchHooks Function({bool profileId})
    >;
typedef $$ProvidersTableCreateCompanionBuilder = ProvidersCompanion Function({
  Value<int> id,
  Value<int?> profileId,
  required String kind,
  required String name,
  required String specJson,
  required String source,
  Value<String?> cacheRelPath,
});
typedef $$ProvidersTableUpdateCompanionBuilder = ProvidersCompanion Function({
  Value<int> id,
  Value<int?> profileId,
  Value<String> kind,
  Value<String> name,
  Value<String> specJson,
  Value<String> source,
  Value<String?> cacheRelPath,
});

final class $$ProvidersTableReferences
    extends BaseReferences<_$AppDb, $ProvidersTable, Provider> {
  $$ProvidersTableReferences(super.$_db, super.$_table, super.$_typedResult);

  static $ProfilesTable _profileIdTable(_$AppDb db) =>
      db.profiles.createAlias('providers__profile_id__profiles__id');

  $$ProfilesTableProcessedTableManager? get profileId {
    final $_column = $_itemColumn<int>('profile_id');
    if ($_column == null) return null;
    final manager = $$ProfilesTableTableManager(
      $_db,
      $_db.profiles,
    ).filter((f) => f.id.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_profileIdTable($_db));
    if (item == null) return manager;
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }
}

class $$ProvidersTableFilterComposer
    extends Composer<_$AppDb, $ProvidersTable> {
  $$ProvidersTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get kind => $composableBuilder(
    column: $table.kind,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get specJson => $composableBuilder(
    column: $table.specJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get source => $composableBuilder(
    column: $table.source,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get cacheRelPath => $composableBuilder(
    column: $table.cacheRelPath,
    builder: (column) => ColumnFilters(column),
  );

  $$ProfilesTableFilterComposer get profileId {
    final $$ProfilesTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableFilterComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$ProvidersTableOrderingComposer
    extends Composer<_$AppDb, $ProvidersTable> {
  $$ProvidersTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get kind => $composableBuilder(
    column: $table.kind,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get specJson => $composableBuilder(
    column: $table.specJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get source => $composableBuilder(
    column: $table.source,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get cacheRelPath => $composableBuilder(
    column: $table.cacheRelPath,
    builder: (column) => ColumnOrderings(column),
  );

  $$ProfilesTableOrderingComposer get profileId {
    final $$ProfilesTableOrderingComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableOrderingComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$ProvidersTableAnnotationComposer
    extends Composer<_$AppDb, $ProvidersTable> {
  $$ProvidersTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get kind =>
      $composableBuilder(column: $table.kind, builder: (column) => column);

  GeneratedColumn<String> get name =>
      $composableBuilder(column: $table.name, builder: (column) => column);

  GeneratedColumn<String> get specJson =>
      $composableBuilder(column: $table.specJson, builder: (column) => column);

  GeneratedColumn<String> get source =>
      $composableBuilder(column: $table.source, builder: (column) => column);

  GeneratedColumn<String> get cacheRelPath => $composableBuilder(
    column: $table.cacheRelPath,
    builder: (column) => column,
  );

  $$ProfilesTableAnnotationComposer get profileId {
    final $$ProfilesTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableAnnotationComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$ProvidersTableTableManager
    extends
        RootTableManager<
          _$AppDb,
          $ProvidersTable,
          Provider,
          $$ProvidersTableFilterComposer,
          $$ProvidersTableOrderingComposer,
          $$ProvidersTableAnnotationComposer,
          $$ProvidersTableCreateCompanionBuilder,
          $$ProvidersTableUpdateCompanionBuilder,
          (Provider, $$ProvidersTableReferences),
          Provider,
          PrefetchHooks Function({bool profileId})
        > {
  $$ProvidersTableTableManager(_$AppDb db, $ProvidersTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$ProvidersTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$ProvidersTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$ProvidersTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<int?> profileId = const Value.absent(),
                Value<String> kind = const Value.absent(),
                Value<String> name = const Value.absent(),
                Value<String> specJson = const Value.absent(),
                Value<String> source = const Value.absent(),
                Value<String?> cacheRelPath = const Value.absent(),
              }) => ProvidersCompanion(
                id: id,
                profileId: profileId,
                kind: kind,
                name: name,
                specJson: specJson,
                source: source,
                cacheRelPath: cacheRelPath,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<int?> profileId = const Value.absent(),
                required String kind,
                required String name,
                required String specJson,
                required String source,
                Value<String?> cacheRelPath = const Value.absent(),
              }) => ProvidersCompanion.insert(
                id: id,
                profileId: profileId,
                kind: kind,
                name: name,
                specJson: specJson,
                source: source,
                cacheRelPath: cacheRelPath,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$ProvidersTable, Provider>(table),
                  $$ProvidersTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: ({profileId = false}) {
            return PrefetchHooks(
              db: db,
              explicitlyWatchedTables: [],
              addJoins:
                  <
                    T extends TableManagerState<
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic
                    >
                  >(state) {
                    if (profileId) {
                      state = state.withJoin(
                        currentTable: table,
                        currentColumn: table.profileId,
                        referencedTable: $$ProvidersTableReferences
                            ._profileIdTable(db),
                        referencedColumn: $$ProvidersTableReferences
                            ._profileIdTable(db)
                            .id,
                      ) as T;
                    }

                    return state;
                  },
              getPrefetchedDataCallback: (items) async {
                return [];
              },
            );
          },
        ),
      );
}

typedef $$ProvidersTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDb,
      $ProvidersTable,
      Provider,
      $$ProvidersTableFilterComposer,
      $$ProvidersTableOrderingComposer,
      $$ProvidersTableAnnotationComposer,
      $$ProvidersTableCreateCompanionBuilder,
      $$ProvidersTableUpdateCompanionBuilder,
      (Provider, $$ProvidersTableReferences),
      Provider,
      PrefetchHooks Function({bool profileId})
    >;
typedef $$OverridesTableCreateCompanionBuilder = OverridesCompanion Function({
  Value<int> id,
  required String name,
  required String scope,
  Value<int?> profileId,
  required String kind,
  required String content,
  Value<bool> enabled,
  Value<int> priority,
});
typedef $$OverridesTableUpdateCompanionBuilder = OverridesCompanion Function({
  Value<int> id,
  Value<String> name,
  Value<String> scope,
  Value<int?> profileId,
  Value<String> kind,
  Value<String> content,
  Value<bool> enabled,
  Value<int> priority,
});

final class $$OverridesTableReferences
    extends BaseReferences<_$AppDb, $OverridesTable, Override> {
  $$OverridesTableReferences(super.$_db, super.$_table, super.$_typedResult);

  static $ProfilesTable _profileIdTable(_$AppDb db) =>
      db.profiles.createAlias('overrides__profile_id__profiles__id');

  $$ProfilesTableProcessedTableManager? get profileId {
    final $_column = $_itemColumn<int>('profile_id');
    if ($_column == null) return null;
    final manager = $$ProfilesTableTableManager(
      $_db,
      $_db.profiles,
    ).filter((f) => f.id.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_profileIdTable($_db));
    if (item == null) return manager;
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }
}

class $$OverridesTableFilterComposer
    extends Composer<_$AppDb, $OverridesTable> {
  $$OverridesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get scope => $composableBuilder(
    column: $table.scope,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get kind => $composableBuilder(
    column: $table.kind,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get content => $composableBuilder(
    column: $table.content,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get enabled => $composableBuilder(
    column: $table.enabled,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get priority => $composableBuilder(
    column: $table.priority,
    builder: (column) => ColumnFilters(column),
  );

  $$ProfilesTableFilterComposer get profileId {
    final $$ProfilesTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableFilterComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$OverridesTableOrderingComposer
    extends Composer<_$AppDb, $OverridesTable> {
  $$OverridesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get scope => $composableBuilder(
    column: $table.scope,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get kind => $composableBuilder(
    column: $table.kind,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get content => $composableBuilder(
    column: $table.content,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get enabled => $composableBuilder(
    column: $table.enabled,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get priority => $composableBuilder(
    column: $table.priority,
    builder: (column) => ColumnOrderings(column),
  );

  $$ProfilesTableOrderingComposer get profileId {
    final $$ProfilesTableOrderingComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableOrderingComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$OverridesTableAnnotationComposer
    extends Composer<_$AppDb, $OverridesTable> {
  $$OverridesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get name =>
      $composableBuilder(column: $table.name, builder: (column) => column);

  GeneratedColumn<String> get scope =>
      $composableBuilder(column: $table.scope, builder: (column) => column);

  GeneratedColumn<String> get kind =>
      $composableBuilder(column: $table.kind, builder: (column) => column);

  GeneratedColumn<String> get content =>
      $composableBuilder(column: $table.content, builder: (column) => column);

  GeneratedColumn<bool> get enabled =>
      $composableBuilder(column: $table.enabled, builder: (column) => column);

  GeneratedColumn<int> get priority =>
      $composableBuilder(column: $table.priority, builder: (column) => column);

  $$ProfilesTableAnnotationComposer get profileId {
    final $$ProfilesTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableAnnotationComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$OverridesTableTableManager
    extends
        RootTableManager<
          _$AppDb,
          $OverridesTable,
          Override,
          $$OverridesTableFilterComposer,
          $$OverridesTableOrderingComposer,
          $$OverridesTableAnnotationComposer,
          $$OverridesTableCreateCompanionBuilder,
          $$OverridesTableUpdateCompanionBuilder,
          (Override, $$OverridesTableReferences),
          Override,
          PrefetchHooks Function({bool profileId})
        > {
  $$OverridesTableTableManager(_$AppDb db, $OverridesTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$OverridesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$OverridesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$OverridesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<String> name = const Value.absent(),
                Value<String> scope = const Value.absent(),
                Value<int?> profileId = const Value.absent(),
                Value<String> kind = const Value.absent(),
                Value<String> content = const Value.absent(),
                Value<bool> enabled = const Value.absent(),
                Value<int> priority = const Value.absent(),
              }) => OverridesCompanion(
                id: id,
                name: name,
                scope: scope,
                profileId: profileId,
                kind: kind,
                content: content,
                enabled: enabled,
                priority: priority,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required String name,
                required String scope,
                Value<int?> profileId = const Value.absent(),
                required String kind,
                required String content,
                Value<bool> enabled = const Value.absent(),
                Value<int> priority = const Value.absent(),
              }) => OverridesCompanion.insert(
                id: id,
                name: name,
                scope: scope,
                profileId: profileId,
                kind: kind,
                content: content,
                enabled: enabled,
                priority: priority,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$OverridesTable, Override>(table),
                  $$OverridesTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: ({profileId = false}) {
            return PrefetchHooks(
              db: db,
              explicitlyWatchedTables: [],
              addJoins:
                  <
                    T extends TableManagerState<
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic
                    >
                  >(state) {
                    if (profileId) {
                      state = state.withJoin(
                        currentTable: table,
                        currentColumn: table.profileId,
                        referencedTable: $$OverridesTableReferences
                            ._profileIdTable(db),
                        referencedColumn: $$OverridesTableReferences
                            ._profileIdTable(db)
                            .id,
                      ) as T;
                    }

                    return state;
                  },
              getPrefetchedDataCallback: (items) async {
                return [];
              },
            );
          },
        ),
      );
}

typedef $$OverridesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDb,
      $OverridesTable,
      Override,
      $$OverridesTableFilterComposer,
      $$OverridesTableOrderingComposer,
      $$OverridesTableAnnotationComposer,
      $$OverridesTableCreateCompanionBuilder,
      $$OverridesTableUpdateCompanionBuilder,
      (Override, $$OverridesTableReferences),
      Override,
      PrefetchHooks Function({bool profileId})
    >;
typedef $$BorrowGroupMapTableCreateCompanionBuilder =
    BorrowGroupMapCompanion Function({
      required int profileId,
      required int sourceProfileId,
      required String groupName,
      required String mode,
      Value<String?> memberIdsJson,
      Value<bool> userSet,
      Value<int> rowid,
    });
typedef $$BorrowGroupMapTableUpdateCompanionBuilder =
    BorrowGroupMapCompanion Function({
      Value<int> profileId,
      Value<int> sourceProfileId,
      Value<String> groupName,
      Value<String> mode,
      Value<String?> memberIdsJson,
      Value<bool> userSet,
      Value<int> rowid,
    });

final class $$BorrowGroupMapTableReferences
    extends BaseReferences<_$AppDb, $BorrowGroupMapTable, BorrowGroupMapData> {
  $$BorrowGroupMapTableReferences(
    super.$_db,
    super.$_table,
    super.$_typedResult,
  );

  static $ProfilesTable _profileIdTable(_$AppDb db) =>
      db.profiles.createAlias('borrow_group_map__profile_id__profiles__id');

  $$ProfilesTableProcessedTableManager get profileId {
    final $_column = $_itemColumn<int>('profile_id')!;

    final manager = $$ProfilesTableTableManager(
      $_db,
      $_db.profiles,
    ).filter((f) => f.id.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_profileIdTable($_db));
    if (item == null) return manager;
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }

  static $ProfilesTable _sourceProfileIdTable(_$AppDb db) => db.profiles
      .createAlias('borrow_group_map__source_profile_id__profiles__id');

  $$ProfilesTableProcessedTableManager get sourceProfileId {
    final $_column = $_itemColumn<int>('source_profile_id')!;

    final manager = $$ProfilesTableTableManager(
      $_db,
      $_db.profiles,
    ).filter((f) => f.id.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_sourceProfileIdTable($_db));
    if (item == null) return manager;
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }
}

class $$BorrowGroupMapTableFilterComposer
    extends Composer<_$AppDb, $BorrowGroupMapTable> {
  $$BorrowGroupMapTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get groupName => $composableBuilder(
    column: $table.groupName,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get mode => $composableBuilder(
    column: $table.mode,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get memberIdsJson => $composableBuilder(
    column: $table.memberIdsJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get userSet => $composableBuilder(
    column: $table.userSet,
    builder: (column) => ColumnFilters(column),
  );

  $$ProfilesTableFilterComposer get profileId {
    final $$ProfilesTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableFilterComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }

  $$ProfilesTableFilterComposer get sourceProfileId {
    final $$ProfilesTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.sourceProfileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableFilterComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$BorrowGroupMapTableOrderingComposer
    extends Composer<_$AppDb, $BorrowGroupMapTable> {
  $$BorrowGroupMapTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get groupName => $composableBuilder(
    column: $table.groupName,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get mode => $composableBuilder(
    column: $table.mode,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get memberIdsJson => $composableBuilder(
    column: $table.memberIdsJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get userSet => $composableBuilder(
    column: $table.userSet,
    builder: (column) => ColumnOrderings(column),
  );

  $$ProfilesTableOrderingComposer get profileId {
    final $$ProfilesTableOrderingComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableOrderingComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }

  $$ProfilesTableOrderingComposer get sourceProfileId {
    final $$ProfilesTableOrderingComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.sourceProfileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableOrderingComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$BorrowGroupMapTableAnnotationComposer
    extends Composer<_$AppDb, $BorrowGroupMapTable> {
  $$BorrowGroupMapTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get groupName =>
      $composableBuilder(column: $table.groupName, builder: (column) => column);

  GeneratedColumn<String> get mode =>
      $composableBuilder(column: $table.mode, builder: (column) => column);

  GeneratedColumn<String> get memberIdsJson => $composableBuilder(
    column: $table.memberIdsJson,
    builder: (column) => column,
  );

  GeneratedColumn<bool> get userSet =>
      $composableBuilder(column: $table.userSet, builder: (column) => column);

  $$ProfilesTableAnnotationComposer get profileId {
    final $$ProfilesTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableAnnotationComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }

  $$ProfilesTableAnnotationComposer get sourceProfileId {
    final $$ProfilesTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.sourceProfileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableAnnotationComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$BorrowGroupMapTableTableManager
    extends
        RootTableManager<
          _$AppDb,
          $BorrowGroupMapTable,
          BorrowGroupMapData,
          $$BorrowGroupMapTableFilterComposer,
          $$BorrowGroupMapTableOrderingComposer,
          $$BorrowGroupMapTableAnnotationComposer,
          $$BorrowGroupMapTableCreateCompanionBuilder,
          $$BorrowGroupMapTableUpdateCompanionBuilder,
          (BorrowGroupMapData, $$BorrowGroupMapTableReferences),
          BorrowGroupMapData,
          PrefetchHooks Function({bool profileId, bool sourceProfileId})
        > {
  $$BorrowGroupMapTableTableManager(_$AppDb db, $BorrowGroupMapTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$BorrowGroupMapTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$BorrowGroupMapTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$BorrowGroupMapTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> profileId = const Value.absent(),
                Value<int> sourceProfileId = const Value.absent(),
                Value<String> groupName = const Value.absent(),
                Value<String> mode = const Value.absent(),
                Value<String?> memberIdsJson = const Value.absent(),
                Value<bool> userSet = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => BorrowGroupMapCompanion(
                profileId: profileId,
                sourceProfileId: sourceProfileId,
                groupName: groupName,
                mode: mode,
                memberIdsJson: memberIdsJson,
                userSet: userSet,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required int profileId,
                required int sourceProfileId,
                required String groupName,
                required String mode,
                Value<String?> memberIdsJson = const Value.absent(),
                Value<bool> userSet = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => BorrowGroupMapCompanion.insert(
                profileId: profileId,
                sourceProfileId: sourceProfileId,
                groupName: groupName,
                mode: mode,
                memberIdsJson: memberIdsJson,
                userSet: userSet,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$BorrowGroupMapTable, BorrowGroupMapData>(table),
                  $$BorrowGroupMapTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback:
              ({profileId = false, sourceProfileId = false}) {
                return PrefetchHooks(
                  db: db,
                  explicitlyWatchedTables: [],
                  addJoins:
                      <
                        T extends TableManagerState<
                          dynamic,
                          dynamic,
                          dynamic,
                          dynamic,
                          dynamic,
                          dynamic,
                          dynamic,
                          dynamic,
                          dynamic,
                          dynamic,
                          dynamic
                        >
                      >(state) {
                        if (profileId) {
                          state = state.withJoin(
                            currentTable: table,
                            currentColumn: table.profileId,
                            referencedTable: $$BorrowGroupMapTableReferences
                                ._profileIdTable(db),
                            referencedColumn: $$BorrowGroupMapTableReferences
                                ._profileIdTable(db)
                                .id,
                          ) as T;
                        }
                        if (sourceProfileId) {
                          state = state.withJoin(
                            currentTable: table,
                            currentColumn: table.sourceProfileId,
                            referencedTable: $$BorrowGroupMapTableReferences
                                ._sourceProfileIdTable(db),
                            referencedColumn: $$BorrowGroupMapTableReferences
                                ._sourceProfileIdTable(db)
                                .id,
                          ) as T;
                        }

                        return state;
                      },
                  getPrefetchedDataCallback: (items) async {
                    return [];
                  },
                );
              },
        ),
      );
}

typedef $$BorrowGroupMapTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDb,
      $BorrowGroupMapTable,
      BorrowGroupMapData,
      $$BorrowGroupMapTableFilterComposer,
      $$BorrowGroupMapTableOrderingComposer,
      $$BorrowGroupMapTableAnnotationComposer,
      $$BorrowGroupMapTableCreateCompanionBuilder,
      $$BorrowGroupMapTableUpdateCompanionBuilder,
      (BorrowGroupMapData, $$BorrowGroupMapTableReferences),
      BorrowGroupMapData,
      PrefetchHooks Function({bool profileId, bool sourceProfileId})
    >;
typedef $$AppliedConfigsTableCreateCompanionBuilder =
    AppliedConfigsCompanion Function({
      Value<int> id,
      required int profileId,
      required int createdAt,
      required String contentHash,
      required String relPath,
      required String status,
      Value<String?> error,
    });
typedef $$AppliedConfigsTableUpdateCompanionBuilder =
    AppliedConfigsCompanion Function({
      Value<int> id,
      Value<int> profileId,
      Value<int> createdAt,
      Value<String> contentHash,
      Value<String> relPath,
      Value<String> status,
      Value<String?> error,
    });

final class $$AppliedConfigsTableReferences
    extends BaseReferences<_$AppDb, $AppliedConfigsTable, AppliedConfig> {
  $$AppliedConfigsTableReferences(
    super.$_db,
    super.$_table,
    super.$_typedResult,
  );

  static $ProfilesTable _profileIdTable(_$AppDb db) =>
      db.profiles.createAlias('applied_configs__profile_id__profiles__id');

  $$ProfilesTableProcessedTableManager get profileId {
    final $_column = $_itemColumn<int>('profile_id')!;

    final manager = $$ProfilesTableTableManager(
      $_db,
      $_db.profiles,
    ).filter((f) => f.id.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_profileIdTable($_db));
    if (item == null) return manager;
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }
}

class $$AppliedConfigsTableFilterComposer
    extends Composer<_$AppDb, $AppliedConfigsTable> {
  $$AppliedConfigsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get contentHash => $composableBuilder(
    column: $table.contentHash,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get relPath => $composableBuilder(
    column: $table.relPath,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get error => $composableBuilder(
    column: $table.error,
    builder: (column) => ColumnFilters(column),
  );

  $$ProfilesTableFilterComposer get profileId {
    final $$ProfilesTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableFilterComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$AppliedConfigsTableOrderingComposer
    extends Composer<_$AppDb, $AppliedConfigsTable> {
  $$AppliedConfigsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get contentHash => $composableBuilder(
    column: $table.contentHash,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get relPath => $composableBuilder(
    column: $table.relPath,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get error => $composableBuilder(
    column: $table.error,
    builder: (column) => ColumnOrderings(column),
  );

  $$ProfilesTableOrderingComposer get profileId {
    final $$ProfilesTableOrderingComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableOrderingComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$AppliedConfigsTableAnnotationComposer
    extends Composer<_$AppDb, $AppliedConfigsTable> {
  $$AppliedConfigsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<int> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);

  GeneratedColumn<String> get contentHash => $composableBuilder(
    column: $table.contentHash,
    builder: (column) => column,
  );

  GeneratedColumn<String> get relPath =>
      $composableBuilder(column: $table.relPath, builder: (column) => column);

  GeneratedColumn<String> get status =>
      $composableBuilder(column: $table.status, builder: (column) => column);

  GeneratedColumn<String> get error =>
      $composableBuilder(column: $table.error, builder: (column) => column);

  $$ProfilesTableAnnotationComposer get profileId {
    final $$ProfilesTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.profileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableAnnotationComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$AppliedConfigsTableTableManager
    extends
        RootTableManager<
          _$AppDb,
          $AppliedConfigsTable,
          AppliedConfig,
          $$AppliedConfigsTableFilterComposer,
          $$AppliedConfigsTableOrderingComposer,
          $$AppliedConfigsTableAnnotationComposer,
          $$AppliedConfigsTableCreateCompanionBuilder,
          $$AppliedConfigsTableUpdateCompanionBuilder,
          (AppliedConfig, $$AppliedConfigsTableReferences),
          AppliedConfig,
          PrefetchHooks Function({bool profileId})
        > {
  $$AppliedConfigsTableTableManager(_$AppDb db, $AppliedConfigsTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$AppliedConfigsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$AppliedConfigsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$AppliedConfigsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<int> profileId = const Value.absent(),
                Value<int> createdAt = const Value.absent(),
                Value<String> contentHash = const Value.absent(),
                Value<String> relPath = const Value.absent(),
                Value<String> status = const Value.absent(),
                Value<String?> error = const Value.absent(),
              }) => AppliedConfigsCompanion(
                id: id,
                profileId: profileId,
                createdAt: createdAt,
                contentHash: contentHash,
                relPath: relPath,
                status: status,
                error: error,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required int profileId,
                required int createdAt,
                required String contentHash,
                required String relPath,
                required String status,
                Value<String?> error = const Value.absent(),
              }) => AppliedConfigsCompanion.insert(
                id: id,
                profileId: profileId,
                createdAt: createdAt,
                contentHash: contentHash,
                relPath: relPath,
                status: status,
                error: error,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$AppliedConfigsTable, AppliedConfig>(table),
                  $$AppliedConfigsTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: ({profileId = false}) {
            return PrefetchHooks(
              db: db,
              explicitlyWatchedTables: [],
              addJoins:
                  <
                    T extends TableManagerState<
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic
                    >
                  >(state) {
                    if (profileId) {
                      state = state.withJoin(
                        currentTable: table,
                        currentColumn: table.profileId,
                        referencedTable: $$AppliedConfigsTableReferences
                            ._profileIdTable(db),
                        referencedColumn: $$AppliedConfigsTableReferences
                            ._profileIdTable(db)
                            .id,
                      ) as T;
                    }

                    return state;
                  },
              getPrefetchedDataCallback: (items) async {
                return [];
              },
            );
          },
        ),
      );
}

typedef $$AppliedConfigsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDb,
      $AppliedConfigsTable,
      AppliedConfig,
      $$AppliedConfigsTableFilterComposer,
      $$AppliedConfigsTableOrderingComposer,
      $$AppliedConfigsTableAnnotationComposer,
      $$AppliedConfigsTableCreateCompanionBuilder,
      $$AppliedConfigsTableUpdateCompanionBuilder,
      (AppliedConfig, $$AppliedConfigsTableReferences),
      AppliedConfig,
      PrefetchHooks Function({bool profileId})
    >;
typedef $$LibraryPicksTableCreateCompanionBuilder =
    LibraryPicksCompanion Function({Value<int> nodeId, Value<int> sortOrder});
typedef $$LibraryPicksTableUpdateCompanionBuilder =
    LibraryPicksCompanion Function({Value<int> nodeId, Value<int> sortOrder});

final class $$LibraryPicksTableReferences
    extends BaseReferences<_$AppDb, $LibraryPicksTable, LibraryPick> {
  $$LibraryPicksTableReferences(super.$_db, super.$_table, super.$_typedResult);

  static $NodesTable _nodeIdTable(_$AppDb db) =>
      db.nodes.createAlias('library_picks__node_id__nodes__id');

  $$NodesTableProcessedTableManager get nodeId {
    final $_column = $_itemColumn<int>('node_id')!;

    final manager = $$NodesTableTableManager(
      $_db,
      $_db.nodes,
    ).filter((f) => f.id.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_nodeIdTable($_db));
    if (item == null) return manager;
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }
}

class $$LibraryPicksTableFilterComposer
    extends Composer<_$AppDb, $LibraryPicksTable> {
  $$LibraryPicksTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get sortOrder => $composableBuilder(
    column: $table.sortOrder,
    builder: (column) => ColumnFilters(column),
  );

  $$NodesTableFilterComposer get nodeId {
    final $$NodesTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.nodeId,
      referencedTable: $db.nodes,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$NodesTableFilterComposer(
            $db: $db,
            $table: $db.nodes,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$LibraryPicksTableOrderingComposer
    extends Composer<_$AppDb, $LibraryPicksTable> {
  $$LibraryPicksTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get sortOrder => $composableBuilder(
    column: $table.sortOrder,
    builder: (column) => ColumnOrderings(column),
  );

  $$NodesTableOrderingComposer get nodeId {
    final $$NodesTableOrderingComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.nodeId,
      referencedTable: $db.nodes,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$NodesTableOrderingComposer(
            $db: $db,
            $table: $db.nodes,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$LibraryPicksTableAnnotationComposer
    extends Composer<_$AppDb, $LibraryPicksTable> {
  $$LibraryPicksTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get sortOrder =>
      $composableBuilder(column: $table.sortOrder, builder: (column) => column);

  $$NodesTableAnnotationComposer get nodeId {
    final $$NodesTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.nodeId,
      referencedTable: $db.nodes,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$NodesTableAnnotationComposer(
            $db: $db,
            $table: $db.nodes,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$LibraryPicksTableTableManager
    extends
        RootTableManager<
          _$AppDb,
          $LibraryPicksTable,
          LibraryPick,
          $$LibraryPicksTableFilterComposer,
          $$LibraryPicksTableOrderingComposer,
          $$LibraryPicksTableAnnotationComposer,
          $$LibraryPicksTableCreateCompanionBuilder,
          $$LibraryPicksTableUpdateCompanionBuilder,
          (LibraryPick, $$LibraryPicksTableReferences),
          LibraryPick,
          PrefetchHooks Function({bool nodeId})
        > {
  $$LibraryPicksTableTableManager(_$AppDb db, $LibraryPicksTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$LibraryPicksTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$LibraryPicksTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$LibraryPicksTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback: ({
            Value<int> nodeId = const Value.absent(),
            Value<int> sortOrder = const Value.absent(),
          }) => LibraryPicksCompanion(nodeId: nodeId, sortOrder: sortOrder),
          createCompanionCallback:
              ({
                Value<int> nodeId = const Value.absent(),
                Value<int> sortOrder = const Value.absent(),
              }) => LibraryPicksCompanion.insert(
                nodeId: nodeId,
                sortOrder: sortOrder,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$LibraryPicksTable, LibraryPick>(table),
                  $$LibraryPicksTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: ({nodeId = false}) {
            return PrefetchHooks(
              db: db,
              explicitlyWatchedTables: [],
              addJoins:
                  <
                    T extends TableManagerState<
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic
                    >
                  >(state) {
                    if (nodeId) {
                      state = state.withJoin(
                        currentTable: table,
                        currentColumn: table.nodeId,
                        referencedTable: $$LibraryPicksTableReferences
                            ._nodeIdTable(db),
                        referencedColumn: $$LibraryPicksTableReferences
                            ._nodeIdTable(db)
                            .id,
                      ) as T;
                    }

                    return state;
                  },
              getPrefetchedDataCallback: (items) async {
                return [];
              },
            );
          },
        ),
      );
}

typedef $$LibraryPicksTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDb,
      $LibraryPicksTable,
      LibraryPick,
      $$LibraryPicksTableFilterComposer,
      $$LibraryPicksTableOrderingComposer,
      $$LibraryPicksTableAnnotationComposer,
      $$LibraryPicksTableCreateCompanionBuilder,
      $$LibraryPicksTableUpdateCompanionBuilder,
      (LibraryPick, $$LibraryPicksTableReferences),
      LibraryPick,
      PrefetchHooks Function({bool nodeId})
    >;
typedef $$ProxifierRulesTableCreateCompanionBuilder =
    ProxifierRulesCompanion Function({
      Value<int> id,
      Value<String> name,
      required String matchKind,
      required String pattern,
      Value<bool> children,
      Value<String> protocols,
      required String action,
      Value<int?> targetProfileId,
      Value<String?> targetGroup,
      Value<bool> enabled,
      Value<int> sortOrder,
    });
typedef $$ProxifierRulesTableUpdateCompanionBuilder =
    ProxifierRulesCompanion Function({
      Value<int> id,
      Value<String> name,
      Value<String> matchKind,
      Value<String> pattern,
      Value<bool> children,
      Value<String> protocols,
      Value<String> action,
      Value<int?> targetProfileId,
      Value<String?> targetGroup,
      Value<bool> enabled,
      Value<int> sortOrder,
    });

final class $$ProxifierRulesTableReferences
    extends BaseReferences<_$AppDb, $ProxifierRulesTable, ProxifierRule> {
  $$ProxifierRulesTableReferences(
    super.$_db,
    super.$_table,
    super.$_typedResult,
  );

  static $ProfilesTable _targetProfileIdTable(_$AppDb db) => db.profiles
      .createAlias('proxifier_rules__target_profile_id__profiles__id');

  $$ProfilesTableProcessedTableManager? get targetProfileId {
    final $_column = $_itemColumn<int>('target_profile_id');
    if ($_column == null) return null;
    final manager = $$ProfilesTableTableManager(
      $_db,
      $_db.profiles,
    ).filter((f) => f.id.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_targetProfileIdTable($_db));
    if (item == null) return manager;
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }
}

class $$ProxifierRulesTableFilterComposer
    extends Composer<_$AppDb, $ProxifierRulesTable> {
  $$ProxifierRulesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get matchKind => $composableBuilder(
    column: $table.matchKind,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get pattern => $composableBuilder(
    column: $table.pattern,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get children => $composableBuilder(
    column: $table.children,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get protocols => $composableBuilder(
    column: $table.protocols,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get action => $composableBuilder(
    column: $table.action,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get targetGroup => $composableBuilder(
    column: $table.targetGroup,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get enabled => $composableBuilder(
    column: $table.enabled,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get sortOrder => $composableBuilder(
    column: $table.sortOrder,
    builder: (column) => ColumnFilters(column),
  );

  $$ProfilesTableFilterComposer get targetProfileId {
    final $$ProfilesTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.targetProfileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableFilterComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$ProxifierRulesTableOrderingComposer
    extends Composer<_$AppDb, $ProxifierRulesTable> {
  $$ProxifierRulesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get matchKind => $composableBuilder(
    column: $table.matchKind,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get pattern => $composableBuilder(
    column: $table.pattern,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get children => $composableBuilder(
    column: $table.children,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get protocols => $composableBuilder(
    column: $table.protocols,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get action => $composableBuilder(
    column: $table.action,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get targetGroup => $composableBuilder(
    column: $table.targetGroup,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get enabled => $composableBuilder(
    column: $table.enabled,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get sortOrder => $composableBuilder(
    column: $table.sortOrder,
    builder: (column) => ColumnOrderings(column),
  );

  $$ProfilesTableOrderingComposer get targetProfileId {
    final $$ProfilesTableOrderingComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.targetProfileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableOrderingComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$ProxifierRulesTableAnnotationComposer
    extends Composer<_$AppDb, $ProxifierRulesTable> {
  $$ProxifierRulesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get name =>
      $composableBuilder(column: $table.name, builder: (column) => column);

  GeneratedColumn<String> get matchKind =>
      $composableBuilder(column: $table.matchKind, builder: (column) => column);

  GeneratedColumn<String> get pattern =>
      $composableBuilder(column: $table.pattern, builder: (column) => column);

  GeneratedColumn<bool> get children =>
      $composableBuilder(column: $table.children, builder: (column) => column);

  GeneratedColumn<String> get protocols =>
      $composableBuilder(column: $table.protocols, builder: (column) => column);

  GeneratedColumn<String> get action =>
      $composableBuilder(column: $table.action, builder: (column) => column);

  GeneratedColumn<String> get targetGroup => $composableBuilder(
    column: $table.targetGroup,
    builder: (column) => column,
  );

  GeneratedColumn<bool> get enabled =>
      $composableBuilder(column: $table.enabled, builder: (column) => column);

  GeneratedColumn<int> get sortOrder =>
      $composableBuilder(column: $table.sortOrder, builder: (column) => column);

  $$ProfilesTableAnnotationComposer get targetProfileId {
    final $$ProfilesTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.targetProfileId,
      referencedTable: $db.profiles,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$ProfilesTableAnnotationComposer(
            $db: $db,
            $table: $db.profiles,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$ProxifierRulesTableTableManager
    extends
        RootTableManager<
          _$AppDb,
          $ProxifierRulesTable,
          ProxifierRule,
          $$ProxifierRulesTableFilterComposer,
          $$ProxifierRulesTableOrderingComposer,
          $$ProxifierRulesTableAnnotationComposer,
          $$ProxifierRulesTableCreateCompanionBuilder,
          $$ProxifierRulesTableUpdateCompanionBuilder,
          (ProxifierRule, $$ProxifierRulesTableReferences),
          ProxifierRule,
          PrefetchHooks Function({bool targetProfileId})
        > {
  $$ProxifierRulesTableTableManager(_$AppDb db, $ProxifierRulesTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$ProxifierRulesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$ProxifierRulesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$ProxifierRulesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<String> name = const Value.absent(),
                Value<String> matchKind = const Value.absent(),
                Value<String> pattern = const Value.absent(),
                Value<bool> children = const Value.absent(),
                Value<String> protocols = const Value.absent(),
                Value<String> action = const Value.absent(),
                Value<int?> targetProfileId = const Value.absent(),
                Value<String?> targetGroup = const Value.absent(),
                Value<bool> enabled = const Value.absent(),
                Value<int> sortOrder = const Value.absent(),
              }) => ProxifierRulesCompanion(
                id: id,
                name: name,
                matchKind: matchKind,
                pattern: pattern,
                children: children,
                protocols: protocols,
                action: action,
                targetProfileId: targetProfileId,
                targetGroup: targetGroup,
                enabled: enabled,
                sortOrder: sortOrder,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<String> name = const Value.absent(),
                required String matchKind,
                required String pattern,
                Value<bool> children = const Value.absent(),
                Value<String> protocols = const Value.absent(),
                required String action,
                Value<int?> targetProfileId = const Value.absent(),
                Value<String?> targetGroup = const Value.absent(),
                Value<bool> enabled = const Value.absent(),
                Value<int> sortOrder = const Value.absent(),
              }) => ProxifierRulesCompanion.insert(
                id: id,
                name: name,
                matchKind: matchKind,
                pattern: pattern,
                children: children,
                protocols: protocols,
                action: action,
                targetProfileId: targetProfileId,
                targetGroup: targetGroup,
                enabled: enabled,
                sortOrder: sortOrder,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$ProxifierRulesTable, ProxifierRule>(table),
                  $$ProxifierRulesTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: ({targetProfileId = false}) {
            return PrefetchHooks(
              db: db,
              explicitlyWatchedTables: [],
              addJoins:
                  <
                    T extends TableManagerState<
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic
                    >
                  >(state) {
                    if (targetProfileId) {
                      state = state.withJoin(
                        currentTable: table,
                        currentColumn: table.targetProfileId,
                        referencedTable: $$ProxifierRulesTableReferences
                            ._targetProfileIdTable(db),
                        referencedColumn: $$ProxifierRulesTableReferences
                            ._targetProfileIdTable(db)
                            .id,
                      ) as T;
                    }

                    return state;
                  },
              getPrefetchedDataCallback: (items) async {
                return [];
              },
            );
          },
        ),
      );
}

typedef $$ProxifierRulesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDb,
      $ProxifierRulesTable,
      ProxifierRule,
      $$ProxifierRulesTableFilterComposer,
      $$ProxifierRulesTableOrderingComposer,
      $$ProxifierRulesTableAnnotationComposer,
      $$ProxifierRulesTableCreateCompanionBuilder,
      $$ProxifierRulesTableUpdateCompanionBuilder,
      (ProxifierRule, $$ProxifierRulesTableReferences),
      ProxifierRule,
      PrefetchHooks Function({bool targetProfileId})
    >;
typedef $$TrafficUsageHoursTableCreateCompanionBuilder =
    TrafficUsageHoursCompanion Function({
      required String day,
      required int hour,
      Value<int> upload,
      Value<int> download,
      Value<int> rowid,
    });
typedef $$TrafficUsageHoursTableUpdateCompanionBuilder =
    TrafficUsageHoursCompanion Function({
      Value<String> day,
      Value<int> hour,
      Value<int> upload,
      Value<int> download,
      Value<int> rowid,
    });

class $$TrafficUsageHoursTableFilterComposer
    extends Composer<_$AppDb, $TrafficUsageHoursTable> {
  $$TrafficUsageHoursTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get day => $composableBuilder(
    column: $table.day,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get hour => $composableBuilder(
    column: $table.hour,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get upload => $composableBuilder(
    column: $table.upload,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get download => $composableBuilder(
    column: $table.download,
    builder: (column) => ColumnFilters(column),
  );
}

class $$TrafficUsageHoursTableOrderingComposer
    extends Composer<_$AppDb, $TrafficUsageHoursTable> {
  $$TrafficUsageHoursTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get day => $composableBuilder(
    column: $table.day,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get hour => $composableBuilder(
    column: $table.hour,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get upload => $composableBuilder(
    column: $table.upload,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get download => $composableBuilder(
    column: $table.download,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$TrafficUsageHoursTableAnnotationComposer
    extends Composer<_$AppDb, $TrafficUsageHoursTable> {
  $$TrafficUsageHoursTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get day =>
      $composableBuilder(column: $table.day, builder: (column) => column);

  GeneratedColumn<int> get hour =>
      $composableBuilder(column: $table.hour, builder: (column) => column);

  GeneratedColumn<int> get upload =>
      $composableBuilder(column: $table.upload, builder: (column) => column);

  GeneratedColumn<int> get download =>
      $composableBuilder(column: $table.download, builder: (column) => column);
}

class $$TrafficUsageHoursTableTableManager
    extends
        RootTableManager<
          _$AppDb,
          $TrafficUsageHoursTable,
          TrafficUsageHour,
          $$TrafficUsageHoursTableFilterComposer,
          $$TrafficUsageHoursTableOrderingComposer,
          $$TrafficUsageHoursTableAnnotationComposer,
          $$TrafficUsageHoursTableCreateCompanionBuilder,
          $$TrafficUsageHoursTableUpdateCompanionBuilder,
          (
            TrafficUsageHour,
            BaseReferences<_$AppDb, $TrafficUsageHoursTable, TrafficUsageHour>,
          ),
          TrafficUsageHour,
          PrefetchHooks Function()
        > {
  $$TrafficUsageHoursTableTableManager(
    _$AppDb db,
    $TrafficUsageHoursTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$TrafficUsageHoursTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$TrafficUsageHoursTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$TrafficUsageHoursTableAnnotationComposer(
                $db: db,
                $table: table,
              ),
          updateCompanionCallback:
              ({
                Value<String> day = const Value.absent(),
                Value<int> hour = const Value.absent(),
                Value<int> upload = const Value.absent(),
                Value<int> download = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => TrafficUsageHoursCompanion(
                day: day,
                hour: hour,
                upload: upload,
                download: download,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String day,
                required int hour,
                Value<int> upload = const Value.absent(),
                Value<int> download = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => TrafficUsageHoursCompanion.insert(
                day: day,
                hour: hour,
                upload: upload,
                download: download,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$TrafficUsageHoursTable, TrafficUsageHour>(table),
                  BaseReferences<
                    _$AppDb,
                    $TrafficUsageHoursTable,
                    TrafficUsageHour
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$TrafficUsageHoursTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDb,
      $TrafficUsageHoursTable,
      TrafficUsageHour,
      $$TrafficUsageHoursTableFilterComposer,
      $$TrafficUsageHoursTableOrderingComposer,
      $$TrafficUsageHoursTableAnnotationComposer,
      $$TrafficUsageHoursTableCreateCompanionBuilder,
      $$TrafficUsageHoursTableUpdateCompanionBuilder,
      (
        TrafficUsageHour,
        BaseReferences<_$AppDb, $TrafficUsageHoursTable, TrafficUsageHour>,
      ),
      TrafficUsageHour,
      PrefetchHooks Function()
    >;
typedef $$TrafficUsageStateTableCreateCompanionBuilder =
    TrafficUsageStateCompanion Function({
      Value<int> id,
      required int upload,
      required int download,
    });
typedef $$TrafficUsageStateTableUpdateCompanionBuilder =
    TrafficUsageStateCompanion Function({
      Value<int> id,
      Value<int> upload,
      Value<int> download,
    });

class $$TrafficUsageStateTableFilterComposer
    extends Composer<_$AppDb, $TrafficUsageStateTable> {
  $$TrafficUsageStateTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get upload => $composableBuilder(
    column: $table.upload,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get download => $composableBuilder(
    column: $table.download,
    builder: (column) => ColumnFilters(column),
  );
}

class $$TrafficUsageStateTableOrderingComposer
    extends Composer<_$AppDb, $TrafficUsageStateTable> {
  $$TrafficUsageStateTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get upload => $composableBuilder(
    column: $table.upload,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get download => $composableBuilder(
    column: $table.download,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$TrafficUsageStateTableAnnotationComposer
    extends Composer<_$AppDb, $TrafficUsageStateTable> {
  $$TrafficUsageStateTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<int> get upload =>
      $composableBuilder(column: $table.upload, builder: (column) => column);

  GeneratedColumn<int> get download =>
      $composableBuilder(column: $table.download, builder: (column) => column);
}

class $$TrafficUsageStateTableTableManager
    extends
        RootTableManager<
          _$AppDb,
          $TrafficUsageStateTable,
          TrafficUsageStateData,
          $$TrafficUsageStateTableFilterComposer,
          $$TrafficUsageStateTableOrderingComposer,
          $$TrafficUsageStateTableAnnotationComposer,
          $$TrafficUsageStateTableCreateCompanionBuilder,
          $$TrafficUsageStateTableUpdateCompanionBuilder,
          (
            TrafficUsageStateData,
            BaseReferences<
              _$AppDb,
              $TrafficUsageStateTable,
              TrafficUsageStateData
            >,
          ),
          TrafficUsageStateData,
          PrefetchHooks Function()
        > {
  $$TrafficUsageStateTableTableManager(
    _$AppDb db,
    $TrafficUsageStateTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$TrafficUsageStateTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$TrafficUsageStateTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$TrafficUsageStateTableAnnotationComposer(
                $db: db,
                $table: table,
              ),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<int> upload = const Value.absent(),
                Value<int> download = const Value.absent(),
              }) => TrafficUsageStateCompanion(
                id: id,
                upload: upload,
                download: download,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required int upload,
                required int download,
              }) => TrafficUsageStateCompanion.insert(
                id: id,
                upload: upload,
                download: download,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$TrafficUsageStateTable, TrafficUsageStateData>(
                    table,
                  ),
                  BaseReferences<
                    _$AppDb,
                    $TrafficUsageStateTable,
                    TrafficUsageStateData
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$TrafficUsageStateTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDb,
      $TrafficUsageStateTable,
      TrafficUsageStateData,
      $$TrafficUsageStateTableFilterComposer,
      $$TrafficUsageStateTableOrderingComposer,
      $$TrafficUsageStateTableAnnotationComposer,
      $$TrafficUsageStateTableCreateCompanionBuilder,
      $$TrafficUsageStateTableUpdateCompanionBuilder,
      (
        TrafficUsageStateData,
        BaseReferences<_$AppDb, $TrafficUsageStateTable, TrafficUsageStateData>,
      ),
      TrafficUsageStateData,
      PrefetchHooks Function()
    >;

class $AppDbManager {
  final _$AppDb _db;
  $AppDbManager(this._db);
  $$ProfilesTableTableManager get profiles =>
      $$ProfilesTableTableManager(_db, _db.profiles);
  $$NodesTableTableManager get nodes =>
      $$NodesTableTableManager(_db, _db.nodes);
  $$GroupsTableTableManager get groups =>
      $$GroupsTableTableManager(_db, _db.groups);
  $$GroupAdditionsTableTableManager get groupAdditions =>
      $$GroupAdditionsTableTableManager(_db, _db.groupAdditions);
  $$SelectionsTableTableManager get selections =>
      $$SelectionsTableTableManager(_db, _db.selections);
  $$RulesTableTableManager get rules =>
      $$RulesTableTableManager(_db, _db.rules);
  $$ProvidersTableTableManager get providers =>
      $$ProvidersTableTableManager(_db, _db.providers);
  $$OverridesTableTableManager get overrides =>
      $$OverridesTableTableManager(_db, _db.overrides);
  $$BorrowGroupMapTableTableManager get borrowGroupMap =>
      $$BorrowGroupMapTableTableManager(_db, _db.borrowGroupMap);
  $$AppliedConfigsTableTableManager get appliedConfigs =>
      $$AppliedConfigsTableTableManager(_db, _db.appliedConfigs);
  $$LibraryPicksTableTableManager get libraryPicks =>
      $$LibraryPicksTableTableManager(_db, _db.libraryPicks);
  $$ProxifierRulesTableTableManager get proxifierRules =>
      $$ProxifierRulesTableTableManager(_db, _db.proxifierRules);
  $$TrafficUsageHoursTableTableManager get trafficUsageHours =>
      $$TrafficUsageHoursTableTableManager(_db, _db.trafficUsageHours);
  $$TrafficUsageStateTableTableManager get trafficUsageState =>
      $$TrafficUsageStateTableTableManager(_db, _db.trafficUsageState);
}
