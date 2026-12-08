import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/providers.dart';
import '../domain/import_analyzer.dart';
import 'common.dart';
import 'prism_bar.dart';
import 'prism_bridge.dart';
import 'prism_tiles.dart';
import 'theme.dart';
import 'widgets.dart';
import '../l10n/l10n.dart';
import 'adaptive.dart';

/// SPEC §4.1 / F-IMP-8: paste or scan → recognise → preview → confirm.
/// Nothing is downloaded before the user confirms.
/// docs/M3.3.md R5: what the import dial asked for; runs as the page opens.
enum ImportStart { camera, image, clipboard, file, manual, form, deepLink }

bool get canScanCamera => Platform.isAndroid || Platform.isIOS;

class ImportPage extends ConsumerStatefulWidget {
  const ImportPage({super.key, this.initialText, this.initialName, this.start});
  final String? initialText;
  final String? initialName;
  final ImportStart? start;
  @override
  ConsumerState<ImportPage> createState() => _ImportPageState();
}

class _ImportPageState extends ConsumerState<ImportPage> {
  final _text = TextEditingController();
  List<ImportItem> _items = const [];
  final _asProxy = <int>{};

  /// 仅导入 (own node) or 导入并加入节点库.
  bool _addToLibrary = false;

  /// The source action of the import dial is still running.
  late bool _waiting =
      widget.start != null &&
      widget.start != ImportStart.manual &&
      widget.start != ImportStart.form &&
      widget.start != ImportStart.deepLink;

  /// Show the text field for content that came from a scan, image, clipboard or file.
  bool _editing = false;

  bool get _manual =>
      widget.start == null ||
      widget.start == ImportStart.manual ||
      widget.start == ImportStart.form;

  @override
  void initState() {
    super.initState();
    if (widget.initialText != null) {
      _text.text = widget.initialText!;
      _analyze();
    }
    final start = widget.start;
    if (_waiting && start != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        final got = await _run(start);
        if (!mounted) return;
        // Nothing came back (scan cancelled, no file picked, empty clipboard):
        // go back to where the user came from instead of an empty page.
        if (!got && _text.text.trim().isEmpty) {
          Navigator.pop(context);
          return;
        }
        setState(() => _waiting = false);
      });
    }
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<bool> _run(ImportStart start) => switch (start) {
    ImportStart.camera => _scanCamera(),
    ImportStart.image => _scanImage(),
    ImportStart.clipboard => _paste(),
    ImportStart.file => _fromFile(),
    ImportStart.manual ||
    ImportStart.form ||
    ImportStart.deepLink => Future.value(true),
  };

  Future<bool> _paste() async {
    final d = await Clipboard.getData(Clipboard.kTextPlain);
    final v = d?.text?.trim() ?? '';
    if (v.isEmpty) {
      if (mounted) snack(context, tr('剪贴板里没有内容'));
      return false;
    }
    _setText(v);
    return true;
  }

  void _setText(String v) {
    if (!mounted) return;
    _text.text = _text.text.trim().isEmpty ? v : '${_text.text.trim()}\n$v';
    _analyze();
  }

  void _analyze() => setState(() {
    _asProxy.clear();
    _items = analyzeImport(_text.text);
  });

  String? _fileName;

  /// F-IMP-5: a file goes through the same flow as pasted text.
  Future<bool> _fromFile() async {
    final s = ref.read(appStateProvider);
    final f = await s.suspendLightweight(
      () => FilePicker.pickFile(dialogTitle: tr('选择文件')),
    );
    if (f == null) return false;
    final bytes = await f.readAsBytes();
    if (bytes.length > 16 << 20) {
      if (mounted) snack(context, tr('文件太大（超过 16 MB）'));
      return false;
    }
    _fileName = f.name.replaceAll(
      RegExp(r'\.(ya?ml|txt|conf|json|ovpn)$', caseSensitive: false),
      '',
    );
    _setText(utf8.decode(bytes, allowMalformed: true));
    return true;
  }

  /// A whole Clash config becomes a local profile (F-OVR-6).
  Future<void> _saveLocal() async {
    final s = ref.read(appStateProvider);
    final name = await promptText(
      context,
      tr('本地配置名称'),
      initial: _fileName ?? tr('本地配置'),
    );
    if (name == null || name.trim().isEmpty) return;
    final id = await s.createLocalProfile(name.trim(), _text.text);
    if (!mounted) return;
    if (id == null) {
      snack(context, tr('没有保存：{0}', [s.lastError ?? '']));
    } else {
      Navigator.pop(context);
      snack(context, tr('已保存为本地配置「{0}」', [name.trim()]));
    }
  }

  Future<bool> _scanCamera() async {
    final v = await push<String>(context, const _ScannerPage());
    if (v == null) return false;
    _setText(v);
    return true;
  }

  Future<bool> _scanImage() async {
    final s = ref.read(appStateProvider);
    final img = await s.suspendLightweight(
      () => ImagePicker().pickImage(source: ImageSource.gallery),
    );
    if (img == null) return false;
    final ctl = MobileScannerController();
    try {
      final r = await ctl.analyzeImage(img.path);
      final v = r?.barcodes
          .map((b) => b.rawValue)
          .whereType<String>()
          .firstOrNull;
      if (!mounted) return false;
      if (v == null) {
        snack(context, tr('图片里没有找到二维码'));
        return false;
      }
      _setText(v);
      return true;
    } finally {
      await ctl.dispose();
    }
  }

  String get _title => switch (widget.start) {
    ImportStart.camera => tr('扫描二维码'),
    ImportStart.image => tr('识别图片二维码'),
    ImportStart.clipboard => tr('从剪贴板导入'),
    ImportStart.file => tr('从文件导入'),
    ImportStart.deepLink => tr('从链接导入'),
    ImportStart.manual || ImportStart.form => tr('手动输入'),
    null => tr('导入'),
  };

  (IconData, String) get _source => switch (widget.start) {
    ImportStart.camera => (Icons.qr_code_scanner_rounded, tr('二维码内容')),
    ImportStart.image => (Icons.image_search_rounded, tr('图片里的二维码')),
    ImportStart.clipboard => (Icons.content_paste_rounded, tr('剪贴板内容')),
    ImportStart.file => (
      Icons.description_rounded,
      _fileName == null ? tr('文件内容') : tr('文件「{0}」', [_fileName]),
    ),
    ImportStart.deepLink => (
      Icons.link_rounded,
      widget.initialName != null && widget.initialName!.isNotEmpty
          ? tr('外部链接「{0}」', [widget.initialName])
          : tr('外部链接'),
    ),
    _ => (Icons.edit_note_rounded, tr('内容')),
  };

  /// Another scan or image adds to what is already there.
  Future<void> _again() async {
    final start = widget.start;
    if (start != null) await _run(start);
  }

  Widget _textField() => prism.TextField(
    controller: _text,
    maxLines: 8,
    minLines: 4,
    style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
    decoration: prism.InputDecoration(
      contentPadding: const EdgeInsets.all(16),
      hintText: tr(
        '分享链接（可多行）、订阅地址，Clash YAML、Xray/sing-box JSON，或 WireGuard .conf / OpenVPN .ovpn',
      ),
    ),
    onChanged: (_) => _analyze(),
  );

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    final t = Theme.of(context);
    final m = Mimo.of(context);
    final nodes =
        _items.where((i) => i.kind == ImportKind.node).length +
        _items
            .where(
              (i) =>
                  i.kind == ImportKind.ambiguousUrl &&
                  _asProxy.contains(i.line),
            )
            .length +
        _items
            .where((i) => i.kind == ImportKind.xrayJson)
            .fold<int>(0, (a, i) => a + i.xrayJson!.nodes.length) +
        _items
            .where((i) => i.kind == ImportKind.singboxJson)
            .fold<int>(0, (a, i) => a + i.singboxJson!.nodes.length);
    final subs = _items
        .where(
          (i) =>
              i.kind == ImportKind.subscriptionUrl ||
              (i.kind == ImportKind.ambiguousUrl && !_asProxy.contains(i.line)),
        )
        .length;
    final usable = _items.where(
      (i) => const {
        ImportKind.node,
        ImportKind.subscriptionUrl,
        ImportKind.ambiguousUrl,
        ImportKind.xrayJson,
        ImportKind.singboxJson,
      }.contains(i.kind),
    );
    final clash = _items.any((i) => i.kind == ImportKind.clashYaml);
    final hasText = _text.text.trim().isNotEmpty;
    final (srcIcon, srcLabel) = _source;
    final lines = _text.text.trim().split('\n');

    if (_waiting) {
      return PrismBridge(
        child: Scaffold(
          appBar: mimoBar(context, _title),
          body: const Center(child: prism.ActivityIndicator()),
        ),
      );
    }
    return PrismBridge(
      child: Scaffold(
        appBar: mimoBar(context, _title),
        body: AdaptiveListView(
          padding: const EdgeInsets.only(top: 8, bottom: 16),
          children: [
            // Where the content came from.
            if (_manual || _editing)
              SettingsGroup(
                title: tr('内容'),
                children: [
                  Column(
                    children: [
                      _textField(),
                      if (_manual)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
                          child: Row(
                            children: [
                              prism.TextButton.icon(
                                onPressed: _paste,
                                icon: const Icon(
                                  Icons.content_paste_rounded,
                                  size: 18,
                                ),
                                label: Text(tr('粘贴')),
                              ),
                              if (hasText)
                                prism.TextButton.icon(
                                  onPressed: () {
                                    _text.clear();
                                    _analyze();
                                  },
                                  icon: const Icon(
                                    Icons.clear_rounded,
                                    size: 18,
                                  ),
                                  label: Text(tr('清空')),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ],
              )
            else
              SettingsGroup(
                title: srcLabel,
                children: [
                  PrismTile(
                    leading: IconBadge(srcIcon),
                    title: Text(
                      redact(lines.first),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 13,
                      ),
                    ),
                    subtitle: Text(
                      tr('共 {0} 行', [lines.length]),
                      style: TextStyle(color: m.muted, fontSize: 12),
                    ),
                  ),
                  PrismTile(
                    leading: const SizedBox(
                      width: 36,
                      child: Icon(Icons.edit_outlined),
                    ),
                    title: Text(tr('查看或修改文本')),
                    onTap: () => setState(() => _editing = true),
                  ),
                  if (widget.start == ImportStart.camera ||
                      widget.start == ImportStart.image)
                    PrismTile(
                      leading: SizedBox(width: 36, child: Icon(srcIcon)),
                      title: Text(tr('再识别一个')),
                      onTap: _again,
                    ),
                ],
              ),
            // What was recognised.
            if (hasText && _items.isEmpty)
              SettingsGroup(
                children: [
                  PrismTile(
                    leading: IconBadge(
                      Icons.help_outline_rounded,
                      color: t.colorScheme.error,
                    ),
                    title: Text(tr('没有识别到可以导入的内容')),
                  ),
                ],
              )
            else if (_items.isNotEmpty)
              SettingsGroup(
                title: tr('识别结果（{0}）', [_items.length]),
                children: [for (final i in _items) _itemTile(context, i)],
              ),
            // F-IMP-8: own nodes are imported only, or also put into the library.
            if (nodes > 0)
              RadioGroup<bool>(
                groupValue: _addToLibrary,
                onChanged: (v) => setState(() => _addToLibrary = v ?? false),
                child: SettingsGroup(
                  title: tr('自建节点'),
                  children: [
                    RadioListTile<bool>(
                      value: false,
                      title: Text(tr('仅导入')),
                      subtitle: Text(tr('保存为自建节点，点一下就能单独使用')),
                    ),
                    RadioListTile<bool>(
                      value: true,
                      title: Text(tr('导入并加入节点库')),
                      subtitle: Text(tr('同时放进节点库，和库里的其他节点一起按节点库的规则使用')),
                    ),
                  ],
                ),
              ),
            if (subs > 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 0, 22, 12),
                child: Text(
                  tr('确认后下载节点，使用应用内置规则和 DNS'),
                  style: TextStyle(color: m.muted, fontSize: 12),
                ),
              ),
          ],
        ),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: clash
                ? prism.FilledButton(
                    onPressed: s.busy ? null : _saveLocal,
                    child: Text(tr('保存为本地配置')),
                  )
                : prism.FilledButton(
                    onPressed: usable.isEmpty
                        ? null
                        : () async {
                            if (s.busy) return;
                            final msg = await s.confirmImport(
                              _items,
                              addToLibrary: _addToLibrary,
                              ambiguousAsProxy: _asProxy,
                              subscriptionName:
                                  _text.text.trim() ==
                                      widget.initialText?.trim()
                                  ? widget.initialName
                                  : null,
                            );
                            if (!context.mounted) return;
                            Navigator.pop(context);
                            final text = [
                              msg,
                              ?s.lastError,
                            ].where((e) => e.isNotEmpty).join('\n');
                            if (text.isNotEmpty) snack(context, text);
                          },
                    child: Text(tr('确认导入（{0}）', [usable.length])),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _itemTile(BuildContext context, ImportItem i) {
    final t = Theme.of(context);
    final bad =
        i.kind == ImportKind.invalid || i.kind == ImportKind.unsupported;
    final icon = switch (i.kind) {
      ImportKind.node => Icons.dns_rounded,
      ImportKind.subscriptionUrl => Icons.cloud_download_rounded,
      ImportKind.ambiguousUrl => Icons.help_outline_rounded,
      ImportKind.clashYaml => Icons.description_rounded,
      ImportKind.xrayJson ||
      ImportKind.singboxJson => Icons.data_object_rounded,
      _ => Icons.error_outline_rounded,
    };
    return PrismTile(
      leading: IconBadge(icon, color: bad ? t.colorScheme.error : null),
      title: Text(
        i.node?['name']?.toString() ?? i.raw,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            [
              if (i.line > 0) tr('第 {0} 行', [i.line]),
              switch (i.kind) {
                ImportKind.node when i.xrayOnly => tr('{0} 节点 · 仅 Xray 可运行', [
                  i.node!['type'],
                ]),
                ImportKind.node => tr('{0} 节点', [i.node!['type']]),
                ImportKind.xrayJson => tr(
                  '整篇 Xray 配置：{0} 个代理出站，默认由 Xray 插件运行',
                  [i.xrayJson!.nodes.length],
                ),
                ImportKind.singboxJson => tr('整篇 sing-box 配置：{0} 个代理出站', [
                  i.singboxJson!.nodes.length,
                ]),
                ImportKind.subscriptionUrl => tr('订阅地址（确认后才会下载）'),
                ImportKind.ambiguousUrl =>
                  _asProxy.contains(i.line) ? tr('作为 HTTP 代理节点') : tr('作为订阅地址'),
                ImportKind.clashYaml => tr('整篇 Clash 配置：可以保存为本地配置'),
                _ => i.error ?? '',
              },
            ].join(' · '),
          ),
          if (i.kind == ImportKind.xrayJson) ...[
            const SizedBox(height: 6),
            _JsonImportDetails(
              extracted: i.xrayJson!.extracted,
              ignored: i.xrayJson!.ignored,
            ),
          ],
          if (i.kind == ImportKind.singboxJson) ...[
            const SizedBox(height: 6),
            _JsonImportDetails(
              extracted: i.singboxJson!.extracted,
              ignored: i.singboxJson!.ignored,
            ),
          ],
        ],
      ),
      trailing: i.kind == ImportKind.ambiguousUrl
          ? MimoSwitch(
              value: _asProxy.contains(i.line),
              onChanged: (v) => setState(
                () => v ? _asProxy.add(i.line) : _asProxy.remove(i.line),
              ),
            )
          : null,
    );
  }
}

/// SPEC §3.10 / F-IMP-4: what a JSON config import (Xray or sing-box) extracts
/// and what it leaves behind.
class _JsonImportDetails extends StatelessWidget {
  const _JsonImportDetails({required this.extracted, required this.ignored});
  final List<String> extracted;
  final List<String> ignored;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    Widget line(IconData icon, Color color, String text) => Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: t.textTheme.bodySmall)),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final e in extracted)
          line(Icons.check, t.colorScheme.primary, tr('已提取：{0}', [e])),
        for (final e in ignored)
          line(
            Icons.remove,
            t.colorScheme.onSurfaceVariant,
            tr('已忽略：{0}', [e]),
          ),
      ],
    );
  }
}

class _ScannerPage extends StatefulWidget {
  const _ScannerPage();
  @override
  State<_ScannerPage> createState() => _ScannerPageState();
}

class _ScannerPageState extends State<_ScannerPage> {
  bool _done = false;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: mimoBar(context, tr('扫描二维码')),
      body: MobileScanner(
        onDetect: (cap) {
          if (_done) return;
          final v = cap.barcodes
              .map((b) => b.rawValue)
              .whereType<String>()
              .firstOrNull;
          if (v == null) return;
          _done = true;
          Navigator.pop(context, v);
        },
        errorBuilder: (context, e) => Empty(
          Icons.no_photography_outlined,
          tr('无法打开相机：{0}', [e.errorCode.name]),
        ),
      ),
    );
  }
}
