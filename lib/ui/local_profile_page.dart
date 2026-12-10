import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/providers.dart';
import '../data/custom_repo.dart';
import '../data/db.dart';
import 'common.dart';
import 'prism_bar.dart';
import 'page_chrome.dart';
import 'profiles_page.dart' show showUpdateReport;
import '../l10n/l10n.dart';

/// F-OVR-6: raw YAML editor for local profiles. Saving runs the normal
/// update path (node identity, user data kept, real core check), so a broken
/// edit is refused and the old text stays.
class LocalProfilePage extends ConsumerStatefulWidget {
  const LocalProfilePage({super.key, required this.profile});
  final Profile profile;
  @override
  ConsumerState<LocalProfilePage> createState() => _LocalProfilePageState();
}

class _LocalProfilePageState extends ConsumerState<LocalProfilePage> {
  final _ctl = TextEditingController();
  String? _original;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    ref.read(appStateProvider).repo.rawText(widget.profile.id).then((t) {
      if (!mounted) return;
      setState(() {
        _original = t ?? '';
        _ctl.text = _original!;
      });
    });
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final s = ref.read(appStateProvider);
    setState(() {
      _busy = true;
      _error = null;
    });
    final r = await s.saveLocalYaml(widget.profile.id, _ctl.text);
    if (!mounted) return;
    setState(() => _busy = false);
    if (r == null) {
      setState(() => _error = s.lastError ?? tr('保存失败'));
      return;
    }
    _original = _ctl.text;
    await showUpdateReport(context, s, widget.profile.id, r);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _original == null || _ctl.text == _original,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await confirm(
              context,
              tr('放弃修改？'),
              tr('还没保存的修改会丢失。'),
              ok: tr('放弃'),
              danger: true,
            ) &&
            context.mounted) {
          _original = _ctl.text;
          Navigator.pop(context);
        }
      },
      child: MimoPageScaffold(
        appBar: mimoBar(context, tr('编辑「{0}」', [widget.profile.name]),
          actions: [
            prism.TextButton(
              onPressed: _busy || _original == null ? null : _save,
              child: Text(tr('保存')),
            ),
          ],
        ),
        body: Builder(builder: (context) => Padding(
          padding: MimoPageInsets.padding(context),
          child: _original == null
            ? const Center(child: prism.ActivityIndicator())
            : Column(
                children: [
                  if (_busy) const prism.LinearProgressIndicator(),
                  if (_error != null)
                    MaterialBanner(
                      backgroundColor: Theme.of(context)
                          .colorScheme
                          .errorContainer,
                      content: SelectableText(
                        tr('没有保存，原来的内容保持不变：\n{0}', [_error]),
                      ),
                      actions: [
                        prism.TextButton(
                          onPressed: () => setState(() => _error = null),
                          child: Text(tr('知道了')),
                        ),
                      ],
                    ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: prism.TextField(
                        controller: _ctl,
                        expands: true,
                        maxLines: null,
                        onChanged: (_) => setState(() {}),
                        textAlignVertical: TextAlignVertical.top,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12.5,
                        ),
                        decoration: const prism.InputDecoration(),
                      ),
                    ),
                  ),
                ],
              ),
        )),
      ),
    );
  }
}
