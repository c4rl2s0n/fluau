import 'dto.dart';

/// App-owned FFI façade. Bind once after `RustLib.init()` via [bind].
///
/// UI/events/capability payloads are JSON strings. Manifest/grants use generic
/// DTOs — this interface does **not** change when the app adds HostApis or widgets.
abstract class LuaPluginBridge {
  static LuaPluginBridge? _instance;

  /// Install the app's FRB (or other) adapter.
  static void bind(LuaPluginBridge impl) {
    _instance = impl;
  }

  static LuaPluginBridge get instance {
    final i = _instance;
    if (i == null) {
      throw StateError(
        'LuaPluginBridge.bind(...) was not called. '
        'After RustLib.init(), bind the stamped adapter (see fluau:bootstrap).',
      );
    }
    return i;
  }

  static bool get isBound => _instance != null;

  void registerPlugin({
    required PluginManifestDto manifest,
    required String scriptSource,
    required List<PluginModuleDto> modules,
  });

  /// Attach ARB bundle JSON (`default` / `supported` / `catalogs`) to [pluginId].
  ///
  /// Default no-op so older stamped adapters keep compiling until re-bootstrap.
  void registerPluginStrings(String pluginId, String bundleJson) {}

  List<PluginManifestDto> listPlugins();

  PluginManifestDto getPlugin(String pluginId);

  bool pluginHasCapability(String pluginId, String capability);

  void startRegisteredPlugin(String pluginId, {String? locale});

  void startRegisteredPluginWithGrants(
    String pluginId,
    PluginGrantsDto grants, {
    String? locale,
  });

  void startPlugin(String pluginId, String script);

  void stopPlugin(String pluginId);

  PluginResponseDto renderPlugin(String pluginId);

  /// Rust-first async render that waits through debugger pauses until finished.
  Future<PluginResponseDto> renderPluginAwaitDebug(String pluginId) {
    throw UnsupportedError('renderPluginAwaitDebug not wired in this host bridge');
  }

  /// Out-of-band pause events: JSON `{ "pluginId", "pause" }`.
  Stream<String> debugPauseEvents() {
    throw UnsupportedError('debugPauseEvents not wired in this host bridge');
  }

  Future<PluginResponseDto> pluginOnEvent({
    required String pluginId,
    required String eventJson,
    String? fieldsJson,
  });

  Future<String> callPlugin({
    required String pluginId,
    required String method,
    required String argsJson,
  });

  List<HostApiInfoDto> listHostApiInfo();

  /// JSON `{ "main": "...", "modules": { "name": "..." } }` for debugger source panes.
  ///
  /// Default throws so older adapters fail loudly until re-bootstrap / regen.
  String getPluginSources(String pluginId) {
    throw UnsupportedError('getPluginSources not wired in this host bridge');
  }

  // --- Optional debugger (hosts without debug-runtime may throw) ---

  void debugAttach(String pluginId) {
    throw UnsupportedError('fluau debug-runtime not enabled in this host');
  }

  void debugDetach(String pluginId) {
    throw UnsupportedError('fluau debug-runtime not enabled in this host');
  }

  int debugSetBreakpoint(String pluginId, String source, int line) {
    throw UnsupportedError('fluau debug-runtime not enabled in this host');
  }

  void debugClearBreakpoint(String pluginId, String source, int line) {
    throw UnsupportedError('fluau debug-runtime not enabled in this host');
  }

  String debugStack(String pluginId) {
    throw UnsupportedError('fluau debug-runtime not enabled in this host');
  }

  String debugLocals(String pluginId, int frame) {
    throw UnsupportedError('fluau debug-runtime not enabled in this host');
  }

  Future<String> debugContinue(String pluginId) {
    throw UnsupportedError('fluau debug-runtime not enabled in this host');
  }

  Future<String> debugStepInto(String pluginId) {
    throw UnsupportedError('fluau debug-runtime not enabled in this host');
  }

  Future<String> debugStepOver(String pluginId) {
    throw UnsupportedError('fluau debug-runtime not enabled in this host');
  }

  Future<String> debugStepOut(String pluginId) {
    throw UnsupportedError('fluau debug-runtime not enabled in this host');
  }
}
