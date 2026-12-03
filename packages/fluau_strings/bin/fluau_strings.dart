#!/usr/bin/env dart
import 'dart:io';

import 'package:args/args.dart';
import 'package:fluau_strings/fluau_strings.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

void main(List<String> args) {
  final parser = ArgParser()
    ..addCommand(
      'stubs',
      ArgParser()
        ..addOption('arb-dir', help: 'ARB directory relative to plugin root')
        ..addOption(
          'out',
          help: 'Output .d.luau path (default: _types/strings.d.luau)',
        )
        ..addOption(
          'locale',
          help: 'Locale file stem (default: plugin.yaml locales.default or en)',
        )
        ..addOption('plugin', help: 'Plugin root (default: cwd or positional)'),
    )
    ..addFlag('help', abbr: 'h', negatable: false);

  ArgResults results;
  try {
    results = parser.parse(args);
  } on FormatException catch (e) {
    stderr.writeln(e.message);
    stderr.writeln(usage(parser));
    exit(64);
  }

  if (results['help'] == true || results.command == null) {
    stdout.writeln(usage(parser));
    exit(results.command == null && args.isEmpty ? 0 : 64);
  }

  final cmd = results.command!;
  if (cmd.name != 'stubs') {
    stderr.writeln('Unknown command: ${cmd.name}');
    stderr.writeln(usage(parser));
    exit(64);
  }

  final pluginRoot = _pluginRoot(cmd);
  try {
    final arbDir = _resolveArbDir(pluginRoot, cmd['arb-dir'] as String?);
    final locale = _resolveLocale(pluginRoot, cmd['locale'] as String?);
    if (locale.contains('/') || locale.contains('\\') || locale.contains('..')) {
      throw ArgumentError('locale must be a bare stem, not a path');
    }
    final outPath = resolvePathUnderPluginRoot(
      pluginRoot,
      cmd['out'] as String? ?? p.join('_types', 'strings.d.luau'),
    );

    final arbFile = File(p.join(arbDir, '$locale.arb'));
    if (!arbFile.existsSync()) {
      stderr.writeln('ARB not found: ${arbFile.path}');
      exit(1);
    }

    final arb = parseArbJson(arbFile.readAsStringSync());
    final stub = generateStub(
      arb: arb,
      sourceLabel: p.relative(arbFile.path, from: pluginRoot),
    );

    final outFile = File(outPath);
    outFile.parent.createSync(recursive: true);
    outFile.writeAsStringSync(stub);
    stdout.writeln('Wrote $outPath');
  } on ArgumentError catch (e) {
    stderr.writeln(e.message);
    exit(1);
  } on FormatException catch (e) {
    stderr.writeln(e.message);
    exit(1);
  }
}

String usage(ArgParser parser) => '''
fluau_strings — generate Luau stubs from plugin ARB files

Usage:
  fluau_strings stubs [plugin_path] [options]

Options:
${parser.commands['stubs']!.usage}

Defaults:
  ARB dir:   strings/ (fallback l10n/)
  locale:    plugin.yaml locales.default, else en
  out:       _types/strings.d.luau
''';

String _pluginRoot(ArgResults cmd) {
  final opt = cmd['plugin'] as String?;
  if (opt != null && opt.isNotEmpty) return p.normalize(opt);
  if (cmd.rest.isNotEmpty) return p.normalize(cmd.rest.first);
  return Directory.current.path;
}

String _resolveArbDir(String pluginRoot, String? override) {
  if (override != null && override.isNotEmpty) {
    return resolvePathUnderPluginRoot(pluginRoot, override);
  }
  final strings = Directory(p.join(pluginRoot, 'strings'));
  if (strings.existsSync()) return strings.path;
  final l10n = Directory(p.join(pluginRoot, 'l10n'));
  if (l10n.existsSync()) return l10n.path;
  return strings.path;
}

String _resolveLocale(String pluginRoot, String? override) {
  if (override != null && override.isNotEmpty) return override;
  final yamlFile = File(p.join(pluginRoot, 'plugin.yaml'));
  if (yamlFile.existsSync()) {
    try {
      final doc = loadYaml(yamlFile.readAsStringSync());
      if (doc is YamlMap) {
        final locales = doc['locales'];
        if (locales is YamlMap) {
          final d = locales['default']?.toString();
          if (d != null && d.isNotEmpty) return d;
        }
      }
    } catch (_) {}
  }
  return 'en';
}
