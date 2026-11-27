import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core_bridge/core_controller.dart';
import '../core_bridge/mihomo_api.dart';
import 'sample_config.dart';

/// M0 platform check page (SPEC §10 M0). Not the real UI: it exists to prove
/// start/stop, TUN, per-app routing, the controller and the system proxy work.
class M0Page extends StatefulWidget {
  const M0Page({super.key});

  @override
  State<M0Page> createState() => _M0PageState();
}

class _M0PageState extends State<M0Page> {
  final _core = CoreController.create();
  final _config = TextEditingController();

  CoreStatus _status = CoreStatus.idle;
  StreamSubscription<CoreStatus>? _statusSub;

  MihomoApi? _api;
  StreamSubscription<Traffic>? _trafficSub;
  Traffic _traffic = const Traffic(0, 0);
  String? _version;
  List<ProxyGroup> _groups = const [];
  final Map<String, int?> _delays = {};
  String? _apiError;

  AppMode _appMode = AppMode.all;
  Set<String> _apps = {};
  bool _sysProxy = false;

  @override
  void initState() {
    super.initState();
    _load();
    _statusSub = _core.status.listen(_onStatus);
  }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    setState(() {
      _config.text = p.getString('m0.config') ?? sampleConfig.trimLeft();
      _appMode = AppMode.values.byName(p.getString('m0.appMode') ?? AppMode.all.name);
      _apps = (p.getStringList('m0.apps') ?? const []).toSet();
    });
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('m0.config', _config.text);
    await p.setString('m0.appMode', _appMode.name);
    await p.setStringList('m0.apps', _apps.toList());
  }

  void _onStatus(CoreStatus s) {
    setState(() => _status = s);
    if (s.state == CoreState.running) {
      _attachApi();
    } else {
      _detachApi();
    }
  }

  Future<void> _attachApi() async {
    _detachApi();
    final ep = await _core.endpoint();
    if (ep == null) return;
    final api = MihomoApi(ep);
    _api = api;
    try {
      // The controller comes up asynchronously right after start.
      String? v;
      for (var i = 0; i < 10 && v == null; i++) {
        try {
          v = await api.version();
        } catch (_) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
      }
      if (v == null) throw Exception('controller not reachable');
      final groups = await api.groups();
      if (!mounted || _api != api) return;
      setState(() {
        _version = v;
        _groups = groups;
        _apiError = null;
      });
      _trafficSub = api.traffic().listen(
        (t) => setState(() => _traffic = t),
        onError: (Object e) => setState(() => _apiError = '$e'),
      );
    } catch (e) {
      if (mounted) setState(() => _apiError = '$e');
    }
  }

  void _detachApi() {
    _trafficSub?.cancel();
    _trafficSub = null;
    _api?.close();
    _api = null;
    if (mounted) {
      setState(() {
        _traffic = const Traffic(0, 0);
        _groups = const [];
        _delays.clear();
      });
    }
  }

  Future<void> _toggle() async {
    final running = _status.state == CoreState.running || _status.state == CoreState.starting;
    if (running) {
      if (_sysProxy) await _setSysProxy(false);
      await _core.stop();
      return;
    }
    await _save();
    final ok = await _core.start(StartRequest(
      configYaml: _config.text,
      appMode: _appMode,
      apps: _apps.toList(),
    ));
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('没有获得 VPN 权限')));
    }
  }

  Future<void> _setSysProxy(bool on) async {
    try {
      await _core.setSystemProxy(on);
      setState(() => _sysProxy = on);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _select(ProxyGroup g, String member) async {
    final api = _api;
    if (api == null) return;
    await api.select(g.name, member);
    final groups = await api.groups();
    setState(() => _groups = groups);
  }

  Future<void> _testGroup(ProxyGroup g) async {
    final api = _api;
    if (api == null) return;
    await Future.wait(g.members.map((m) async {
      final d = await api.delay(m);
      if (mounted) setState(() => _delays[m] = d);
    }));
  }

  Future<void> _pickApps() async {
    final apps = await _core.listApps();
    if (!mounted) return;
    final picked = await showDialog<Set<String>>(
      context: context,
      builder: (_) => _AppPicker(apps: apps, selected: _apps),
    );
    if (picked != null) {
      setState(() => _apps = picked);
      await _save();
    }
  }

  @override
  void dispose() {
    _statusSub?.cancel();
    _detachApi();
    _core.dispose();
    _config.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final busy = _status.state == CoreState.starting || _status.state == CoreState.stopping;
    final running = _status.state == CoreState.running;

    return Scaffold(
      appBar: AppBar(title: const Text('MimoX · M0 平台验证')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Chip(label: Text(_status.state.name.toUpperCase())),
                    const Spacer(),
                    if (_version != null) Text('mihomo $_version', style: Theme.of(context).textTheme.bodySmall),
                  ]),
                  const SizedBox(height: 8),
                  Text('↑ ${_fmt(_traffic.up)}    ↓ ${_fmt(_traffic.down)}',
                      style: Theme.of(context).textTheme.headlineSmall),
                  if (_status.error != null) ...[
                    const SizedBox(height: 8),
                    Text(_status.error!, style: TextStyle(color: scheme.error)),
                  ],
                  if (_apiError != null) ...[
                    const SizedBox(height: 8),
                    Text('控制端点：$_apiError', style: TextStyle(color: scheme.error)),
                  ],
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: busy ? null : _toggle,
                      icon: Icon(running ? Icons.stop : Icons.play_arrow),
                      label: Text(running ? '断开' : '连接'),
                    ),
                  ),
                  if (_core.supportsSystemProxy)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('系统代理（127.0.0.1:7890）'),
                      subtitle: const Text('断开时自动恢复原设置'),
                      value: _sysProxy,
                      onChanged: running ? _setSysProxy : null,
                    ),
                ],
              ),
            ),
          ),
          if (_core.supportsPerApp) ...[
            const SizedBox(height: 16),
            Text('分应用代理', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            SegmentedButton<AppMode>(
              segments: const [
                ButtonSegment(value: AppMode.all, label: Text('全部')),
                ButtonSegment(value: AppMode.deny, label: Text('黑名单')),
                ButtonSegment(value: AppMode.allow, label: Text('白名单')),
              ],
              selected: {_appMode},
              onSelectionChanged: (s) {
                setState(() => _appMode = s.first);
                _save();
              },
            ),
            if (_appMode != AppMode.all)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('已选 ${_apps.length} 个应用'),
                subtitle: const Text('修改后需重新连接（会重建 TUN）'),
                trailing: const Icon(Icons.chevron_right),
                onTap: _pickApps,
              ),
          ],
          if (_groups.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text('策略组', style: Theme.of(context).textTheme.titleMedium),
            for (final g in _groups)
              Card(
                child: ExpansionTile(
                  title: Text(g.name),
                  subtitle: Text('${g.type} · ${g.now ?? '-'}'),
                  trailing: IconButton(
                    tooltip: '测速',
                    icon: const Icon(Icons.speed),
                    onPressed: () => _testGroup(g),
                  ),
                  children: [
                    for (final m in g.members)
                      ListTile(
                        dense: true,
                        leading: Icon(m == g.now ? Icons.radio_button_checked : Icons.radio_button_off),
                        title: Text(m),
                        trailing: _delays.containsKey(m) ? Text(_delays[m] == null ? '超时' : '${_delays[m]} ms') : null,
                        onTap: g.type == 'Selector' ? () => _select(g, m) : null,
                      ),
                  ],
                ),
              ),
          ],
          const SizedBox(height: 16),
          Row(children: [
            Text('配置（YAML）', style: Theme.of(context).textTheme.titleMedium),
            const Spacer(),
            TextButton(
              onPressed: running ? null : () => setState(() => _config.text = sampleConfig.trimLeft()),
              child: const Text('恢复示例'),
            ),
          ]),
          TextField(
            controller: _config,
            enabled: !running,
            maxLines: 18,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            decoration: const InputDecoration(border: OutlineInputBorder()),
            onChanged: (_) => _save(),
          ),
        ],
      ),
    );
  }

  static String _fmt(int bps) {
    if (bps >= 1 << 20) return '${(bps / 1048576).toStringAsFixed(1)} MB/s';
    if (bps >= 1 << 10) return '${(bps / 1024).toStringAsFixed(1)} KB/s';
    return '$bps B/s';
  }
}

class _AppPicker extends StatefulWidget {
  const _AppPicker({required this.apps, required this.selected});
  final List<InstalledApp> apps;
  final Set<String> selected;

  @override
  State<_AppPicker> createState() => _AppPickerState();
}

class _AppPickerState extends State<_AppPicker> {
  late final Set<String> _sel = {...widget.selected};
  String _q = '';
  bool _showSystem = false;

  @override
  Widget build(BuildContext context) {
    final q = _q.toLowerCase();
    final list = widget.apps
        .where((a) => _showSystem || !a.system || _sel.contains(a.package))
        .where((a) => q.isEmpty || a.label.toLowerCase().contains(q) || a.package.contains(q))
        .toList();
    return AlertDialog(
      title: const Text('选择应用'),
      content: SizedBox(
        width: double.maxFinite,
        height: 480,
        child: Column(children: [
          TextField(
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: '搜索'),
            onChanged: (v) => setState(() => _q = v),
          ),
          CheckboxListTile(
            title: const Text('显示系统应用'),
            value: _showSystem,
            onChanged: (v) => setState(() => _showSystem = v ?? false),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: list.length,
              itemBuilder: (_, i) {
                final a = list[i];
                return CheckboxListTile(
                  dense: true,
                  title: Text(a.label),
                  subtitle: Text(a.package),
                  value: _sel.contains(a.package),
                  onChanged: (v) => setState(() => v == true ? _sel.add(a.package) : _sel.remove(a.package)),
                );
              },
            ),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(context, _sel), child: const Text('确定')),
      ],
    );
  }
}
