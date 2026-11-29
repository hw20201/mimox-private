import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../app/app_state.dart';
import '../app/backup.dart';
import '../app/providers.dart';
import 'common.dart';
import '../l10n/l10n.dart';
import 'adaptive.dart';

/// F-SET-8: encrypted backup and restore onto a fresh install.
class BackupPage extends ConsumerStatefulWidget {
  const BackupPage({super.key});
  @override
  ConsumerState<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends ConsumerState<BackupPage> {
  bool _busy = false;

  Future<void> _export() async {
    final s = ref.read(appStateProvider);
    final pass = await _askNewPassphrase();
    if (pass == null || !mounted) return; // cancelled
    setState(() => _busy = true);
    File? tempFile;
    try {
      tempFile = await s.exportBackup(passphrase: pass.isEmpty ? null : pass);
      final stamp = DateTime.now().toIso8601String().substring(0, 10);
      final name = 'MimoX-$stamp.${pass.isEmpty ? 'zip' : 'mimoxbak'}';
      final bytes = await tempFile.readAsBytes();
      // The picker writes the bytes itself (SAF on Android, a save dialog on desktop).
      final saved = await FilePicker.saveFile(
        dialogTitle: tr('保存备份'),
        fileName: name,
        bytes: bytes,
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
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Empty string = no encryption (after an explicit warning); null = cancel.
  Future<String?> _askNewPassphrase() async {
    final a = TextEditingController();
    final b = TextEditingController();
    var encrypt = true;
    String? err;
    try {
      return await showDialog<String>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text(tr('备份')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(tr('备份里有订阅地址、节点密码和私钥，请妥善保管。')),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(tr('加密（推荐）')),
                  subtitle: Text(tr('AES-256-GCM，口令经 Argon2id 派生；忘记口令就无法恢复')),
                  value: encrypt,
                  onChanged: (v) => set(() => encrypt = v),
                ),
                if (encrypt) ...[
                  TextField(
                    controller: a,
                    obscureText: true,
                    decoration: InputDecoration(labelText: tr('口令')),
                  ),
                  TextField(
                    controller: b,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: tr('再输一次'),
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
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: Text(tr('取消')),
            ),
            FilledButton(
              onPressed: () {
                if (!encrypt) return Navigator.pop(c, '');
                if (a.text.length < 6) return set(() => err = tr('口令至少 6 个字符'));
                if (a.text != b.text) return set(() => err = tr('两次输入不一样'));
                Navigator.pop(c, a.text);
              },
              child: Text(tr('导出')),
            ),
          ],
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
    final file = await FilePicker.pickFile(dialogTitle: tr('选择备份'));
    if (file == null) return;
    final bytes = await file.readAsBytes();
    if (!mounted) return;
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
    setState(() => _busy = true);
    BackupContents c;
    try {
      c = await s.readBackupBytes(bytes, passphrase: pass);
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        snack(context, '$e');
      }
      return;
    }
    if (!mounted) return;
    setState(() => _busy = false);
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
    setState(() => _busy = true);
    try {
      await s.restore(c);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    snack(
      context,
      s.lastError == null ? tr('已恢复，可以重新连接') : tr('恢复失败：{0}', [s.lastError]),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr('备份与恢复'))),
      body: AdaptiveListView(
        children: [
          if (_busy) const LinearProgressIndicator(),
          ListTile(
            leading: const Icon(Icons.upload_file),
            title: Text(tr('导出备份')),
            subtitle: Text(tr('配置、节点、覆写、规则、订阅原文、规则集缓存和设置')),
            enabled: !_busy,
            onTap: _export,
          ),
          ListTile(
            leading: const Icon(Icons.settings_backup_restore),
            title: Text(tr('从备份恢复')),
            subtitle: Text(tr('支持加密（.mimoxbak）和未加密（.zip）的备份；可以在全新安装上恢复')),
            enabled: !_busy,
            onTap: _import,
          ),
        ],
      ),
    );
  }
}
