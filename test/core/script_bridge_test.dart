import 'package:flutter_test/flutter_test.dart';
import 'package:mimox/core_bridge/script_bridge.dart';

/// The bridge is an optional native library: without a host build of
/// `rust/mimox_script` these cases cannot run, so they say so instead of
/// pretending to pass. Build one with
/// `cargo build --release --manifest-path rust/mimox_script/Cargo.toml`.
final _bridge = ScriptBridge.instance;

/// Runs [body] only where a host build of the bridge exists.
void _test(String name, Future<void> Function() body) => test(name, body,
    skip: _bridge == null ? 'no host build of libmimox_script' : null);

void main() {
  _test('runs main over the config and collects console lines', () async {
    final r = await ScriptBridge.run(
      "function main(config, profileName) {"
      "  config.proxies = (config.proxies || []).filter(p => p.name !== 'drop');"
      "  console.log('kept', config.proxies.length, profileName);"
      "  return config;"
      "}",
      {
        'proxies': [
          {'name': 'drop'},
          {'name': 'keep'},
        ],
      },
      'mine',
    );
    expect(r.error, isNull);
    expect(r.config?['proxies'], [
      {'name': 'keep'},
    ]);
    expect(r.logs, ['kept 1 mine']);
  });

  _test('a script without main is refused', () async {
    final r = await ScriptBridge.run('var x = 1;', {}, 'p');
    expect(r.error, 'script must define function main(config, profileName)');
  });

  _test('a script that does not return the config is refused', () async {
    final r = await ScriptBridge.run("function main(c) { return 'nope'; }", {}, 'p');
    expect(r.error, 'main must return the config object');
  });

  _test('a script that never ends is stopped after a second', () async {
    final r = await ScriptBridge.run('function main(c) { while (true) {} }', {}, 'p');
    expect(r.error, 'script ran longer than 1s');
  });

  _test('an exception keeps its message', () async {
    final r = await ScriptBridge.run("function main(c) { throw new Error('boom'); }", {}, 'p');
    expect(r.error, 'boom');
  });

  _test('an async main is settled', () async {
    final r = await ScriptBridge.run(
        'async function main(c) { c.touched = true; return c; }', {}, 'p');
    expect(r.error, isNull);
    expect(r.config?['touched'], isTrue);
  });

  _test('the sandbox has no file or network access', () async {
    final r = await ScriptBridge.run(
        "function main(c) { c.hasRequire = typeof require; return c; }", {}, 'p');
    expect(r.config?['hasRequire'], 'undefined');
  });
}
