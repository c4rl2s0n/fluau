import 'bridge.dart';
import 'dto.dart';

/// Host registration surface used by IDE / tooling (no UI).
///
/// Disk/LSP layers should depend on this interface rather than
/// [LuaPluginBridge.instance] directly.
abstract class PluginRegistrar {
  void register({
    required PluginManifestDto manifest,
    required String scriptSource,
    required List<PluginModuleDto> modules,
  });

  void registerStrings(String pluginId, String bundleJson);

  void start(
    String pluginId, {
    PluginGrantsDto? grants,
    String? locale,
  });

  void stop(String pluginId);
}

/// Default registrar over the bound [LuaPluginBridge] singleton.
class LuaPluginBridgeRegistrar implements PluginRegistrar {
  LuaPluginBridgeRegistrar([LuaPluginBridge? bridge])
      : _bridge = bridge ?? LuaPluginBridge.instance;

  final LuaPluginBridge _bridge;

  @override
  void register({
    required PluginManifestDto manifest,
    required String scriptSource,
    required List<PluginModuleDto> modules,
  }) {
    _bridge.registerPlugin(
      manifest: manifest,
      scriptSource: scriptSource,
      modules: modules,
    );
  }

  @override
  void registerStrings(String pluginId, String bundleJson) {
    _bridge.registerPluginStrings(pluginId, bundleJson);
  }

  @override
  void start(
    String pluginId, {
    PluginGrantsDto? grants,
    String? locale,
  }) {
    try {
      _bridge.stopPlugin(pluginId);
    } catch (_) {}
    if (grants != null) {
      _bridge.startRegisteredPluginWithGrants(pluginId, grants, locale: locale);
    } else {
      _bridge.startRegisteredPlugin(pluginId, locale: locale);
    }
  }

  @override
  void stop(String pluginId) {
    try {
      _bridge.stopPlugin(pluginId);
    } catch (_) {}
  }
}
