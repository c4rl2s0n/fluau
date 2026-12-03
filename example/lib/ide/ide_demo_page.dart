import 'dart:io';

import 'package:fluau/debug.dart';
import 'package:fluau/fluau.dart';
import 'package:fluau_ide/fluau_ide.dart';
import 'package:flutter/material.dart';
import 'package:luatest/fluau/widget_serializers.g.dart';
import 'package:luatest/ide/frb_lsp_transport.dart';
import 'package:path_provider/path_provider.dart';

/// Showcase: workspace path prefs + asset seed args + FRB transport + preview.
class IdeDemoPage extends StatefulWidget {
  const IdeDemoPage({super.key});

  static const sampleAssetPackages = [
    'assets/plugins/counter',
    'assets/plugins/echo_form',
  ];
  static const sharedTypesAssetDir = 'assets/plugins/_types';

  @override
  State<IdeDemoPage> createState() => _IdeDemoPageState();
}

class _IdeDemoPageState extends State<IdeDemoPage> {
  IdeSession? _session;
  List<Directory> _plugins = const [];
  String? _error;
  bool _booting = true;
  final _workspacePathCtrl = TextEditingController();

  String _basename(String path) {
    final norm = path.replaceAll('\\', '/');
    final i = norm.lastIndexOf('/');
    return i < 0 ? norm : norm.substring(i + 1);
  }

  Future<Directory> _defaultWorkspaceRoot() async {
    final docs = await getApplicationDocumentsDirectory();
    return Directory('${docs.path}${Platform.pathSeparator}fluau_ide');
  }

  Future<Directory> _resolveWorkspaceRoot() async {
    final docs = await getApplicationDocumentsDirectory();
    final marker = File(
      '${docs.path}${Platform.pathSeparator}fluau_ide_workspace_path.txt',
    );
    if (await marker.exists()) {
      final path = (await marker.readAsString()).trim();
      if (path.isNotEmpty) return Directory(path);
    }
    return _defaultWorkspaceRoot();
  }

  Future<void> _persistWorkspaceRoot(Directory root) async {
    final docs = await getApplicationDocumentsDirectory();
    final marker = File(
      '${docs.path}${Platform.pathSeparator}fluau_ide_workspace_path.txt',
    );
    await marker.writeAsString(root.path);
  }

  Future<void> _seed(Directory root) {
    return IdeWorkspaceSeed.seedIfEmpty(
      workspaceRoot: root,
      assetPackageDirs: IdeDemoPage.sampleAssetPackages,
      sharedTypesAssetDir: IdeDemoPage.sharedTypesAssetDir,
    );
  }

  IdeSession _buildSession(Directory root, {String? localeTag}) {
    return IdeSession(
      workspaceRoot: root,
      registrar: LuaPluginBridgeRegistrar(),
      locale: localeTag,
      createTransport: FrbLspTransport.new,
      createHost: ({required String pluginId, String? locale}) =>
          PluginHostController(pluginId: pluginId, locale: locale),
      createDebug: ({required String pluginId}) =>
          FluauDebugController(pluginId: pluginId),
    );
  }

  Future<void> _boot() async {
    try {
      final root = await _resolveWorkspaceRoot();
      await root.create(recursive: true);
      await _seed(root);
      final plugins = await WorkspaceFacade.listPlugins(root);
      if (plugins.isEmpty) {
        throw StateError('workspace has no plugins: ${root.path}');
      }

      if (!mounted) return;
      final loc = Fluau.localeOf(context);
      final localeTag = loc == null
          ? null
          : (loc.countryCode != null && loc.countryCode!.isNotEmpty
              ? '${loc.languageCode}_${loc.countryCode}'
              : loc.languageCode);

      final session = _buildSession(root, localeTag: localeTag);
      await session.openPlugin(plugins.first);
      session.addListener(_onSession);

      if (!mounted) return;
      setState(() {
        _session = session;
        _workspacePathCtrl.text = root.path;
        _plugins = plugins;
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

  void _onSession() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _boot());
  }

  Future<void> _switchPlugin(String? folderName) async {
    final session = _session;
    if (folderName == null || session == null) return;
    if (folderName == session.pluginFolderName) return;
    final ws = session.workspace;
    if (ws != null && ws.documents.dirtyDocuments.isNotEmpty) {
      final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Unsaved changes'),
          content: const Text('Save before switching plugins?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'cancel'),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'discard'),
              child: const Text('Discard'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'save'),
              child: const Text('Save'),
            ),
          ],
        ),
      );
      if (choice == null || choice == 'cancel') return;
      if (choice == 'save') await ws.saveAll();
    }
    final dir = Directory(
      '${session.workspaceRoot.path}${Platform.pathSeparator}$folderName',
    );
    setState(() => _booting = true);
    try {
      await session.openPlugin(dir);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _booting = false);
    }
  }

  Future<void> _applyWorkspacePath() async {
    final path = _workspacePathCtrl.text.trim();
    if (path.isEmpty) return;
    final root = Directory(path);
    await root.create(recursive: true);
    await _seed(root);
    await _persistWorkspaceRoot(root);
    final plugins = await WorkspaceFacade.listPlugins(root);
    if (plugins.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('No plugins in $path')),
        );
      }
      return;
    }

    final old = _session;
    old?.removeListener(_onSession);
    await old?.disposeSession();

    if (!mounted) return;
    final loc = Fluau.localeOf(context);
    final localeTag = loc == null
        ? null
        : (loc.countryCode != null && loc.countryCode!.isNotEmpty
            ? '${loc.languageCode}_${loc.countryCode}'
            : loc.languageCode);

    setState(() {
      _booting = true;
      _plugins = plugins;
    });
    try {
      final session = _buildSession(root, localeTag: localeTag);
      await session.openPlugin(plugins.first);
      session.addListener(_onSession);
      if (!mounted) return;
      setState(() {
        _session = session;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _booting = false);
    }
  }

  Future<void> _newPlugin() async {
    final session = _session;
    if (session == null) return;
    final idCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New plugin'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: idCtrl,
              decoration: const InputDecoration(
                labelText: 'Id (snake_case)',
                hintText: 'my_plugin',
              ),
              autofocus: true,
            ),
            TextField(
              controller: nameCtrl,
              decoration: const InputDecoration(
                labelText: 'Display name',
                hintText: 'My Plugin',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Create'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final id = idCtrl.text.trim();
    final name = nameCtrl.text.trim().isEmpty ? id : nameCtrl.text.trim();
    try {
      final dir = await IdeWorkspaceSeed.createTemplatePlugin(
        workspaceRoot: session.workspaceRoot,
        id: id,
        displayName: name,
        sharedTypesAssetDir: IdeDemoPage.sharedTypesAssetDir,
      );
      final plugins = await session.listPlugins();
      setState(() {
        _plugins = plugins;
        _booting = true;
      });
      await session.openPlugin(dir);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Create plugin failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _booting = false);
    }
  }

  @override
  void dispose() {
    _workspacePathCtrl.dispose();
    _session?.removeListener(_onSession);
    _session?.disposeSession();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    if (_booting && session == null) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }
    if ((_error != null && session == null) || session?.workspace == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Plugin IDE')),
        body: Center(child: Text(_error ?? 'failed')),
      );
    }

    final workspace = session!.workspace!;
    final host = session.host;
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
        title: const Text('Plugin IDE'),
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
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(
                children: [
                  const Text('Workspace'),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _workspacePathCtrl,
                      style: const TextStyle(
                        fontSize: 13,
                        fontFamily: 'monospace',
                      ),
                      decoration: const InputDecoration(
                        isDense: true,
                        border: OutlineInputBorder(),
                        contentPadding:
                            EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                      ),
                      onSubmitted: (_) => _applyWorkspacePath(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: _applyWorkspacePath,
                    child: const Text('Open'),
                  ),
                  const SizedBox(width: 16),
                  const Text('Plugin'),
                  const SizedBox(width: 8),
                  DropdownButton<String>(
                    value: _plugins.any(
                            (d) =>
                                _basename(d.path) == session.pluginFolderName)
                        ? session.pluginFolderName
                        : null,
                    items: [
                      for (final d in _plugins)
                        DropdownMenuItem(
                          value: _basename(d.path),
                          child: Text(_basename(d.path)),
                        ),
                    ],
                    onChanged: _booting ? null : _switchPlugin,
                  ),
                  IconButton(
                    tooltip: 'New plugin',
                    onPressed: _booting ? null : _newPlugin,
                    icon: const Icon(Icons.create_new_folder_outlined),
                  ),
                ],
              ),
            ),
          ),
          if (_booting) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: IdeShell(
              workspace: workspace,
              debug: session.debug,
              preview: preview,
              onRun: session.run,
            ),
          ),
        ],
      ),
    );
  }
}
