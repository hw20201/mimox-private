// The real Xray plugin the Xray tests run: built from the xray-core version
// pinned in plugins/xray/go.mod, by plugins/xray/build.ps1 on Windows and
// natively by CI on Linux, next to the desktop core (which finds it there).
import 'dart:io';

final xrayBinary = File('build/core/xray${Platform.isWindows ? '.exe' : ''}');

/// For `skip:` on a test that needs [xrayBinary]: false once it is built.
final Object xraySkip = xrayBinary.existsSync() ? false : 'xray not built: ${xrayBinary.path}';
