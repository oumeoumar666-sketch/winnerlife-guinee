import 'package:flutter_test/flutter_test.dart';
import 'package:winnerlife/game/game_clock.dart';

void main() {
  group('Chronomètre', () {
    test('le temps est remis à plein au début de chaque coup', () {
      final clock = GameClock(perMove: const Duration(seconds: 30));
      expect(clock.remaining, const Duration(seconds: 30));
      expect(clock.isExpired, isFalse);

      clock.startTurn();
      clock.advance(const Duration(seconds: 10));
      expect(clock.remaining, const Duration(seconds: 20));

      clock.startTurn();
      expect(
        clock.remaining,
        const Duration(seconds: 30),
        reason: 'pas de report du temps d\'un coup sur l\'autre',
      );
    });

    test('le temps s\'écoule jusqu\'à zéro et signale l\'expiration', () {
      final clock = GameClock(perMove: const Duration(seconds: 5))..startTurn();

      expect(clock.advance(const Duration(seconds: 3)), isFalse);
      expect(clock.isExpired, isFalse);

      expect(clock.advance(const Duration(seconds: 2)), isTrue);
      expect(clock.isExpired, isTrue);
      expect(clock.remaining, Duration.zero);
      expect(clock.label, '0:00');
    });

    test('le temps négatif est ramené à zéro, jamais en dessous', () {
      final clock = GameClock(perMove: const Duration(seconds: 1))..startTurn();
      clock.advance(const Duration(seconds: 10));
      expect(clock.remaining, Duration.zero);
      expect(clock.fraction, 0.0);
    });

    test('une horloge arrêtée ne s\'écoule plus', () {
      final clock = GameClock(perMove: const Duration(seconds: 5))..startTurn();
      clock.stop();
      clock.advance(const Duration(seconds: 4));
      expect(clock.remaining, const Duration(seconds: 5));
    });

    test('la part restante va de 1 à 0', () {
      final clock = GameClock(perMove: const Duration(seconds: 10))
        ..startTurn();
      expect(clock.fraction, 1.0);
      clock.advance(const Duration(seconds: 5));
      expect(clock.fraction, closeTo(0.5, 0.001));
    });

    test('affichage mm:ss', () {
      expect(GameClock.format(const Duration(seconds: 95)), '1:35');
      expect(GameClock.format(const Duration(seconds: 60)), '1:00');
      expect(GameClock.format(const Duration(seconds: 7)), '0:07');
      expect(GameClock.format(Duration.zero), '0:00');
      expect(GameClock.format(const Duration(seconds: -3)), '0:00');
    });

    test('alerte sous les dix dernières secondes', () {
      final clock = GameClock(perMove: const Duration(seconds: 60))
        ..startTurn();
      expect(clock.isLowTime, isFalse);
      clock.advance(const Duration(seconds: 51));
      expect(clock.isLowTime, isTrue);
      clock.advance(const Duration(seconds: 10));
      expect(clock.isLowTime, isFalse, reason: 'expiré n\'est plus « alerte »');
    });

    test('le serveur peut imposer un temps restant', () {
      final clock = GameClock(perMove: const Duration(seconds: 60))
        ..startTurn();
      clock.setRemaining(const Duration(seconds: 12));
      expect(clock.remaining, const Duration(seconds: 12));
      expect(clock.isExpired, isFalse);

      clock.setRemaining(Duration.zero);
      expect(clock.isExpired, isTrue);
    });
  });
}
