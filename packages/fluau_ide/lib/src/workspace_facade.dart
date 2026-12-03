import 'dart:convert';
import 'dart:io';

import 'package:fluau/fluau.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'document_store.dart';
import 'language_service.dart';

/// Opens a plugin workspace, syncs definition files, register/run/debug hooks.
class WorkspaceFacade extends ChangeNotifier {
  WorkspaceFacade({
    required this.pluginId,
    required this.language,
    DocumentStore? documents,
  }) : documents = documents ?? DocumentStore();

  final String pluginId;
  final DocumentStore documents;
  final LanguageService language;

  Directory? _root;
  PluginManifestDto? _manifest;
  final Map<String, String> _definitionFiles = {};
  String? _arbBundleJson;

  Directory? get root => _root;
  PluginManifestDto? get manifest => _manifest;
  Map<String, String> get definitionFiles => Map.unmodifiable(_definitionFiles);
  String? get arbBundleJson => _arbBundleJson;

  String uriFor(String relativePath) =>
      'fluau:///$pluginId/${relativePath.replaceAll('\\', '/')}';

  /// Seed from Flutter assets into [rootDir], open main + modules, load `_types`.
  Future<void> openFromAssets({
    required String packageAssetDir,
    required Directory rootDir,
  }) async {
    _root = rootDir;
    if (!await rootDir.exists()) {
      await rootDir.create(recursive: true);
    }

    final manifestAsset = await _firstExistingAsset([
      '$packageAssetDir/plugin.yaml',
      '$packageAssetDir/plugin.json',
    ]);
    final manifestRaw = await rootBundle.loadString(manifestAsset);
    final map = _decodeManifest(manifestRaw, manifestAsset);

    final mainRel =
        (map['main'] as String?) ?? (map['script'] as String?) ?? 'main.lua';
    final mainAsset = '$packageAssetDir/$mainRel';
    final mainText = await rootBundle.loadString(mainAsset);
    await _writeFile(rootDir, mainRel, mainText);

    final modules = <PluginModuleDto>[];
    final declared = map['modules'];
    if (declared is List) {
      for (final m in declared) {
        if (m is! Map) continue;
        final name = m['name']?.toString();
        final src = m['source']?.toString() ?? m['path']?.toString();
        if (name == null || src == null) continue;
        final text = await rootBundle.loadString('$packageAssetDir/$src');
        await _writeFile(rootDir, src, text);
        modules.add(PluginModuleDto(name: name, source: text));
        documents.open(uri: uriFor(src), path: src, text: text);
      }
    }

    await _copyTypesDir('assets/plugins/_types', p.join(rootDir.path, '_types'));
    await _copyTypesDir(
      '$packageAssetDir/_types',
      p.join(rootDir.path, '_types'),
    );
    await _loadDefinitionsFrom(p.join(rootDir.path, '_types'));

    _manifest = PluginManifestDto(
      id: map['id']?.toString() ?? pluginId,
      name: map['name']?.toString() ?? pluginId,
      version: map['version']?.toString() ?? '0.0.0',
      script: mainAsset,
      main: mainRel,
      capabilities: [
        if (map['capabilities'] is List)
          ...((map['capabilities'] as List).map((e) => e.toString())),
      ],
      permissions: PluginRegistryLoader.normalizePermissions(map['permissions']),
    );

    final arbBundle =
        await PluginRegistryLoader.loadArbBundle(packageAssetDir, map);
    _arbBundleJson = (arbBundle != null && !arbBundle.isEmpty)
        ? arbBundle.toBundleJson()
        : null;

    documents.open(uri: uriFor(mainRel), path: mainRel, text: mainText);

    await language.openDocument(
      uri: uriFor(mainRel),
      languageId: 'luau',
      version: 1,
      text: mainText,
    );

    notifyListeners();
  }

  /// Open from already-loaded registry strings (tests / custom hosts).
  Future<void> openParsed({
    required PluginManifestDto manifest,
    required String mainText,
    required List<PluginModuleDto> modules,
    required Directory rootDir,
    Map<String, String> definitionFiles = const {},
  }) async {
    _root = rootDir;
    _manifest = manifest;
    if (!await rootDir.exists()) {
      await rootDir.create(recursive: true);
    }
    await _writeFile(rootDir, manifest.main, mainText);
    documents.open(
      uri: uriFor(manifest.main),
      path: manifest.main,
      text: mainText,
    );
    for (final m in modules) {
      final rel = 'lib/${m.name}.lua';
      await _writeFile(rootDir, rel, m.source);
      documents.open(uri: uriFor(rel), path: rel, text: m.source);
    }
    _definitionFiles
      ..clear()
      ..addAll(definitionFiles);
    for (final e in definitionFiles.entries) {
      await _writeFile(rootDir, '_types/${e.key}.d.luau', e.value);
    }
    await language.openDocument(
      uri: uriFor(manifest.main),
      languageId: 'luau',
      version: 1,
      text: mainText,
    );
    notifyListeners();
  }

  /// Persist dirty buffers and re-register the plugin script in the Rust registry.
  ///
  /// Does **not** start the session — call [PluginHostController.startRegistered]
  /// (or equivalent) so bootstrap / grants stay host-owned.
  Future<void> registerToHost() async {
    final manifest = _manifest;
    final root = _root;
    if (manifest == null || root == null) {
      throw StateError('workspace not open');
    }

    await saveDirty();

    final mainRel = manifest.main;
    final mainDoc = documents.byPath(mainRel);
    final mainText = mainDoc?.text ??
        await File(p.join(root.path, mainRel)).readAsString();

    final modules = <PluginModuleDto>[];
    for (final doc in documents.documents) {
      if (doc.path == mainRel) continue;
      if (doc.path.startsWith('_types/')) continue;
      if (!doc.path.endsWith('.lua') && !doc.path.endsWith('.luau')) continue;
      final name = p.basenameWithoutExtension(doc.path);
      modules.add(PluginModuleDto(name: name, source: doc.text));
    }

    final bridge = LuaPluginBridge.instance;
    bridge.registerPlugin(
      manifest: manifest,
      scriptSource: mainText,
      modules: modules,
    );
    final arb = _arbBundleJson;
    if (arb != null && arb.isNotEmpty) {
      bridge.registerPluginStrings(pluginId, arb);
    }
    notifyListeners();
  }

  /// Register then start with optional grants (convenience for MCP / headless).
  Future<void> run({
    PluginGrantsDto? grants,
    String? locale,
  }) async {
    await registerToHost();
    final bridge = LuaPluginBridge.instance;
    try {
      bridge.stopPlugin(pluginId);
    } catch (_) {}
    if (grants != null) {
      bridge.startRegisteredPluginWithGrants(pluginId, grants, locale: locale);
    } else {
      bridge.startRegisteredPlugin(pluginId, locale: locale);
    }
    notifyListeners();
  }

  Future<void> saveDirty() async {
    final root = _root;
    if (root == null) return;
    for (final doc in documents.dirtyDocuments) {
      await _writeFile(root, doc.path, doc.text);
      doc.markClean();
    }
    notifyListeners();
  }

  Future<void> onDocumentEdited(IdeDocument doc) async {
    await language.changeDocument(
      uri: doc.uri,
      version: doc.version,
      text: doc.text,
    );
    notifyListeners();
  }

  Future<void> disposeFacade() async {
    await language.disposeService();
    documents.clear();
  }

  Future<void> _loadDefinitionsFrom(String dirPath) async {
    final dir = Directory(dirPath);
    if (!await dir.exists()) return;
    await for (final ent in dir.list()) {
      if (ent is! File) continue;
      final base = p.basename(ent.path);
      if (!base.endsWith('.d.luau')) continue;
      final key = base.substring(0, base.length - '.d.luau'.length);
      _definitionFiles[key] = await ent.readAsString();
    }
  }

  Future<void> _copyTypesDir(String assetDir, String destDir) async {
    const known = [
      'host.d.luau',
      'ui.d.luau',
      'plugin.d.luau',
      'capabilities.d.luau',
      'strings.d.luau',
      '.luaurc',
    ];
    for (final name in known) {
      try {
        final text = await rootBundle.loadString('$assetDir/$name');
        final out = File(p.join(destDir, name));
        await out.parent.create(recursive: true);
        await out.writeAsString(text);
      } catch (_) {}
    }
  }

  Future<String> _firstExistingAsset(List<String> paths) async {
    for (final path in paths) {
      try {
        await rootBundle.loadString(path);
        return path;
      } catch (_) {}
    }
    throw StateError('no manifest in $paths');
  }

  Future<void> _writeFile(Directory root, String relative, String text) async {
    final file = File(p.join(root.path, relative));
    await file.parent.create(recursive: true);
    await file.writeAsString(text);
  }

  Map<String, dynamic> _decodeManifest(String raw, String path) {
    if (path.endsWith('.yaml') || path.endsWith('.yml')) {
      return jsonDecode(jsonEncode(loadYaml(raw))) as Map<String, dynamic>;
    }
    return jsonDecode(raw) as Map<String, dynamic>;
  }
}
