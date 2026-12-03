import 'dart:convert';
import 'dart:io';

import 'package:fluau/fluau.dart';
import 'package:fluau_strings/fluau_strings.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'document_store.dart';
import 'language_service.dart';
import 'path_containment.dart';

/// Disk-backed plugin package under a host-supplied workspace root.
///
/// Open/edit/save only touch [root] (the plugin directory). Assets are not
/// read here — demos may seed the workspace via [IdeWorkspaceSeed].
class WorkspaceFacade extends ChangeNotifier {
  WorkspaceFacade({
    required this.language,
    PluginRegistrar? registrar,
    DocumentStore? documents,
    String pluginId = '',
  })  : documents = documents ?? DocumentStore(),
        _registrar = registrar,
        _pluginId = pluginId;

  final DocumentStore documents;
  final LanguageService language;
  PluginRegistrar? _registrar;

  /// Defaults to [LuaPluginBridgeRegistrar] on first use (after bridge bind).
  PluginRegistrar get registrar =>
      _registrar ??= LuaPluginBridgeRegistrar();

  String _pluginId;
  Directory? _root;
  PluginManifestDto? _manifest;
  final Map<String, String> _definitionFiles = {};
  String? _arbBundleJson;
  String? _lastDerivedError;

  String get pluginId => _pluginId;
  Directory? get root => _root;
  PluginManifestDto? get manifest => _manifest;
  Map<String, String> get definitionFiles => Map.unmodifiable(_definitionFiles);
  String? get arbBundleJson => _arbBundleJson;
  String? get lastDerivedError => _lastDerivedError;

  String uriFor(String relativePath) =>
      'fluau:///$_pluginId/${relativePath.replaceAll('\\', '/')}';

  /// Child directories of [workspaceRoot] that contain `plugin.yaml` / `.json`.
  static Future<List<Directory>> listPlugins(Directory workspaceRoot) async {
    if (!await workspaceRoot.exists()) return const [];
    final out = <Directory>[];
    await for (final ent in workspaceRoot.list()) {
      if (ent is! Directory) continue;
      if (await _manifestFile(ent) != null) out.add(ent);
    }
    out.sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
    return out;
  }

  /// Load a plugin package entirely from [pluginDir] on disk.
  Future<void> openPlugin(Directory pluginDir) async {
    if (!await pluginDir.exists()) {
      throw StateError('plugin dir missing: ${pluginDir.path}');
    }
    final manifestFile = await _manifestFile(pluginDir);
    if (manifestFile == null) {
      throw StateError('no plugin.yaml/json in ${pluginDir.path}');
    }

    for (final doc in List<IdeDocument>.from(documents.documents)) {
      await language.closeDocument(doc.uri);
    }
    documents.clear();

    _root = pluginDir;
    final raw = await manifestFile.readAsString();
    final map = _decodeManifest(raw, manifestFile.path);
    _pluginId = map['id']?.toString() ?? p.basename(pluginDir.path);

    final mainRel =
        (map['main'] as String?) ?? (map['script'] as String?) ?? 'main.lua';
    final mainAbs = resolveUnderPluginRoot(pluginDir, mainRel);
    _manifest = PluginManifestDto(
      id: _pluginId,
      name: map['name']?.toString() ?? _pluginId,
      version: map['version']?.toString() ?? '0.0.0',
      script: mainAbs,
      main: relativeUnderPluginRoot(pluginDir, mainAbs),
      capabilities: [
        if (map['capabilities'] is List)
          ...((map['capabilities'] as List).map((e) => e.toString())),
      ],
      permissions: PluginRegistryLoader.normalizePermissions(map['permissions']),
    );

    // Open every text-ish file under the plugin (skip hidden / binary junk).
    await for (final ent in pluginDir.list(recursive: true, followLinks: false)) {
      if (ent is! File) continue;
      final rel = p.relative(ent.path, from: pluginDir.path).replaceAll('\\', '/');
      if (rel.startsWith('.')) continue;
      if (!_isEditableRelative(rel)) continue;
      final text = await ent.readAsString();
      documents.open(uri: uriFor(rel), path: rel, text: text);
    }

    await _loadDefinitionsFrom(p.join(pluginDir.path, '_types'));
    await refreshDerivedState();

    for (final doc in documents.documents) {
      if (_isLuauPath(doc.path)) {
        await language.openDocument(
          uri: doc.uri,
          languageId: 'luau',
          version: doc.version,
          text: doc.text,
        );
      }
    }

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
    _pluginId = manifest.id;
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

  Future<List<String>> listFiles() async {
    final root = _root;
    if (root == null || !await root.exists()) return const [];
    final out = <String>[];
    await for (final ent in root.list(recursive: true, followLinks: false)) {
      if (ent is! File) continue;
      final rel = p.relative(ent.path, from: root.path).replaceAll('\\', '/');
      if (rel.startsWith('.')) continue;
      if (_isEditableRelative(rel)) out.add(rel);
    }
    out.sort();
    return out;
  }

  Future<IdeDocument> createFile(String relativePath, {String text = ''}) async {
    final root = _root;
    if (root == null) throw StateError('plugin not open');
    final abs = resolveUnderPluginRoot(root, relativePath);
    final rel = relativeUnderPluginRoot(root, abs);
    await _writeFile(root, rel, text);
    final doc = documents.open(uri: uriFor(rel), path: rel, text: text);
    if (_isLuauPath(rel) && language.isAvailable) {
      await language.openDocument(
        uri: doc.uri,
        languageId: 'luau',
        version: doc.version,
        text: doc.text,
      );
    }
    if (_isLuauPath(rel) &&
        rel != (_manifest?.main ?? 'main.lua') &&
        !rel.startsWith('_types/')) {
      await _ensureModuleInManifest(rel);
    }
    notifyListeners();
    return doc;
  }

  /// Flush dirty buffers then refresh manifest / ARB / strings stub.
  Future<void> saveAll() async {
    final root = _root;
    if (root == null) return;
    for (final doc in documents.dirtyDocuments) {
      await _writeFile(root, doc.path, doc.text);
      doc.markClean();
    }
    await refreshDerivedState();
    notifyListeners();
  }

  /// Reparse manifest, rebuild ARB bundle, regenerate strings stub + LSP defs.
  Future<void> refreshDerivedState() async {
    final root = _root;
    if (root == null) return;
    _lastDerivedError = null;
    try {
      final manifestFile = await _manifestFile(root);
      if (manifestFile != null) {
        final raw = documents.byPath(p.basename(manifestFile.path))?.text ??
            documents.byPath(
              p.relative(manifestFile.path, from: root.path).replaceAll('\\', '/'),
            )?.text ??
            await manifestFile.readAsString();
        final map = _decodeManifest(raw, manifestFile.path);
        final mainRel =
            (map['main'] as String?) ?? (map['script'] as String?) ?? 'main.lua';
        final mainAbs = resolveUnderPluginRoot(root, mainRel);
        final mainContained = relativeUnderPluginRoot(root, mainAbs);
        _pluginId = map['id']?.toString() ?? _pluginId;
        _manifest = PluginManifestDto(
          id: _pluginId,
          name: map['name']?.toString() ?? _pluginId,
          version: map['version']?.toString() ?? '0.0.0',
          script: mainAbs,
          main: mainContained,
          capabilities: [
            if (map['capabilities'] is List)
              ...((map['capabilities'] as List).map((e) => e.toString())),
          ],
          permissions:
              PluginRegistryLoader.normalizePermissions(map['permissions']),
        );

        final localeToArb = await _readArbMap(root, map);
        final bundle = PluginArbBundle.fromManifestAndArbs(
          manifestMap: map,
          localeToArbJson: localeToArb,
        );
        _arbBundleJson =
            (bundle != null && !bundle.isEmpty) ? bundle.toBundleJson() : null;

        if (localeToArb.isNotEmpty) {
          final defaultLocale = bundle?.defaultLocale ?? 'en';
          final arbJson = localeToArb[defaultLocale] ?? localeToArb.values.first;
          final stub = generateStub(
            arb: parseArbJson(arbJson),
            sourceLabel: 'strings/$defaultLocale.arb',
          );
          await _writeFile(root, '_types/strings.d.luau', stub);
          final stubDoc = documents.byPath('_types/strings.d.luau');
          if (stubDoc != null) {
            stubDoc.replaceAll(stub);
            stubDoc.markClean();
          } else {
            documents.open(
              uri: uriFor('_types/strings.d.luau'),
              path: '_types/strings.d.luau',
              text: stub,
            );
          }
          _definitionFiles['strings'] = stub;
          await language.setDefinition('strings', stub);
        }
      }

      await _loadDefinitionsFrom(p.join(root.path, '_types'));
      for (final e in _definitionFiles.entries) {
        if (e.key == 'strings') continue;
        await language.setDefinition(e.key, e.value);
      }
    } catch (e) {
      _lastDerivedError = e.toString();
    }
  }

  /// Persist dirty buffers and re-register the plugin script in the Rust registry.
  Future<void> registerToHost() async {
    final manifest = _manifest;
    final root = _root;
    if (manifest == null || root == null) {
      throw StateError('workspace not open');
    }

    await saveAll();

    final mainRel = manifest.main;
    final mainAbs = resolveUnderPluginRoot(root, mainRel);
    final mainDoc = documents.byPath(mainRel);
    final mainText = mainDoc?.text ?? await File(mainAbs).readAsString();

    final modules = <PluginModuleDto>[];
    for (final doc in documents.documents) {
      if (doc.path == mainRel) continue;
      if (doc.path.startsWith('_types/')) continue;
      if (!_isLuauPath(doc.path)) continue;
      final name = p.basenameWithoutExtension(doc.path);
      modules.add(PluginModuleDto(name: name, source: doc.text));
    }

    registrar.register(
      manifest: manifest,
      scriptSource: mainText,
      modules: modules,
    );
    final arb = _arbBundleJson;
    if (arb != null && arb.isNotEmpty) {
      registrar.registerStrings(_pluginId, arb);
    }
    notifyListeners();
  }

  Future<void> run({
    PluginGrantsDto? grants,
    String? locale,
  }) async {
    await registerToHost();
    registrar.start(_pluginId, grants: grants, locale: locale);
    notifyListeners();
  }

  Future<void> onDocumentEdited(IdeDocument doc) async {
    if (_isLuauPath(doc.path)) {
      await language.changeDocument(
        uri: doc.uri,
        version: doc.version,
        text: doc.text,
      );
    }
    notifyListeners();
  }

  /// Open [relativePath] from disk into the store if needed.
  Future<IdeDocument> ensureOpen(String relativePath) async {
    final root = _root;
    if (root == null) throw StateError('plugin not open');
    final abs = resolveUnderPluginRoot(root, relativePath);
    final rel = relativeUnderPluginRoot(root, abs);
    final existing = documents.byPath(rel);
    if (existing != null) return existing;
    final text = await File(abs).readAsString();
    final doc = documents.open(
      uri: uriFor(rel),
      path: rel,
      text: text,
    );
    if (_isLuauPath(rel) && language.isAvailable) {
      await language.openDocument(
        uri: doc.uri,
        languageId: 'luau',
        version: doc.version,
        text: doc.text,
      );
    }
    notifyListeners();
    return doc;
  }

  Future<void> disposeFacade() async {
    await language.disposeService();
    documents.clear();
  }

  Future<void> _ensureModuleInManifest(String rel) async {
    final root = _root;
    final manifest = _manifest;
    if (root == null || manifest == null) return;
    final manifestPath = (await _manifestFile(root))?.path;
    if (manifestPath == null) return;
    final relManifest =
        p.relative(manifestPath, from: root.path).replaceAll('\\', '/');
    final doc = documents.byPath(relManifest);
    if (doc == null) return;
    // Only auto-patch YAML with a simple modules append when missing.
    if (!relManifest.endsWith('.yaml') && !relManifest.endsWith('.yml')) {
      return;
    }
    final name = p.basenameWithoutExtension(rel);
    if (doc.text.contains('name: $name') || doc.text.contains('path: $rel')) {
      return;
    }
    final addition = '\nmodules:\n  - name: $name\n    path: $rel\n';
    if (doc.text.contains(RegExp(r'^modules:\s*$', multiLine: true)) ||
        doc.text.contains('\nmodules:')) {
      doc.replaceAll('${doc.text.trimRight()}\n  - name: $name\n    path: $rel\n');
    } else {
      doc.replaceAll('${doc.text.trimRight()}$addition');
    }
  }

  Future<Map<String, String>> _readArbMap(
    Directory root,
    Map<String, dynamic> map,
  ) async {
    final localeToArb = <String, String>{};
    for (final dirName in const ['strings', 'l10n']) {
      final dir = Directory(p.join(root.path, dirName));
      if (!await dir.exists()) continue;
      await for (final ent in dir.list()) {
        if (ent is! File || !ent.path.endsWith('.arb')) continue;
        final locale = p.basenameWithoutExtension(ent.path);
        final rel = p.relative(ent.path, from: root.path).replaceAll('\\', '/');
        localeToArb[locale] =
            documents.byPath(rel)?.text ?? await ent.readAsString();
      }
      if (localeToArb.isNotEmpty) break;
    }
    return localeToArb;
  }

  Future<void> _loadDefinitionsFrom(String dirPath) async {
    final dir = Directory(dirPath);
    if (!await dir.exists()) return;
    await for (final ent in dir.list()) {
      if (ent is! File) continue;
      final base = p.basename(ent.path);
      if (!base.endsWith('.d.luau')) continue;
      final key = base.substring(0, base.length - '.d.luau'.length);
      final rel = p.relative(ent.path, from: _root!.path).replaceAll('\\', '/');
      _definitionFiles[key] =
          documents.byPath(rel)?.text ?? await ent.readAsString();
    }
  }

  Future<void> _writeFile(Directory root, String relative, String text) async {
    final abs = resolveUnderPluginRoot(root, relative);
    final file = File(abs);
    await file.parent.create(recursive: true);
    await file.writeAsString(text);
  }

  Map<String, dynamic> _decodeManifest(String raw, String path) {
    if (path.endsWith('.yaml') || path.endsWith('.yml')) {
      return jsonDecode(jsonEncode(loadYaml(raw))) as Map<String, dynamic>;
    }
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  static Future<File?> _manifestFile(Directory dir) async {
    for (final name in const ['plugin.yaml', 'plugin.yml', 'plugin.json']) {
      final f = File(p.join(dir.path, name));
      if (await f.exists()) return f;
    }
    return null;
  }

  static bool _isLuauPath(String path) =>
      path.endsWith('.lua') || path.endsWith('.luau');

  static bool _isEditableRelative(String rel) {
    final lower = rel.toLowerCase();
    return lower.endsWith('.lua') ||
        lower.endsWith('.luau') ||
        lower.endsWith('.yaml') ||
        lower.endsWith('.yml') ||
        lower.endsWith('.json') ||
        lower.endsWith('.arb') ||
        lower.endsWith('.luaurc') ||
        lower.endsWith('.md') ||
        lower.endsWith('.txt');
  }
}
