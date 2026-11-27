import 'package:flutter_riverpod/legacy.dart';

import 'app_state.dart';
import 'settings.dart';

/// Opened in main() and injected with `overrideWith` (SPEC §8: Riverpod).
final appStateProvider = ChangeNotifierProvider<AppState>((ref) => throw UnimplementedError('override in main'));

final settingsProvider = ChangeNotifierProvider<AppSettings>((ref) => ref.watch(appStateProvider).settings);
