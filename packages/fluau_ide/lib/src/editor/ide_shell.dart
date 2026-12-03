import 'package:fluau/debug.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../document_store.dart';
import '../workspace_facade.dart';
import 'debug_panel.dart';
import 'luau_editor.dart';
import 'plain_text_editor.dart';

/// File tree + editor + Save/Run, with optional debugger controller.
class IdeShell extends StatefulWidget {
  const IdeShell({
    super.key,
    required this.workspace,
    this.debug,
    this.preview,
    this.onRun,
  });

  final WorkspaceFacade workspace;
  final FluauDebugController? debug;
  final Widget? preview;
  final Future<void> Function()? onRun;

  @override
  State<IdeShell> createState() => _IdeShellState();
}

class _IdeShellState extends State<IdeShell> {
  String? _openUri;
  bool _running = false;
  bool _saving = false;
  List<String> _files = const [];

  @override
  void initState() {
    super.initState();
    widget.workspace.addListener(_onWorkspace);
    widget.debug?.addListener(_onDebug);
    _selectFirst();
    _refreshFiles();
  }

  @override
  void didUpdateWidget(covariant IdeShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.workspace != widget.workspace) {
      oldWidget.workspace.removeListener(_onWorkspace);
      widget.workspace.addListener(_onWorkspace);
      _selectFirst();
      _refreshFiles();
    }
    if (oldWidget.debug != widget.debug) {
      oldWidget.debug?.removeListener(_onDebug);
      widget.debug?.addListener(_onDebug);
    }
  }

  @override
  void dispose() {
    widget.workspace.removeListener(_onWorkspace);
    widget.debug?.removeListener(_onDebug);
    super.dispose();
  }

  void _onWorkspace() {
    if (!mounted) return;
    setState(() {
      if (_openUri == null || widget.workspace.documents[_openUri!] == null) {
        _selectFirst();
      }
    });
    _refreshFiles();
  }

  void _onDebug() {
    if (mounted) setState(() {});
  }

  Future<void> _refreshFiles() async {
    final files = await widget.workspace.listFiles();
    if (!mounted) return;
    setState(() => _files = files);
  }

  void _selectFirst() {
    final docs = widget.workspace.documents.documents
        .where((d) => !d.path.startsWith('_types/'))
        .toList();
    if (docs.isEmpty) {
      final any = widget.workspace.documents.documents.toList();
      _openUri = any.isEmpty ? null : any.first.uri;
    } else {
      _openUri = docs.first.uri;
    }
  }

  IdeDocument? get _open {
    final uri = _openUri;
    if (uri == null) return null;
    return widget.workspace.documents[uri];
  }

  bool get _anyDirty =>
      widget.workspace.documents.dirtyDocuments.isNotEmpty;

  bool _isLuau(String path) =>
      path.endsWith('.lua') || path.endsWith('.luau');

  Set<int> _breakpointsFor(IdeDocument doc) {
    final debug = widget.debug;
    if (debug == null) return {};
    final chunk = doc.path == (widget.workspace.manifest?.main ?? 'main.lua')
        ? '@${widget.workspace.pluginId}'
        : '@${doc.path.split('/').last.replaceAll('.lua', '')}';
    return Set<int>.from(debug.breakpoints[chunk] ?? const {});
  }

  int? _pcLine(IdeDocument doc) {
    final debug = widget.debug;
    if (debug == null || !debug.paused || debug.frames.isEmpty) return null;
    final frame = debug.frames.first;
    final source = frame['source']?.toString() ?? '';
    final expected = doc.path == (widget.workspace.manifest?.main ?? 'main.lua')
        ? '@${widget.workspace.pluginId}'
        : '@${doc.path.split('/').last.replaceAll('.lua', '')}';
    if (source != expected) return null;
    final line = frame['line'];
    if (line is int) return line;
    return int.tryParse('$line');
  }

  Future<void> _toggleBp(IdeDocument doc, int line) async {
    final debug = widget.debug;
    if (debug == null) return;
    if (!debug.attached) await debug.attach();
    final chunk = doc.path == (widget.workspace.manifest?.main ?? 'main.lua')
        ? '@${widget.workspace.pluginId}'
        : '@${doc.path.split('/').last.replaceAll('.lua', '')}';
    if (debug.hasBreakpoint(chunk, line)) {
      debug.clearBreakpoint(chunk, line);
    } else {
      debug.setBreakpoint(chunk, line);
    }
    setState(() {});
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await widget.workspace.saveAll();
      final err = widget.workspace.lastDerivedError;
      if (mounted && err != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Saved with warning: $err')),
        );
      }
      await _refreshFiles();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Save failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _newFile() async {
    final controller = TextEditingController(text: 'lib/untitled.lua');
    final path = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New file'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(
            labelText: 'Path relative to plugin',
            hintText: 'lib/foo.lua',
          ),
          autofocus: true,
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('Create'),
          ),
        ],
      ),
    );
    if (path == null || path.isEmpty) return;
    try {
      final doc = await widget.workspace.createFile(path);
      setState(() => _openUri = doc.uri);
      await _refreshFiles();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Create failed: $e')),
        );
      }
    }
  }

  Future<void> _openPath(String path) async {
    try {
      final doc = await widget.workspace.ensureOpen(path);
      setState(() => _openUri = doc.uri);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Open failed: $e')),
        );
      }
    }
  }

  Future<void> _run() async {
    setState(() => _running = true);
    try {
      if (widget.onRun != null) {
        await widget.onRun!();
      } else {
        await widget.workspace.run();
        await widget.debug?.loadSources();
        await widget.debug?.rebindAfterSessionRestart();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Run failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final open = _open;
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final debug = widget.debug;
    final scriptFiles =
        _files.where((f) => !f.startsWith('_types/')).toList();
    final typeFiles = _files.where((f) => f.startsWith('_types/')).toList();

    final editorPane = CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): _save,
        const SingleActivator(LogicalKeyboardKey.keyS, meta: true): _save,
      },
      child: Focus(
        autofocus: true,
        child: Column(
          children: [
            Material(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              child: SizedBox(
                height: 48,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Row(
                          children: [
                            for (final d in widget.workspace.documents.documents
                                .where((d) =>
                                    !d.path.startsWith('_types/') ||
                                    d.uri == _openUri))
                              Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 4),
                                child: ChoiceChip(
                                  visualDensity: VisualDensity.compact,
                                  label: Text(d.path + (d.dirty ? ' *' : '')),
                                  selected: d.uri == _openUri,
                                  onSelected: (_) =>
                                      setState(() => _openUri = d.uri),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'New file',
                      visualDensity: VisualDensity.compact,
                      onPressed: _newFile,
                      icon: const Icon(Icons.note_add_outlined, size: 18),
                    ),
                    TextButton.icon(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: (_saving || !_anyDirty) ? null : _save,
                      icon: _saving
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.save_outlined, size: 18),
                      label: const Text('Save'),
                    ),
                    TextButton.icon(
                      key: const ValueKey('ide_run'),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: _running ? null : _run,
                      icon: _running
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.play_arrow, size: 18),
                      label: const Text('Run'),
                    ),
                    if (debug != null) ...[
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: debug.attached ? 'Detach' : 'Attach',
                        onPressed: () async {
                          if (debug.attached) {
                            await debug.detach();
                          } else {
                            await debug.attach();
                          }
                          setState(() {});
                        },
                        icon: Icon(
                          debug.attached ? Icons.link_off : Icons.bug_report,
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: 'Continue',
                        onPressed: debug.paused
                            ? () => debug.continueExecution()
                            : null,
                        icon: const Icon(Icons.play_circle_outline),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: 'Step into',
                        onPressed:
                            debug.paused ? () => debug.stepInto() : null,
                        icon: const Icon(Icons.keyboard_arrow_down),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: 'Step over',
                        onPressed:
                            debug.paused ? () => debug.stepOver() : null,
                        icon: const Icon(Icons.keyboard_arrow_right),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: 'Step out',
                        onPressed:
                            debug.paused ? () => debug.stepOut() : null,
                        icon: const Icon(Icons.keyboard_arrow_up),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            Expanded(
              child: open == null
                  ? const Center(child: Text('No file open'))
                  : _isLuau(open.path)
                      ? LuauEditor(
                          document: open,
                          language: widget.workspace.language,
                          breakpoints: _breakpointsFor(open),
                          pcLine: _pcLine(open),
                          onBreakpointToggle: (line) => _toggleBp(open, line),
                          onChanged: () async {
                            await widget.workspace.onDocumentEdited(open);
                            setState(() {});
                          },
                        )
                      : PlainTextEditor(
                          document: open,
                          onChanged: () async {
                            await widget.workspace.onDocumentEdited(open);
                            setState(() {});
                          },
                        ),
            ),
          ],
        ),
      ),
    );

    final tree = SizedBox(
      width: 200,
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        child: ListView(
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Text('Files', style: TextStyle(fontWeight: FontWeight.w600)),
            ),
            for (final f in scriptFiles)
              ListTile(
                dense: true,
                visualDensity: VisualDensity.compact,
                selected: open?.path == f,
                title: Text(f, style: const TextStyle(fontSize: 12)),
                onTap: () => _openPath(f),
              ),
            if (typeFiles.isNotEmpty)
              ExpansionTile(
                dense: true,
                title: const Text('_types', style: TextStyle(fontSize: 12)),
                children: [
                  for (final f in typeFiles)
                    ListTile(
                      dense: true,
                      visualDensity: VisualDensity.compact,
                      selected: open?.path == f,
                      title: Text(
                        f.substring('_types/'.length),
                        style: const TextStyle(fontSize: 12),
                      ),
                      onTap: () => _openPath(f),
                    ),
                ],
              ),
          ],
        ),
      ),
    );

    final withTree = Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        tree,
        const VerticalDivider(width: 1),
        Expanded(child: editorPane),
      ],
    );

    final mainRow = (!wide || widget.preview == null)
        ? withTree
        : Row(
            children: [
              Expanded(flex: 3, child: withTree),
              const VerticalDivider(width: 1),
              Expanded(flex: 2, child: widget.preview!),
            ],
          );

    if (debug == null) {
      return mainRow;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: mainRow),
        AnimatedSize(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeInOut,
          alignment: Alignment.topCenter,
          child: SizedBox(
            height: debug.paused ? 180 : 0,
            child: debug.paused
                ? IdeDebugPanel(controller: debug)
                : const SizedBox.shrink(),
          ),
        ),
      ],
    );
  }
}
