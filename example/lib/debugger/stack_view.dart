import 'package:fluau/debug.dart';
import 'package:flutter/material.dart';

/// Call-stack list bound to a [FluauDebugController].
class DebugStackView extends StatelessWidget {
  const DebugStackView({
    super.key,
    required this.controller,
    this.onFrameSelected,
    this.selectedLevel,
  });

  final FluauDebugController controller;
  final ValueChanged<int>? onFrameSelected;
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
          itemCount: controller.frames.length,
          itemBuilder: (context, index) {
            final frame = controller.frames[index];
            final name = frame['name']?.toString() ?? '?';
            final source = frame['source']?.toString() ?? '';
            final line = frame['line'];
            final level = frame['level'] is int
                ? frame['level'] as int
                : int.tryParse('${frame['level']}') ?? index;
            final selected = selectedLevel == level;
            return ListTile(
              dense: true,
              selected: selected,
              title: Text('$name  ($source:$line)'),
              subtitle: Text('frame $level'),
              onTap: onFrameSelected == null
                  ? null
                  : () => onFrameSelected!(level),
            );
          },
        );
      },
    );
  }
}
