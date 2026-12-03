import 'dart:io';

import 'package:fluau/debug.dart';
import 'package:fluau/fluau.dart';
import 'package:fluau_ide/fluau_ide.dart';
import 'package:flutter/material.dart';
import 'package:luatest/fluau/widget_serializers.g.dart';
import 'package:luatest/ide/frb_lsp_transport.dart';
import 'package:path_provider/path_provider.dart';

/// Plugin Luau IDE demo: editable sources + run/debug + embedded language service.
class IdeDemoPage extends StatefulWidget {
  const IdeDemoPage({super.key, this.pluginId = 'counter'});

  final String pluginId;

  @override
  State<IdeDemoPage> createState() => _IdeDemoPageState();
}

class _IdeDemoPageState extends State<IdeDemoPage> {
  WorkspaceFacade? _workspace;
  FluauDebugController? _debug;
  PluginHostController? _host;
  String? _error;
  bool _booting = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _boot());
  }

  Future<void> _boot() async {
    try {
      final transport = FrbLspTransport();
      final language = EmbeddedLanguageService(transport);
      final docsDir = await getApplicationDocumentsDirectory();
      final root = Directory(
        '${docsDir.path}${Platform.pathSeparator}fluau_ide${Platform.pathSeparator}${widget.pluginId}',
      );

      final workspace = WorkspaceFacade(
        pluginId: widget.pluginId,
        language: language,
      );
      await workspace.openFromAssets(
        packageAssetDir: 'assets/plugins/${widget.pluginId}',
        rootDir: root,
      );

      await language.start(definitions: workspace.definitionFiles);

      final host = PluginHostController(pluginId: widget.pluginId);
      final debug = FluauDebugController(pluginId: widget.pluginId);

      await workspace.registerToHost();
      await host.startRegistered();
      await debug.loadSources();

      if (!mounted) return;
      setState(() {
        _workspace = workspace;
        _host = host;
        _debug = debug;
        _booting = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _booting = false;
      });
    }
  }

  @override
  void dispose() {
    _workspace?.disposeFacade();
    _debug?.dispose();
    _host?.dispose();
    try {
      LuaPluginBridge.instance.stopPlugin(widget.pluginId);
    } catch (_) {}
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_booting) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }
    if (_error != null || _workspace == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Plugin IDE')),
        body: Center(child: Text(_error ?? 'failed')),
      );
    }

    final workspace = _workspace!;
    final host = _host;
    final preview = host == null
        ? null
        : ListenableBuilder(
            listenable: host,
            builder: (context, _) {
              return LuaPluginView(
                controller: host,
                buildWidget: LuaWidgetRegistry.buildFromMap,
              );
            },
          );

    return Scaffold(
      appBar: AppBar(
        title: Text('Plugin IDE (${widget.pluginId})'),
        actions: [
          if (workspace.language.isAvailable)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Tooltip(
                message: 'Embedded Luau LSP active',
                child: Icon(Icons.psychology_alt),
              ),
            ),
        ],
      ),
      body: IdeShell(
        workspace: workspace,
        debug: _debug,
        preview: preview,
        onRun: () async {
          await workspace.registerToHost();
          await host?.startRegistered();
          await _debug?.loadSources();
        },
      ),
    );
  }
}
