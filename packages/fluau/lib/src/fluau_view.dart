import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'dto.dart';
import 'event_scope.dart';
import 'fluau_strings.dart';
import 'plugin_host.dart';
import 'widgets/widget.dart';

/// Renders a Lua plugin session driven by [PluginHostController].
///
/// [buildWidget] is the host's UI catalog entry point (typically a generated
/// `LuaWidgetRegistry.buildFromMap`).
class LuaPluginView extends StatelessWidget {
  final PluginHostController controller;
  final LuaWidgetMapBuilder buildWidget;

  const LuaPluginView({
    super.key,
    required this.controller,
    required this.buildWidget,
  });

  @override
  Widget build(BuildContext context) {
    final s = Fluau.stringsOf(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        if (controller.error != null) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                '${s.pluginErrorPrefix}${controller.error}',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Color(0xFFB00020),
                  decoration: TextDecoration.none,
                  fontSize: 14,
                ),
              ),
            ),
          );
        }

        final map = controller.widgetMap;
        if (map == null) {
          return const Center(child: _FluauSpinner());
        }

        return Stack(
          children: [
            PluginEventScope(
              onEvent: controller.onEvent,
              fieldBuffer: controller.fieldBuffer,
              child: Builder(
                builder: (pluginContext) => SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: buildWidget(pluginContext, map),
                ),
              ),
            ),
            if (controller.loading)
              const Positioned(
                top: 8,
                right: 8,
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: _FluauSpinner(strokeWidth: 2),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Starts a **registered** plugin session and renders its UI.
class LuaPlugin extends StatefulWidget {
  final String pluginId;
  final void Function(String result)? onProvideResult;

  /// Effective grants from [PluginGrantStore] / grant UI. Null ⇒ grant all requested.
  final PluginGrantsDto? grants;

  /// Host UI catalog: JSON snapshot map → Flutter widget.
  final LuaWidgetMapBuilder buildWidget;

  /// Plugin ARB locale override. Falls back to [Fluau.locale], then manifest default.
  final Locale? locale;

  const LuaPlugin({
    super.key,
    required this.pluginId,
    required this.buildWidget,
    this.onProvideResult,
    this.grants,
    this.locale,
  });

  @override
  State<LuaPlugin> createState() => _LuaPluginState();
}

class _LuaPluginState extends State<LuaPlugin> {
  PluginHostController? _controller;
  String? _localeTag;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tag = _resolveLocaleTag();
    if (_controller == null) {
      _localeTag = tag;
      _controller = PluginHostController(
        pluginId: widget.pluginId,
        onProvideResult: widget.onProvideResult,
        grants: widget.grants,
        locale: tag,
      );
      _controller!.startRegistered();
    } else if (tag != _localeTag) {
      // v1: locale is bound at session start only; document recreate for changes.
      _localeTag = tag;
    }
  }

  String? _resolveLocaleTag() {
    final loc = widget.locale ?? Fluau.localeOf(context);
    if (loc == null) return null;
    if (loc.countryCode != null && loc.countryCode!.isNotEmpty) {
      return '${loc.languageCode}_${loc.countryCode}';
    }
    return loc.languageCode;
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    if (c == null) {
      return const Center(child: _FluauSpinner());
    }
    return LuaPluginView(
      controller: c,
      buildWidget: widget.buildWidget,
    );
  }
}

/// Lightweight spinner that does not depend on Material/Cupertino localizations.
class _FluauSpinner extends StatefulWidget {
  const _FluauSpinner({this.strokeWidth = 3});

  final double strokeWidth;

  @override
  State<_FluauSpinner> createState() => _FluauSpinnerState();
}

class _FluauSpinnerState extends State<_FluauSpinner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        return Transform.rotate(
          angle: _controller.value * 2 * math.pi,
          child: child,
        );
      },
      child: CustomPaint(
        size: const Size(24, 24),
        painter: _SpinnerPainter(strokeWidth: widget.strokeWidth),
      ),
    );
  }
}

class _SpinnerPainter extends CustomPainter {
  _SpinnerPainter({required this.strokeWidth});

  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = const Color(0xFF3B6FD9)
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    final rect = Offset.zero & size;
    canvas.drawArc(rect.deflate(strokeWidth), 0, 1.7 * math.pi, false, paint);
  }

  @override
  bool shouldRepaint(covariant _SpinnerPainter oldDelegate) =>
      oldDelegate.strokeWidth != strokeWidth;
}
