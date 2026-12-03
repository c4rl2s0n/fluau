import 'dart:convert';

import 'package:fluau/debug.dart';
import 'package:flutter/material.dart';

/// Compact stack + locals strip for [IdeShell] while paused.
class IdeDebugPanel extends StatefulWidget {
  const IdeDebugPanel({super.key, required this.controller});

  final FluauDebugController controller;

  @override
  State<IdeDebugPanel> createState() => _IdeDebugPanelState();
}

class _IdeDebugPanelState extends State<IdeDebugPanel> {
  int? _selectedFrame;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_syncSelection);
    _syncSelection();
  }

  @override
  void didUpdateWidget(covariant IdeDebugPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_syncSelection);
      widget.controller.addListener(_syncSelection);
      _syncSelection();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_syncSelection);
    super.dispose();
  }

  void _syncSelection() {
    final frames = widget.controller.frames;
    if (frames.isEmpty) {
      if (_selectedFrame != null && mounted) {
        setState(() => _selectedFrame = null);
      }
      return;
    }
    final level = frames.first['level'];
    final first = level is int ? level : int.tryParse('$level') ?? 0;
    final stillValid = frames.any((f) {
      final l = f['level'] is int
          ? f['level'] as int
          : int.tryParse('${f['level']}');
      return l == _selectedFrame;
    });
    if (_selectedFrame == null || !stillValid) {
      if (mounted) setState(() => _selectedFrame = first);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Text(
              'Debugger',
              style: theme.textTheme.labelLarge,
            ),
          ),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          child: Text('Stack', style: theme.textTheme.labelMedium),
                        ),
                        Expanded(
                          child: _StackList(
                            controller: widget.controller,
                            selectedLevel: _selectedFrame,
                            onFrameSelected: (level) {
                              setState(() => _selectedFrame = level);
                              widget.controller.loadLocals(level);
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const VerticalDivider(width: 1),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          child: Text(
                            'Locals',
                            style: theme.textTheme.labelMedium,
                          ),
                        ),
                        Expanded(
                          child: _LocalsList(controller: widget.controller),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _StackList extends StatelessWidget {
  const _StackList({
    required this.controller,
    required this.onFrameSelected,
    this.selectedLevel,
  });

  final FluauDebugController controller;
  final ValueChanged<int> onFrameSelected;
  final int? selectedLevel;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        if (controller.frames.isEmpty) {
          return const Center(child: Text('No stack'));
        }
        return ListView.builder(
          padding: EdgeInsets.zero,
          itemCount: controller.frames.length,
          itemBuilder: (context, index) {
            final frame = controller.frames[index];
            final name = frame['name']?.toString() ?? '?';
            final source = frame['source']?.toString() ?? '';
            final line = frame['line'];
            final level = frame['level'] is int
                ? frame['level'] as int
                : int.tryParse('${frame['level']}') ?? index;
            return ListTile(
              dense: true,
              visualDensity: VisualDensity.compact,
              selected: selectedLevel == level,
              title: Text('$name  ($source:$line)'),
              onTap: () => onFrameSelected(level),
            );
          },
        );
      },
    );
  }
}

class _LocalsList extends StatelessWidget {
  const _LocalsList({required this.controller});

  final FluauDebugController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        if (controller.locals.isEmpty) {
          return const Center(child: Text('No locals'));
        }
        return ListView.builder(
          padding: EdgeInsets.zero,
          itemCount: controller.locals.length,
          itemBuilder: (context, index) {
            final local = controller.locals[index];
            final name = local['name']?.toString() ?? '?';
            final value = local['value'];
            final kind = local['kind']?.toString() ?? 'local';
            final text = value is String ? value : jsonEncode(value);
            return ListTile(
              dense: true,
              visualDensity: VisualDensity.compact,
              title: Text(name),
              subtitle: Text(
                text,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: kind == 'upvalue'
                  ? Text(
                      'upvalue',
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: Theme.of(context).hintColor,
                          ),
                    )
                  : null,
            );
          },
        );
      },
    );
  }
}
