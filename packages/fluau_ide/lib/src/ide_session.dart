import 'dart:io';

import 'package:fluau/debug.dart';
import 'package:fluau/fluau.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'embedded_language_service.dart';
import 'language_service.dart';
import 'workspace_facade.dart';

/// Host-agnostic IDE session: workspace plugin + language + register + debug bind.
///
/// The host supplies [createTransport], [createHost], and optional locale; the
/// demo only wires FRB / widgets / path UI around this.
///
/// **Grants:** pass a [PluginHostController] that sets `grants` for production.
/// If `grants` is null, start auto-grants all APIs the plugin requested — fine
/// for demos, unsafe for untrusted plugins (see docs/security).
class IdeSession extends ChangeNotifier {
  IdeSession({
    required this.workspaceRoot,
    required this.createTransport,
    required this.createHost,
    PluginRegistrar? registrar,
    this.createDebug,
    this.locale,
  }) : registrar = registrar ?? LuaPluginBridgeRegistrar();

  final Directory workspaceRoot;
  final LspMessageTransport Function() createTransport;
  final PluginHostController Function({
    required String pluginId,
    String? locale,
  }) createHost;
  final FluauDebugController Function({required String pluginId})? createDebug;
  final PluginRegistrar registrar;
  final String? locale;

  WorkspaceFacade? _workspace;
  PluginHostController? _host;
  FluauDebugController? _debug;
  IdeHostDebugBinder? _binder;
  Directory? _pluginDir;

  WorkspaceFacade? get workspace => _workspace;
  PluginHostController? get host => _host;
  FluauDebugController? get debug => _debug;
  Directory? get pluginDir => _pluginDir;
  String? get pluginFolderName =>
      _pluginDir == null ? null : p.basename(_pluginDir!.path);

  Future<List<Directory>> listPlugins() =>
      WorkspaceFacade.listPlugins(workspaceRoot);

  /// Open [pluginDir], recreate language service, register, start host (+ debug).
  Future<void> openPlugin(Directory pluginDir) async {
    await _tearDownRuntime(keepWorkspaceRoot: true);

    final transport = createTransport();
    final language = EmbeddedLanguageService(transport);
    final workspace = WorkspaceFacade(
      language: language,
      registrar: registrar,
    );
    await workspace.openPlugin(pluginDir);
    await language.start(definitions: workspace.definitionFiles);

    final pluginId = workspace.pluginId;
    final host = createHost(pluginId: pluginId, locale: locale);
    final debugFactory = createDebug;
    final debug =
        debugFactory == null ? null : debugFactory(pluginId: pluginId);

    IdeHostDebugBinder? binder;
    if (debug != null) {
      binder = IdeHostDebugBinder(host: host, debug: debug);
    }

    await workspace.registerToHost();
    await host.startRegistered();
    if (debug != null) {
      await debug.loadSources();
    }

    _workspace = workspace;
    _host = host;
    _debug = debug;
    _binder = binder;
    _pluginDir = pluginDir;
    notifyListeners();
  }

  /// Register + host restart + debug rebind (typical IDE Run).
  Future<void> run() async {
    final workspace = _workspace;
    final host = _host;
    final debug = _debug;
    if (workspace == null || host == null) {
      throw StateError('session has no open plugin');
    }
    await workspace.registerToHost();
    await host.startRegistered();
    if (debug != null) {
      await debug.loadSources();
      await debug.rebindAfterSessionRestart();
      if (debug.attached) {
        await host.onEvent({'type': 'bootstrap'});
      }
    }
    notifyListeners();
  }

  Future<void> disposeSession() async {
    await _tearDownRuntime(keepWorkspaceRoot: false);
    notifyListeners();
  }

  Future<void> _tearDownRuntime({required bool keepWorkspaceRoot}) async {
    final oldId = _workspace?.pluginId;
    _binder?.dispose();
    _binder = null;
    if (oldId != null) {
      registrar.stop(oldId);
    }
    await _workspace?.disposeFacade();
    _host?.dispose();
    _debug?.dispose();
    _workspace = null;
    _host = null;
    _debug = null;
    if (!keepWorkspaceRoot) {
      _pluginDir = null;
    }
  }
}
