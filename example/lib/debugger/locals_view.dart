import 'dart:convert';

import 'package:fluau/debug.dart';
import 'package:flutter/material.dart';

/// Locals list for the current pause.
class DebugLocalsView extends StatelessWidget {
  const DebugLocalsView({super.key, required this.controller});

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
          itemCount: controller.locals.length,
          itemBuilder: (context, index) {
            final local = controller.locals[index];
            final name = local['name']?.toString() ?? '?';
            final value = local['value'];
            final kind = local['kind']?.toString() ?? 'local';
            final text = value is String ? value : jsonEncode(value);
            return ListTile(
              dense: true,
              title: Text(name),
              subtitle: Text(text, maxLines: 4, overflow: TextOverflow.ellipsis),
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
