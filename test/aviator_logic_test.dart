import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';

import 'package:winnerlife/casino/aviator_logic.dart';

Map<String, dynamic> flyingState({
  int startedAt = 1000,
  dynamic myBet,
  String roundId = 'av_round_1',
}) => {
  'phase': 'flying',
  'roundId': roundId,
  'serverTime': 3000,
  'flightStartedAt': startedAt,
  'growthPerSecond': 1,
  'myBet': myBet,
  'bets': const [],
  'history': const [],
};

void main() {
  group('multiplicateur interpolé', () {
    test('attente : toujours 1,00×', () {
      final state = {'phase': 'waiting', 'sqrt': 2};
      expect(aviatorLiveMultiplier(state, serverNowMs: 5000), 1);
    });

    test('vol : croissance exponentielle depuis flightStartedAt', () {
      final state = flyingState(startedAt: 1000);
      final value = aviatorLiveMultiplier(state, serverNowMs: 2000);
      expect(value, closeTo(math.e, 0.00001));
    });

    test('vol : plafonné à 10 000×', () {
      final state = flyingState(startedAt: 1000);
      expect(
        aviatorLiveMultiplier(state, serverNowMs: 100000000),
        aviatorMaxMultiplier,
      );
    });

    test('crash : valeur exacte du serveur, sans interpolation', () {
      final state = {
        'phase': 'crashed',
        'crashMultiplier': 3.75,
        'flightStartedAt': 1000,
      };
      expect(aviatorLiveMultiplier(state, serverNowMs: 99999), 3.75);
    });

    test('vol sans début : repli sur le multiplicateur annoncé', () {
      final state = {'phase': 'flying', 'multiplier': 2.34};
      expect(aviatorLiveMultiplier(state, serverNowMs: 5000), 2.34);
    });
  });

  group('compte à rebours et ouverture des paris', () {
    test('temps restant avant le décollage', () {
      final state = {'phase': 'waiting', 'waitingEndsAt': 5000, 'myBet': null};
      expect(aviatorCountdownMs(state, serverNowMs: 2000), 3000);
      expect(aviatorCountdownMs(state, serverNowMs: 6000), 0);
    });

    test('les paris ferment avec une marge de sécurité', () {
      Map<String, dynamic> state(int ends) => {
        'phase': 'waiting',
        'waitingEndsAt': ends,
      };
      expect(aviatorBettingOpen(state(2000), serverNowMs: 1000), isTrue);
      expect(aviatorBettingOpen(state(1700), serverNowMs: 1000), isFalse);
      expect(
        aviatorBettingOpen({
          ...state(2000),
          'myBet': {'id': 'b1', 'status': 'pending'},
        }, serverNowMs: 1000),
        isFalse,
      );
      expect(aviatorBettingOpen(flyingState(), serverNowMs: 2000), isFalse);
    });
  });

  group('encaissement automatique personnalisé', () {
    test('accepte les bornes 1,01× et 10 000×', () {
      expect(parseAviatorAutoCashoutCents('1,01'), 101);
      expect(parseAviatorAutoCashoutCents('10000'), 1000000);
      expect(parseAviatorAutoCashoutCents('10 000'), 1000000);
      expect(parseAviatorAutoCashoutCents('2.5'), 250);
      expect(parseAviatorAutoCashoutCents(' 3,75 '), 375);
    });

    test('refuse hors bornes et saisies invalides', () {
      expect(parseAviatorAutoCashoutCents('1,00'), isNull);
      expect(parseAviatorAutoCashoutCents('0,99'), isNull);
      expect(parseAviatorAutoCashoutCents('10000,01'), isNull);
      expect(parseAviatorAutoCashoutCents('abc'), isNull);
      expect(parseAviatorAutoCashoutCents(''), isNull);
      expect(parseAviatorAutoCashoutCents('1,5,2'), isNull);
    });

    test('formatage de la cible et du multiplicateur', () {
      expect(formatAviatorAutoInput(150), '1,50');
      expect(formatAviatorAutoInput(101), '1,01');
      expect(aviatorAutoTarget(375), 3.75);
      expect(aviatorFormatMultiplier(1.5), '1,50×');
      expect(aviatorFormatMultiplier(150), '150,0×');
    });
  });

  group('gain potentiel', () {
    test('arrondi cohérent avec le serveur', () {
      expect(aviatorPotentialPayout(stakeGNF: 1000, multiplier: 1.5), 1500);
      expect(aviatorPotentialPayout(stakeGNF: 2000, multiplier: 1.645), 3290);
      expect(aviatorPotentialPayout(stakeGNF: 1000, multiplier: 1), 0);
    });

    test('plafonné à 100 000 000 GNF', () {
      expect(
        aviatorPotentialPayout(stakeGNF: 500000, multiplier: 10000),
        aviatorMaxPayoutGNF,
      );
    });
  });

  group('transitions et listes', () {
    test('détecte décollage, crash, gain et perte', () {
      final waiting = {
        'phase': 'waiting',
        'roundId': 'av_1',
        'myBet': {'id': 'b1', 'status': 'pending'},
      };
      final flying = {...waiting, 'phase': 'flying'};
      final crashed = {...flying, 'phase': 'crashed'};
      final won = {
        ...flying,
        'myBet': {'id': 'b1', 'status': 'won'},
      };
      final lost = {
        ...crashed,
        'myBet': {'id': 'b1', 'status': 'lost'},
      };

      expect(aviatorTransition(null, flying).hasAny, isFalse);
      expect(aviatorTransition(waiting, flying).flightStarted, isTrue);
      final crash = aviatorTransition(flying, crashed);
      expect(crash.crashed, isTrue);
      expect(crash.newRound, isFalse);
      expect(aviatorTransition(flying, won).betWon, isTrue);
      expect(aviatorTransition(waiting, won).betWon, isTrue);
      expect(aviatorTransition(crashed, lost).betLost, isTrue);
      expect(aviatorTransition(crashed, won).betLost, isFalse);

      final next = aviatorTransition(crashed, {
        'phase': 'waiting',
        'roundId': 'av_2',
        'myBet': null,
      });
      expect(next.newRound, isTrue);
      expect(next.crashed, isFalse);
    });

    test(
      'extrait les paris et l’historique en ignorant les entrées invalides',
      () {
        final state = {
          'bets': [
            {'id': 'b1', 'name': 'Aïcha', 'status': 'pending'},
            'invalide',
            {'id': 'b2', 'name': 'Sékou', 'status': 'won'},
          ],
          'history': [
            {'roundId': 'r1', 'crashMultiplier': 2.5},
            42,
          ],
        };
        expect(aviatorBetsOf(state).map((bet) => bet['id']), ['b1', 'b2']);
        expect(aviatorHistoryOf(state).map((entry) => entry['roundId']), [
          'r1',
        ]);
        expect(aviatorBetsOf({'bets': 'pas une liste'}), isEmpty);
        expect(aviatorHistoryOf(null), isEmpty);
      },
    );

    test('libellés de statut des paris', () {
      expect(aviatorBetStatusLabel('pending'), 'En vol');
      expect(aviatorBetStatusLabel('won'), 'Encaissé');
      expect(aviatorBetStatusLabel('lost'), 'Perdu');
      expect(aviatorBetStatusLabel('settling'), 'Encaissement…');
      expect(aviatorBetStatusLabel('refunded'), 'Remboursé');
      expect(aviatorBetStatusLabel(null), '—');
    });
  });
}
