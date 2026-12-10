import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/legacy.dart';

import 'app_state.dart';
import 'settings.dart';

/// Opened in main() and injected with `overrideWith` (SPEC §8: Riverpod).
final appStateProvider = ChangeNotifierProvider<AppState>(
  (ref) => throw UnimplementedError('override in main'),
);

/// [AppSettings] is owned by [AppState] (created in main and used for the whole
/// process), so the provider only listens to it: `disposeNotifier: false` keeps
/// a disposed container from disposing a notifier AppState still uses, which
/// made the next container throw "A AppSettings was used after being disposed".
final settingsProvider = ChangeNotifierProvider<AppSettings>(
  (ref) => ref.watch(appStateProvider.notifier).settings,
  disposeNotifier: false,
);

/// Borrowed from AppState, like settings: only telemetry widgets subscribe.
final trafficStatsProvider = ChangeNotifierProvider<ValueNotifier<int>>(
  (ref) => ref.watch(appStateProvider.notifier).trafficStatsRevision,
  disposeNotifier: false,
);
