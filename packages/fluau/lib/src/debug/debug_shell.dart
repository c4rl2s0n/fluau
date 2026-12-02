import 'package:flutter/material.dart';

import 'debug_controller.dart';
import 'locals_view.dart';
import 'stack_view.dart';

/// Side-by-side (or stacked) plugin preview + debugger panes.
///
/// While [FluauDebugController.paused] is true, [preview] should ignore input
/// (wrap with [IgnorePointer] here).
class FluauDebugShell extends StatelessWidget {
  const FluauDebugShell({
    super.key,
    required this.controller,
    this.preview,
    this.breakpointPanel,
  });

  final FluauDebugController controller;

  /// Plugin UI preview (optional — omit for headless capability debugging).
  final Widget? preview;

  /// Optional host-built breakpoint / source panel.
  final Widget? breakpointPanel;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final debugger = _DebuggerPane(
          controller: controller,
          breakpointPanel: breakpointPanel,
        );
        final previewPane = preview == null
            ? const SizedBox.shrink()
            : IgnorePointer(
                ignoring: controller.paused,
                child: Opacity(
                  opacity: controller.paused ? 0.7 : 1,
                  child: preview!,
                ),
              );

        return LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 900;
            if (wide && preview != null) {
              return Row(
                children: [
                  Expanded(flex: 3, child: previewPane),
                  const VerticalDivider(width: 1),
                  Expanded(flex: 2, child: debugger),
                ],
              );
            }
            return Column(
              children: [
                if (preview != null) Expanded(flex: 2, child: previewPane),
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
    this.breakpointPanel,
  });

  final FluauDebugController controller;
  final Widget? breakpointPanel;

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
                onPressed: controller.attached
                    ? null
                    : () => controller.attach(),
                child: const Text('Attach'),
              ),
              OutlinedButton(
                onPressed: controller.attached
                    ? () => controller.detach()
                    : null,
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
                child: const Text('Step'),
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
        if (breakpointPanel != null)
          SizedBox(height: 120, child: breakpointPanel),
        const Divider(height: 1),
        const Padding(
          padding: EdgeInsets.all(8),
          child: Text('Stack', style: TextStyle(fontWeight: FontWeight.w600)),
        ),
        Expanded(
          child: FluauDebugStackView(
            controller: controller,
            onFrameSelected: (level) => controller.loadLocals(level),
          ),
        ),
        const Divider(height: 1),
        const Padding(
          padding: EdgeInsets.all(8),
          child: Text('Locals', style: TextStyle(fontWeight: FontWeight.w600)),
        ),
        Expanded(child: FluauDebugLocalsView(controller: controller)),
      ],
    );
  }
}
