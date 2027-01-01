import 'dart:math' as math;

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
      'mines' => const _MinesCoverPainter(),
      'plinko' => const _PlinkoCoverPainter(),
      'wheel' => const _WheelCoverPainter(),
      'penalty' => const _PenaltyCoverPainter(),
      'virtual' => const _VirtualCoverPainter(),
      'loto' => const _LotoCoverPainter(),
      'jackpot' => const _JackpotCoverPainter(),
      'challenges' => const _ChallengesCoverPainter(),
      'pronostics' => const _PronosticsCoverPainter(),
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

/// Grille de Mines : cases cachées, diamants révélés et une mine explosive.
class _MinesCoverPainter extends CustomPainter {
  const _MinesCoverPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF160C1E), Color(0xFF2A1026), Color(0xFF0B0F1C)],
        ).createShader(rect),
    );
    final glowCenter = Offset(w * 0.82, h * 0.14);
    canvas.drawCircle(
      glowCenter,
      h * 0.38,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0x44FF6B81), Color(0x00FF6B81)],
        ).createShader(Rect.fromCircle(center: glowCenter, radius: h * 0.38)),
    );

    final side = math.min(w, h) * 0.74;
    final tile = side / 5;
    final gap = tile * 0.13;
    final left = (w - side) / 2;
    final top = (h - side) / 2 + h * 0.015;
    const revealed = {6, 12, 18, 23};
    const mineIndex = 17;

    for (var index = 0; index < 25; index += 1) {
      final row = index ~/ 5;
      final col = index % 5;
      final tileRect = Rect.fromLTWH(
        left + col * tile + gap / 2,
        top + row * tile + gap / 2,
        tile - gap,
        tile - gap,
      );
      final rrect = RRect.fromRectAndRadius(
        tileRect,
        Radius.circular(tile * 0.16),
      );
      if (index == mineIndex) {
        canvas.drawRRect(rrect, Paint()..color = const Color(0xFF5A1622));
        canvas.drawRRect(
          rrect,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.4
            ..color = const Color(0xFFFF6B81),
        );
        final center = tileRect.center;
        final radius = tile * 0.2;
        final spike = Paint()
          ..color = const Color(0xFFFFC857)
          ..strokeWidth = 1.8
          ..strokeCap = StrokeCap.round;
        for (var k = 0; k < 8; k += 1) {
          final angle = k * math.pi / 4;
          final direction = Offset(math.cos(angle), math.sin(angle));
          canvas.drawLine(
            center + direction * radius * 0.8,
            center + direction * radius * 1.45,
            spike,
          );
        }
        canvas.drawCircle(center, radius, Paint()..color = const Color(0xFF2B1A24));
        canvas.drawCircle(
          center - Offset(radius * 0.3, radius * 0.3),
          radius * 0.26,
          Paint()..color = Colors.white.withValues(alpha: 0.65),
        );
      } else if (revealed.contains(index)) {
        canvas.drawRRect(rrect, Paint()..color = const Color(0xFF143D3A));
        canvas.drawRRect(
          rrect,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2
            ..color = const Color(0xFF4DD0C1),
        );
        final center = tileRect.center;
        final radius = tile * 0.22;
        final diamond = Path()
          ..moveTo(center.dx, center.dy - radius)
          ..lineTo(center.dx + radius * 0.82, center.dy)
          ..lineTo(center.dx, center.dy + radius)
          ..lineTo(center.dx - radius * 0.82, center.dy)
          ..close();
        canvas.drawPath(diamond, Paint()..color = const Color(0xFF6EF3E2));
        final shine = Path()
          ..moveTo(center.dx, center.dy - radius)
          ..lineTo(center.dx + radius * 0.82, center.dy)
          ..lineTo(center.dx, center.dy - radius * 0.1)
          ..close();
        canvas.drawPath(shine, Paint()..color = Colors.white.withValues(alpha: 0.5));
      } else {
        canvas.drawRRect(rrect, Paint()..color = const Color(0xFF221830));
        canvas.drawRRect(
          rrect,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1
            ..color = const Color(0x40FFFFFF),
        );
        canvas.drawCircle(
          tileRect.center,
          tile * 0.065,
          Paint()..color = const Color(0x66FF9AA8),
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _MinesCoverPainter oldDelegate) => false;
}

/// Planche de Plinko : pyramide de picots, bille lumineuse et cases multicolores.
class _PlinkoCoverPainter extends CustomPainter {
  const _PlinkoCoverPainter();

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
          colors: [Color(0xFF06202A), Color(0xFF0B3B46), Color(0xFF081421)],
        ).createShader(rect),
    );
    final halo = Offset(w * 0.5, h * 0.1);
    canvas.drawCircle(
      halo,
      h * 0.55,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0x4466F0FF), Color(0x0066F0FF)],
        ).createShader(Rect.fromCircle(center: halo, radius: h * 0.55)),
    );

    final stepX = w * 0.095;
    final pegPaint = Paint()..color = const Color(0xFFB7F5FF);
    final pegGlow = Paint()..color = const Color(0x3366F0FF);
    for (var row = 0; row < 6; row += 1) {
      final y = h * 0.17 + row * h * 0.102;
      for (var j = 0; j <= row; j += 1) {
        final x = w * 0.5 + (j - row / 2) * stepX;
        canvas.drawCircle(Offset(x, y), 5.5, pegGlow);
        canvas.drawCircle(Offset(x, y), 2.4, pegPaint);
      }
    }

    // Cases de score en bas.
    const bucketColors = [
      Color(0xFFE85D75),
      Color(0xFFB388FF),
      Color(0xFF4DD0E1),
      Color(0xFFFFD166),
      Color(0xFF4DD0E1),
      Color(0xFFB388FF),
      Color(0xFFE85D75),
    ];
    final bucketWidth = w * 0.105;
    final bucketTop = h * 0.82;
    final bucketHeight = h * 0.105;
    final totalWidth = bucketColors.length * bucketWidth + (bucketColors.length - 1) * 3;
    var bucketLeft = (w - totalWidth) / 2;
    for (final color in bucketColors) {
      final r = RRect.fromRectAndRadius(
        Rect.fromLTWH(bucketLeft, bucketTop, bucketWidth, bucketHeight),
        const Radius.circular(4),
      );
      canvas.drawRRect(r, Paint()..color = color.withValues(alpha: 0.9));
      canvas.drawRRect(
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = Colors.white.withValues(alpha: 0.35),
      );
      bucketLeft += bucketWidth + 3;
    }

    // Bille et traînée.
    final ball = Offset(w * 0.5 + stepX * 1.1, h * 0.5);
    final trail = Path()
      ..moveTo(w * 0.5 + stepX * 0.2, h * 0.32)
      ..quadraticBezierTo(w * 0.5 + stepX * 0.2, h * 0.44, ball.dx, ball.dy);
    canvas.drawPath(
      trail,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..color = const Color(0x88FFD166),
    );
    canvas.drawCircle(ball, 13, Paint()..color = const Color(0x33FFD166));
    canvas.drawCircle(ball, 7, Paint()..color = const Color(0xFFFFE29A));
    canvas.drawCircle(
      ball - const Offset(2, 2),
      2.4,
      Paint()..color = Colors.white.withValues(alpha: 0.9),
    );
  }

  @override
  bool shouldRepaint(covariant _PlinkoCoverPainter oldDelegate) => false;
}

/// Roue de la fortune : 24 segments colorés, moyeu doré et pointeur.
class _WheelCoverPainter extends CustomPainter {
  const _WheelCoverPainter();

  static const List<Color> _palette = [
    Color(0xFF3A2B55),
    Color(0xFF1F8A8A),
    Color(0xFF3A2B55),
    Color(0xFF3D6FD6),
    Color(0xFF3A2B55),
    Color(0xFF8E4FD8),
    Color(0xFF3A2B55),
    Color(0xFF1F8A8A),
    Color(0xFF3A2B55),
    Color(0xFFFFC857),
    Color(0xFF3A2B55),
    Color(0xFF1F8A8A),
    Color(0xFF3A2B55),
    Color(0xFF3D6FD6),
    Color(0xFF1F8A8A),
    Color(0xFFE8792E),
    Color(0xFF3A2B55),
    Color(0xFF1F8A8A),
    Color(0xFF3A2B55),
    Color(0xFF8E4FD8),
    Color(0xFF3A2B55),
    Color(0xFF3D6FD6),
    Color(0xFF3A2B55),
    Color(0xFF1F8A8A),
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
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF170B2E), Color(0xFF2B1450), Color(0xFF0E0819)],
        ).createShader(rect),
    );
    final center = Offset(w * 0.5, h * 0.54);
    final radius = math.min(w, h) * 0.37;
    final glowRadius = radius * 1.5;
    canvas.drawCircle(
      center,
      glowRadius,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0x55FFB74D), Color(0x00FFB74D)],
        ).createShader(Rect.fromCircle(center: center, radius: glowRadius)),
    );

    final wheelRect = Rect.fromCircle(center: center, radius: radius);
    const sector = 2 * math.pi / 24;
    final start = -math.pi / 2;
    for (var index = 0; index < 24; index += 1) {
      canvas.drawArc(
        wheelRect,
        start + index * sector,
        sector + 0.01,
        true,
        Paint()..color = _palette[index],
      );
    }
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4
        ..color = const Color(0xFFFFD166),
    );
    canvas.drawCircle(
      center,
      radius * 0.64,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = Colors.white.withValues(alpha: 0.25),
    );

    // Moyeu central.
    canvas.drawCircle(center, radius * 0.24, Paint()..color = const Color(0xFF1B102E));
    canvas.drawCircle(
      center,
      radius * 0.24,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = const Color(0xFFFFD166),
    );
    canvas.drawCircle(center, radius * 0.09, Paint()..color = const Color(0xFFFFD166));

    // Pointeur en haut de la roue.
    final pointer = Path()
      ..moveTo(w * 0.5, center.dy - radius - 4)
      ..lineTo(w * 0.5 - 7, center.dy - radius - 19)
      ..lineTo(w * 0.5 + 7, center.dy - radius - 19)
      ..close();
    canvas.drawPath(pointer, Paint()..color = const Color(0xFFFFE29A));
  }

  @override
  bool shouldRepaint(covariant _WheelCoverPainter oldDelegate) => false;
}

/// Penalty Kick : but, filet, gardien et ballon sous les projecteurs.
class _PenaltyCoverPainter extends CustomPainter {
  const _PenaltyCoverPainter();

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
          colors: [Color(0xFF082018), Color(0xFF115232), Color(0xFF071A12)],
        ).createShader(rect),
    );
    final light = Offset(w * 0.5, h * 0.05);
    canvas.drawCircle(
      light,
      h * 0.8,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0x3359F2A5), Color(0x0059F2A5)],
        ).createShader(Rect.fromCircle(center: light, radius: h * 0.8)),
    );

    // But et filet.
    final goal = Rect.fromLTRB(w * 0.14, h * 0.2, w * 0.86, h * 0.68);
    final netPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.2)
      ..strokeWidth = 1;
    for (var i = 1; i < 10; i += 1) {
      final x = goal.left + goal.width * i / 10;
      canvas.drawLine(Offset(x, goal.top), Offset(x, goal.bottom), netPaint);
    }
    for (var i = 1; i < 6; i += 1) {
      final y = goal.top + goal.height * i / 6;
      canvas.drawLine(Offset(goal.left, y), Offset(goal.right, y), netPaint);
    }
    final postPaint = Paint()
      ..color = Colors.white
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(goal.topLeft, goal.topRight, postPaint);
    canvas.drawLine(goal.topLeft, goal.bottomLeft, postPaint);
    canvas.drawLine(goal.topRight, goal.bottomRight, postPaint);

    // Ligne de but et point de penalty.
    canvas.drawLine(
      Offset(0, goal.bottom),
      Offset(w, goal.bottom),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.55)
        ..strokeWidth = 2,
    );
    canvas.drawCircle(
      Offset(w * 0.5, h * 0.88),
      h * 0.018,
      Paint()..color = Colors.white.withValues(alpha: 0.85),
    );

    // Gardien (maillot jaune) au centre du but.
    final keeper = Offset(w * 0.5, goal.center.dy + goal.height * 0.06);
    final kit = Paint()..color = const Color(0xFFFFD166);
    final skin = Paint()..color = const Color(0xFF8D5524);
    final arm = Paint()
      ..color = const Color(0xFFFFD166)
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(keeper + Offset(-7, -2), keeper + Offset(-20, -17), arm);
    canvas.drawLine(keeper + Offset(7, -2), keeper + Offset(20, -17), arm);
    canvas.drawCircle(keeper + Offset(-21, -18), 4, Paint()..color = Colors.white);
    canvas.drawCircle(keeper + Offset(21, -18), 4, Paint()..color = Colors.white);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: keeper + const Offset(0, 6), width: 17, height: 24),
        const Radius.circular(6),
      ),
      kit,
    );
    canvas.drawCircle(keeper + const Offset(0, -13), 6, skin);

    // Ballon et trajectoire.
    final ball = Offset(w * 0.28, h * 0.82);
    final flight = Path()
      ..moveTo(ball.dx + 8, ball.dy - 8)
      ..quadraticBezierTo(w * 0.46, h * 0.62, w * 0.56, h * 0.48);
    canvas.drawPath(
      flight,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round
        ..color = Colors.white.withValues(alpha: 0.55),
    );
    canvas.drawCircle(ball, 10, Paint()..color = Colors.white);
    canvas.drawCircle(ball, 10, Paint()..style = PaintingStyle.stroke..strokeWidth = 1.4..color = const Color(0x33000000));
    canvas.drawCircle(ball, 3.4, Paint()..color = const Color(0xFF1B1B1B));
  }

  @override
  bool shouldRepaint(covariant _PenaltyCoverPainter oldDelegate) => false;
}

/// Ligue virtuelle : terrain vu de haut, rond central et tableau lumineux.
class _VirtualCoverPainter extends CustomPainter {
  const _VirtualCoverPainter();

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
          colors: [Color(0xFF07212B), Color(0xFF0E5E68), Color(0xFF05161E)],
        ).createShader(rect),
    );
    // Projecteurs latéraux.
    for (final x in [0.12, 0.88]) {
      final glow = Offset(w * x, h * 0.08);
      canvas.drawCircle(
        glow,
        h * 0.55,
        Paint()
          ..shader = RadialGradient(
            colors: [
              const Color(0xFF4DE8E0).withValues(alpha: 0.26),
              const Color(0x004DE8E0),
            ],
          ).createShader(Rect.fromCircle(center: glow, radius: h * 0.55)),
      );
    }
    // Bandes alternées du gazon.
    final pitch = Rect.fromLTRB(w * 0.10, h * 0.18, w * 0.90, h * 0.86);
    for (var i = 0; i < 6; i += 1) {
      final band = Rect.fromLTWH(
        pitch.left + pitch.width * i / 6,
        pitch.top,
        pitch.width / 6,
        pitch.height,
      );
      canvas.drawRect(
        band,
        Paint()
          ..color = i.isEven
              ? const Color(0xFF1B8A7A).withValues(alpha: 0.75)
              : const Color(0xFF14695E).withValues(alpha: 0.75),
      );
    }
    final line = Paint()
      ..color = Colors.white.withValues(alpha: 0.62)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;
    canvas.drawRect(pitch, line);
    canvas.drawLine(
      Offset(pitch.center.dx, pitch.top),
      Offset(pitch.center.dx, pitch.bottom),
      line,
    );
    canvas.drawCircle(pitch.center, pitch.height * 0.16, line);
    canvas.drawCircle(
      pitch.center,
      2.6,
      Paint()..color = Colors.white.withValues(alpha: 0.8),
    );
    // Surfaces de réparation.
    final boxW = pitch.width * 0.14;
    final boxH = pitch.height * 0.44;
    canvas.drawRect(
      Rect.fromLTWH(
        pitch.left,
        pitch.center.dy - boxH / 2,
        boxW,
        boxH,
      ),
      line,
    );
    canvas.drawRect(
      Rect.fromLTWH(
        pitch.right - boxW,
        pitch.center.dy - boxH / 2,
        boxW,
        boxH,
      ),
      line,
    );
    // Tableau de score suspendu.
    final board = RRect.fromRectAndRadius(
      Rect.fromCenter(center: Offset(w * 0.5, h * 0.10), width: w * 0.34, height: h * 0.11),
      const Radius.circular(6),
    );
    canvas.drawRRect(board, Paint()..color = const Color(0xFF0A0F14));
    canvas.drawRRect(
      board,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = const Color(0xFF4DE8E0).withValues(alpha: 0.8),
    );
    final dot = Paint()..color = const Color(0xFF4DE8E0);
    for (var i = 0; i < 4; i += 1) {
      canvas.drawRect(
        Rect.fromLTWH(
          w * 0.5 - w * 0.13 + i * w * 0.07,
          h * 0.10 - h * 0.018,
          w * 0.045,
          h * 0.036,
        ),
        dot,
      );
    }
    // Ballon lumineux sur le rond central.
    final ball = pitch.center + Offset(pitch.width * 0.10, -pitch.height * 0.06);
    canvas.drawCircle(
      ball,
      16,
      Paint()..color = const Color(0xFF7CF5EC).withValues(alpha: 0.22),
    );
    canvas.drawCircle(ball, 7, Paint()..color = Colors.white);
    canvas.drawCircle(
      ball,
      7,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = const Color(0xFF0E5E68),
    );
  }

  @override
  bool shouldRepaint(covariant _VirtualCoverPainter oldDelegate) => false;
}

/// Loto / Tombola : boules numérotées et ticket à gratter.
class _LotoCoverPainter extends CustomPainter {
  const _LotoCoverPainter();

  static const List<(String, Color)> _balls = [
    ('7', Color(0xFFFFD166)),
    ('12', Color(0xFF4ADEA0)),
    ('23', Color(0xFFFF8A65)),
    ('31', Color(0xFF8C6BFF)),
    ('36', Color(0xFF4FC3F7)),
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
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF2A1622), Color(0xFF6B2E3E), Color(0xFF1A0D16)],
        ).createShader(rect),
    );
    // Halo doré.
    final halo = Offset(w * 0.5, h * 0.36);
    canvas.drawCircle(
      halo,
      h * 0.5,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0x33FFD166), Color(0x00FFD166)],
        ).createShader(Rect.fromCircle(center: halo, radius: h * 0.5)),
    );
    // Ticket en bas.
    final ticket = RRect.fromRectAndRadius(
      Rect.fromLTRB(w * 0.10, h * 0.64, w * 0.90, h * 0.90),
      const Radius.circular(10),
    );
    canvas.drawRRect(ticket, Paint()..color = const Color(0xFFF6EBD3));
    canvas.drawRRect(
      ticket,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = const Color(0xFFC9972E),
    );
    final notch = Paint()..color = const Color(0xFF3B1B29);
    for (var i = 0; i < 7; i += 1) {
      canvas.drawCircle(
        Offset(w * 0.5, ticket.top + ticket.height * (i + 0.5) / 7),
        ticket.height * 0.055,
        notch,
      );
    }
    final ink = Paint()..color = const Color(0xFF6B2E3E);
    for (var i = 0; i < 5; i += 1) {
      final x = ticket.left + ticket.width * (0.12 + i * 0.16);
      final y = ticket.center.dy;
      canvas.drawCircle(Offset(x, y), ticket.height * 0.15, ink);
      canvas.drawLine(
        Offset(x - 5, y),
        Offset(x + 5, y),
        Paint()
          ..color = const Color(0xFFF6EBD3)
          ..strokeWidth = 2.2
          ..strokeCap = StrokeCap.round,
      );
    }
    // Boules alignées au-dessus.
    for (var i = 0; i < _balls.length; i += 1) {
      final (label, color) = _balls[i];
      final cx = w * (0.16 + i * 0.17);
      final cy = h * (i.isEven ? 0.36 : 0.26);
      final r = h * 0.115;
      final center = Offset(cx, cy);
      canvas.drawCircle(center, r, Paint()..color = color);
      canvas.drawCircle(
        center,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..color = Colors.white.withValues(alpha: 0.55),
      );
      canvas.drawCircle(
        center + Offset(-r * 0.32, -r * 0.34),
        r * 0.24,
        Paint()..color = Colors.white.withValues(alpha: 0.45),
      );
      final painter = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(
            color: const Color(0xFF1C1020).withValues(alpha: 0.85),
            fontSize: r * 0.95,
            fontWeight: FontWeight.w900,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      painter.paint(canvas, center - Offset(painter.width / 2, painter.height / 2));
    }
  }

  @override
  bool shouldRepaint(covariant _LotoCoverPainter oldDelegate) => false;
}

/// Jackpot progressif : couronne et pièces sous une pluie d'étincelles.
class _JackpotCoverPainter extends CustomPainter {
  const _JackpotCoverPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF2E2008), Color(0xFF7A5412), Color(0xFF1A1206)],
        ).createShader(rect),
    );
    final center = Offset(w * 0.5, h * 0.48);
    // Rayons tournants.
    final ray = Paint()
      ..color = const Color(0xFFFFD166).withValues(alpha: 0.10)
      ..strokeWidth = w * 0.045
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 12; i += 1) {
      final angle = i * math.pi / 6;
      final inner = Offset(
        center.dx + math.cos(angle) * h * 0.30,
        center.dy + math.sin(angle) * h * 0.30,
      );
      final outer = Offset(
        center.dx + math.cos(angle) * h * 0.62,
        center.dy + math.sin(angle) * h * 0.62,
      );
      canvas.drawLine(inner, outer, ray);
    }
    // Halo central.
    canvas.drawCircle(
      center,
      h * 0.42,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0x66FFD166), Color(0x00FFD166)],
        ).createShader(Rect.fromCircle(center: center, radius: h * 0.42)),
    );
    // Couronne.
    final crown = Path()
      ..moveTo(w * 0.30, h * 0.40)
      ..lineTo(w * 0.26, h * 0.22)
      ..lineTo(w * 0.39, h * 0.32)
      ..lineTo(w * 0.50, h * 0.16)
      ..lineTo(w * 0.61, h * 0.32)
      ..lineTo(w * 0.74, h * 0.22)
      ..lineTo(w * 0.70, h * 0.40)
      ..close();
    canvas.drawPath(
      crown,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFFFF1B8), Color(0xFFE9C46A), Color(0xFFC9972E)],
        ).createShader(Rect.fromLTRB(w * 0.26, h * 0.16, w * 0.74, h * 0.40)),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTRB(w * 0.29, h * 0.41, w * 0.71, h * 0.48),
        const Radius.circular(5),
      ),
      Paint()..color = const Color(0xFFE9C46A),
    );
    for (final x in [0.30, 0.50, 0.70]) {
      canvas.drawCircle(
        Offset(w * x, h * (x == 0.50 ? 0.16 : 0.22)),
        h * 0.028,
        Paint()..color = const Color(0xFFFFF6D8),
      );
    }
    // Pièces.
    for (final (x, y, r) in const [
      (0.18, 0.70, 0.075),
      (0.34, 0.80, 0.09),
      (0.54, 0.78, 0.08),
      (0.74, 0.82, 0.07),
      (0.86, 0.66, 0.085),
    ]) {
      final coin = Offset(w * x, h * y);
      canvas.drawCircle(coin, h * r, Paint()..color = const Color(0xFFE9C46A));
      canvas.drawCircle(
        coin,
        h * r * 0.72,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4
          ..color = const Color(0xFF8A6418),
      );
    }
    // Étincelles.
    final spark = Paint()..color = const Color(0xFFFFF3C4);
    for (final (x, y, s) in const [
      (0.16, 0.22, 3.0),
      (0.84, 0.26, 2.6),
      (0.12, 0.46, 2.2),
      (0.90, 0.44, 2.4),
      (0.64, 0.12, 2.2),
    ]) {
      final p = Offset(w * x, h * y);
      canvas.drawCircle(p, s, spark);
    }
  }

  @override
  bool shouldRepaint(covariant _JackpotCoverPainter oldDelegate) => false;
}

/// Défis 1v1 : deux joueurs, un échiquier et un trophée en or.
class _ChallengesCoverPainter extends CustomPainter {
  const _ChallengesCoverPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF0D1B33), Color(0xFF1E2A45), Color(0xFF0A0711)],
        ).createShader(rect),
    );
    // Halo central.
    canvas.drawCircle(
      Offset(w * 0.5, h * 0.44),
      h * 0.42,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0x4464B5F6), Color(0x0064B5F6)],
        ).createShader(
          Rect.fromCircle(center: Offset(w * 0.5, h * 0.44), radius: h * 0.42),
        ),
    );
    // Deux joueurs : bleu (créateur) et or (adversaire).
    for (final (x, color) in [
      (0.25, const Color(0xFF64B5F6)),
      (0.75, const Color(0xFFE9C46A)),
    ]) {
      canvas.drawCircle(
        Offset(w * x, h * 0.27),
        h * 0.09,
        Paint()..color = color.withValues(alpha: 0.22),
      );
      canvas.drawCircle(
        Offset(w * x, h * 0.27),
        h * 0.055,
        Paint()..color = color,
      );
    }
    // Trophée central.
    final cup = Path()
      ..moveTo(w * 0.43, h * 0.15)
      ..lineTo(w * 0.57, h * 0.15)
      ..quadraticBezierTo(w * 0.565, h * 0.25, w * 0.50, h * 0.27)
      ..quadraticBezierTo(w * 0.435, h * 0.25, w * 0.43, h * 0.15)
      ..close();
    canvas.drawPath(
      cup,
      Paint()..color = const Color(0xFFE9C46A),
    );
    canvas.drawRect(
      Rect.fromCenter(center: Offset(w * 0.5, h * 0.30), width: w * 0.035, height: h * 0.06),
      Paint()..color = const Color(0xFFC9972E),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset(w * 0.5, h * 0.345), width: w * 0.14, height: h * 0.028),
        const Radius.circular(4),
      ),
      Paint()..color = const Color(0xFFE9C46A),
    );
    // Échiquier stylisé en bas.
    final boardSize = w * 0.44;
    final left = (w - boardSize) / 2;
    final top = h * 0.52;
    final cell = boardSize / 4;
    for (var row = 0; row < 4; row += 1) {
      for (var col = 0; col < 4; col += 1) {
        final light = (row + col).isEven;
        canvas.drawRect(
          Rect.fromLTWH(left + col * cell, top + row * cell, cell, cell),
          Paint()
            ..color = light
                ? const Color(0xFF9C85FF).withValues(alpha: 0.55)
                : const Color(0xFF120D1B).withValues(alpha: 0.75),
        );
      }
    }
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(left, top, boardSize, boardSize),
        const Radius.circular(6),
      ),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = const Color(0xFFE9C46A).withValues(alpha: 0.55),
    );
  }

  @override
  bool shouldRepaint(covariant _ChallengesCoverPainter oldDelegate) => false;
}

/// Concours de pronostics : terrain de football et grille 1/X/2.
class _PronosticsCoverPainter extends CustomPainter {
  const _PronosticsCoverPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF3B1F33), Color(0xFF7A2F4A), Color(0xFF120D1B)],
        ).createShader(rect),
    );
    // Lignes du terrain.
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = Colors.white.withValues(alpha: 0.18);
    final pitch = Rect.fromLTWH(w * 0.10, h * 0.12, w * 0.80, h * 0.52);
    canvas.drawRRect(
      RRect.fromRectAndRadius(pitch, const Radius.circular(10)),
      line,
    );
    canvas.drawLine(
      Offset(w * 0.5, pitch.top),
      Offset(w * 0.5, pitch.bottom),
      line,
    );
    canvas.drawCircle(Offset(w * 0.5, pitch.center.dy), h * 0.10, line);
    canvas.drawRect(
      Rect.fromCenter(
        center: Offset(pitch.left, pitch.center.dy),
        width: w * 0.10,
        height: h * 0.18,
      ),
      line,
    );
    canvas.drawRect(
      Rect.fromCenter(
        center: Offset(pitch.right, pitch.center.dy),
        width: w * 0.10,
        height: h * 0.18,
      ),
      line,
    );
    // Ballon.
    final ballCenter = Offset(w * 0.5, pitch.center.dy);
    canvas.drawCircle(
      ballCenter,
      h * 0.055,
      Paint()..color = const Color(0xFFF9F4E8),
    );
    canvas.drawCircle(
      ballCenter,
      h * 0.024,
      Paint()..color = const Color(0xFF171120),
    );
    // Trois cases 1/X/2 : la case du milieu est validée.
    final chipWidth = w * 0.22;
    final chipHeight = h * 0.14;
    final top = h * 0.74;
    final colors = [
      const Color(0xFFF06292),
      const Color(0xFF4ADEA0),
      const Color(0xFFF06292),
    ];
    for (var i = 0; i < 3; i += 1) {
      final left = w * 0.10 + i * (chipWidth + w * 0.06);
      final chip = RRect.fromRectAndRadius(
        Rect.fromLTWH(left, top, chipWidth, chipHeight),
        const Radius.circular(12),
      );
      canvas.drawRRect(
        chip,
        Paint()
          ..color = colors[i].withValues(alpha: i == 1 ? 0.32 : 0.16),
      );
      canvas.drawRRect(
        chip,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = colors[i].withValues(alpha: i == 1 ? 0.95 : 0.55),
      );
      final center = Offset(left + chipWidth / 2, top + chipHeight / 2);
      if (i == 1) {
        final check = Path()
          ..moveTo(center.dx - w * 0.045, center.dy)
          ..lineTo(center.dx - w * 0.012, center.dy + h * 0.035)
          ..lineTo(center.dx + w * 0.05, center.dy - h * 0.035);
        canvas.drawPath(
          check,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.6
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round
            ..color = const Color(0xFF4ADEA0),
        );
      } else {
        canvas.drawCircle(
          center,
          h * 0.028,
          Paint()..color = colors[i].withValues(alpha: 0.75),
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _PronosticsCoverPainter oldDelegate) => false;
}
