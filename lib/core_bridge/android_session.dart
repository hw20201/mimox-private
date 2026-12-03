// M4-AND-01: the `:core` service's session facts as the UI sees them after
// it attaches again (runtime contract §1, §4 "Android VPN, JNI and UI
// attachment"). Read only: nothing here starts, stops or reloads anything,
// and nothing consumes it yet; later M4-AND cards decide by it.

/// The VPN consent as the service last read it.
enum VpnAuthorization { granted, notGranted, revoked, unknown }

/// One state push of the `:core` service, as facts. A field the push does
/// not carry (an older service, the service process gone) is unknown, never
/// a default.
class AndroidSessionFacts {
  const AndroidSessionFacts({
    this.instance,
    this.generation,
    this.authorization = VpnAuthorization.unknown,
    this.coreRun,
  });

  /// The service object that pushed (new each time the service is created).
  final String? instance;

  /// Bumped by every start and stop in that service object.
  final int? generation;

  final VpnAuthorization authorization;

  /// The generation whose core runs; -1 when none; null when unknown.
  final int? coreRun;

  static const unknown = AndroidSessionFacts();

  /// The facts of the push [m] (see MainActivity.kt).
  factory AndroidSessionFacts.fromPush(Map<String, Object?> m) {
    final instance = m['instance'];
    final generation = m['generation'];
    final coreRun = m['coreRun'];
    return AndroidSessionFacts(
      instance: instance is String && instance.isNotEmpty ? instance : null,
      generation: generation is int && generation >= 0 ? generation : null,
      authorization: switch (m['auth']) {
        'granted' => VpnAuthorization.granted,
        'not_granted' => VpnAuthorization.notGranted,
        'revoked' => VpnAuthorization.revoked,
        _ => VpnAuthorization.unknown,
      },
      coreRun: coreRun is int && coreRun >= -1 ? coreRun : null,
    );
  }

  /// Whether the core is known to run, and for this generation.
  bool? get coreRunsNow => generation == null || coreRun == null ? null : coreRun == generation;
}

/// The latest facts: a push from a service object that was replaced, or an
/// older generation of the current one, does not overwrite them.
class AndroidSessionView {
  AndroidSessionFacts _facts = AndroidSessionFacts.unknown;
  final _replaced = <String>{};

  AndroidSessionFacts get facts => _facts;

  /// Takes [f] when it is not stale; false when it was dropped.
  bool accept(AndroidSessionFacts f) {
    final id = f.instance;
    // Not attributable to a service object (the `:core` process exited, or
    // an older service): nothing about the session is known, and the object
    // that pushed before is gone.
    if (id == null) {
      if (_facts.instance case final gone?) _replaced.add(gone);
      _facts = AndroidSessionFacts.unknown;
      return true;
    }
    if (_replaced.contains(id)) return false;
    final current = _facts.instance;
    if (current == id) {
      final last = _facts.generation;
      if (last != null && (f.generation == null || f.generation! < last)) return false;
    } else if (current != null) {
      _replaced.add(current);
    }
    _facts = f;
    return true;
  }
}
