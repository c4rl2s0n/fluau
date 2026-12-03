import 'dart:convert';
import 'dart:io';

import 'package:fluau_strings/fluau_strings.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

/// Copy Flutter asset plugin packages into a workspace root (seed-only).
///
/// Callers must pass asset paths — this API does not hard-code app layouts.
/// Not used by [WorkspaceFacade.openPlugin].
class IdeWorkspaceSeed {
  /// If [workspaceRoot] has no plugin children, copy [assetPackageDirs] into it.
  ///
  /// After each package copy, [sharedTypesAssetDir] (e.g. `assets/plugins/_types`)
  /// is merged into that plugin's `_types/` when non-null.
  /// Returns true if seeding ran.
  static Future<bool> seedIfEmpty({
    required Directory workspaceRoot,
    required List<String> assetPackageDirs,
    String? sharedTypesAssetDir,
    List<String> sharedTypeFileNames = defaultSharedTypeFileNames,
  }) async {
    if (assetPackageDirs.isEmpty) {
      throw ArgumentError('assetPackageDirs must not be empty when seeding');
    }
    await workspaceRoot.create(recursive: true);
    final existing = await _pluginChildren(workspaceRoot);
    if (existing.isNotEmpty) return false;
    for (final assetDir in assetPackageDirs) {
      final id = p.basename(assetDir);
      final dest = Directory(p.join(workspaceRoot.path, id));
      await copyAssetPackage(
        assetDir: assetDir,
        destDir: dest,
        sharedTypesAssetDir: sharedTypesAssetDir,
        sharedTypeFileNames: sharedTypeFileNames,
      );
    }
    return true;
  }

  /// Scaffold a minimal plugin under [workspaceRoot]/[id].
  static Future<Directory> createTemplatePlugin({
    required Directory workspaceRoot,
    required String id,
    required String displayName,
    String? sharedTypesAssetDir,
    List<String> sharedTypeFileNames = defaultSharedTypeFileNames,
  }) async {
    if (!RegExp(r'^[a-z][a-z0-9_]*$').hasMatch(id)) {
      throw ArgumentError('plugin id must be snake_case starting with a letter');
    }
    if (displayName.isEmpty ||
        displayName.contains('\n') ||
        displayName.contains('\r') ||
        !RegExp(r'^[\w .+\-]+$').hasMatch(displayName)) {
      throw ArgumentError(
        'displayName must be a single-line safe label (letters, digits, space, .+-_)',
      );
    }
    final dest = Directory(p.join(workspaceRoot.path, id));
    if (await dest.exists()) {
      throw StateError('plugin already exists: ${dest.path}');
    }
    await dest.create(recursive: true);

    final yamlName = jsonEncode(displayName);
    final yaml = '''
id: $id
name: $yamlName
version: 0.1.0
main: main.lua
permissions:
  host: ["log"]
locales:
  default: en
  supported: [en]
''';
    final arb = '''
{
  "@@locale": "en",
  "title": ${jsonEncode(displayName)}
}
''';
    final main = '''
function render()
  return ui.Column {
    spacing = 8,
    children = {
      ui.Text { text = strings.title },
    },
  }
end
''';
    await File(p.join(dest.path, 'plugin.yaml')).writeAsString(yaml);
    await File(p.join(dest.path, 'main.lua')).writeAsString(main);
    await Directory(p.join(dest.path, 'strings')).create(recursive: true);
    await File(p.join(dest.path, 'strings', 'en.arb')).writeAsString(arb);
    final stub = generateStub(
      arb: parseArbJson(arb),
      sourceLabel: 'strings/en.arb',
    );
    await Directory(p.join(dest.path, '_types')).create(recursive: true);
    await File(p.join(dest.path, '_types', 'strings.d.luau')).writeAsString(stub);
    if (sharedTypesAssetDir != null) {
      await copySharedTypes(
        destTypesDir: Directory(p.join(dest.path, '_types')),
        sharedTypesAssetDir: sharedTypesAssetDir,
        fileNames: sharedTypeFileNames,
      );
    }
    return dest;
  }

  static Future<void> copyAssetPackage({
    required String assetDir,
    required Directory destDir,
    String? sharedTypesAssetDir,
    List<String> sharedTypeFileNames = defaultSharedTypeFileNames,
  }) async {
    await destDir.create(recursive: true);
    final keys = await _assetKeysWithPrefix('$assetDir/');
    for (final key in keys) {
      final rel = key.substring(assetDir.length + 1).replaceAll('\\', '/');
      if (rel.isEmpty) continue;
      if (rel.split('/').contains('..') || p.isAbsolute(rel)) continue;
      try {
        final text = await rootBundle.loadString(key);
        final outPath = p.normalize(p.join(destDir.path, rel));
        if (!p.isWithin(p.normalize(destDir.absolute.path), outPath) &&
            outPath != p.normalize(destDir.absolute.path)) {
          continue;
        }
        final out = File(outPath);
        await out.parent.create(recursive: true);
        await out.writeAsString(text);
      } catch (_) {}
    }
    if (sharedTypesAssetDir != null) {
      await copySharedTypes(
        destTypesDir: Directory(p.join(destDir.path, '_types')),
        sharedTypesAssetDir: sharedTypesAssetDir,
        fileNames: sharedTypeFileNames,
      );
    }
  }

  /// Copy named stub files from [sharedTypesAssetDir] into [destTypesDir].
  static Future<void> copySharedTypes({
    required Directory destTypesDir,
    required String sharedTypesAssetDir,
    List<String> fileNames = defaultSharedTypeFileNames,
  }) async {
    final prefix = sharedTypesAssetDir.endsWith('/')
        ? sharedTypesAssetDir
        : '$sharedTypesAssetDir/';
    await destTypesDir.create(recursive: true);
    for (final name in fileNames) {
      try {
        final text = await rootBundle.loadString('$prefix$name');
        await File(p.join(destTypesDir.path, name)).writeAsString(text);
      } catch (_) {}
    }
  }

  /// Conventional shared definition filenames (paths still provided by caller).
  static const defaultSharedTypeFileNames = [
    'host.d.luau',
    'ui.d.luau',
    'plugin.d.luau',
    'capabilities.d.luau',
    '.luaurc',
  ];

  static Future<List<Directory>> _pluginChildren(Directory root) async {
    if (!await root.exists()) return const [];
    final out = <Directory>[];
    await for (final ent in root.list()) {
      if (ent is! Directory) continue;
      final yaml = File(p.join(ent.path, 'plugin.yaml'));
      final json = File(p.join(ent.path, 'plugin.json'));
      if (await yaml.exists() || await json.exists()) out.add(ent);
    }
    return out;
  }

  static Future<List<String>> _assetKeysWithPrefix(String prefix) async {
    try {
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      return manifest.listAssets().where((k) => k.startsWith(prefix)).toList();
    } catch (_) {}
    final base =
        prefix.endsWith('/') ? prefix.substring(0, prefix.length - 1) : prefix;
    final candidates = <String>[
      '$base/plugin.yaml',
      '$base/plugin.json',
      '$base/main.lua',
      '$base/strings/en.arb',
      '$base/strings/de.arb',
      '$base/_types/strings.d.luau',
    ];
    final found = <String>[];
    for (final c in candidates) {
      try {
        await rootBundle.loadString(c);
        found.add(c);
      } catch (_) {}
    }
    return found;
  }
}

/// Decode YAML or JSON plugin manifest text.
Map<String, dynamic> decodePluginManifest(String raw, String path) {
  if (path.endsWith('.yaml') || path.endsWith('.yml')) {
    return jsonDecode(jsonEncode(loadYaml(raw))) as Map<String, dynamic>;
  }
  return jsonDecode(raw) as Map<String, dynamic>;
}
