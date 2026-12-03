#!/usr/bin/env dart
// Bootstrap: stamp FRB api forwards + Dart LuaPluginBridge adapter.
//
// Assumes an existing FRB app (flutter_rust_bridge.yaml + Native Assets or Cargokit). Does NOT
// create FRB from scratch.
//
// fluau.yaml is optional — built-in defaults apply when the file is missing.
// Create one to override stamp paths or dart.frb_plugin_import.
// dart.frb_plugin_import defaults to package:<pubspec.name>/src/rust/api/<stem>.dart.
//
// Usage (from an app with fluau dependency):
//   dart run fluau:bootstrap
//   dart run fluau:bootstrap --config path/to/fluau.yaml
//   dart run fluau:bootstrap --generate-frb
//
// Recommended order:
//   1. Ensure rust api_module exists (this script stamps it)
//   2. flutter_rust_bridge_codegen generate
//   3. Re-run this script to refresh the Dart adapter (or use --generate-frb)

import 'dart:io';

import 'package:yaml/yaml.dart';

const _defaultCrateRoot = 'rust/';
const _defaultApiModule = 'src/api/fluau.rs';
const _defaultLuaRoot = 'lib/fluau/';
const _defaultFrbVersion = '2.13.0';
const _fluauCargoDep = 'fluau = "0.1"';
const _fluauBuildDep =
    'fluau = { version = "0.1", default-features = false, features = ["stub-gen"] }';
const _buildRsOneLiner = '''
fn main() {
    fluau::emit_host_stubs();
}
''';

final _starterYaml = '''
# Optional — omit fluau.yaml to use these defaults.
# frb_plugin_import is inferred from pubspec.yaml name when omitted.
rust:
  crate_root: $_defaultCrateRoot
  api_module: $_defaultApiModule
  # host_apis: src/demo_host   # optional stub scan root (default: full src/)
dart:
  lua_root: $_defaultLuaRoot
  # bridge_adapter defaults to <lua_root>/fluau_bridge.g.dart
# stubs:
#   host_d_luau: assets/plugins/_types/host.d.luau
frb_version: "$_defaultFrbVersion"
'''.trim();

void main(List<String> args) async {
  var configPath = 'fluau.yaml';
  var generateFrb = false;
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--config' && i + 1 < args.length) {
      configPath = args[++i];
    } else if (args[i] == '--generate-frb') {
      generateFrb = true;
    } else if (args[i] == '--help' || args[i] == '-h') {
      stdout.writeln(
        'Usage: dart run fluau:bootstrap [--config FILE] [--generate-frb]\n'
        '\n'
        'fluau.yaml is optional. Defaults when omitted:\n'
        '  rust.crate_root:         $_defaultCrateRoot\n'
        '  rust.api_module:         $_defaultApiModule\n'
        '  dart.lua_root:           $_defaultLuaRoot\n'
        '  dart.bridge_adapter:     <lua_root>/fluau_bridge.g.dart\n'
        '  dart.frb_plugin_import:  package:<pubspec.name>/src/rust/api/<stem>.dart\n'
        '  frb_version:             $_defaultFrbVersion\n'
        '\n'
        'Also: ensures pub mod <stem> in api/mod.rs, fluau in Cargo.toml,\n'
        'build.rs with emit_host_stubs(), and stub-gen under [build-dependencies].\n'
        'Re-run after upgrading fluau so stamped façades stay aligned.\n'
        '\n'
        'Create fluau.yaml to override paths. Example starter:\n'
        '\n'
        '$_starterYaml',
      );
      exit(0);
    }
  }

  final root = Directory.current.path;
  final configFile = File(configPath);
  final YamlMap rust;
  final YamlMap dart;
  final String? frbVersionRaw;
  final usedDefaultsOnly = !configFile.existsSync();

  if (usedDefaultsOnly) {
    stderr.writeln(
      'No $configPath — using built-in defaults '
      '(frb_plugin_import inferred from pubspec.yaml).\n'
      'Create fluau.yaml only when stamp paths differ:\n'
      '\n'
      '$_starterYaml\n',
    );
    rust = YamlMap();
    dart = YamlMap();
    frbVersionRaw = null;
  } else {
    final doc = loadYaml(configFile.readAsStringSync()) as YamlMap;
    rust = doc['rust'] as YamlMap? ?? YamlMap();
    dart = doc['dart'] as YamlMap? ?? YamlMap();
    frbVersionRaw = doc['frb_version'] as String?;
  }

  final crateRoot =
      _join(root, (rust['crate_root'] as String?) ?? _defaultCrateRoot);
  final apiModuleRel = (rust['api_module'] as String?) ?? _defaultApiModule;
  final apiModule = _join(crateRoot, apiModuleRel);
  final moduleStem = _moduleStem(apiModuleRel);
  final luaRootRel = (dart['lua_root'] as String?) ?? _defaultLuaRoot;
  final defaultBridge = _join(luaRootRel, 'fluau_bridge.g.dart');
  final bridgeRel = (dart['bridge_adapter'] as String?) ?? defaultBridge;
  final bridgePath = _join(root, bridgeRel);
  final frbVersion = frbVersionRaw ?? _defaultFrbVersion;

  final configuredImport = dart['frb_plugin_import'] as String?;
  final String frbImport;
  if (configuredImport != null && configuredImport.isNotEmpty) {
    frbImport = configuredImport;
  } else {
    final packageName = _readPubspecPackageName(root);
    if (packageName == null) {
      stderr.writeln(
        'Warning: could not read package name from pubspec.yaml — '
        'set dart.frb_plugin_import in fluau.yaml '
        '(expected package:<name>/src/rust/api/$moduleStem.dart).',
      );
      frbImport = 'package:app/src/rust/api/$moduleStem.dart';
    } else {
      frbImport = 'package:$packageName/src/rust/api/$moduleStem.dart';
    }
  }

  final report = _BootstrapReport();
  _ensureCargoDeps(crateRoot, report);
  _ensureBuildRs(crateRoot, report);
  final rustCreated = _stampRustApiIfMissing(apiModule);
  // Fresh stamps already include current APIs — migrate only existing façades.
  final pathMigrated =
      rustCreated ? false : _migrateRustHostApiInfoPath(apiModule);
  final stringsMigrated =
      rustCreated ? false : _migrateRustPluginStringsApis(apiModule);
  if (rustCreated) {
    report.rustApi = 'created';
  } else if (pathMigrated || stringsMigrated) {
    final bits = <String>[
      if (pathMigrated) 'HostApiInfo.path',
      if (stringsMigrated) 'strings/locale',
    ];
    report.rustApi = 'migrated (${bits.join(', ')})';
  } else {
    report.rustApi = 'unchanged (already up to date)';
  }
  _ensureApiModDecl(apiModule, moduleStem, report);
  _stampDartAdapter(bridgePath, frbImport, report);

  final rustFacadeChanged = rustCreated || pathMigrated || stringsMigrated;

  stdout.writeln('');
  stdout.writeln('Summary:');
  stdout.writeln('  Cargo.toml [dependencies]       ${report.cargoDeps}');
  stdout.writeln('  Cargo.toml [build-dependencies] ${report.cargoBuildDeps}');
  stdout.writeln('  build.rs                        ${report.buildRs}');
  stdout.writeln('  Rust API                        ${report.rustApi}');
  stdout.writeln('  Dart bridge                     ${report.dartBridge}');
  stdout.writeln('  api/mod.rs                      ${report.apiMod}');
  stdout.writeln('');
  stdout.writeln('Paths:');
  stdout.writeln('  Rust api:     $apiModule');
  stdout.writeln('  Dart bridge:  $bridgePath');
  stdout.writeln('  build.rs:     ${_join(crateRoot, 'build.rs')}');
  stdout.writeln('  FRB import:   $frbImport');
  stdout.writeln('  FRB version:  $frbVersion');
  stdout.writeln('');
  if (rustFacadeChanged) {
    stdout.writeln(
      'Next: flutter_rust_bridge_codegen generate '
      '(required — Rust FRB façade changed), then rebuild.\n'
      '  Or: dart run fluau:bootstrap --generate-frb',
    );
  } else {
    stdout.writeln(
      'Next: No Rust API changes. FRB generate is optional unless '
      'Dart FRB bindings are still missing symbols.\n'
      '  Rebuild the app; use --generate-frb if needed.',
    );
  }

  if (generateFrb) {
    stdout.writeln('Running flutter_rust_bridge_codegen generate…');
    final result = await Process.run(
      'flutter_rust_bridge_codegen',
      ['generate'],
      workingDirectory: root,
      runInShell: true,
    );
    stdout.write(result.stdout);
    stderr.write(result.stderr);
    if (result.exitCode != 0) {
      exit(result.exitCode);
    }
    // Refresh adapter after generate in case symbols changed.
    _stampDartAdapter(bridgePath, frbImport, report);
    stdout.writeln('Refreshed Dart adapter after FRB generate.');
  }
}

/// Per-step outcomes for the end-of-run Summary.
class _BootstrapReport {
  String cargoDeps = 'skipped';
  String cargoBuildDeps = 'skipped';
  String buildRs = 'skipped';
  String? rustApi;
  String dartBridge = 'skipped';
  String apiMod = 'skipped';
}

String _join(String a, String b) {
  if (b.startsWith('/')) return b;
  final left = a.endsWith('/') ? a.substring(0, a.length - 1) : a;
  final right = b.startsWith('./') ? b.substring(2) : b;
  return '$left${Platform.pathSeparator}$right'.replaceAll('/', Platform.pathSeparator);
}

/// Basename without extension: `src/api/fluau.rs` → `fluau`.
String _moduleStem(String apiModuleRel) {
  final normalized = apiModuleRel.replaceAll('\\', '/');
  final base = normalized.split('/').last;
  final dot = base.lastIndexOf('.');
  return dot > 0 ? base.substring(0, dot) : base;
}

String? _readPubspecPackageName(String root) {
  final pubspec = File(_join(root, 'pubspec.yaml'));
  if (!pubspec.existsSync()) return null;
  try {
    final doc = loadYaml(pubspec.readAsStringSync());
    if (doc is YamlMap) {
      final name = doc['name'];
      if (name is String && name.isNotEmpty) return name;
    }
  } catch (_) {}
  return null;
}

void _ensureCargoDeps(String crateRoot, _BootstrapReport report) {
  final cargo = File(_join(crateRoot, 'Cargo.toml'));
  if (!cargo.existsSync()) {
    stderr.writeln('Warning: no Cargo.toml at $crateRoot — skip dep check');
    report.cargoDeps = 'skipped (no Cargo.toml)';
    report.cargoBuildDeps = 'skipped (no Cargo.toml)';
    return;
  }
  var text = cargo.readAsStringSync();
  final deps = _ensureTomlKey(
    cargo: cargo,
    text: text,
    section: 'dependencies',
    line: _fluauCargoDep,
  );
  report.cargoDeps = deps.status;
  text = deps.text;
  final buildDeps = _ensureTomlKey(
    cargo: cargo,
    text: text,
    section: 'build-dependencies',
    line: _fluauBuildDep,
    createSection: true,
  );
  report.cargoBuildDeps = buildDeps.status;
}

/// Insert [line] under `[section]` when that section does not already define `fluau`.
({String text, String status}) _ensureTomlKey({
  required File cargo,
  required String text,
  required String section,
  required String line,
  bool createSection = false,
}) {
  if (_sectionHasKey(text, section, 'fluau')) {
    stdout.writeln(
      'Cargo.toml [$section]: unchanged (already configured)',
    );
    return (text: text, status: 'unchanged');
  }
  final header = RegExp('^\\[$section\\]\\s*\$', multiLine: true);
  final match = header.firstMatch(text);
  if (match == null) {
    if (!createSection) {
      stderr.writeln(
        'Warning: no [$section] section in ${cargo.path} — add manually:\n'
        '  $line',
      );
      return (text: text, status: 'warning (missing section)');
    }
    final updated = '${text.trimRight()}\n\n[$section]\n$line\n';
    cargo.writeAsStringSync(updated);
    stdout.writeln('Cargo.toml [$section]: created with fluau');
    return (text: updated, status: 'created');
  }
  final insertAt = match.end;
  final updated =
      '${text.substring(0, insertAt)}\n$line${text.substring(insertAt)}';
  cargo.writeAsStringSync(updated);
  stdout.writeln('Cargo.toml [$section]: added fluau');
  return (text: updated, status: 'updated');
}

bool _sectionHasKey(String text, String section, String key) {
  final header = RegExp('^\\[$section\\]\\s*\$', multiLine: true);
  final match = header.firstMatch(text);
  if (match == null) return false;
  final rest = text.substring(match.end);
  final nextSection = RegExp(r'^\[', multiLine: true).firstMatch(rest);
  final body = nextSection == null ? rest : rest.substring(0, nextSection.start);
  return RegExp('^\\s*${RegExp.escape(key)}\\s*=', multiLine: true)
      .hasMatch(body);
}

void _ensureBuildRs(String crateRoot, _BootstrapReport report) {
  final buildRs = File(_join(crateRoot, 'build.rs'));
  if (!buildRs.existsSync()) {
    buildRs.writeAsStringSync(_buildRsOneLiner);
    stdout.writeln('build.rs: created with fluau::emit_host_stubs()');
    report.buildRs = 'created';
    return;
  }
  final text = buildRs.readAsStringSync();
  if (text.contains('emit_host_stubs')) {
    stdout.writeln('build.rs: unchanged (already configured)');
    report.buildRs = 'unchanged';
    return;
  }
  final mainFn = RegExp(r'fn\s+main\s*\(\s*\)\s*\{');
  final match = mainFn.firstMatch(text);
  if (match == null) {
    stderr.writeln(
      'Warning: ${buildRs.path} has no `fn main()` — add this inside main:\n'
      '  fluau::emit_host_stubs();',
    );
    report.buildRs = 'warning (no fn main)';
    return;
  }
  final updated =
      '${text.substring(0, match.end)}\n    fluau::emit_host_stubs();'
      '${text.substring(match.end)}';
  buildRs.writeAsStringSync(updated);
  stdout.writeln('build.rs: injected fluau::emit_host_stubs()');
  report.buildRs = 'updated';
}

/// Returns true if a new Rust API module was created.
bool _stampRustApiIfMissing(String apiModule) {
  final file = File(apiModule);
  if (file.existsSync()) {
    stdout.writeln(
      'Rust API: kept existing façade (not overwritten): $apiModule',
    );
    return false;
  }
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(_rustApiTemplate);
  stdout.writeln('Rust API: created $apiModule');
  return true;
}

/// Drop stale `HostApiInfo.path` from an existing stamped façade.
/// Returns true if the file was modified.
bool _migrateRustHostApiInfoPath(String apiModule) {
  final file = File(apiModule);
  if (!file.existsSync()) return false;
  var text = file.readAsStringSync();
  if (!RegExp(
    r'struct\s+HostApiInfo\s*\{[^}]*pub\s+path\s*:',
    dotAll: true,
  ).hasMatch(text)) {
    return false;
  }
  final before = text;
  text = text.replaceAllMapped(
    RegExp(r'(pub\s+struct\s+HostApiInfo\s*\{)([^}]*)(\})', dotAll: true),
    (m) {
      final body =
          m[2]!.replaceAll(RegExp(r'\n[ \t]*pub path:\s*String,'), '');
      return '${m[1]}$body${m[3]}';
    },
  );
  text = text.replaceAllMapped(
    RegExp(r'(HostApiInfo\s*\{)([^}]*)(\})', dotAll: true),
    (m) {
      final body = m[2]!.replaceAll(RegExp(r'\n?[ \t]*path:\s*[^,]+,'), '');
      return '${m[1]}$body${m[3]}';
    },
  );
  if (text == before) {
    stderr.writeln(
      'Warning: $apiModule still looks like it has HostApiInfo.path — '
      'remove `pub path` manually (id is grant key and Lua path).',
    );
    return false;
  }
  file.writeAsStringSync(text);
  stdout.writeln('Rust API: migrated HostApiInfo.path out of $apiModule');
  return true;
}

/// Inject ARB strings / locale FRB entry points into an existing Rust façade.
///
/// Hosts customize `ensure()` / setup — we never overwrite the whole module.
/// Returns true if the file was modified.
bool _migrateRustPluginStringsApis(String apiModule) {
  final file = File(apiModule);
  if (!file.existsSync()) return false;
  var text = file.readAsStringSync();
  if (text.contains('fn register_plugin_strings') &&
      text.contains('fn start_registered_plugin_locale') &&
      text.contains('fn start_registered_plugin_with_grants_locale')) {
    stdout.writeln(
      'Rust API: façade already has plugin strings/locale APIs',
    );
    return false;
  }

  final useEnsure = _rustFnBodyContains(text, 'register_plugin', 'ensure()') ||
      _rustFnBodyContains(text, 'start_registered_plugin', 'ensure()');
  final ensureLine = useEnsure ? '    ensure();\n' : '';

  var changed = false;

  if (!text.contains('fn register_plugin_strings')) {
    final inserted = _insertAfterRustFn(
      text,
      'register_plugin',
      '''
#[flutter_rust_bridge::frb(sync)]
pub fn register_plugin_strings(
    plugin_id: String,
    bundle_json: String,
) -> Result<(), String> {
$ensureLine    core::register_plugin_strings(&plugin_id, &bundle_json)
}
''',
    );
    if (inserted == null) {
      stderr.writeln(
        'Warning: could not insert register_plugin_strings into $apiModule — '
        'add it manually (see fluau example rust/src/api/plugin.rs).',
      );
      return false;
    }
    text = inserted;
    changed = true;
  }

  if (!text.contains('fn start_registered_plugin_locale')) {
    final inserted = _insertAfterRustFn(
      text,
      'start_registered_plugin',
      '''
#[flutter_rust_bridge::frb(sync)]
pub fn start_registered_plugin_locale(
    plugin_id: String,
    locale: Option<String>,
) -> Result<(), String> {
$ensureLine    core::start_registered_plugin_locale(&plugin_id, locale)
}
''',
    );
    if (inserted == null) {
      stderr.writeln(
        'Warning: could not insert start_registered_plugin_locale into $apiModule',
      );
    } else {
      text = inserted;
      changed = true;
    }
  }

  if (!text.contains('fn start_registered_plugin_with_grants_locale')) {
    final inserted = _insertAfterRustFn(
      text,
      'start_registered_plugin_with_grants',
      '''
#[flutter_rust_bridge::frb(sync)]
pub fn start_registered_plugin_with_grants_locale(
    plugin_id: String,
    grants: PluginGrants,
    locale: Option<String>,
) -> Result<(), String> {
$ensureLine    core::start_registered_plugin_with_grants_locale(&plugin_id, grants.into(), locale)
}
''',
    );
    if (inserted == null) {
      stderr.writeln(
        'Warning: could not insert start_registered_plugin_with_grants_locale '
        'into $apiModule',
      );
    } else {
      text = inserted;
      changed = true;
    }
  }

  if (!changed) return false;
  file.writeAsStringSync(text);
  stdout.writeln(
    'Rust API: migrated plugin strings/locale FRB APIs into $apiModule',
  );
  return true;
}

/// Whether [needle] appears inside the body of `pub fn [fnName]`.
bool _rustFnBodyContains(String source, String fnName, String needle) {
  final start = _rustFnBodyStart(source, fnName);
  if (start < 0) return false;
  final end = _matchingBraceEnd(source, start);
  if (end < 0) return false;
  return source.substring(start, end).contains(needle);
}

/// Insert [snippet] immediately after the closing brace of `pub fn [fnName]`.
String? _insertAfterRustFn(String source, String fnName, String snippet) {
  final start = _rustFnBodyStart(source, fnName);
  if (start < 0) return null;
  final end = _matchingBraceEnd(source, start);
  if (end < 0) return null;
  final insertAt = end + 1;
  final before = source.substring(0, insertAt);
  final after = source.substring(insertAt);
  final gap = after.startsWith('\n') ? '\n' : '\n\n';
  return '$before$gap${snippet.trimRight()}\n$after';
}

/// Index of `{` that opens `pub fn [fnName]`, or -1.
int _rustFnBodyStart(String source, String fnName) {
  final re = RegExp(
    r'#\[flutter_rust_bridge::frb[^\]]*\]\s*'
    r'pub\s+fn\s+' +
        RegExp.escape(fnName) +
        r'\s*\(',
  );
  // Prefer the exact fn name not followed by `_locale` / `_strings` suffix.
  for (final m in re.allMatches(source)) {
    // Ensure we matched the bare name: check char after name is not an identifier.
    final nameStart = source.lastIndexOf(fnName, m.end);
    if (nameStart < 0) continue;
    final after = nameStart + fnName.length;
    if (after < source.length &&
        (source[after] == '_' ||
            RegExp(r'[A-Za-z0-9]').hasMatch(source[after]))) {
      continue; // longer name like start_registered_plugin_locale
    }
    final brace = source.indexOf('{', m.end);
    if (brace < 0) return -1;
    return brace;
  }
  // Fallback without frb attribute.
  final re2 = RegExp(r'pub\s+fn\s+' + RegExp.escape(fnName) + r'\s*\(');
  for (final m in re2.allMatches(source)) {
    final nameStart = source.lastIndexOf(fnName, m.end);
    if (nameStart < 0) continue;
    final after = nameStart + fnName.length;
    if (after < source.length &&
        (source[after] == '_' ||
            RegExp(r'[A-Za-z0-9]').hasMatch(source[after]))) {
      continue;
    }
    final brace = source.indexOf('{', m.end);
    if (brace < 0) return -1;
    return brace;
  }
  return -1;
}

/// Index of matching `}` for `{` at [openBrace], or -1.
int _matchingBraceEnd(String source, int openBrace) {
  var depth = 0;
  for (var i = openBrace; i < source.length; i++) {
    final c = source[i];
    if (c == '{') {
      depth++;
    } else if (c == '}') {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

/// Ensure `pub mod <stem>;` in the sibling `api/mod.rs` when api_module is under `api/`.
void _ensureApiModDecl(String apiModule, String stem, _BootstrapReport report) {
  final normalized = apiModule.replaceAll('\\', '/');
  final apiDirMarker = '/api/';
  final idx = normalized.lastIndexOf(apiDirMarker);
  if (idx < 0) {
    stdout.writeln(
      'api/mod.rs: skipped (api_module is not under …/api/)',
    );
    report.apiMod = 'skipped (not under api/)';
    return;
  }
  final apiDir = normalized.substring(0, idx + apiDirMarker.length - 1);
  final modRs = File('$apiDir/mod.rs'.replaceAll('/', Platform.pathSeparator));
  final decl = 'pub mod $stem;';
  final already = RegExp(
    r'(?:pub\s+)?mod\s+' + RegExp.escape(stem) + r'\s*;',
  );

  if (modRs.existsSync()) {
    final text = modRs.readAsStringSync();
    if (already.hasMatch(text)) {
      stdout.writeln('api/mod.rs: unchanged (already declares mod $stem)');
      report.apiMod = 'unchanged';
      return;
    }
    final trimmed = text.trimRight();
    final next = trimmed.isEmpty ? '$decl\n' : '$trimmed\n$decl\n';
    modRs.writeAsStringSync(next);
    stdout.writeln('api/mod.rs: registered `$decl`');
    report.apiMod = 'updated';
    return;
  }

  modRs.parent.createSync(recursive: true);
  modRs.writeAsStringSync('$decl\n');
  stdout.writeln('api/mod.rs: created with `$decl`');
  report.apiMod = 'created';
}

/// Always overwrite the stamped Dart bridge adapter (`.g.dart` — do not hand-edit).
void _stampDartAdapter(
  String bridgePath,
  String frbImport,
  _BootstrapReport report,
) {
  final file = File(bridgePath);
  file.parent.createSync(recursive: true);
  final existed = file.existsSync();
  file.writeAsStringSync(_dartAdapterTemplate(frbImport));
  stdout.writeln(
    existed
        ? 'Dart bridge: rewritten $bridgePath'
        : 'Dart bridge: wrote $bridgePath',
  );
  report.dartBridge = existed ? 'rewritten' : 'created';
}

const _rustApiTemplate = r'''//! Stamped FRB façade — forwards to fluau.
//! Customize: call your app `setup()` from init; keep DTOs FRB-compatible.

use fluau::{
    self as core,
    HostApiPermission as RegistryHostApiPermission, PluginGrants as RegistryGrants,
    PluginManifest as RegistryManifest, PluginModule as RegistryModule,
    PluginPermissions as RegistryPermissions, PluginResponse as SessionPluginResponse,
};

#[derive(Clone, Debug)]
pub struct HostApiPermission {
    pub id: String,
    pub required: bool,
    pub constraints_json: String,
}

impl From<RegistryHostApiPermission> for HostApiPermission {
    fn from(value: RegistryHostApiPermission) -> Self {
        Self {
            id: value.id,
            required: value.required,
            constraints_json: value.constraints_json,
        }
    }
}

impl From<HostApiPermission> for RegistryHostApiPermission {
    fn from(value: HostApiPermission) -> Self {
        Self {
            id: value.id,
            required: value.required,
            constraints_json: value.constraints_json,
        }
    }
}

#[derive(Clone, Debug, Default)]
pub struct PluginPermissions {
    pub host: Vec<HostApiPermission>,
    pub libraries: Vec<String>,
}

impl From<RegistryPermissions> for PluginPermissions {
    fn from(value: RegistryPermissions) -> Self {
        Self {
            host: value.host.into_iter().map(Into::into).collect(),
            libraries: value.libraries,
        }
    }
}

impl From<PluginPermissions> for RegistryPermissions {
    fn from(value: PluginPermissions) -> Self {
        Self {
            host: value.host.into_iter().map(Into::into).collect(),
            libraries: value.libraries,
        }
    }
}

#[derive(Clone, Debug, Default)]
pub struct PluginGrants {
    pub host_apis: Vec<String>,
    pub libraries: Vec<String>,
}

impl From<RegistryGrants> for PluginGrants {
    fn from(value: RegistryGrants) -> Self {
        Self {
            host_apis: value.host_apis,
            libraries: value.libraries,
        }
    }
}

impl From<PluginGrants> for RegistryGrants {
    fn from(value: PluginGrants) -> Self {
        Self {
            host_apis: value.host_apis,
            libraries: value.libraries,
        }
    }
}

#[derive(Clone, Debug)]
pub struct PluginModule {
    pub name: String,
    pub source: String,
}

impl From<PluginModule> for RegistryModule {
    fn from(value: PluginModule) -> Self {
        Self {
            name: value.name,
            source: value.source,
        }
    }
}

#[derive(Clone, Debug)]
pub struct PluginManifest {
    pub id: String,
    pub name: String,
    pub version: String,
    pub script: String,
    pub main: String,
    pub capabilities: Vec<String>,
    pub permissions: PluginPermissions,
}

impl From<RegistryManifest> for PluginManifest {
    fn from(value: RegistryManifest) -> Self {
        Self {
            id: value.id,
            name: value.name,
            version: value.version,
            script: value.script,
            main: value.main,
            capabilities: value.capabilities,
            permissions: value.permissions.into(),
        }
    }
}

impl From<PluginManifest> for RegistryManifest {
    fn from(value: PluginManifest) -> Self {
        Self {
            id: value.id,
            name: value.name,
            version: value.version,
            script: value.script,
            main: value.main,
            capabilities: value.capabilities,
            permissions: value.permissions.into(),
        }
    }
}

#[derive(Clone, Debug)]
pub struct PluginResponse {
    pub widget_json: String,
    pub provide_results: Vec<String>,
    pub debug_pause_json: Option<String>,
}

impl From<SessionPluginResponse> for PluginResponse {
    fn from(value: SessionPluginResponse) -> Self {
        Self {
            widget_json: value.widget_json,
            provide_results: value.provide_results,
            debug_pause_json: value.debug_pause_json,
        }
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn register_plugin(
    manifest: PluginManifest,
    script_source: String,
    modules: Vec<PluginModule>,
) -> Result<(), String> {
    core::register_plugin(
        manifest.into(),
        script_source,
        modules.into_iter().map(Into::into).collect(),
    )
}

#[flutter_rust_bridge::frb(sync)]
pub fn register_plugin_strings(
    plugin_id: String,
    bundle_json: String,
) -> Result<(), String> {
    core::register_plugin_strings(&plugin_id, &bundle_json)
}

#[flutter_rust_bridge::frb(sync)]
pub fn list_plugins() -> Result<Vec<PluginManifest>, String> {
    Ok(core::list_plugins()?.into_iter().map(Into::into).collect())
}

#[flutter_rust_bridge::frb(sync)]
pub fn get_plugin(plugin_id: String) -> Result<PluginManifest, String> {
    core::get_plugin(&plugin_id).map(Into::into)
}

#[flutter_rust_bridge::frb(sync)]
pub fn plugin_has_capability(plugin_id: String, capability: String) -> Result<bool, String> {
    core::plugin_has_capability(&plugin_id, &capability)
}

#[flutter_rust_bridge::frb(sync)]
pub fn start_registered_plugin(plugin_id: String) -> Result<(), String> {
    core::start_registered_plugin(&plugin_id)
}

#[flutter_rust_bridge::frb(sync)]
pub fn start_registered_plugin_locale(
    plugin_id: String,
    locale: Option<String>,
) -> Result<(), String> {
    core::start_registered_plugin_locale(&plugin_id, locale)
}

#[flutter_rust_bridge::frb(sync)]
pub fn start_registered_plugin_with_grants(
    plugin_id: String,
    grants: PluginGrants,
) -> Result<(), String> {
    core::start_registered_plugin_with_grants(&plugin_id, grants.into())
}

#[flutter_rust_bridge::frb(sync)]
pub fn start_registered_plugin_with_grants_locale(
    plugin_id: String,
    grants: PluginGrants,
    locale: Option<String>,
) -> Result<(), String> {
    core::start_registered_plugin_with_grants_locale(&plugin_id, grants.into(), locale)
}

#[flutter_rust_bridge::frb(sync)]
pub fn start_plugin(plugin_id: String, script: String) -> Result<(), String> {
    let perms = core::PluginPermissions::default();
    let grants = core::PluginGrants::default();
    core::start_plugin(&plugin_id, &script, perms, grants)
}

#[flutter_rust_bridge::frb(sync)]
pub fn stop_plugin(plugin_id: String) -> Result<(), String> {
    core::stop_plugin(&plugin_id)
}

#[flutter_rust_bridge::frb(sync)]
pub fn render_plugin(plugin_id: String) -> Result<PluginResponse, String> {
    core::render_plugin(&plugin_id).map(Into::into)
}

/// Rust-first async render: parks on breakpoints and waits until continue finishes.
pub fn render_plugin_await_debug(plugin_id: String) -> Result<PluginResponse, String> {
    ensure();
    core::render_plugin_await_debug(&plugin_id).map(Into::into)
}

/// Subscribe to out-of-band debugger pause events.
///
/// Payload per event: JSON `{ "pluginId": "...", "pause": { ... } }`.
pub fn debug_pause_events(sink: crate::frb_generated::StreamSink<String>) {
    ensure();
    fluau::debug_set_pause_listener(Some(std::sync::Arc::new(move |plugin_id, pause_json| {
        let payload = serde_json::json!({
            "pluginId": plugin_id,
            "pause": serde_json::from_str::<serde_json::Value>(pause_json)
                .unwrap_or(serde_json::Value::Null),
        })
        .to_string();
        let _ = sink.add(payload);
    })));
}

pub fn plugin_on_event(
    plugin_id: String,
    event_json: String,
    fields_json: Option<String>,
) -> Result<PluginResponse, String> {
    core::plugin_on_event(&plugin_id, &event_json, fields_json.as_deref()).map(Into::into)
}

pub fn call_plugin(
    plugin_id: String,
    method: String,
    args_json: String,
) -> Result<String, String> {
    core::call_plugin(&plugin_id, &method, &args_json)
}

#[derive(Clone, Debug)]
pub struct HostApiInfo {
    pub id: String,
    pub summary: String,
}

#[flutter_rust_bridge::frb(sync)]
pub fn list_host_api_info() -> Vec<HostApiInfo> {
    core::host::list_host_apis()
        .into_iter()
        .map(|e| HostApiInfo {
            id: e.id,
            summary: e.summary,
        })
        .collect()
}

#[flutter_rust_bridge::frb(sync)]
pub fn get_plugin_sources(plugin_id: String) -> Result<String, String> {
    ensure();
    core::get_plugin_sources_json(&plugin_id)
}
''';

String _dartAdapterTemplate(String frbImport) => '''
// GENERATED by fluau:bootstrap — LuaPluginBridge ↔ FRB.
// DO NOT EDIT — re-run `dart run fluau:bootstrap` after upgrading fluau
// or changing dart.frb_plugin_import / FRB plugin API paths.

import 'dart:convert';

import 'package:fluau/fluau.dart';
import '$frbImport' as frb;

class FrbLuaPluginBridge implements LuaPluginBridge {
  @override
  void registerPlugin({
    required PluginManifestDto manifest,
    required String scriptSource,
    required List<PluginModuleDto> modules,
  }) {
    frb.registerPlugin(
      manifest: _toFrbManifest(manifest),
      scriptSource: scriptSource,
      modules: modules
          .map((m) => frb.PluginModule(name: m.name, source: m.source))
          .toList(),
    );
  }

  @override
  List<PluginManifestDto> listPlugins() =>
      frb.listPlugins().map(_fromFrbManifest).toList();

  @override
  PluginManifestDto getPlugin(String pluginId) =>
      _fromFrbManifest(frb.getPlugin(pluginId: pluginId));

  @override
  bool pluginHasCapability(String pluginId, String capability) =>
      frb.pluginHasCapability(pluginId: pluginId, capability: capability);

  @override
  void registerPluginStrings(String pluginId, String bundleJson) {
    frb.registerPluginStrings(pluginId: pluginId, bundleJson: bundleJson);
  }

  @override
  void startRegisteredPlugin(String pluginId, {String? locale}) {
    if (locale != null) {
      frb.startRegisteredPluginLocale(pluginId: pluginId, locale: locale);
    } else {
      frb.startRegisteredPlugin(pluginId: pluginId);
    }
  }

  @override
  void startRegisteredPluginWithGrants(
    String pluginId,
    PluginGrantsDto grants, {
    String? locale,
  }) {
    final g = frb.PluginGrants(
      hostApis: grants.hostApis,
      libraries: grants.libraries,
    );
    if (locale != null) {
      frb.startRegisteredPluginWithGrantsLocale(
        pluginId: pluginId,
        grants: g,
        locale: locale,
      );
    } else {
      frb.startRegisteredPluginWithGrants(pluginId: pluginId, grants: g);
    }
  }

  @override
  void startPlugin(String pluginId, String script) =>
      frb.startPlugin(pluginId: pluginId, script: script);

  @override
  void stopPlugin(String pluginId) => frb.stopPlugin(pluginId: pluginId);

  @override
  PluginResponseDto renderPlugin(String pluginId) {
    final r = frb.renderPlugin(pluginId: pluginId);
    return PluginResponseDto(
      widgetJson: r.widgetJson,
      provideResults: r.provideResults,
      debugPauseJson: r.debugPauseJson,
    );
  }

  @override
  Future<PluginResponseDto> renderPluginAwaitDebug(String pluginId) async {
    final r = await frb.renderPluginAwaitDebug(pluginId: pluginId);
    return PluginResponseDto(
      widgetJson: r.widgetJson,
      provideResults: r.provideResults,
      debugPauseJson: r.debugPauseJson,
    );
  }

  @override
  Stream<String> debugPauseEvents() => frb.debugPauseEvents();

  @override
  Future<PluginResponseDto> pluginOnEvent({
    required String pluginId,
    required String eventJson,
    String? fieldsJson,
  }) async {
    final r = await frb.pluginOnEvent(
      pluginId: pluginId,
      eventJson: eventJson,
      fieldsJson: fieldsJson,
    );
    return PluginResponseDto(
      widgetJson: r.widgetJson,
      provideResults: r.provideResults,
      debugPauseJson: r.debugPauseJson,
    );
  }

  @override
  Future<String> callPlugin({
    required String pluginId,
    required String method,
    required String argsJson,
  }) =>
      frb.callPlugin(
        pluginId: pluginId,
        method: method,
        argsJson: argsJson,
      );

  @override
  List<HostApiInfoDto> listHostApiInfo() => frb
      .listHostApiInfo()
      .map((i) => HostApiInfoDto(id: i.id, summary: i.summary))
      .toList();

  @override
  String getPluginSources(String pluginId) =>
      frb.getPluginSources(pluginId: pluginId);

  @override
  void debugAttach(String pluginId) => frb.debugAttach(pluginId: pluginId);

  @override
  void debugDetach(String pluginId) => frb.debugDetach(pluginId: pluginId);

  @override
  int debugSetBreakpoint(String pluginId, String source, int line) =>
      frb.debugSetBreakpoint(pluginId: pluginId, source: source, line: line);

  @override
  void debugClearBreakpoint(String pluginId, String source, int line) =>
      frb.debugClearBreakpoint(pluginId: pluginId, source: source, line: line);

  @override
  String debugStack(String pluginId) => frb.debugStack(pluginId: pluginId);

  @override
  String debugLocals(String pluginId, int frame) =>
      frb.debugLocals(pluginId: pluginId, frame: frame);

  @override
  Future<String> debugContinue(String pluginId) =>
      frb.debugContinue(pluginId: pluginId);

  @override
  Future<String> debugStepInto(String pluginId) =>
      frb.debugStepInto(pluginId: pluginId);

  @override
  Future<String> debugStepOver(String pluginId) =>
      frb.debugStepOver(pluginId: pluginId);

  @override
  Future<String> debugStepOut(String pluginId) =>
      frb.debugStepOut(pluginId: pluginId);
}

frb.PluginManifest _toFrbManifest(PluginManifestDto m) {
  return frb.PluginManifest(
    id: m.id,
    name: m.name,
    version: m.version,
    script: m.script,
    main: m.main,
    capabilities: m.capabilities,
    permissions: frb.PluginPermissions(
      host: m.permissions.host
          .map(
            (h) => frb.HostApiPermission(
              id: h.id,
              required_: h.isRequired,
              constraintsJson: h.constraintsJson,
            ),
          )
          .toList(),
      libraries: m.permissions.libraries,
    ),
  );
}

PluginManifestDto _fromFrbManifest(frb.PluginManifest m) {
  return PluginManifestDto(
    id: m.id,
    name: m.name,
    version: m.version,
    script: m.script,
    main: m.main,
    capabilities: m.capabilities,
    permissions: PluginPermissionsDto(
      host: m.permissions.host.map((h) {
        Map<String, dynamic> constraints = {};
        try {
          final decoded = jsonDecode(h.constraintsJson);
          if (decoded is Map) {
            constraints = Map<String, dynamic>.from(
              decoded.map((k, v) => MapEntry(k.toString(), v)),
            );
          }
        } catch (_) {}
        return HostApiPermissionDto(
          id: h.id,
          isRequired: h.required_,
          constraints: constraints,
        );
      }).toList(),
      libraries: m.permissions.libraries,
    ),
  );
}
''';
