import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/app_state.dart';
import '../app/backup.dart';
import '../app/providers.dart';
import '../app/webdav.dart';
import 'common.dart';
import 'prism_bar.dart';
import 'page_chrome.dart';
import '../l10n/l10n.dart';
import 'adaptive.dart';
import 'prism_tiles.dart';

/// F-SET-8: encrypted backup and restore onto a fresh install (local + WebDAV).
class BackupPage extends ConsumerStatefulWidget {
  const BackupPage({super.key});
  @override
  ConsumerState<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends ConsumerState<BackupPage> {
  bool _busy = false;
  String? _busyText;

  WebDavConfig _webdavConfig(AppState s) => WebDavConfig(
        url: s.settings.webdavUrl,
        username: s.settings.webdavUser,
        password: s.settings.webdavPass,
        path: s.settings.webdavPath,
        allowInsecureHttp: s.settings.webdavAllowHttp,
      );

  Future<void> _export() async {
    final s = ref.read(appStateProvider);
    final pass = await _askNewPassphrase();
    if (pass == null || !mounted) return; // cancelled
    setState(() {
      _busy = true;
      _busyText = tr('正在生成备份...');
    });
    File? tempFile;
    try {
      tempFile = await s.exportBackup(passphrase: pass.isEmpty ? null : pass);
      final stamp = DateTime.now().toIso8601String().substring(0, 10);
      final name = 'MimoX-$stamp.${pass.isEmpty ? 'zip' : 'mimoxbak'}';
      final bytes = await tempFile.readAsBytes();
      // The picker writes the bytes itself (SAF on Android, a save dialog on desktop).
      final saved = await s.suspendLightweight(
        () => FilePicker.saveFile(
          dialogTitle: tr('保存备份'),
          fileName: name,
          bytes: bytes,
        ),
      );
      if (mounted) snack(context, saved == null ? tr('已取消') : tr('备份已保存'));
    } catch (e) {
      if (mounted) snack(context, tr('备份失败：{0}', [e]));
    } finally {
      if (tempFile != null) {
        try {
          if (await tempFile.exists()) await tempFile.delete();
        } catch (_) {}
      }
      if (mounted) {
        setState(() {
          _busy = false;
          _busyText = null;
        });
      }
    }
  }

  /// Empty string = no encryption (after an explicit warning); null = cancel.
  /// When [requireEncryption] is true (WebDAV cloud sync), plaintext is forbidden.
  Future<String?> _askNewPassphrase({
    bool requireEncryption = false,
    String? title,
    String? okLabel,
  }) async {
    final a = TextEditingController();
    final b = TextEditingController();
    var encrypt = true;
    String? err;
    try {
      return await prism.showFloatingDialog<String>(
        context: context,
        child: StatefulBuilder(
          builder: (c, set) => prism.AlertDialog(
            title: title ?? tr('备份'),
            hasFields: true,
            actions: [
              prism.TextButton(
                onPressed: () => Navigator.pop(c),
                child: Text(tr('取消')),
              ),
              prism.FilledButton(
                onPressed: () {
                  if (!requireEncryption && !encrypt) return Navigator.pop(c, '');
                  if (a.text.length < 6) {
                    return set(() => err = tr('口令至少 6 个字符'));
                  }
                  if (a.text != b.text) {
                    return set(() => err = tr('两次输入不一样'));
                  }
                  Navigator.pop(c, a.text);
                },
                child: Text(okLabel ?? tr('导出')),
              ),
            ],
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    requireEncryption
                        ? tr('云端同步始终使用 AES-256-GCM 加密（Argon2id 派生口令），不会上传明文；请牢记口令。')
                        : tr('备份里有订阅地址、节点密码和私钥，请妥善保管。'),
                  ),
                  if (!requireEncryption)
                    PrismSwitchTile(
                      title: Text(tr('加密（推荐）')),
                      subtitle: Text(tr('AES-256-GCM，口令经 Argon2id 派生；忘记口令就无法恢复')),
                      value: encrypt,
                      onChanged: (v) => set(() => encrypt = v),
                    ),
                  if (encrypt || requireEncryption) ...[
                    prism.TextField(
                      controller: a,
                      obscureText: true,
                      decoration: prism.InputDecoration(hintText: tr('口令')),
                    ),
                    prism.TextField(
                      controller: b,
                      obscureText: true,
                      decoration: prism.InputDecoration(
                        hintText: tr('再输一次'),
                        errorText: err,
                      ),
                    ),
                  ] else
                    Text(
                      tr('不加密的备份任何人拿到都能读取全部节点和订阅。'),
                      style: TextStyle(color: Theme.of(c).colorScheme.error),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    } finally {
      a.dispose();
      b.dispose();
    }
  }

  Future<void> _import() async {
    final s = ref.read(appStateProvider);
    final file = await s.suspendLightweight(
      () => FilePicker.pickFile(dialogTitle: tr('选择备份')),
    );
    if (file == null) return;
    final bytes = await file.readAsBytes();
    if (!mounted) return;
    await _restoreFromBytes(s, bytes);
  }

  Future<void> _restoreFromBytes(
    AppState s,
    List<int> bytes, {
    WebDavConfig? preserveWebDav,
    bool requireSealed = false,
  }) async {
    if (requireSealed && !AppState.isSealedBackup(bytes)) {
      snack(context, tr('云端文件不是加密的 .mimoxbak 备份，已拒绝恢复'));
      return;
    }
    String? pass;
    if (AppState.isSealedBackup(bytes)) {
      pass = await promptText(
        context,
        tr('输入备份口令'),
        ok: tr('解密'),
        obscure: true,
      );
      if (pass == null || !mounted) return;
    }
    setState(() {
      _busy = true;
      _busyText = tr('正在解密并校验备份...');
    });
    BackupContents c;
    try {
      c = await s.readBackupBytes(
        bytes,
        passphrase: pass,
        requireSealed: requireSealed,
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyText = null;
        });
        snack(context, '$e');
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _busyText = null;
    });
    final ok = await confirm(
      context,
      tr('用这个备份替换现在的全部数据？'),
      tr(
        '备份时间：{0}\n配置 {1} 个 · 节点 {2} 个 · 覆写 {3} 个 · 规则 {4} 条\n\n现在的配置、节点、覆写和设置都会被替换，连接会断开。',
        [
          c.manifest['created'] ?? '?',
          c.count('profiles'),
          c.count('nodes'),
          c.count('overrides'),
          c.count('rules'),
        ],
      ),
      ok: tr('恢复'),
      danger: true,
    );
    if (!ok || !mounted) return;
    setState(() {
      _busy = true;
      _busyText = tr('正在恢复数据...');
    });
    try {
      await s.restore(c);
      if (preserveWebDav != null && s.lastError == null) {
        if (s.settings.webdavUrl.isEmpty) {
          s.settings.webdavUrl = preserveWebDav.url;
          s.settings.webdavUser = preserveWebDav.username;
          s.settings.webdavPass = preserveWebDav.password;
          s.settings.webdavPath = preserveWebDav.effectivePath;
          s.settings.webdavAllowHttp = preserveWebDav.allowInsecureHttp;
        }
        s.settings.webdavLastSync = DateTime.now().millisecondsSinceEpoch;
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyText = null;
        });
      }
    }
    if (!mounted) return;
    snack(
      context,
      s.lastError == null ? tr('已恢复，可以重新连接') : tr('恢复失败：{0}', [s.lastError]),
    );
  }

  Future<bool> _configureWebDav(AppState s) async {
    final urlCtl = TextEditingController(text: s.settings.webdavUrl);
    final userCtl = TextEditingController(text: s.settings.webdavUser);
    final passCtl = TextEditingController(text: s.settings.webdavPass);
    final pathCtl = TextEditingController(text: s.settings.webdavPath);
    var allowHttp = s.settings.webdavAllowHttp;
    var obscure = true;
    var testing = false;
    String? statusMsg;
    var statusOk = false;

    WebDavConfig draft() => WebDavConfig(
          url: urlCtl.text.trim(),
          username: userCtl.text.trim(),
          password: passCtl.text,
          path: pathCtl.text.trim().isEmpty
              ? defaultWebDavPath
              : pathCtl.text.trim(),
          allowInsecureHttp: allowHttp,
        );

    try {
      final saved = await prism.showFloatingDialog<bool>(
        context: context,
        child: StatefulBuilder(
          builder: (c, set) => prism.AlertDialog(
            title: tr('配置 WebDAV'),
            hasFields: true,
            actions: [
              prism.TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: Text(tr('取消')),
              ),
              prism.FilledButton(
                onPressed: () {
                  final cfg = draft();
                  if (cfg.url.isNotEmpty) {
                    try {
                      resolveWebDavBase(
                        cfg.url,
                        allowInsecureHttp: cfg.allowInsecureHttp,
                      );
                      normalizeRemoteSegments(cfg.effectivePath);
                    } catch (e) {
                      set(() {
                        statusOk = false;
                        statusMsg = '$e';
                      });
                      return;
                    }
                  }
                  s.settings.webdavUrl = cfg.url;
                  s.settings.webdavUser = cfg.username;
                  s.settings.webdavPass = cfg.password;
                  s.settings.webdavPath = cfg.effectivePath;
                  s.settings.webdavAllowHttp = cfg.allowInsecureHttp;
                  Navigator.pop(c, true);
                },
                child: Text(tr('保存')),
              ),
            ],
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  prism.TextField(
                    controller: urlCtl,
                    keyboardType: TextInputType.url,
                    decoration: prism.InputDecoration(
                      hintText: 'https://dav.jianguoyun.com/dav/',
                    ),
                  ),
                  prism.TextField(
                    controller: userCtl,
                    decoration: prism.InputDecoration(hintText: tr('用户名')),
                  ),
                  prism.TextField(
                    controller: passCtl,
                    obscureText: obscure,
                    decoration: prism.InputDecoration(
                      hintText: tr('密码 / 应用密码'),
                      suffixIcon: prism.IconButton(
                        tooltip: obscure ? tr('显示') : tr('隐藏'),
                        icon: Icon(
                          obscure ? Icons.visibility : Icons.visibility_off,
                        ),
                        onPressed: () => set(() => obscure = !obscure),
                      ),
                    ),
                  ),
                  prism.TextField(
                    controller: pathCtl,
                    decoration: prism.InputDecoration(
                      hintText: tr('远程路径'),
                    ),
                  ),
                  PrismSwitchTile(
                    title: Text(tr('允许不安全的 HTTP')),
                    subtitle: Text(tr('仅建议内网自建 NAS / Alist；公网请始终使用 HTTPS')),
                    value: allowHttp,
                    onChanged: (v) => set(() => allowHttp = v),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      prism.OutlinedButton.icon(
                        onPressed: testing
                            ? null
                            : () async {
                                set(() {
                                  testing = true;
                                  statusMsg = null;
                                });
                                try {
                                  await WebDavClient.testConnection(
                                    draft(),
                                    proxyPort:
                                        s.running ? s.settings.mixedPort : null,
                                  );
                                  if (c.mounted) {
                                    set(() {
                                      statusOk = true;
                                      statusMsg = tr('连接成功');
                                    });
                                  }
                                } catch (e) {
                                  if (c.mounted) {
                                    set(() {
                                      statusOk = false;
                                      statusMsg = '$e';
                                    });
                                  }
                                } finally {
                                  if (c.mounted) set(() => testing = false);
                                }
                              },
                        icon: testing
                            ? const SizedBox.square(
                                dimension: 14,
                                child: prism.ActivityIndicator(size: 14),
                              )
                            : const Icon(Icons.wifi_tethering, size: 18),
                        label: Text(tr('测试连接')),
                      ),
                    ],
                  ),
                  if (statusMsg != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      statusMsg!,
                      style: TextStyle(
                        fontSize: 12,
                        color: statusOk
                            ? Theme.of(c).colorScheme.primary
                            : Theme.of(c).colorScheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
      if (mounted) setState(() {});
      return saved == true;
    } finally {
      urlCtl.dispose();
      userCtl.dispose();
      passCtl.dispose();
      pathCtl.dispose();
    }
  }

  Future<void> _webdavUpload() async {
    final s = ref.read(appStateProvider);
    var cfg = _webdavConfig(s);
    if (!cfg.isConfigured) {
      if (!await _configureWebDav(s) || !mounted) return;
      cfg = _webdavConfig(s);
      if (!cfg.isConfigured) return;
    }
    final pass = await _askNewPassphrase(
      requireEncryption: true,
      title: tr('加密上传到 WebDAV'),
      okLabel: tr('加密上传'),
    );
    if (pass == null || pass.length < 6 || !mounted) return;

    setState(() {
      _busy = true;
      _busyText = tr('正在加密并上传到 WebDAV...');
    });
    File? tempFile;
    try {
      tempFile = await s.exportBackup(passphrase: pass);
      final bytes = await tempFile.readAsBytes();
      if (!AppState.isSealedBackup(bytes)) {
        throw StateError(tr('安全校验失败：仅允许上传加密备份'));
      }
      await WebDavClient.upload(
        cfg,
        bytes,
        proxyPort: s.running ? s.settings.mixedPort : null,
      );
      s.settings.webdavLastSync = DateTime.now().millisecondsSinceEpoch;
      if (mounted) snack(context, tr('已加密上传到 WebDAV'));
    } catch (e) {
      if (mounted) snack(context, tr('WebDAV 上传失败：{0}', [e]));
    } finally {
      if (tempFile != null) {
        try {
          if (await tempFile.exists()) await tempFile.delete();
        } catch (_) {}
      }
      if (mounted) {
        setState(() {
          _busy = false;
          _busyText = null;
        });
      }
    }
  }

  Future<void> _webdavDownload() async {
    final s = ref.read(appStateProvider);
    var cfg = _webdavConfig(s);
    if (!cfg.isConfigured) {
      if (!await _configureWebDav(s) || !mounted) return;
      cfg = _webdavConfig(s);
      if (!cfg.isConfigured) return;
    }
    setState(() {
      _busy = true;
      _busyText = tr('正在从 WebDAV 下载...');
    });
    List<int> bytes;
    try {
      bytes = await WebDavClient.download(
        cfg,
        proxyPort: s.running ? s.settings.mixedPort : null,
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyText = null;
        });
        snack(context, tr('WebDAV 下载失败：{0}', [e]));
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _busyText = null;
    });
    await _restoreFromBytes(s, bytes, preserveWebDav: cfg, requireSealed: true);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    final cfg = _webdavConfig(s);
    final lastSync = s.settings.webdavLastSync;
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;

    return MimoPageScaffold(
      appBar: mimoBar(context, tr('备份与恢复')),
      body: AdaptiveListView(
        children: [
          if (_busy) ...[
            const prism.LinearProgressIndicator(),
            if (_busyText != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Text(
                  _busyText!,
                  style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                ),
              ),
          ],
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text(tr('本地备份'), style: tt.titleSmall),
          ),
          PrismTile(
            leading: const Icon(Icons.upload_file),
            title: Text(tr('导出备份')),
            subtitle: Text(tr('配置、节点、覆写、规则、订阅原文、规则集缓存和设置')),
            onTap: _busy ? null : _export,
          ),
          PrismTile(
            leading: const Icon(Icons.settings_backup_restore),
            title: Text(tr('从备份恢复')),
            subtitle: Text(tr('支持加密（.mimoxbak）和未加密（.zip）的备份；可以在全新安装上恢复')),
            onTap: _busy ? null : _import,
          ),
          const prism.Divider(height: 24),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Text(tr('WebDAV 加密云同步'), style: tt.titleSmall),
          ),
          PrismTile(
            leading: const Icon(Icons.cloud_outlined),
            title: Text(tr('WebDAV 服务器')),
            subtitle: Text(
              cfg.isConfigured
                  ? '${cfg.url} · ${cfg.effectivePath}'
                  : tr('未配置（支持坚果云、Nextcloud、Alist 等）'),
            ),
            trailing: const Icon(Icons.edit_outlined),
            onTap: _busy ? null : () => _configureWebDav(s),
          ),
          PrismTile(
            leading: const Icon(Icons.cloud_upload_outlined),
            title: Text(tr('加密上传到云端')),
            subtitle: Text(
              lastSync > 0
                  ? tr('上次同步：{0} · 始终以 .mimoxbak 加密上传', [fmtTime(lastSync)])
                  : tr('始终使用 AES-256-GCM 加密上传，不上传明文'),
            ),
            onTap: _busy ? null : _webdavUpload,
          ),
          PrismTile(
            leading: const Icon(Icons.cloud_download_outlined),
            title: Text(tr('从云端下载恢复')),
            subtitle: Text(tr('下载云端 .mimoxbak 并用口令解密恢复')),
            onTap: _busy ? null : _webdavDownload,
          ),
        ],
      ),
    );
  }
}
