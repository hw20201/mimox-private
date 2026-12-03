// The real desktop core the validation tests run (SPEC §9): built from this
// repository's core/cmd/mimox-core with its pinned mihomo, by
// core/build_desktop.ps1 on Windows and natively by CI on Linux.
import 'dart:io';

final coreBinary = File('build/core/mimox-core${Platform.isWindows ? '.exe' : ''}');

/// For `skip:` on a test that needs [coreBinary]: false once it is built.
final Object coreSkip = coreBinary.existsSync() ? false : 'mimox-core not built: ${coreBinary.path}';
