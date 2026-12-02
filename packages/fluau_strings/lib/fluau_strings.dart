/// ARB → Luau stub generation for fluau plugin `strings`.
library;

import 'dart:convert';

/// Emit `declare strings: { … }` from an ARB map.
String generateStub({
  required Map<String, dynamic> arb,
  required String sourceLabel,
}) {
  final buf = StringBuffer();
  buf.writeln('-- Generated from $sourceLabel — fluau_strings stubs');
  buf.writeln('-- DO NOT EDIT - re-run: fluau_strings stubs');
  buf.writeln();
  buf.writeln('declare strings: {');

  final ids = arb.keys.where((k) => !k.startsWith('@')).toList()..sort();
  for (final id in ids) {
    final pattern = arb[id];
    if (pattern is! String) continue;
    final placeholders = placeholdersFor(arb, id, pattern);
    if (placeholders.isEmpty) {
      buf.writeln('\t$id: string,');
    } else {
      final fields = placeholders.entries
          .map((e) => '${e.key}: ${luauType(e.value)}')
          .join(', ');
      buf.writeln('\t$id: (args: { $fields }) -> string,');
    }
  }

  buf.writeln('}');
  buf.writeln();
  return buf.toString();
}

/// Parse ARB JSON text into a map.
Map<String, dynamic> parseArbJson(String raw) {
  final decoded = jsonDecode(raw);
  if (decoded is! Map) {
    throw FormatException('ARB must be a JSON object');
  }
  return Map<String, dynamic>.from(
    decoded.map((k, v) => MapEntry(k.toString(), v)),
  );
}

Map<String, String> placeholdersFor(
  Map<String, dynamic> arb,
  String id,
  String pattern,
) {
  final meta = arb['@$id'];
  if (meta is Map && meta['placeholders'] is Map) {
    final ph = meta['placeholders'] as Map;
    return {
      for (final e in ph.entries)
        e.key.toString(): (e.value is Map
                ? (e.value as Map)['type']?.toString()
                : null) ??
            'String',
    };
  }
  final found = <String, String>{};
  final re = RegExp(r'\{([A-Za-z_][A-Za-z0-9_]*)');
  for (final m in re.allMatches(pattern)) {
    found.putIfAbsent(m.group(1)!, () => 'String');
  }
  return found;
}

String luauType(String dartOrArbType) {
  switch (dartOrArbType.toLowerCase()) {
    case 'int':
    case 'integer':
    case 'double':
    case 'float':
    case 'num':
    case 'number':
      return 'number';
    case 'bool':
    case 'boolean':
      return 'boolean';
    default:
      return 'string';
  }
}
