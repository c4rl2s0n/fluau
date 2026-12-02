import 'package:flutter_test/flutter_test.dart';
import 'package:fluau/fluau.dart';

void main() {
  final manifest = PluginManifestDto(
    id: 'p',
    name: 'P',
    version: '1.0.0',
    permissions: const PluginPermissionsDto(
      host: [
        HostApiPermissionDto(id: 'log'),
        HostApiPermissionDto(id: 'db', isRequired: false),
      ],
    ),
  );

  test('tryResolve returns null when store empty', () async {
    final ctrl = PluginPermissionController(store: MemoryPluginGrantStore());
    expect(await ctrl.tryResolve(manifest), isNull);
    expect(await ctrl.needsPrompt(manifest), isTrue);
  });

  test('applySelection persists and tryResolve hits cache path', () async {
    final ctrl = PluginPermissionController(store: MemoryPluginGrantStore());
    await ctrl.applySelection(
      manifest: manifest,
      selectedHostApis: {'log'},
    );
    expect(ctrl.grantsFor('p')?.hostApis, ['log']);
    expect(await ctrl.needsPrompt(manifest), isFalse);
    final again = await ctrl.tryResolve(manifest);
    expect(again?.hostApis, ['log']);
  });

  test('resolve uses prompt when needed and applies result', () async {
    final ctrl = PluginPermissionController(store: MemoryPluginGrantStore());
    final grants = await ctrl.resolve(
      manifest,
      prompt: (m, previous) async {
        expect(previous, isNull);
        return StoredPluginGrants.fromManifestSelection(
          manifest: m,
          selectedHostApis: {'log', 'db'},
        );
      },
    );
    expect(grants?.hostApis, ['db', 'log']);
    expect(ctrl.grantsFor('p')?.hostApis, ['db', 'log']);
  });

  test('resolve cancel clears cache', () async {
    final ctrl = PluginPermissionController(store: MemoryPluginGrantStore());
    await ctrl.applySelection(manifest: manifest, selectedHostApis: {'log'});
    final grants = await ctrl.resolve(
      manifest,
      forcePrompt: true,
      prompt: (_, __) async => null,
    );
    expect(grants, isNull);
    expect(ctrl.grantsFor('p'), isNull);
  });

  test('clear removes store and cache', () async {
    final ctrl = PluginPermissionController(store: MemoryPluginGrantStore());
    await ctrl.applySelection(manifest: manifest, selectedHostApis: {'log'});
    await ctrl.clear('p');
    expect(ctrl.grantsFor('p'), isNull);
    expect(await ctrl.store.read('p'), isNull);
  });
}
