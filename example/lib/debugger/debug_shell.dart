import 'package:fluau/debug.dart';
import 'package:flutter/material.dart';
import 'package:luatest/debugger/locals_view.dart';
import 'package:luatest/debugger/source_pane.dart';
import 'package:luatest/debugger/stack_view.dart';

/// Example-owned debugger chrome: preview + source + stack/locals.
class DebugShell extends StatefulWidget {
  const DebugShell({
    super.key,
    required this.controller,
    this.preview,
  });

  final FluauDebugController controller;
  final Widget? preview;

  @override
  State<DebugShell> createState() => _DebugShellState();
}

class _DebugShellState extends State<DebugShell> {
  int? _selectedFrame;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onDebug);
  }

  @override
  void didUpdateWidget(covariant DebugShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onDebug);
      widget.controller.addListener(_onDebug);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onDebug);
    super.dispose();
  }

  void _onDebug() {
    final frames = widget.controller.frames;
    if (frames.isEmpty) {
      if (_selectedFrame != null) {
        setState(() => _selectedFrame = null);
      }
      return;
    }
    final level = frames.first['level'];
    final first = level is int ? level : int.tryParse('$level') ?? 0;
    if (_selectedFrame == null ||
        !frames.any((f) {
          final l = f['level'] is int
              ? f['level'] as int
              : int.tryParse('${f['level']}');
          return l == _selectedFrame;
        })) {
      setState(() => _selectedFrame = first);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final debugger = _DebuggerPane(
          controller: widget.controller,
          selectedFrame: _selectedFrame,
          onFrameSelected: (level) {
            setState(() => _selectedFrame = level);
            widget.controller.loadLocals(level);
          },
        );
        final previewPane = widget.preview == null
            ? const SizedBox.shrink()
            : IgnorePointer(
                ignoring: widget.controller.paused,
                child: Opacity(
                  opacity: widget.controller.paused ? 0.7 : 1,
                  child: widget.preview!,
                ),
              );

        return LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 900;
            if (wide && widget.preview != null) {
              return Row(
                children: [
                  Expanded(flex: 2, child: previewPane),
                  const VerticalDivider(width: 1),
                  Expanded(flex: 3, child: debugger),
                ],
              );
            }
            return Column(
              children: [
                if (widget.preview != null)
                  Expanded(flex: 2, child: previewPane),
                const Divider(height: 1),
                Expanded(flex: 3, child: debugger),
              ],
            );
          },
        );
      },
    );
  }
}

class _DebuggerPane extends StatelessWidget {
  const _DebuggerPane({
    required this.controller,
    required this.selectedFrame,
    required this.onFrameSelected,
  });

  final FluauDebugController controller;
  final int? selectedFrame;
  final ValueChanged<int> onFrameSelected;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton(
                onPressed:
                    controller.attached ? null : () => controller.attach(),
                child: const Text('Attach'),
              ),
              OutlinedButton(
                onPressed:
                    controller.attached ? () => controller.detach() : null,
                child: const Text('Detach'),
              ),
              FilledButton.tonal(
                onPressed: controller.paused
                    ? () => controller.continueExecution()
                    : null,
                child: const Text('Continue'),
              ),
              FilledButton.tonal(
                onPressed:
                    controller.paused ? () => controller.stepInto() : null,
                child: const Text('Step into'),
              ),
              FilledButton.tonal(
                onPressed:
                    controller.paused ? () => controller.stepOver() : null,
                child: const Text('Step over'),
              ),
              FilledButton.tonal(
                onPressed:
                    controller.paused ? () => controller.stepOut() : null,
                child: const Text('Step out'),
              ),
            ],
          ),
        ),
        if (controller.error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              controller.error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        const Divider(height: 1),
        Expanded(
          flex: 3,
          child: DebugSourcePane(
            controller: controller,
            selectedFrameLevel: selectedFrame,
          ),
        ),
        const Divider(height: 1),
        const Padding(
          padding: EdgeInsets.all(8),
          child: Text('Stack', style: TextStyle(fontWeight: FontWeight.w600)),
        ),
        Expanded(
          flex: 1,
          child: DebugStackView(
            controller: controller,
            selectedLevel: selectedFrame,
            onFrameSelected: onFrameSelected,
          ),
        ),
        const Divider(height: 1),
        const Padding(
          padding: EdgeInsets.all(8),
          child: Text('Locals', style: TextStyle(fontWeight: FontWeight.w600)),
        ),
        Expanded(
          flex: 1,
          child: DebugLocalsView(controller: controller),
        ),
      ],
    );
  }
}
