import 'dart:io';

import 'package:fluau_ide/fluau_ide.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Path containment for Checklist A (docs/security/CHECKLIST.md).
void main() {
  late Directory temp;
  late Directory plugin;
  late Directory outside;
  late WorkspaceFacade workspace;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('fluau_ide_path_');
    plugin = Directory(p.join(temp.path, 'plugin'));
    outside = Directory(p.join(temp.path, 'outside'));
    await plugin.create(recursive: true);
    await outside.create(recursive: true);
    await File(p.join(plugin.path, 'plugin.yaml')).writeAsString('''
id: path_probe
name: Path Probe
version: 0.0.1
main: main.lua
''');
    await File(p.join(plugin.path, 'main.lua')).writeAsString('function render() end\n');
    await File(p.join(outside.path, 'secret.txt')).writeAsString('outside-secret\n');

    workspace = WorkspaceFacade(language: NoopLanguageService());
    await workspace.openPlugin(plugin);
  });

  tearDown(() async {
    await workspace.disposeFacade();
    if (await temp.exists()) {
      await temp.delete(recursive: true);
    }
  });

  group('A1 createFile rejects traversal', () {
    test('rejects empty, absolute, and .. segments', () async {
      await expectLater(
        () => workspace.createFile(''),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        () => workspace.createFile('/etc/passwd'),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        () => workspace.createFile('../outside/evil.lua'),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        () => workspace.createFile('lib/../../outside/evil.lua'),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('allows nested relative paths under plugin root', () async {
      final doc = await workspace.createFile('lib/helper.lua', text: '-- ok\n');
      expect(doc.path, 'lib/helper.lua');
      expect(await File(p.join(plugin.path, 'lib', 'helper.lua')).exists(), isTrue);
    });
  });

  group('A2/A3/A6 containment', () {
    test('ensureOpen rejects .. outside plugin root', () async {
      await expectLater(
        () => workspace.ensureOpen('../outside/secret.txt'),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('saveAll rejects dirty path with ..', () async {
      final escapeRel = '../outside/pwned.lua';
      final doc = workspace.documents.open(
        uri: workspace.uriFor(escapeRel),
        path: escapeRel,
        text: '-- initial\n',
      );
      doc.replaceAll('-- escaped write\n');
      expect(doc.dirty, isTrue);

      await expectLater(workspace.saveAll, throwsA(isA<ArgumentError>()));
      expect(await File(p.join(outside.path, 'pwned.lua')).exists(), isFalse);
    });

    test('symlink target write is rejected', () async {
      final linkPath = p.join(plugin.path, 'escape_link.lua');
      final target = File(p.join(outside.path, 'via_symlink.lua'));
      await Link(linkPath).create(target.path);

      await expectLater(
        () => workspace.createFile('escape_link.lua', text: '-- via symlink\n'),
        throwsA(isA<ArgumentError>()),
      );
      expect(await target.exists(), isFalse);
    }, skip: !Platform.isLinux && !Platform.isMacOS
        ? 'symlink create not exercised on this platform'
        : null);
  });

  test('hostile main escapes are rejected on open', () async {
    final bad = Directory(p.join(temp.path, 'bad_main'));
    await bad.create(recursive: true);
    await File(p.join(bad.path, 'plugin.yaml')).writeAsString('''
id: bad_main
name: Bad
version: 0.0.1
main: ../outside/secret.txt
''');
    final ws = WorkspaceFacade(language: NoopLanguageService());
    await expectLater(
      () => ws.openPlugin(bad),
      throwsA(isA<ArgumentError>()),
    );
    await ws.disposeFacade();
  });
}
