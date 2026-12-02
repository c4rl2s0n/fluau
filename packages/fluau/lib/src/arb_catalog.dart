import 'dart:convert';

import 'package:intl/message_format.dart';

/// Soft cap for a single ARB JSON document (bytes as UTF-16 code units ≈ size).
const int kFluauArbMaxChars = 512 * 1024;

/// Parsed plugin ARB bundle (one or more locales).
class PluginArbBundle {
  const PluginArbBundle({
    required this.defaultLocale,
    required this.supported,
    required this.catalogs,
  });

  final String defaultLocale;
  final List<String> supported;

  /// locale → raw ARB map (includes `@key` metadata entries).
  final Map<String, Map<String, dynamic>> catalogs;

  bool get isEmpty => catalogs.isEmpty;

  /// Resolve which catalog locale to use for [preferred] (e.g. `en_US` / `en`).
  String resolveLocale(String? preferred) {
    if (catalogs.isEmpty) return defaultLocale;
    if (preferred != null && preferred.isNotEmpty) {
      if (catalogs.containsKey(preferred)) return preferred;
      final lang = preferred.split(RegExp('[_-]')).first;
      if (catalogs.containsKey(lang)) return lang;
      for (final key in catalogs.keys) {
        if (key == lang || key.startsWith('${lang}_') || key.startsWith('$lang-')) {
          return key;
        }
      }
    }
    if (catalogs.containsKey(defaultLocale)) return defaultLocale;
    return catalogs.keys.first;
  }

  PluginArbCatalog catalogFor(String? preferred) {
    final locale = resolveLocale(preferred);
    final raw = catalogs[locale] ?? const <String, dynamic>{};
    return PluginArbCatalog(locale: locale, arb: raw);
  }

  /// JSON for the Rust registry (`default`, `supported`, `catalogs`).
  String toBundleJson() => jsonEncode({
        'default': defaultLocale,
        'supported': supported,
        'catalogs': {
          for (final e in catalogs.entries) e.key: e.value,
        },
      });

  static PluginArbBundle? fromManifestAndArbs({
    required Map<String, dynamic> manifestMap,
    required Map<String, String> localeToArbJson,
  }) {
    if (localeToArbJson.isEmpty) return null;

    final localesNode = manifestMap['locales'];
    var defaultLocale = 'en';
    var supported = <String>[];
    if (localesNode is Map) {
      final d = localesNode['default']?.toString();
      if (d != null && d.isNotEmpty) defaultLocale = d;
      final s = localesNode['supported'];
      if (s is List) {
        supported = s.map((e) => e.toString()).toList();
      }
    }
    if (supported.isEmpty) {
      supported = localeToArbJson.keys.toList()..sort();
    }
    if (!localeToArbJson.containsKey(defaultLocale) &&
        localeToArbJson.isNotEmpty) {
      defaultLocale = supported.isNotEmpty
          ? supported.first
          : localeToArbJson.keys.first;
    }

    final catalogs = <String, Map<String, dynamic>>{};
    for (final e in localeToArbJson.entries) {
      if (e.value.length > kFluauArbMaxChars) {
        throw StateError(
          'ARB for locale ${e.key} exceeds $kFluauArbMaxChars characters',
        );
      }
      final decoded = jsonDecode(e.value);
      if (decoded is! Map) {
        throw FormatException('ARB for ${e.key} must be a JSON object');
      }
      catalogs[e.key] = Map<String, dynamic>.from(
        decoded.map((k, v) => MapEntry(k.toString(), v)),
      );
    }

    return PluginArbBundle(
      defaultLocale: defaultLocale,
      supported: supported,
      catalogs: catalogs,
    );
  }
}

/// One locale's messages with [MessageFormat] formatting.
class PluginArbCatalog {
  PluginArbCatalog({
    required this.locale,
    required Map<String, dynamic> arb,
  }) : _arb = Map<String, dynamic>.from(arb);

  final String locale;
  final Map<String, dynamic> _arb;
  final Map<String, MessageFormat> _formats = {};

  /// Message ids (excludes `@metadata` and `@@locale`).
  Iterable<String> get messageIds => _arb.keys.where(
        (k) => !k.startsWith('@'),
      );

  bool hasPlaceholders(String id) {
    final meta = _arb['@$id'];
    if (meta is Map && meta['placeholders'] is Map) {
      return (meta['placeholders'] as Map).isNotEmpty;
    }
    final pattern = _arb[id];
    if (pattern is! String) return false;
    return _looksParameterized(pattern);
  }

  Map<String, String>? placeholderTypes(String id) {
    final meta = _arb['@$id'];
    if (meta is! Map) return null;
    final placeholders = meta['placeholders'];
    if (placeholders is! Map) return null;
    return {
      for (final e in placeholders.entries)
        e.key.toString(): (e.value is Map
                ? (e.value as Map)['type']?.toString()
                : null) ??
            'String',
    };
  }

  String? pattern(String id) {
    final v = _arb[id];
    return v is String ? v : null;
  }

  /// Format [id] with named [args] via Dart `intl` [MessageFormat].
  String format(String id, [Map<String, Object?>? args]) {
    final p = pattern(id);
    if (p == null) {
      throw StateError('Unknown message id: $id');
    }
    if (args == null || args.isEmpty) {
      if (!hasPlaceholders(id) && !_looksParameterized(p)) {
        return p;
      }
    }
    final mf = _formats.putIfAbsent(
      id,
      () => MessageFormat(p, locale: locale),
    );
    final mapped = <String, Object>{
      for (final e in (args ?? const <String, Object?>{}).entries)
        if (e.value != null) e.key: e.value as Object,
    };
    return mf.format(mapped);
  }

  /// Payload for Rust injection of the active locale.
  ///
  /// Plain messages are pre-resolved strings; parameterized keep the pattern
  /// (runtime format uses the same ICU MessageFormat patterns; see session
  /// inject). Dart [format] is the host-side formatter.
  Map<String, dynamic> toInjectPayload() {
    final out = <String, dynamic>{};
    for (final id in messageIds) {
      final p = pattern(id);
      if (p == null) continue;
      if (hasPlaceholders(id) || _looksParameterized(p)) {
        out[id] = {'t': 'p', 'v': p};
      } else {
        out[id] = {'t': 's', 'v': p};
      }
    }
    return {'locale': locale, 'messages': out};
  }

  static bool _looksParameterized(String pattern) {
    return RegExp(r'\{[A-Za-z_]').hasMatch(pattern);
  }
}
