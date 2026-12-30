import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Décor de vol Aviator : ciel étoilé, piste d'envol, trajectoire et avion.
///
/// L'avion est dessiné vectoriellement (fuselage, ailes, cockpit, hélice,
/// train d'atterrissage) pour rester net à toutes les tailles d'écran. Le
/// peintre ne décide jamais du crash : il reflète uniquement `progress` et
/// `crashed` reçus du serveur.
class AviatorFlightPainter extends CustomPainter {
  AviatorFlightPainter({
    required this.progress,
    required this.crashed,
    required this.color,
    required this.active,
    required this.animationMs,
  });

  final double progress;
  final bool crashed;
  final Color color;
  final bool active;
  final int animationMs;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    _paintSky(canvas, size);
    _paintGround(canvas, size);

    final travel = progress.clamp(0.0, 1.0);
    final start = Offset(size.width * 0.17, size.height * 0.79);
    final end = Offset(
      size.width * (0.17 + 0.54 * travel),
      size.height * (0.79 - 0.37 * travel),
    );
    // Point de contrôle solidaire du segment : la courbe ne repasse jamais
    // derrière l'avion, même sur les premiers centièmes du décollage.
    final control = Offset(
      start.dx + (end.dx - start.dx) * 0.45,
      start.dy +
          (end.dy - start.dy) * 0.45 +
          size.height * 0.10 * (1 - travel),
    );

    final curve = Path()
      ..moveTo(start.dx, start.dy)
      ..quadraticBezierTo(control.dx, control.dy, end.dx, end.dy);

    if (progress > 0.015) {
      final fill = Path.from(curve)
        ..lineTo(end.dx, size.height * 0.87)
        ..lineTo(start.dx, size.height * 0.87)
        ..close();
      final shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          color.withValues(alpha: crashed ? 0.26 : 0.20),
          color.withValues(alpha: 0.0),
        ],
      ).createShader(Rect.fromLTWH(0, 0, size.width, size.height));
      canvas.drawPath(fill, Paint()..shader = shader);
    }

    // Trajectoire : halo, trait net, point de départ.
    canvas.drawPath(
      curve,
      Paint()
        ..color = color.withValues(alpha: 0.28)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 10
        ..strokeCap = StrokeCap.round
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
    );
    canvas.drawPath(
      curve,
      Paint()
        ..color = color.withValues(alpha: 0.95)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawCircle(start, 5, Paint()..color = color.withValues(alpha: 0.28));
    canvas.drawCircle(start, 2.6, Paint()..color = color);

    // Assiette de l'appareil : cabré au décollage, puis palier ; nez piqué
    // vers le sol quand la manche se termine par un crash.
    final climb = math.sin(travel * math.pi * 0.85);
    final angle = crashed ? 0.20 : (-0.05 - 0.42 * climb);

    if (active && progress > 0.03) {
      _paintContrail(canvas, start, control, end, angle);
    }

    if (crashed) {
      _paintCrashBurst(canvas, end);
    }

    // L'avion frémit doucement à l'arrêt sur la piste avant le décollage.
    final bob = (!active && !crashed)
        ? math.sin(animationMs / 1000 * 3.0) * 0.9
        : 0.0;
    _paintPlane(canvas, size, Offset(end.dx, end.dy + bob), angle);

    if (crashed) {
      _paintSmoke(canvas, end);
    }
  }

  Offset _quadraticPoint(Offset a, Offset b, Offset c, double t) {
    final inv = 1 - t;
    return Offset(
      inv * inv * a.dx + 2 * inv * t * b.dx + t * t * c.dx,
      inv * inv * a.dy + 2 * inv * t * b.dy + t * t * c.dy,
    );
  }

  void _paintSky(Canvas canvas, Size size) {
    // Lueur d'horizon.
    final glowRect = Rect.fromLTWH(
      0,
      size.height * 0.45,
      size.width,
      size.height * 0.55,
    );
    canvas.drawRect(
      glowRect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, color.withValues(alpha: 0.08)],
        ).createShader(glowRect),
    );

    // Étoiles avec léger scintillement.
    final phase = (animationMs % 4000) / 4000 * 2 * math.pi;
    for (var i = 0; i < 44; i++) {
      final x = (((i * 73) % 101) / 101) * size.width;
      final y = (((i * 37) % 61) / 61) * size.height * 0.76;
      final twinkle = 0.24 + 0.20 * math.sin(phase + i * 1.7);
      final radius = i % 7 == 0 ? 1.5 : (i % 3 == 0 ? 0.95 : 0.6);
      canvas.drawCircle(
        Offset(x, y),
        radius,
        Paint()
          ..color = Colors.white.withValues(alpha: twinkle.clamp(0.06, 0.46)),
      );
    }

    // Nuages translucides qui dérivent lentement.
    final drift = (animationMs / 1000 * 4) % (size.width + 160);
    _paintCloud(
      canvas,
      Offset(
        (size.width * 0.78 - drift * 0.35) % (size.width + 140) - 50,
        size.height * 0.33,
      ),
      size.width * 0.30,
    );
    _paintCloud(
      canvas,
      Offset(
        (size.width * 0.22 - drift * 0.22) % (size.width + 140) - 40,
        size.height * 0.21,
      ),
      size.width * 0.22,
    );
  }

  void _paintCloud(Canvas canvas, Offset center, double width) {
    final paint = Paint()..color = Colors.white.withValues(alpha: 0.055);
    canvas.drawOval(
      Rect.fromCenter(center: center, width: width, height: width * 0.34),
      paint,
    );
    canvas.drawOval(
      Rect.fromCenter(
        center: center + Offset(width * 0.12, -width * 0.10),
        width: width * 0.52,
        height: width * 0.32,
      ),
      paint,
    );
    canvas.drawOval(
      Rect.fromCenter(
        center: center - Offset(width * 0.18, -width * 0.07),
        width: width * 0.45,
        height: width * 0.25,
      ),
      paint,
    );
  }

  void _paintGround(Canvas canvas, Size size) {
    final groundTop = size.height * 0.87;

    // Silhouette de ville à l'horizon.
    final skylinePaint = Paint()..color = const Color(0xFF0B1524);
    const towers = <(double, double)>[
      (0.03, 10),
      (0.09, 16),
      (0.16, 8),
      (0.23, 13),
      (0.34, 7),
      (0.46, 12),
      (0.58, 9),
      (0.68, 15),
      (0.79, 8),
      (0.88, 12),
      (0.95, 7),
    ];
    for (final (x, height) in towers) {
      canvas.drawRect(
        Rect.fromLTWH(
          size.width * x,
          groundTop - height,
          size.width * 0.045,
          height,
        ),
        skylinePaint,
      );
      canvas.drawRect(
        Rect.fromLTWH(
          size.width * x + size.width * 0.016,
          groundTop - height + 3,
          2,
          2,
        ),
        Paint()..color = const Color(0xFFFFD27D).withValues(alpha: 0.55),
      );
    }

    final groundRect = Rect.fromLTWH(
      0,
      groundTop,
      size.width,
      size.height - groundTop,
    );
    canvas.drawRect(
      groundRect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF16283C), Color(0xFF070B12)],
        ).createShader(groundRect),
    );

    // Piste d'envol en perspective.
    final runway = Path()
      ..moveTo(-size.width * 0.08, size.height)
      ..lineTo(size.width * 0.05, groundTop)
      ..lineTo(size.width * 0.22, groundTop)
      ..lineTo(size.width * 0.62, size.height)
      ..close();
    canvas.drawPath(runway, Paint()..color = const Color(0xFF1F2C3F));
    canvas.drawPath(
      runway,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = Colors.white.withValues(alpha: 0.12),
    );

    // Axe central pointillé.
    final dash = Paint()
      ..color = Colors.white.withValues(alpha: 0.30)
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 6; i++) {
      final t0 = (i + 0.15) / 6;
      final t1 = (i + 0.62) / 6;
      final p0 = Offset(
        size.width * (0.135 + 0.27 * t0),
        groundTop + (size.height - groundTop) * t0,
      );
      final p1 = Offset(
        size.width * (0.135 + 0.27 * t1),
        groundTop + (size.height - groundTop) * t1,
      );
      canvas.drawLine(p0, p1, dash);
    }

    // Feux de piste jumelés.
    for (var i = 0; i < 4; i++) {
      final t = 0.12 + i * 0.25;
      final left = Offset(
        size.width * (0.05 + 0.38 * t),
        groundTop + 2 + (size.height - groundTop - 3) * t,
      );
      final right = Offset(
        size.width * (0.22 + 0.39 * t),
        groundTop + 2 + (size.height - groundTop - 3) * t,
      );
      _paintLight(canvas, left, const Color(0xFFFFD27D));
      _paintLight(canvas, right, const Color(0xFF7BE0FF));
    }
  }

  void _paintLight(Canvas canvas, Offset center, Color light) {
    canvas.drawCircle(
      center,
      4.5,
      Paint()
        ..color = light.withValues(alpha: 0.28)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );
    canvas.drawCircle(center, 1.4, Paint()..color = light);
  }

  void _paintContrail(
    Canvas canvas,
    Offset start,
    Offset control,
    Offset end,
    double angle,
  ) {
    for (var i = 1; i <= 6; i++) {
      final t = (1 - i * 0.09).clamp(0.0, 1.0);
      final point = _quadraticPoint(start, control, end, t);
      canvas.drawCircle(
        point,
        2.0 + i * 1.2,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.15 * (1 - i / 8)),
      );
    }
    // Direction réelle du déplacement le long de la trajectoire.
    final previous = _quadraticPoint(start, control, end, 0.88);
    final delta = end - previous;
    final length = delta.distance;
    final dir = length > 0.01
        ? delta / length
        : Offset(math.cos(angle), math.sin(angle));
    final perp = Offset(-dir.dy, dir.dx);
    final streak = Paint()
      ..color = Colors.white.withValues(alpha: 0.30)
      ..strokeWidth = 1.3
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 4; i++) {
      final side = i.isEven ? 1.0 : -1.0;
      final base =
          end -
          dir * (34.0 + i * 5.0) +
          perp * (side * (8.0 + i * 3.5));
      canvas.drawLine(base, base - dir * (11.0 + i * 4.0), streak);
    }
  }

  void _paintCrashBurst(Canvas canvas, Offset center) {
    canvas.drawCircle(
      center,
      34,
      Paint()
        ..color = const Color(0xFFFFB300).withValues(alpha: 0.30)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 14),
    );
    final outer = Paint()
      ..color = const Color(0xFFFF7043).withValues(alpha: 0.9)
      ..strokeWidth = 3.2
      ..strokeCap = StrokeCap.round;
    final inner = Paint()
      ..color = const Color(0xFFFFD54F)
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 9; i++) {
      final theta = i * 2 * math.pi / 9 + 0.25;
      final length = i.isEven ? 40.0 : 28.0;
      final dir = Offset(math.cos(theta), math.sin(theta));
      canvas.drawLine(center + dir * 14, center + dir * length, outer);
      canvas.drawLine(center + dir * 16, center + dir * (length - 8), inner);
    }
    canvas.drawCircle(
      center,
      11,
      Paint()..color = const Color(0xFFFFF3C4).withValues(alpha: 0.9),
    );
  }

  void _paintSmoke(Canvas canvas, Offset center) {
    canvas.drawCircle(
      center + const Offset(-24, -34),
      16,
      Paint()..color = const Color(0xFF1B1B1B).withValues(alpha: 0.40),
    );
    canvas.drawCircle(
      center + const Offset(-10, -26),
      13,
      Paint()..color = const Color(0xFF1B1B1B).withValues(alpha: 0.50),
    );
    canvas.drawCircle(
      center + const Offset(-42, -38),
      19,
      Paint()..color = const Color(0xFF343434).withValues(alpha: 0.30),
    );
    canvas.drawCircle(
      center + const Offset(-4, -12),
      9,
      Paint()..color = const Color(0xFFFF7043).withValues(alpha: 0.35),
    );
  }

  void _paintWheel(Canvas canvas, Offset center, double radius) {
    canvas.drawCircle(center, radius, Paint()..color = const Color(0xFF1A1A1A));
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = const Color(0xFF5D6D7E),
    );
    canvas.drawCircle(
      center,
      radius * 0.42,
      Paint()..color = AppColors.gold,
    );
    canvas.drawCircle(
      center - Offset(radius * 0.28, radius * 0.28),
      radius * 0.22,
      Paint()..color = Colors.white.withValues(alpha: 0.7),
    );
  }

  void _paintPlane(Canvas canvas, Size size, Offset position, double angle) {
    final scale = (size.height / 320).clamp(0.78, 1.05);
    final flying = active;
    final waiting = !active && !crashed;

    canvas.save();
    canvas.translate(position.dx, position.dy);
    canvas.rotate(angle);
    canvas.scale(scale);

    // Halo / ombre portée autour de l'appareil.
    canvas.drawOval(
      Rect.fromCenter(center: const Offset(-4, 8), width: 112, height: 46),
      Paint()
        ..color = (crashed ? AppColors.red : color).withValues(
          alpha: flying ? 0.20 : 0.10,
        )
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
    );

    // Stabilisateur horizontal arrière.
    final tailplane = Path()
      ..moveTo(-30, 0)
      ..cubicTo(-40, -1, -52, -4, -60, -5)
      ..cubicTo(-63, -4, -62, -1, -58, 0)
      ..cubicTo(-50, 2, -40, 4, -30, 4)
      ..close();
    canvas.drawPath(
      tailplane,
      Paint()
        ..shader = const LinearGradient(
          colors: [Color(0xFFE53935), Color(0xFF8E1B16)],
        ).createShader(const Rect.fromLTWH(-63, -6, 34, 12)),
    );

    // Dérive (queue) rouge avec liseré doré.
    final fin = Path()
      ..moveTo(-24, -6)
      ..cubicTo(-30, -16, -38, -29, -50, -35)
      ..cubicTo(-55, -35, -57, -30, -56, -25)
      ..cubicTo(-53, -16, -48, -8, -43, -2)
      ..close();
    canvas.drawPath(
      fin,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFFF6B5E), Color(0xFFC62828), Color(0xFF7F1010)],
        ).createShader(const Rect.fromLTWH(-58, -36, 36, 36)),
    );
    canvas.drawPath(
      Path()
        ..moveTo(-25, -7)
        ..cubicTo(-31, -17, -39, -29, -50, -34),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round
        ..color = AppColors.gold.withValues(alpha: 0.9),
    );

    // Train d'atterrissage visible tant que l'avion n'a pas décollé.
    if (waiting) {
      final strut = Paint()
        ..color = const Color(0xFF8D99AE)
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(const Offset(18, 6), const Offset(18, 20), strut);
      canvas.drawLine(const Offset(-10, 5), const Offset(-12, 15), strut);
      _paintWheel(canvas, const Offset(18, 22), 5.4);
      _paintWheel(canvas, const Offset(-12, 17), 4.2);
    }

    // Fuselage.
    final body = Path()
      ..moveTo(48, -1.5)
      ..cubicTo(47, -8, 39, -12, 28, -12)
      ..cubicTo(12, -12, -8, -11, -30, -8)
      ..lineTo(-43, -5)
      ..cubicTo(-47, -4, -48, -1, -47, 1)
      ..cubicTo(-45, 4, -40, 5, -32, 5)
      ..cubicTo(-10, 9, 12, 10, 28, 8)
      ..cubicTo(39, 7, 47, 4, 48, -1.5)
      ..close();
    const bodyRect = Rect.fromLTWH(-48, -12, 98, 24);
    canvas.drawPath(
      body,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFFFFEF8), Color(0xFFF1E9D6), Color(0xFFC9BEA6)],
          stops: [0.0, 0.55, 1.0],
        ).createShader(bodyRect),
    );

    // Livrée : nez rouge, bande dorée, hublots et lignes de tôle.
    canvas.save();
    canvas.clipPath(body);
    canvas.drawRect(
      const Rect.fromLTWH(38, -14, 14, 28),
      Paint()..color = const Color(0xFFD32F2F),
    );
    final stripe = Path()
      ..moveTo(38, 2.2)
      ..lineTo(-46, 3.4)
      ..lineTo(-46, 5.6)
      ..lineTo(38, 4.4)
      ..close();
    canvas.drawPath(stripe, Paint()..color = AppColors.goldDeep);
    canvas.drawRect(
      const Rect.fromLTWH(-48, 6.5, 98, 6),
      Paint()..color = Colors.black.withValues(alpha: 0.12),
    );
    for (final x in const [-16.0, -25.0, -34.0]) {
      final window = RRect.fromRectAndRadius(
        Rect.fromLTWH(x, -4.2, 5.6, 4.2),
        const Radius.circular(1.6),
      );
      canvas.drawRRect(window, Paint()..color = const Color(0xFF2C3E50));
      canvas.drawRRect(
        window.deflate(0.9),
        Paint()..color = const Color(0xFF9AD8F5),
      );
    }
    final panel = Paint()
      ..color = Colors.black.withValues(alpha: 0.08)
      ..strokeWidth = 0.8;
    for (final x in const [-4.0, -20.0, -38.0]) {
      canvas.drawLine(Offset(x, -11), Offset(x - 2, 9), panel);
    }
    canvas.restore();
    canvas.drawPath(
      body,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..color = const Color(0x552B1E12),
    );

    // Verrière du cockpit.
    final canopy = Path()
      ..moveTo(9, -10.5)
      ..cubicTo(12, -19, 22, -22, 31, -19)
      ..cubicTo(36, -17.5, 39, -14, 38, -11)
      ..cubicTo(30, -12.5, 19, -12, 9, -10.5)
      ..close();
    canvas.drawPath(
      canopy,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFBEE7FF), Color(0xFF3D7EA6), Color(0xFF17364F)],
        ).createShader(const Rect.fromLTWH(9, -22, 30, 12)),
    );
    canvas.drawPath(
      canopy,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = const Color(0xFF10202E),
    );
    canvas.drawPath(
      Path()
        ..moveTo(14, -16.5)
        ..cubicTo(17, -19.5, 22, -20.5, 26, -20),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..strokeCap = StrokeCap.round
        ..color = Colors.white.withValues(alpha: 0.55),
    );
    canvas.drawLine(
      const Offset(24, -21),
      const Offset(24, -12),
      Paint()
        ..color = const Color(0xFF17364F)
        ..strokeWidth = 1.1,
    );

    // Aile principale, dorée avec bout rouge.
    final wing = Path()
      ..moveTo(20, 1)
      ..cubicTo(12, 6, -8, 14, -28, 19)
      ..cubicTo(-36, 20.5, -39, 17, -34, 13.5)
      ..cubicTo(-18, 8, 0, 1, 8, -4)
      ..close();
    final wingRect = const Rect.fromLTWH(-39, -4, 60, 24);
    canvas.drawPath(
      wing,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFF7DE9A), Color(0xFFE9C46A), Color(0xFFB47F22)],
        ).createShader(wingRect),
    );
    canvas.save();
    canvas.clipPath(wing);
    final wingTip = Path()
      ..moveTo(-24, 14)
      ..lineTo(-42, 14)
      ..lineTo(-42, 24)
      ..lineTo(-24, 22)
      ..close();
    canvas.drawPath(wingTip, Paint()..color = const Color(0xFFD32F2F));
    canvas.drawPath(
      Path()
        ..moveTo(18, 2)
        ..lineTo(-16, 14),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = Colors.white.withValues(alpha: 0.4),
    );
    canvas.restore();
    canvas.drawPath(
      wing,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..color = const Color(0x662B1E12),
    );
    canvas.drawLine(
      const Offset(10, -1),
      const Offset(-6, 10),
      Paint()
        ..color = const Color(0xFF5D4037)
        ..strokeWidth = 1.8,
    );

    // Hélice : lente à l'arrêt, floue en vol.
    const hub = Offset(52, 0);
    final spinning = flying;
    final bladeAngle = spinning
        ? (animationMs / 1000 * 46) % (2 * math.pi)
        : (animationMs / 1000 * 2.6) % (2 * math.pi);
    if (spinning) {
      canvas.drawOval(
        Rect.fromCenter(center: hub, width: 9, height: 50),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.10)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2),
      );
      canvas.drawOval(
        Rect.fromCenter(center: hub, width: 3.5, height: 48),
        Paint()..color = Colors.white.withValues(alpha: 0.16),
      );
    }
    canvas.save();
    canvas.translate(hub.dx, hub.dy);
    canvas.rotate(bladeAngle);
    final bladePaint = Paint()
      ..color = const Color(0xFF2B2B2B).withValues(alpha: spinning ? 0.42 : 0.9);
    for (var i = 0; i < 2; i++) {
      canvas.save();
      canvas.rotate(i * math.pi);
      final blade = Path()
        ..moveTo(-1.6, 2.2)
        ..cubicTo(-3.2, 9, -2.8, 18, -1.4, 23.5)
        ..cubicTo(-0.6, 26, 1.2, 26, 1.8, 23.5)
        ..cubicTo(2.8, 17, 2.6, 9, 1.8, 2.2)
        ..close();
      canvas.drawPath(blade, bladePaint);
      canvas.drawPath(
        blade,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.8
          ..color = AppColors.gold.withValues(alpha: spinning ? 0.35 : 0.8),
      );
      canvas.restore();
    }
    if (spinning) {
      for (var k = 1; k <= 2; k++) {
        canvas.save();
        canvas.rotate(k * math.pi / 3);
        canvas.drawOval(
          Rect.fromCenter(center: Offset.zero, width: 2.6, height: 46),
          Paint()..color = Colors.white.withValues(alpha: 0.10),
        );
        canvas.restore();
      }
    }
    canvas.restore();

    // Cône d'hélice et moyeu.
    final spinner = Path()
      ..moveTo(47, -4)
      ..quadraticBezierTo(56, -3, 59, 0)
      ..quadraticBezierTo(56, 3, 47, 4)
      ..close();
    canvas.drawPath(
      spinner,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFFF8A80), Color(0xFFD32F2F), Color(0xFF7F1010)],
        ).createShader(const Rect.fromLTWH(47, -4, 12, 8)),
    );
    canvas.drawPath(
      spinner,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9
        ..color = const Color(0x662B1E12),
    );
    canvas.drawCircle(hub, 2.4, Paint()..color = const Color(0xFF3E2723));
    canvas.drawCircle(
      hub + const Offset(-0.6, -0.6),
      0.9,
      Paint()..color = Colors.white.withValues(alpha: 0.8),
    );

    // Feu de navigation clignotant sur le bout d'aile.
    final blink = 0.55 + 0.45 * math.sin(animationMs / 1000 * 5);
    canvas.drawCircle(
      const Offset(-34, 14),
      4.2,
      Paint()
        ..color = AppColors.red.withValues(alpha: 0.35 * blink)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );
    canvas.drawCircle(
      const Offset(-34, 14),
      1.7,
      Paint()..color = AppColors.red.withValues(alpha: 0.2 + 0.8 * blink),
    );

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant AviatorFlightPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.crashed != crashed ||
        oldDelegate.color != color ||
        oldDelegate.active != active ||
        oldDelegate.animationMs != animationMs;
  }
}
