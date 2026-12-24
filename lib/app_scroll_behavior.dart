import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// Défilement utilisable à la souris sur PC : en plus de la molette, un clic
/// glissé fait défiler les listes et les plateaux, comme au doigt.
class WinnerLifeScrollBehavior extends MaterialScrollBehavior {
  const WinnerLifeScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const {
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
    PointerDeviceKind.trackpad,
  };
}
