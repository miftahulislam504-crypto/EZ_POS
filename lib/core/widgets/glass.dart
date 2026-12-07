import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

/// Marks the widgets below as sitting on the desktop glass canvas (wide screens).
/// Phones and narrow windows are never inside an enabled scope, so they keep the original solid look.
class GlassScope extends InheritedWidget {
  const GlassScope({super.key, required this.enabled, required super.child});

  final bool enabled;

  static bool of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<GlassScope>()?.enabled ?? false;

  @override
  bool updateShouldNotify(GlassScope oldWidget) => enabled != oldWidget.enabled;
}

/// Colours and shadows for the glass look.
class Glass {
  Glass._();

  /// Flat colour under the aurora.
  static const Color base = Color(0xFFE8F0EE);

  /// Fill and edge of in-page cards (AppCard). No blur: they sit on a smooth backdrop, so blur would show nothing.
  static const Color cardFill = Color.fromRGBO(255, 255, 255, 0.66);
  static const Color cardEdge = Color.fromRGBO(255, 255, 255, 0.95);

  /// Fill and edge of floating chrome (header capsules, command centre, dialogs). These are blurred.
  static const Color panelFill = Color.fromRGBO(255, 255, 255, 0.5);
  static const Color panelFillStrong = Color.fromRGBO(255, 255, 255, 0.78);
  static const Color panelEdge = Color.fromRGBO(255, 255, 255, 0.85);

  /// Ink at 8%: quiet dividers and chip fills on top of glass.
  static const Color hairline = Color.fromRGBO(14, 31, 28, 0.08);

  static const List<BoxShadow> softShadow = [
    BoxShadow(color: Color.fromRGBO(14, 31, 28, 0.06), blurRadius: 18, offset: Offset(0, 6)),
  ];
  static const List<BoxShadow> floatShadow = [
    BoxShadow(color: Color.fromRGBO(14, 31, 28, 0.10), blurRadius: 36, offset: Offset(0, 14)),
  ];

  /// [solid] on phones and narrow windows, a translucent white on the glass canvas.
  static Color surface(BuildContext context, Color solid, {double alpha = 0.6}) =>
      GlassScope.of(context) ? Color.fromRGBO(255, 255, 255, alpha) : solid;
}

/// Soft jade, saffron and sky light behind everything on wide screens. Painted once and cached.
class AuroraBackdrop extends StatelessWidget {
  const AuroraBackdrop({super.key, required this.visible});

  final bool visible;

  @override
  Widget build(BuildContext context) {
    if (!visible) return const SizedBox.shrink();
    return const IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(painter: _AuroraPainter(), size: Size.infinite),
      ),
    );
  }
}

class _AuroraPainter extends CustomPainter {
  const _AuroraPainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Glass.base);
    final reach = size.longestSide;

    void glow(Offset at, double radius, Color color) {
      final shader = RadialGradient(colors: [color, color.withValues(alpha: 0.0)])
          .createShader(Rect.fromCircle(center: at, radius: radius));
      canvas.drawCircle(at, radius, Paint()..shader = shader);
    }

    glow(Offset(size.width * 0.08, size.height * 0.02), reach * 0.55, const Color.fromRGBO(111, 200, 181, 0.42));
    glow(Offset(size.width * 0.92, size.height * 0.12), reach * 0.42, const Color.fromRGBO(244, 196, 138, 0.36));
    glow(Offset(size.width * 0.70, size.height * 0.98), reach * 0.55, const Color.fromRGBO(170, 200, 238, 0.40));
    glow(Offset(size.width * 0.02, size.height * 0.85), reach * 0.32, const Color.fromRGBO(111, 200, 181, 0.24));
  }

  @override
  bool shouldRepaint(covariant _AuroraPainter oldDelegate) => false;
}

/// Frosted panel: blurs what is behind it, with a bright hairline edge and a long soft shadow.
/// Its child sits on a transparent [Material], so ink splashes and text styles work inside.
class GlassPanel extends StatelessWidget {
  const GlassPanel({
    super.key,
    required this.child,
    this.radius = 24,
    this.blur = 22,
    this.padding,
    this.strong = false,
    this.shadow = true,
  });

  final Widget child;
  final double radius;
  final double blur;
  final EdgeInsetsGeometry? padding;

  /// A more opaque fill, for panels that carry a lot of text.
  final bool strong;
  final bool shadow;

  @override
  Widget build(BuildContext context) {
    final shape = BorderRadius.circular(radius);
    final body = padding == null ? child : Padding(padding: padding!, child: child);
    return DecoratedBox(
      decoration: BoxDecoration(borderRadius: shape, boxShadow: shadow ? Glass.floatShadow : null),
      child: ClipRRect(
        borderRadius: shape,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: shape,
              color: strong ? Glass.panelFillStrong : Glass.panelFill,
              border: Border.all(color: Glass.panelEdge),
            ),
            child: Material(type: MaterialType.transparency, child: body),
          ),
        ),
      ),
    );
  }
}
