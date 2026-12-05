// ignore_for_file: avoid_print
// Exercises lib/core_bridge/script_bridge.dart against a host build of
// rust/mimox_script. Run with MIMOX_SCRIPT_LIB=<path to libmimox_script.so>:
//   dart run tool/verify_script_bridge.dart
import 'package:mimox/core_bridge/script_bridge.dart';

Future<void> main() async {
  if (ScriptBridge.instance == null) {
    print('no bridge: set MIMOX_SCRIPT_LIB');
    return;
  }
  final cases = <String, (String, Map<String, Object?>)>{
    'override + logs': (
      "function main(c, p) { c.proxies = (c.proxies||[]).filter(x => x.name !== 'drop'); console.log('kept', c.proxies.length, p); return c }",
      {'proxies': [{'name': 'drop'}, {'name': 'keep'}]},
    ),
    'no main': ('var x = 1;', {}),
    'bad return': ("function main(c) { return 'nope' }", {}),
    'timeout': ('function main(c) { while (true) {} }', {}),
    'exception': ("function main(c) { throw new Error('boom') }", {}),
    'async main': ('async function main(c) { c.touched = true; return c }', {}),
  };
  for (final e in cases.entries) {
    final r = await ScriptBridge.run(e.value.$1, e.value.$2, 'prof');
    print('${e.key}: config=${r.config} logs=${r.logs} error=${r.error}');
  }
}
