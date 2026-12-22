import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/app_state.dart';
import '../app/update_controller.dart';
import '../app/updater.dart';
import '../app/version.dart';
import '../l10n/l10n.dart';
import '../main.dart' show desktopShell;
import 'common.dart';
import 'prism_tiles.dart';
import 'theme.dart';

/// "A newer version is out": notes, then 稍后 / 跳过此版本 / 立即更新.
Future<void> showUpdateDialog(BuildContext context, AppState s, Release r) =>
    prism.showFloatingDialog<void>(
      context: context,
      dismissible: false,
      child: _UpdateDialog(s: s, r: r),
    );

class _UpdateDialog extends StatelessWidget {
  const _UpdateDialog({required this.s, required this.r});
  final AppState s;
  final Release r;

  Future<void> _install(BuildContext context) async {
    final err = await s.updates.install(
      r,
      proxyPort: s.running ? s.settings.mixedPort : null,
      quitForUpdate: () async {
        await desktopShell?.quit();
        exit(0);
      },
    );
    if (!context.mounted) return;
    if (err == null) {
      Navigator.pop(context);
      return;
    }
    snack(
      context,
      err == 'permission'
          ? tr('请在打开的设置里允许 Acra 安装更新，然后再点一次「立即更新」')
          : tr('更新失败：{0}', [err]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final m = Mimo.of(context);
    return ListenableBuilder(
      listenable: s.updates,
      builder: (context, _) {
        final p = s.updates.progress;
        return PopScope(
          canPop: p == null,
          child: prism.AlertDialog(
            title: tr('有新版本 {0}', [r.version]),
            actions: p != null
                ? const []
                : [
                    prism.TextButton(
                      onPressed: () async {
                        await s.updates.skip(r.version);
                        if (context.mounted) Navigator.pop(context);
                      },
                      child: Text(tr('跳过此版本')),
                    ),
                    prism.TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text(tr('稍后')),
                    ),
                    prism.FilledButton(
                      onPressed: () => _install(context),
                      child: Text(tr('立即更新')),
                    ),
                  ],
            child: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    tr('当前版本 {0}', [appVersion]),
                    style: TextStyle(color: m.muted, fontSize: 13),
                  ),
                  const SizedBox(height: 10),
                  if (r.notes.trim().isNotEmpty)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 260),
                      child: SingleChildScrollView(
                        child: prism.SelectableText(
                          r.notes.trim(),
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                    ),
                  if (p != null) ...[
                    const SizedBox(height: 14),
                    prism.LinearProgressIndicator(value: p > 0 ? p : null),
                    const SizedBox(height: 6),
                    Text(
                      tr('正在下载… {0}%', [(p * 100).round()]),
                      style: TextStyle(color: m.muted, fontSize: 12),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

Future<void> _manageAndroidUpdateCache(BuildContext context, AppState s) async {
  try {
    final info = await s.updates.readAndroidUpdateCache();
    if (!context.mounted) return;
    if (info.totalFiles == 0) {
      snack(context, tr('没有更新包缓存'));
      return;
    }
    final description = tr(
      '缓存占用 {0}（{1} 个文件）；可安全清理 {2} 个旧版 APK（{3}）。新版本和无法识别的文件会保留。',
      [
        fmtBytes(info.totalBytes),
        info.totalFiles,
        info.removableFiles,
        fmtBytes(info.removableBytes),
      ],
    );
    final remove = await prism.showFloatingDialog<bool>(
      context: context,
      child: prism.AlertDialog(
        title: tr('更新包缓存'),
        actions: [
          prism.TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(tr('取消')),
          ),
          if (info.removableFiles > 0)
            prism.FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(tr('清理')),
            ),
        ],
        child: Text(description),
      ),
    );
    if (remove != true || !context.mounted) return;
    final result = await s.updates.clearAndroidUpdateCache();
    if (!context.mounted) return;
    if (result.failedFiles > 0) {
      snack(
        context,
        tr('已清理 {0} 个更新包（{1}），另有 {2} 个文件无法清理。', [
          result.deletedFiles,
          fmtBytes(result.deletedBytes),
          result.failedFiles,
        ]),
      );
    } else if (result.deletedFiles == 0) {
      snack(context, tr('缓存已变化，没有可清理的更新包。'));
    } else {
      snack(
        context,
        tr('已清理 {0} 个更新包，释放 {1}。', [
          result.deletedFiles,
          fmtBytes(result.deletedBytes),
        ]),
      );
    }
  } catch (e) {
    if (context.mounted) snack(context, tr('读取更新包缓存失败：{0}', [e]));
  }
}

/// 设置 → 关于: version, 检查更新, and the on-connect switch.
class UpdateTiles extends StatelessWidget {
  const UpdateTiles({super.key, required this.s, required this.icon});
  final AppState s;
  final Widget Function(IconData) icon;

  @override
  Widget build(BuildContext context) {
    final u = s.updates;
    return ListenableBuilder(
      listenable: u,
      builder: (context, _) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          PrismTile(
            leading: icon(Icons.system_update_alt_rounded),
            title: Text(
              UpdateController.releaseChecksAvailable
                  ? tr('检查更新')
                  : tr('应用内更新暂不可用'),
            ),
            subtitle: Text(
              !UpdateController.releaseChecksAvailable
                  ? tr('当前没有公开更新源；APK 从 GitHub Actions artifact 获取')
                  : u.checking
                  ? tr('正在检查…')
                  : u.error != null
                  ? tr('检查失败：{0}', [u.error])
                  : u.hasUpdate
                  ? tr('有新版本 {0}', [u.latest!.version])
                  : u.latest != null || u.lastChecked != null
                  ? tr('已是最新版本 {0}', [appVersion])
                  : tr('当前版本 {0}', [appVersion]),
            ),
            trailing: u.checking
                ? const SizedBox.square(
                    dimension: 18,
                    child: prism.ActivityIndicator(size: 18),
                  )
                : null,
            onTap: !UpdateController.releaseChecksAvailable || u.checking
                ? null
                : () async {
                    final r = await u.check(
                      proxyPort: s.running ? s.settings.mixedPort : null,
                    );
                    if (!context.mounted) return;
                    if (r != null) {
                      await showUpdateDialog(context, s, r);
                    } else if (u.error == null) {
                      snack(
                        context,
                        u.latest == null
                            ? tr('还没有发布的版本')
                            : tr('已是最新版本 {0}', [appVersion]),
                      );
                    }
                  },
          ),
          PrismSwitchTile(
            leading: icon(Icons.update_rounded),
            title: Text(tr('连接时检查更新')),
            subtitle: Text(
              UpdateController.releaseChecksAvailable
                  ? tr('连接后通过代理检查 GitHub，有新版本时提醒')
                  : tr('当前未配置公开 Release，Actions artifact 需手动下载'),
            ),
            value: u.checkOnConnect,
            onChanged: UpdateController.releaseChecksAvailable
                ? (v) => u.checkOnConnect = v
                : null,
          ),
          if (Platform.isAndroid)
            PrismTile(
              leading: icon(Icons.cleaning_services_rounded),
              title: Text(tr('更新包缓存')),
              subtitle: Text(tr('查看占用并清理已安装或更旧的 APK')),
              onTap: u.progress == null
                  ? () => _manageAndroidUpdateCache(context, s)
                  : null,
            ),
        ],
      ),
    );
  }
}
