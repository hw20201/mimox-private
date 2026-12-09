import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../l10n/l10n.dart';
import 'import_page.dart';
import 'capsule/popup.dart' as capsule;
import 'prism_bridge.dart';
import 'glass_style.dart';

/// The configuration page's import entry and its source menu.
class ProfileImportButton extends StatelessWidget {
  const ProfileImportButton({
    super.key,
    required this.enabled,
    required this.supportsCamera,
    required this.onSelected,
  });

  final bool enabled;
  final bool supportsCamera;
  final ValueChanged<ImportStart> onSelected;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final glass = glassControl(prismSchemeOf(context));
    return PrismBridge(
      child: capsule.PopupAnchor(
        targetBuilder: (open) => prism.IconButton(
          onPressed: enabled ? open : null,
          tooltip: tr('导入'),
          icon: const Icon(Icons.add_rounded),
          style: prism.ButtonStyle.from(
            fixedSize: const Size.square(44),
            padding: EdgeInsets.zero,
            iconSize: 24,
            foregroundColor: prismSchemeOf(context).primary,
            disabledForegroundColor: cs.onSurface.withValues(alpha: 0.38),
            backgroundColor: Colors.transparent,
            // The popup starts and lands on regular glass too. Its source
            // capture omits this pane, leaving only the glyph to morph.
            backgroundBuilder: prism.LiquidGlass.buttonBackground((_) => glass),
          ),
        ),
        popupBuilder: (context) => capsule.PopupMenu(
          // Budget for a title and up to two subtitle lines per action. The
          // route still caps the menu at the screen's safe bounds and scrolls.
          maxVisibleItems: (supportsCamera ? 6 : 4) * 3,
          items: [
            if (supportsCamera)
              prism.PopupMenuItem(
                label: tr('扫描二维码'),
                subtitle: tr('用相机扫订阅或节点的二维码'),
                onPressed: () => onSelected(ImportStart.camera),
              ),
            if (supportsCamera)
              prism.PopupMenuItem(
                label: tr('识别图片二维码'),
                subtitle: tr('从相册里的二维码图片识别'),
                onPressed: () => onSelected(ImportStart.image),
              ),
            prism.PopupMenuItem(
              label: tr('从剪贴板导入'),
              subtitle: tr('订阅地址、分享链接或整篇 Clash 配置'),
              onPressed: () => onSelected(ImportStart.clipboard),
            ),
            prism.PopupMenuItem(
              label: tr('从文件导入'),
              subtitle: tr('选择本地 YAML 或文本配置'),
              onPressed: () => onSelected(ImportStart.file),
            ),
            prism.PopupMenuItem(
              label: tr('手动输入'),
              subtitle: tr('粘贴一大段配置文本'),
              onPressed: () => onSelected(ImportStart.manual),
            ),
            prism.PopupMenuItem(
              label: tr('填写节点参数'),
              subtitle: tr('一项一项填节点信息'),
              onPressed: () => onSelected(ImportStart.form),
            ),
          ],
        ),
      ),
    );
  }
}
