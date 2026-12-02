import 'package:flutter/foundation.dart';

import 'dto.dart';
import 'grant_store.dart';

/// Host-side permission logic: resolve, persist, and cache grants.
///
/// UI is separate — use [showPluginGrantSheet] / [PluginGrantSheet] or any
/// custom prompt, then [applySelection]. Pass [store] to control persistence
/// (`MemoryPluginGrantStore` when omitted).
class PluginPermissionController extends ChangeNotifier {
  PluginPermissionController({PluginGrantStore? store})
      : store = store ?? MemoryPluginGrantStore();

  /// Persistence backend for grant decisions.
  final PluginGrantStore store;

  final Map<String, PluginGrantsDto> _cache = {};

  /// Latest resolved grants for [pluginId], or null if denied / not resolved.
  PluginGrantsDto? grantsFor(String pluginId) => _cache[pluginId];

  /// Whether the UI should prompt: no stored grant or it no longer covers
  /// [manifest].
  Future<bool> needsPrompt(PluginManifestDto manifest) async {
    final previous = await store.read(manifest.id);
    if (previous == null) return true;
    return !previous.covers(manifest);
  }

  /// Read the store; if it covers [manifest], cache and return grants.
  /// Does not show UI. Returns null when a prompt is needed.
  Future<PluginGrantsDto?> tryResolve(PluginManifestDto manifest) async {
    final previous = await store.read(manifest.id);
    if (previous == null || !previous.covers(manifest)) {
      return null;
    }
    final dto = previous.toDto();
    _cache[manifest.id] = dto;
    notifyListeners();
    return dto;
  }

  /// Persist a selection from the default sheet or a custom UI, then cache.
  Future<StoredPluginGrants> applySelection({
    required PluginManifestDto manifest,
    required Set<String> selectedHostApis,
  }) async {
    final stored = StoredPluginGrants.fromManifestSelection(
      manifest: manifest,
      selectedHostApis: selectedHostApis,
    );
    await store.write(stored);
    _cache[manifest.id] = stored.toDto();
    notifyListeners();
    return stored;
  }

  /// Apply an already-built [StoredPluginGrants] (e.g. sheet result).
  Future<PluginGrantsDto> applyStored(StoredPluginGrants stored) async {
    await store.write(stored);
    final dto = stored.toDto();
    _cache[stored.pluginId] = dto;
    notifyListeners();
    return dto;
  }

  /// Drop persisted and cached grants for [pluginId].
  Future<void> clear(String pluginId) async {
    await store.clear(pluginId);
    _cache.remove(pluginId);
    notifyListeners();
  }

  /// [tryResolve], or run [prompt] when a decision is needed / [forcePrompt].
  ///
  /// [prompt] should return stored grants (e.g. from [showPluginGrantSheet])
  /// or null if the user cancels. On cancel, cached grants for that plugin
  /// are cleared and this returns null.
  Future<PluginGrantsDto?> resolve(
    PluginManifestDto manifest, {
    bool forcePrompt = false,
    required Future<StoredPluginGrants?> Function(
      PluginManifestDto manifest,
      StoredPluginGrants? previous,
    ) prompt,
  }) async {
    final previous = await store.read(manifest.id);
    if (!forcePrompt && previous != null && previous.covers(manifest)) {
      final dto = previous.toDto();
      _cache[manifest.id] = dto;
      notifyListeners();
      return dto;
    }

    final decided = await prompt(manifest, previous);
    if (decided == null) {
      _cache.remove(manifest.id);
      notifyListeners();
      return null;
    }
    return applyStored(decided);
  }
}
