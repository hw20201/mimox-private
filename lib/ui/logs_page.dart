import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../app/providers.dart';
import '../core_bridge/mihomo_api.dart';
import '../domain/import_analyzer.dart' show redact;
import 'common.dart';
import 'prism_bar.dart';
import '../l10n/l10n.dart';
import 'prism_menu.dart';

/// F-MON-3: live core log with level filter, search, pause; copying /
/// exporting redacts credentials and query secrets.
class LogsPage extends ConsumerStatefulWidget {
  const LogsPage({super.key});
  @override
  ConsumerState<LogsPage> createState() => _LogsPageState();
}

class _LogsPageState extends ConsumerState<LogsPage> {
  static const _max = 2000;
  final _lines = <LogLine>[];
  StreamSubscription<LogLine>? _sub;
  MihomoApi? _attachedApi;
  String _q = '';
  bool _paused = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final buffered = ref.read(appStateProvider).recentLogs;
    if (buffered.isNotEmpty) _lines.addAll(buffered);
    _listen();
  }

  void _listen() {
    _sub?.cancel();
    _sub = null;
    final s = ref.read(appStateProvider);
    final api = s.uiBackground ? null : s.api;
    _attachedApi = api;
    _error = null;
    if (api == null) return;
    _sub = api
        .logs(level: s.settings.logLevel)
        .listen(
          (l) {
            if (_paused || !mounted) return;
            setState(() {
              _lines.add(l);
              if (_lines.length > _max) {
                _lines.removeRange(0, _lines.length - _max);
              }
            });
          },
          onError: (Object e) {
            if (mounted) setState(() => _error = '$e');
          },
        );
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  String _export(List<LogLine> lines) => [
    for (final l in lines)
      '${l.time.toIso8601String()} [${l.level}] ${redact(l.payload)}',
  ].join('\n');

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStateProvider);
    final wantApi = s.uiBackground ? null : s.api;
    if (!identical(wantApi, _attachedApi)) {
      _attachedApi = wantApi;
      scheduleMicrotask(() {
        if (mounted) _listen();
      });
    }
    final q = _q.toLowerCase();
    final shown = [
      for (final l in _lines.reversed)
        if (q.isEmpty || l.payload.toLowerCase().contains(q)) l,
    ];
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: mimoBar(context, tr('日志'),
        actions: [
          PrismMenuButton(
            tooltip: tr('级别'),
            icon: const Icon(Icons.filter_list),
            items: () => choiceItems(
              options: [for (final l in const ['debug', 'info', 'warning', 'error']) (l, l)],
              value: s.settings.logLevel,
              onSelected: (v) {
                s.settings.logLevel = v;
                _lines.clear();
                _listen();
                setState(() {});
              },
            ),
          ),
          prism.IconButton(
            tooltip: _paused ? tr('继续') : tr('暂停'),
            icon: Icon(_paused ? Icons.play_arrow : Icons.pause),
            onPressed: () => setState(() => _paused = !_paused),
          ),
          prism.IconButton(
            tooltip: tr('清空'),
            icon: const Icon(Icons.delete_sweep_outlined),
            onPressed: () => setState(_lines.clear),
          ),
          prism.IconButton(
            tooltip: tr('复制（已脱敏）'),
            icon: const Icon(Icons.copy),
            onPressed: _lines.isEmpty
                ? null
                : () => copyText(context, _export(_lines), what: tr('日志（已脱敏）')),
          ),
        ],
      ),
      body: s.api == null
          ? Empty(Icons.link_off, tr('连接后显示内核日志'))
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                  child: prism.TextField(
                    decoration: prism.InputDecoration(
                      prefixIcon: const Icon(Icons.search),
                      hintText: tr('搜索 · 级别 {0}', [s.settings.logLevel]),
                      isDense: true,
                    ),
                    onChanged: (v) => setState(() => _q = v.trim()),
                  ),
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text(_error!),
                  ),
                Expanded(
                  child: shown.isEmpty
                      ? Empty(Icons.article_outlined, tr('暂时没有日志'))
                      : ListView.builder(
                          itemCount: shown.length,
                          itemBuilder: (context, i) {
                            final l = shown[i];
                            final color = switch (l.level) {
                              'error' => cs.error,
                              'warning' => cs.tertiary,
                              'debug' => cs.outline,
                              _ => null,
                            };
                            return Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 2,
                              ),
                              child: Text.rich(
                                TextSpan(
                                  children: [
                                    TextSpan(
                                      text:
                                          '${l.time.hour.toString().padLeft(2, '0')}:${l.time.minute.toString().padLeft(2, '0')}:${l.time.second.toString().padLeft(2, '0')} ',
                                      style: TextStyle(color: cs.outline),
                                    ),
                                    TextSpan(
                                      text: '${l.level.toUpperCase()} ',
                                      style: TextStyle(
                                        color: color,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    TextSpan(text: l.payload),
                                  ],
                                ),
                                style: const TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 11.5,
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
    );
  }
}
