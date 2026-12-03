/// JSON Merge Patch (RFC 7396): user edits to subscription nodes are stored
/// as a patch so a subscription update can refresh the base (SPEC §3.2).
Map<String, Object?> mergePatch(Map<String, Object?> target, Map<String, Object?>? patch) {
  if (patch == null || patch.isEmpty) return target;
  final out = Map<String, Object?>.of(target);
  for (final e in patch.entries) {
    final v = e.value;
    if (v == null) {
      out.remove(e.key);
    } else if (v is Map<String, Object?> && out[e.key] is Map<String, Object?>) {
      out[e.key] = mergePatch(out[e.key] as Map<String, Object?>, v);
    } else {
      out[e.key] = v;
    }
  }
  return out;
}

/// The patch that turns [from] into [to] (inverse of [mergePatch]).
Map<String, Object?> diffPatch(Map<String, Object?> from, Map<String, Object?> to) {
  final patch = <String, Object?>{};
  for (final k in from.keys) {
    if (!to.containsKey(k)) patch[k] = null;
  }
  for (final e in to.entries) {
    final old = from[e.key];
    final now = e.value;
    if (old is Map<String, Object?> && now is Map<String, Object?>) {
      final sub = diffPatch(old, now);
      if (sub.isNotEmpty) patch[e.key] = sub;
    } else if (!deepEquals(old, now) || !from.containsKey(e.key)) {
      patch[e.key] = now;
    }
  }
  return patch;
}

/// Maps and lists equal by content, anything else by `==`.
bool deepEquals(Object? a, Object? b) {
  if (a is Map && b is Map) {
    return a.length == b.length && a.keys.every((k) => b.containsKey(k) && deepEquals(a[k], b[k]));
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!deepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}
