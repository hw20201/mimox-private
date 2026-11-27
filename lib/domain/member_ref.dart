import 'dart:convert';

/// A strategy-group member (SPEC §3.3). Nodes are referenced by their
/// permanent database id, never by name.
sealed class MemberRef {
  const MemberRef();

  Map<String, Object?> toJson();

  static MemberRef fromJson(Map<String, Object?> j) => switch (j) {
        {'node': final int id} => NodeRef(id),
        {'group': final String n} => GroupRef(n),
        {'builtin': final String n} => BuiltinRef(n),
        _ => throw FormatException('bad member ref $j'),
      };

  static List<MemberRef> listFromJson(String s) =>
      [for (final e in jsonDecode(s) as List) MemberRef.fromJson(Map<String, Object?>.from(e as Map))];

  static String listToJson(List<MemberRef> refs) => jsonEncode([for (final r in refs) r.toJson()]);
}

class NodeRef extends MemberRef {
  const NodeRef(this.nodeId);
  final int nodeId;
  @override
  Map<String, Object?> toJson() => {'node': nodeId};
  @override
  bool operator ==(Object other) => other is NodeRef && other.nodeId == nodeId;
  @override
  int get hashCode => nodeId.hashCode;
  @override
  String toString() => 'node#$nodeId';
}

class GroupRef extends MemberRef {
  const GroupRef(this.name);
  final String name;
  @override
  Map<String, Object?> toJson() => {'group': name};
  @override
  bool operator ==(Object other) => other is GroupRef && other.name == name;
  @override
  int get hashCode => name.hashCode;
  @override
  String toString() => 'group:$name';
}

class BuiltinRef extends MemberRef {
  const BuiltinRef(this.name);
  final String name;
  @override
  Map<String, Object?> toJson() => {'builtin': name};
  @override
  bool operator ==(Object other) => other is BuiltinRef && other.name == name;
  @override
  int get hashCode => name.hashCode;
  @override
  String toString() => name;
}

/// mihomo's built-in outbounds, valid as group members and rule targets.
const builtinOutbounds = {'DIRECT', 'REJECT', 'REJECT-DROP', 'PASS', 'COMPATIBLE'};
