import 'package:flutter/widgets.dart';

import 'bridge.dart';
import 'dto.dart';
import 'fluau_strings.dart';
import 'grant_store.dart';
import 'permission_controller.dart';

/// Shows a widgets-only grant review route. Returns stored grants if allowed.
///
/// Uses [Navigator] + [PageRouteBuilder] (no Material/Cupertino sheets).
/// Persistence is the caller's job (typically
/// [PluginPermissionController.applyStored] / [PluginPermissionController.resolve]).
Future<StoredPluginGrants?> showPluginGrantSheet({
  required BuildContext context,
  required PluginManifestDto manifest,
  StoredPluginGrants? previous,
}) {
  return Navigator.of(context).push<StoredPluginGrants>(
    PageRouteBuilder<StoredPluginGrants>(
      opaque: false,
      barrierDismissible: true,
      barrierColor: const Color(0x99000000),
      pageBuilder: (ctx, animation, secondaryAnimation) {
        return Align(
          alignment: Alignment.bottomCenter,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 1),
              end: Offset.zero,
            ).animate(CurvedAnimation(
              parent: animation,
              curve: Curves.easeOutCubic,
            )),
            child: PluginGrantSheet(manifest: manifest, previous: previous),
          ),
        );
      },
    ),
  );
}

/// Default widgets-only grant UI. Does not write the store.
class PluginGrantSheet extends StatefulWidget {
  const PluginGrantSheet({
    super.key,
    required this.manifest,
    this.previous,
  });

  final PluginManifestDto manifest;
  final StoredPluginGrants? previous;

  @override
  State<PluginGrantSheet> createState() => _PluginGrantSheetState();
}

class _PluginGrantSheetState extends State<PluginGrantSheet> {
  late final Map<String, HostApiInfoDto> _info;
  late final Set<String> _selected;

  @override
  void initState() {
    super.initState();
    _info = {
      for (final i in LuaPluginBridge.instance.listHostApiInfo()) i.id: i,
    };
    final prev = widget.previous?.hostApis.toSet() ?? {};
    _selected = {
      for (final req in widget.manifest.permissions.host)
        if (req.isRequired || prev.contains(req.id) || prev.isEmpty) req.id,
    };
  }

  static const Color _ink = Color(0xFF1A1A1A);
  static const Color _inkMuted = Color(0xA61A1A1A); // ~65% alpha

  @override
  Widget build(BuildContext context) {
    final s = Fluau.stringsOf(context);
    final host = widget.manifest.permissions.host;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return DefaultTextStyle(
      style: const TextStyle(
        color: _ink,
        fontSize: 14,
        decoration: TextDecoration.none,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: Container(
          width: double.infinity,
          decoration: const BoxDecoration(
            color: Color(0xFFF7F7F8),
            borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
          ),
          padding: EdgeInsets.only(
            left: 16,
            right: 16,
            top: 12,
            bottom: bottomInset + 16,
          ),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFB0B0B5),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Text(
                  s.allowPluginTitle(widget.manifest.name),
                  style: const TextStyle(
                    color: _ink,
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                    decoration: TextDecoration.none,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  host.isEmpty
                      ? s.versionLine(widget.manifest.version)
                      : '${s.versionLine(widget.manifest.version)} ${s.requiredApisHint}',
                  style: const TextStyle(
                    color: _inkMuted,
                    fontSize: 12,
                    decoration: TextDecoration.none,
                  ),
                ),
                const SizedBox(height: 12),
                if (host.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      s.noHostApisMessage,
                      style: const TextStyle(
                        color: _inkMuted,
                        fontSize: 14,
                        decoration: TextDecoration.none,
                      ),
                    ),
                  )
                else
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: host.length,
                      separatorBuilder: (_, _) => Container(
                        height: 1,
                        color: const Color(0xFFE0E0E4),
                      ),
                      itemBuilder: (context, index) {
                        final req = host[index];
                        final info = _info[req.id];
                        final domains = _domains(req.constraints);
                        final selected = _selected.contains(req.id);
                        final title = s.hostApiTitle(req.id, info?.summary);
                        return _GrantRow(
                          title: title,
                          badge: req.isRequired
                              ? s.requiredLabel
                              : s.optionalLabel,
                          subtitle: [
                            '${s.apiPrefix}${req.id}',
                            if (domains.isNotEmpty)
                              '${s.domainsPrefix}${domains.join(', ')}',
                            ...req.constraints.entries
                                .where((e) => e.key != 'domains')
                                .map((e) => '${e.key}: ${e.value}'),
                          ].join('\n'),
                          selected: selected,
                          enabled: !req.isRequired,
                          onChanged: req.isRequired
                              ? null
                              : (v) {
                                  setState(() {
                                    if (v) {
                                      _selected.add(req.id);
                                    } else {
                                      _selected.remove(req.id);
                                    }
                                  });
                                },
                        );
                      },
                    ),
                  ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: _SheetButton(
                        label: s.cancelLabel,
                        filled: false,
                        onPressed: () => Navigator.pop(context),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _SheetButton(
                        label: s.allowAndRunLabel,
                        filled: true,
                        onPressed: () {
                          final missingRequired = host
                              .where((r) => r.isRequired)
                              .any((r) => !_selected.contains(r.id));
                          if (missingRequired) return;
                          final stored =
                              StoredPluginGrants.fromManifestSelection(
                            manifest: widget.manifest,
                            selectedHostApis: _selected,
                          );
                          Navigator.pop(context, stored);
                        },
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<String> _domains(Map<String, dynamic> constraints) {
    final d = constraints['domains'];
    if (d is List) {
      return d.map((e) => e.toString()).toList();
    }
    return const [];
  }
}

class _GrantRow extends StatelessWidget {
  const _GrantRow({
    required this.title,
    required this.badge,
    required this.subtitle,
    required this.selected,
    required this.enabled,
    required this.onChanged,
  });

  final String title;
  final String badge;
  final String subtitle;
  final bool selected;
  final bool enabled;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: const TextStyle(
                          color: _PluginGrantSheetState._ink,
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                          decoration: TextDecoration.none,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFE8E8EC),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        badge,
                        style: const TextStyle(
                          color: Color(0xBF1A1A1A),
                          fontSize: 11,
                          decoration: TextDecoration.none,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: const TextStyle(
                    color: _PluginGrantSheetState._inkMuted,
                    fontSize: 12,
                    height: 1.35,
                    decoration: TextDecoration.none,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          _Toggle(
            value: selected,
            onChanged: enabled ? onChanged : null,
          ),
        ],
      ),
    );
  }
}

class _Toggle extends StatelessWidget {
  const _Toggle({required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final enabled = onChanged != null;
    final bg = !enabled
        ? (value ? const Color(0xFF9BB5E8) : const Color(0xFFD0D0D5))
        : (value ? const Color(0xFF3B6FD9) : const Color(0xFFC4C4CA));
    return GestureDetector(
      onTap: enabled ? () => onChanged!(!value) : null,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        width: 48,
        height: 28,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(14),
        ),
        alignment: value ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          width: 22,
          height: 22,
          decoration: const BoxDecoration(
            color: Color(0xFFFFFFFF),
            shape: BoxShape.circle,
          ),
        ),
      ),
    );
  }
}

class _SheetButton extends StatelessWidget {
  const _SheetButton({
    required this.label,
    required this.filled,
    required this.onPressed,
  });

  final String label;
  final bool filled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onPressed,
      child: Container(
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: filled ? const Color(0xFF3B6FD9) : const Color(0x00000000),
          borderRadius: BorderRadius.circular(10),
          border: filled ? null : Border.all(color: const Color(0xFFB0B0B5)),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: filled ? const Color(0xFFFFFFFF) : const Color(0xFF1A1A1A),
          ),
        ),
      ),
    );
  }
}

/// Convenience: [PluginPermissionController.resolve] with [showPluginGrantSheet].
extension PluginPermissionControllerGrantSheet on PluginPermissionController {
  Future<PluginGrantsDto?> showGrantSheet(
    BuildContext context,
    PluginManifestDto manifest, {
    bool forcePrompt = false,
  }) {
    return resolve(
      manifest,
      forcePrompt: forcePrompt,
      prompt: (m, previous) => showPluginGrantSheet(
        context: context,
        manifest: m,
        previous: previous,
      ),
    );
  }
}
