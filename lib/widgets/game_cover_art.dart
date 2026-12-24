import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Couvertures dessinées pour les univers de jeu qui n'ont pas de photo.
///
/// Les visuels sont entièrement vectoriels et originaux : aucun logo, aucun
/// club ni aucun joueur sous licence n'est reproduit.
class GameCoverArt extends StatelessWidget {
  const GameCoverArt({
    super.key,
    required this.gameId,
    required this.accent,
    required this.icon,
  });

  final String gameId;
  final Color accent;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final painter = switch (gameId) {
      'aviator' => const _AviatorCoverPainter(),
      _ => null,
    };

    if (painter == null) {
      return DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              accent.withValues(alpha: 0.32),
              AppColors.surfaceHigh,
              AppColors.midnight,
            ],
          ),
        ),
        child: Center(
          child: Icon(icon, color: accent.withValues(alpha: 0.75), size: 86),
        ),
      );
    }

    return RepaintBoundary(
      child: CustomPaint(painter: painter, child: const SizedBox.expand()),
    );
  }
}

/// Ciel nocturne, avion rouge en montée et traînée dorée.
class _AviatorCoverPainter extends CustomPainter {
  const _AviatorCoverPainter();

  static const _stars = <Offset>[
    Offset(0.06, 0.14),
    Offset(0.13, 0.30),
    Offset(0.19, 0.09),
    Offset(0.27, 0.22),
    Offset(0.34, 0.12),
    Offset(0.43, 0.30),
    Offset(0.51, 0.08),
    Offset(0.58, 0.20),
    Offset(0.67, 0.07),
    Offset(0.75, 0.27),
    Offset(0.82, 0.12),
    Offset(0.90, 0.24),
    Offset(0.96, 0.09),
    Offset(0.08, 0.44),
    Offset(0.23, 0.39),
    Offset(0.38, 0.47),
    Offset(0.62, 0.42),
    Offset(0.79, 0.46),
    Offset(0.93, 0.41),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final rect = Offset.zero & size;

    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF05040D), Color(0xFF10122A), Color(0xFF291A44)],
          stops: [0, 0.55, 1],
        ).createShader(rect),
    );

    // Halo de lune et lueur chaude à l'horizon.
    canvas.drawCircle(
      Offset(w * 0.87, h * 0.17),
      h * 0.30,
      Paint()
        ..shader =
            RadialGradient(
              colors: [const Color(0x33D9C7FF), const Color(0x00D9C7FF)],
            ).createShader(
              Rect.fromCircle(
                center: Offset(w * 0.87, h * 0.17),
                radius: h * 0.30,
              ),
            ),
    );
    canvas.drawCircle(
      Offset(w * 0.24, h * 0.94),
      h * 0.40,
      Paint()
        ..shader =
            RadialGradient(
              colors: [const Color(0x44FF9E5E), const Color(0x00FF9E5E)],
            ).createShader(
              Rect.fromCircle(
                center: Offset(w * 0.24, h * 0.94),
                radius: h * 0.40,
              ),
            ),
    );

    // Étoiles.
    for (var i = 0; i < _stars.length; i++) {
      final star = _stars[i];
      final radius = i % 4 == 0 ? 1.6 : 1.0;
      canvas.drawCircle(
        Offset(star.dx * w, star.dy * h),
        radius,
        Paint()
          ..color = Colors.white.withValues(alpha: i % 3 == 0 ? 0.85 : 0.45),
      );
    }

    // Nuages bas.
    void cloud(Offset center, double scale, double alpha) {
      final paint = Paint()
        ..color = const Color(0xFF4B3A75).withValues(alpha: alpha);
      canvas.drawOval(
        Rect.fromCenter(
          center: center,
          width: scale * 1.8,
          height: scale * 0.55,
        ),
        paint,
      );
      canvas.drawCircle(
        center.translate(-scale * 0.45, -scale * 0.12),
        scale * 0.34,
        paint,
      );
      canvas.drawCircle(
        center.translate(scale * 0.10, -scale * 0.24),
        scale * 0.42,
        paint,
      );
      canvas.drawCircle(
        center.translate(scale * 0.58, -scale * 0.05),
        scale * 0.28,
        paint,
      );
    }

    cloud(Offset(w * 0.16, h * 0.79), w * 0.13, 0.30);
    cloud(Offset(w * 0.78, h * 0.72), w * 0.10, 0.22);
    cloud(Offset(w * 0.52, h * 0.88), w * 0.18, 0.26);

    // Traînée : large lueur puis trait doré.
    final plane = Offset(w * 0.66, h * 0.36);
    final trail = Path()
      ..moveTo(-w * 0.05, h * 0.88)
      ..cubicTo(
        w * 0.20,
        h * 0.82,
        w * 0.26,
        h * 0.55,
        plane.dx - w * 0.10,
        plane.dy + h * 0.08,
      );
    canvas.drawPath(
      trail,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = h * 0.085
        ..strokeCap = StrokeCap.round
        ..shader = const LinearGradient(
          colors: [Color(0x00E9C46A), Color(0x33E9C46A), Color(0xAAFFD166)],
        ).createShader(rect)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
    );
    canvas.drawPath(
      trail,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = h * 0.018
        ..strokeCap = StrokeCap.round
        ..shader = const LinearGradient(
          colors: [Color(0x44E9C46A), Color(0xFFE9C46A), Color(0xFFFFF2C4)],
        ).createShader(rect),
    );

    // Petites étincelles le long de la trajectoire.
    for (final point in const [
      Offset(0.18, 0.79),
      Offset(0.27, 0.67),
      Offset(0.36, 0.57),
      Offset(0.46, 0.50),
    ]) {
      canvas.drawCircle(
        Offset(point.dx * w, point.dy * h),
        h * 0.008,
        Paint()..color = const Color(0xFFFFE6A3).withValues(alpha: 0.85),
      );
    }

    _paintPlane(canvas, plane, h * 0.36, w * 0.04);
  }

  void _paintPlane(
    Canvas canvas,
    Offset center,
    double length,
    double glowRadius,
  ) {
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(-0.30);

    // Lueur autour de l'appareil.
    canvas.drawCircle(
      Offset.zero,
      glowRadius * 1.6,
      Paint()
        ..shader =
            RadialGradient(
              colors: [const Color(0x55FF6B5E), const Color(0x00FF6B5E)],
            ).createShader(
              Rect.fromCircle(center: Offset.zero, radius: glowRadius * 1.6),
            ),
    );

    final s = length;

    // Aile arrière.
    final backWing = Path()
      ..moveTo(-s * 0.12, s * 0.02)
      ..lineTo(-s * 0.46, s * 0.30)
      ..lineTo(-s * 0.24, s * 0.33)
      ..lineTo(s * 0.02, s * 0.08)
      ..close();
    canvas.drawPath(backWing, Paint()..color = const Color(0xFFB3202F));

    // Dérive.
    final tail = Path()
      ..moveTo(-s * 0.34, -s * 0.02)
      ..lineTo(-s * 0.52, -s * 0.30)
      ..lineTo(-s * 0.26, -s * 0.14)
      ..lineTo(-s * 0.08, -s * 0.03)
      ..close();
    canvas.drawPath(tail, Paint()..color = const Color(0xFFE63946));

    // Fuselage.
    final body = Path()
      ..moveTo(-s * 0.55, s * 0.02)
      ..lineTo(-s * 0.12, -s * 0.10)
      ..lineTo(s * 0.48, -s * 0.05)
      ..lineTo(s * 0.56, 0)
      ..lineTo(s * 0.48, s * 0.05)
      ..lineTo(-s * 0.12, s * 0.10)
      ..lineTo(-s * 0.55, s * 0.04)
      ..close();
    canvas.drawPath(body, Paint()..color = const Color(0xFFE63946));

    // Facette supérieure plus claire.
    final bodyTop = Path()
      ..moveTo(-s * 0.50, s * 0.00)
      ..lineTo(-s * 0.10, -s * 0.09)
      ..lineTo(s * 0.46, -s * 0.045)
      ..lineTo(s * 0.54, -s * 0.005)
      ..lineTo(-s * 0.10, -s * 0.02)
      ..close();
    canvas.drawPath(bodyTop, Paint()..color = const Color(0xFFFF6B5E));

    // Aile avant.
    final wing = Path()
      ..moveTo(-s * 0.06, s * 0.04)
      ..lineTo(-s * 0.24, s * 0.38)
      ..lineTo(-s * 0.02, s * 0.36)
      ..lineTo(s * 0.18, s * 0.07)
      ..close();
    canvas.drawPath(wing, Paint()..color = const Color(0xFFCC2637));
    canvas.drawPath(
      wing,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.18)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );

    // Cockpit.
    final cockpit = Path()
      ..moveTo(s * 0.14, -s * 0.07)
      ..lineTo(s * 0.30, -s * 0.07)
      ..lineTo(s * 0.26, s * 0.01)
      ..lineTo(s * 0.12, s * 0.01)
      ..close();
    canvas.drawPath(cockpit, Paint()..color = const Color(0xFFD9F4FF));

    // Hélice.
    canvas.drawLine(
      Offset(s * 0.58, -s * 0.10),
      Offset(s * 0.58, s * 0.10),
      Paint()
        ..color = const Color(0xFF2A2233)
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawCircle(
      Offset(s * 0.64, 0),
      s * 0.05,
      Paint()..color = Colors.white.withValues(alpha: 0.22),
    );

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _AviatorCoverPainter oldDelegate) => false;
}
