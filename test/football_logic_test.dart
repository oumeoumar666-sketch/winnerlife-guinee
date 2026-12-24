import 'package:flutter_test/flutter_test.dart';

import 'package:winnerlife/football/football_logic.dart';

Map<String, dynamic> matchJson({
  String status = 'open',
  bool bettingOpen = true,
  String startsAt = '2026-12-20T18:00:00.000Z',
  dynamic score,
  dynamic live,
  Map<String, dynamic>? result,
  Map<String, dynamic>? markets,
  String? cancelReason,
  String? homeTeamLogo,
  String? awayTeamLogo,
  String? sport,
}) {
  return {
    'id': 'match_1',
    'homeTeam': 'Horoya AC',
    'awayTeam': 'Hafia FC',
    'homeTeamLogo': homeTeamLogo,
    'awayTeamLogo': awayTeamLogo,
    'competition': 'Ligue 1 Guinée',
    'sport': ?sport,
    'startsAt': startsAt,
    'status': status,
    'bettingOpen': bettingOpen,
    'markets': markets ?? marketsJson(),
    'score': score,
    'live': live,
    'result': result,
    'createdAt': '2026-12-19T10:00:00.000Z',
    'updatedAt': '2026-12-19T10:00:00.000Z',
    'closedAt': status == 'closed' || status == 'settled'
        ? '2026-12-20T17:55:00.000Z'
        : null,
    'settledAt': status == 'settled' ? '2026-12-20T20:00:00.000Z' : null,
    'cancelledAt': status == 'cancelled' ? '2026-12-20T17:00:00.000Z' : null,
    'cancelReason': cancelReason,
  };
}

Map<String, dynamic> marketsJson({
  bool matchResult = true,
  bool doubleChance = true,
  bool totals = true,
  double? totalsLine = 2.5,
  Map<String, dynamic>? odds,
}) {
  final allOdds =
      odds ??
      {
        'home': 1.85,
        'draw': 3.4,
        'away': 4.2,
        'homeOrDraw': 1.25,
        'homeOrAway': 1.45,
        'drawOrAway': 1.7,
        'over': 1.9,
        'under': 1.9,
      };
  Map<String, dynamic>? pick(bool enabled, List<String> keys) {
    if (!enabled) return null;
    return {for (final key in keys) key: allOdds[key]};
  }

  return {
    'matchResult': {
      'enabled': matchResult,
      'odds': pick(matchResult, const ['home', 'draw', 'away']),
    },
    'doubleChance': {
      'enabled': doubleChance,
      'odds': pick(doubleChance, const [
        'homeOrDraw',
        'homeOrAway',
        'drawOrAway',
      ]),
    },
    'totals': {
      'enabled': totals,
      'line': totals ? totalsLine : null,
      'odds': pick(totals, const ['over', 'under']),
    },
  };
}

void main() {
  group('lecture d’un match', () {
    test('un match ouvert expose ses équipes, marchés et cotes', () {
      final match = FootballMatch.fromJson(matchJson())!;
      expect(match.id, 'match_1');
      expect(match.homeTeam, 'Horoya AC');
      expect(match.awayTeam, 'Hafia FC');
      expect(match.competition, 'Ligue 1 Guinée');
      expect(match.startsAt, DateTime.utc(2026, 12, 20, 18));
      expect(match.status, 'open');
      expect(match.isOpen, isTrue);
      expect(match.isClosed, isFalse);
      expect(match.isSettled, isFalse);
      expect(match.isCancelled, isFalse);
      expect(match.bettingOpen, isTrue);
      expect(match.score, isNull);
      expect(match.outcome, isNull);

      expect(match.markets.matchResult.enabled, isTrue);
      expect(match.markets.matchResult.odds['home'], 1.85);
      expect(match.markets.matchResult.odds['draw'], 3.4);
      expect(match.markets.matchResult.odds['away'], 4.2);
      expect(match.markets.doubleChance.enabled, isTrue);
      expect(match.markets.doubleChance.odds['homeOrDraw'], 1.25);
      expect(match.markets.doubleChance.odds['homeOrAway'], 1.45);
      expect(match.markets.doubleChance.odds['drawOrAway'], 1.7);
      expect(match.markets.totals.enabled, isTrue);
      expect(match.markets.totals.line, 2.5);
      expect(match.markets.totals.odds['over'], 1.9);
      expect(match.markets.totals.odds['under'], 1.9);
    });

    test('un match réglé expose le score et l’issue', () {
      final match = FootballMatch.fromJson(
        matchJson(
          status: 'settled',
          bettingOpen: false,
          score: {'homeGoals': 2, 'awayGoals': 1},
          result: {'outcome': 'home'},
        ),
      )!;
      expect(match.isSettled, isTrue);
      expect(match.score!.homeGoals, 2);
      expect(match.score!.awayGoals, 1);
      expect(match.score!.totalGoals, 3);
      expect(match.outcome, 'home');

      final draw = FootballMatch.fromJson(
        matchJson(
          status: 'settled',
          score: {'homeGoals': 1, 'awayGoals': 1},
          result: {'outcome': 'draw'},
        ),
      )!;
      expect(draw.outcome, 'draw');
    });

    test('les marchés désactivés sont sans cotes et sans ligne', () {
      final match = FootballMatch.fromJson(
        matchJson(
          markets: marketsJson(
            matchResult: true,
            doubleChance: false,
            totals: false,
          ),
        ),
      )!;
      expect(match.markets.matchResult.enabled, isTrue);
      expect(match.markets.matchResult.odds, {
        'home': 1.85,
        'draw': 3.4,
        'away': 4.2,
      });
      expect(match.markets.doubleChance.enabled, isFalse);
      expect(match.markets.doubleChance.odds, isEmpty);
      expect(match.markets.totals.enabled, isFalse);
      expect(match.markets.totals.line, isNull);
      expect(match.markets.totals.odds, isEmpty);
      expect(match.markets.forMarket('doubleChance').enabled, isFalse);
      expect(match.markets.forMarket('inconnu').enabled, isFalse);
    });

    test('la lecture tolère les champs absents ou invalides', () {
      expect(FootballMatch.fromJson(null), isNull);
      expect(FootballMatch.fromJson('match'), isNull);
      expect(FootballMatch.fromJson({'id': 'match_1'}), isNull);
      expect(
        FootballMatch.fromJson({'id': 'match_1', 'homeTeam': 'A'}),
        isNull,
      );

      final minimal = FootballMatch.fromJson({
        'id': 'match_2',
        'homeTeam': 'Étoile',
        'awayTeam': 'Kamsar',
      })!;
      expect(minimal.status, 'open');
      expect(minimal.competition, isNull);
      expect(minimal.startsAt, isNull);
      expect(minimal.bettingOpen, isFalse);
      expect(minimal.markets.matchResult.enabled, isFalse);
      expect(minimal.markets.doubleChance.enabled, isFalse);
      expect(minimal.markets.totals.enabled, isFalse);
      expect(minimal.markets.forMarket('matchResult').odds, isEmpty);

      final blankFields = FootballMatch.fromJson({
        'id': 'match_3',
        'homeTeam': 'Étoile',
        'awayTeam': 'Kamsar',
        'status': '',
        'result': {'outcome': ''},
      })!;
      expect(blankFields.status, 'open');
      expect(blankFields.outcome, isNull);
      expect(footballOutcomeLabel(blankFields.outcome), '—');
      final unreadableResult = FootballMatch.fromJson({
        'id': 'match_4',
        'homeTeam': 'Étoile',
        'awayTeam': 'Kamsar',
        'result': 'home',
      })!;
      expect(unreadableResult.outcome, isNull);
      expect(unreadableResult.isBettingOpenAt(DateTime.utc(2026)), isFalse);

      final oddMarkets = FootballMatch.fromJson(
        matchJson(
          markets: {
            'matchResult': {
              'enabled': true,
              'odds': {'home': 1.85, 'draw': 'x', 'away': null},
            },
          },
        ),
      )!;
      expect(oddMarkets.markets.matchResult.odds, {'home': 1.85});
      expect(oddMarkets.markets.totals.enabled, isFalse);
    });

    test('une liste ignore les entrées invalides', () {
      final matches = footballMatchesFromResponse({
        'success': true,
        'matches': [
          matchJson(),
          null,
          'x',
          {'id': 'incomplet'},
        ],
      });
      expect(matches, hasLength(1));
      expect(matches.first.id, 'match_1');
      expect(footballMatchesFromResponse(const {'matches': 'x'}), isEmpty);

      final detail = footballMatchFromResponse({
        'success': true,
        'match': matchJson(startsAt: '2026-12-20T19:30:00.000Z'),
      });
      expect(detail?.startsAt, DateTime.utc(2026, 12, 20, 19, 30));
      expect(footballMatchFromResponse(const {}), isNull);
    });
  });

  group('ouverture des paris', () {
    final beforeKickoff = DateTime.utc(2026, 12, 20, 17, 30);
    final afterKickoff = DateTime.utc(2026, 12, 20, 18, 0, 1);

    test('un match ouvert accepte les paris avant le coup d’envoi', () {
      final match = FootballMatch.fromJson(matchJson())!;
      expect(match.isBettingOpenAt(beforeKickoff), isTrue);
      expect(match.isBettingOpenAt(afterKickoff), isFalse);
    });

    test('le coup d’envoi suffit à fermer les paris même si le serveur '
        'n’a pas encore clôturé le match', () {
      final match = FootballMatch.fromJson(matchJson())!;
      expect(match.status, 'open');
      expect(match.isBettingOpenAt(afterKickoff), isFalse);
    });

    test('un match clos, annulé ou réglé reste fermé', () {
      for (final status in ['closed', 'settled', 'cancelled']) {
        final match = FootballMatch.fromJson(
          matchJson(status: status, bettingOpen: true),
        )!;
        expect(match.isBettingOpenAt(beforeKickoff), isFalse, reason: status);
      }
      final flagFalse = FootballMatch.fromJson(matchJson(bettingOpen: false))!;
      expect(flagFalse.isBettingOpenAt(beforeKickoff), isFalse);

      final noStart = FootballMatch.fromJson(matchJson(startsAt: ''))!;
      expect(noStart.startsAt, isNull);
      expect(noStart.isBettingOpenAt(beforeKickoff), isTrue);
    });
  });

  group('formatage, cote et gain potentiel', () {
    test('cote et ligne au format français', () {
      expect(formatFootballOdds(1.85), '1,85');
      expect(formatFootballOdds(2), '2,00');
      expect(formatFootballOdds(100), '100,00');
      expect(formatFootballOdds(null), '—');
      expect(formatFootballOdds(double.nan), '—');
      expect(formatFootballLine(2.5), '2,5');
      expect(formatFootballLine(10), '10,0');
      expect(formatFootballLine(null), '');
    });

    test('gain potentiel arrondi comme le serveur', () {
      expect(footballPotentialPayoutGNF(1000, 1.85), 1850);
      expect(footballPotentialPayoutGNF(100, 1.33), 133);
      expect(footballPotentialPayoutGNF(333, 2.1), 699);
      expect(footballPotentialPayoutGNF(1000, 1.335), 1335);
      expect(footballPotentialPayoutGNF(1500, 1.9), 2850);
      expect(footballPotentialPayoutGNF(500000, 100), 50000000);
      expect(footballPotentialPayoutGNF(0, 1.85), 0);
      expect(footballPotentialPayoutGNF(1000, 0), 0);
      expect(footballPotentialPayoutGNF(-100, 1.85), 0);
      expect(footballPotentialPayoutGNF(1000, double.infinity), 0);
    });

    test('bornes de mise et saisie', () {
      expect(isValidFootballStake(100), isTrue);
      expect(isValidFootballStake(500000), isTrue);
      expect(isValidFootballStake(99), isFalse);
      expect(isValidFootballStake(500001), isFalse);
      expect(isValidFootballStake(0), isFalse);

      expect(parseFootballStake('1000'), 1000);
      expect(parseFootballStake('1 500'), 1500);
      expect(parseFootballStake('500000'), 500000);
      expect(parseFootballStake('99'), isNull);
      expect(parseFootballStake('500001'), isNull);
      expect(parseFootballStake('abc'), isNull);
      expect(parseFootballStake(''), isNull);
    });
  });

  group('libellés', () {
    final match = FootballMatch.fromJson(matchJson())!;

    test('sélections françaises', () {
      String label(String market, String selection, [double? line]) =>
          footballSelectionLabel(
            match: match,
            market: market,
            selection: selection,
            line: line,
          );

      expect(label('matchResult', 'home'), 'Victoire Horoya AC');
      expect(label('matchResult', 'draw'), 'Match nul');
      expect(label('matchResult', 'away'), 'Victoire Hafia FC');
      expect(label('doubleChance', 'homeOrDraw'), 'Horoya AC ou nul');
      expect(label('doubleChance', 'homeOrAway'), 'Horoya AC ou Hafia FC');
      expect(label('doubleChance', 'drawOrAway'), 'Nul ou Hafia FC');
      expect(label('totals', 'over', 2.5), 'Plus de 2,5 buts');
      expect(label('totals', 'under', 3.5), 'Moins de 3,5 buts');
      expect(label('totals', 'over'), 'Plus de buts');
      expect(label('totals', 'under'), 'Moins de buts');
      expect(label('inconnu', 'home'), 'home');
    });

    test('marchés, statuts et issues', () {
      expect(footballMarketLabel('matchResult'), 'Résultat 1X2');
      expect(footballMarketLabel('doubleChance'), 'Double chance');
      expect(footballMarketLabel('totals'), 'Total de buts');
      expect(footballMarketLabel('autre'), 'autre');

      expect(footballBetStatusLabel('pending'), 'En attente');
      expect(footballBetStatusLabel('won'), 'Gagné');
      expect(footballBetStatusLabel('lost'), 'Perdu');
      expect(footballBetStatusLabel('refunded'), 'Remboursé');

      expect(footballOutcomeLabel('home'), 'Victoire à domicile');
      expect(footballOutcomeLabel('draw'), 'Match nul');
      expect(footballOutcomeLabel('away'), 'Victoire à l’extérieur');
      expect(footballOutcomeLabel(null), '—');
    });

    test('statut d’un match selon l’heure', () {
      final before = DateTime.utc(2026, 12, 20, 17);
      final after = DateTime.utc(2026, 12, 20, 18, 30);

      final open = FootballMatch.fromJson(matchJson())!;
      expect(footballMatchStatusLabel(open, now: before), 'Paris ouverts');
      expect(footballMatchStatusLabel(open, now: after), 'En cours');

      expect(
        footballMatchStatusLabel(
          FootballMatch.fromJson(matchJson(status: 'closed'))!,
          now: before,
        ),
        'Paris fermés',
      );
      expect(
        footballMatchStatusLabel(
          FootballMatch.fromJson(matchJson(status: 'settled'))!,
          now: before,
        ),
        'Terminé',
      );
      expect(
        footballMatchStatusLabel(
          FootballMatch.fromJson(matchJson(status: 'cancelled'))!,
          now: before,
        ),
        'Annulé',
      );
      expect(
        footballMatchStatusLabel(
          FootballMatch.fromJson(matchJson(bettingOpen: false))!,
          now: before,
        ),
        'Paris fermés',
      );
    });

    test('un match en direct expose score, minute et paris fermés', () {
      final live = FootballMatch.fromJson(
        matchJson(
          status: 'live',
          bettingOpen: false,
          live: {
            'homeGoals': 2,
            'awayGoals': 1,
            'minute': 67,
            'period': "67'",
            'updatedAt': '2026-12-20T18:50:00.000Z',
          },
        ),
      )!;
      expect(live.isLive, isTrue);
      expect(live.isOpen, isFalse);
      expect(live.isSettled, isFalse);
      expect(live.live, isNotNull);
      expect(live.live!.homeGoals, 2);
      expect(live.live!.awayGoals, 1);
      expect(live.live!.minute, 67);
      expect(live.live!.period, "67'");
      expect(live.displayScore!.homeGoals, 2);
      expect(live.displayScore!.awayGoals, 1);
      expect(live.score, isNull);
      expect(live.isBettingOpenAt(DateTime.utc(2026, 12, 20, 17)), isFalse);
      expect(footballMatchStatusLabel(live), "En direct · 67'");
      expect(footballLiveLabel(live.live), "En direct · 67'");

      final halfTime = FootballMatch.fromJson(
        matchJson(
          status: 'live',
          live: {'homeGoals': 0, 'awayGoals': 0, 'period': 'Mi-temps'},
        ),
      )!;
      expect(halfTime.live!.minute, isNull);
      expect(footballMatchStatusLabel(halfTime), 'En direct');
      expect(footballLiveLabel(halfTime.live), 'En direct · Mi-temps');
      expect(footballMatchStatusLabel(live, now: DateTime.utc(2026)), "En direct · 67'");

      final malformedLive = FootballMatch.fromJson(
        matchJson(status: 'live', live: {'homeGoals': 'x'}),
      )!;
      expect(malformedLive.live, isNull);
      expect(malformedLive.displayScore, isNull);
      expect(footballLiveLabel(null), 'En direct');
    });

    test('un pari peut lire le direct du match rattaché', () {
      final bet = FootballBet.fromJson({
        'id': 'fbbet_1',
        'matchId': 'match_1',
        'market': 'matchResult',
        'selection': 'home',
        'selectionLabel': 'Victoire Horoya AC',
        'odds': 1.85,
        'stakeGNF': 1000,
        'potentialPayoutGNF': 1850,
        'status': 'pending',
        'payoutGNF': 0,
        'netGNF': 0,
        'balanceAfterGNF': 49000,
        'match': {
          'id': 'match_1',
          'homeTeam': 'Horoya AC',
          'awayTeam': 'Hafia FC',
          'status': 'live',
          'live': {'homeGoals': 1, 'awayGoals': 0, 'minute': 23},
        },
      })!;
      expect(bet.match!.status, 'live');
      expect(bet.match!.live!.minute, 23);
    });
  });

  group('marchés prêts à afficher', () {
    test('trois sections ordonnées avec libellés et cotes', () {
      final match = FootballMatch.fromJson(matchJson())!;
      final sections = footballMarketSections(match);
      expect(sections.map((s) => s.market).toList(), [
        'matchResult',
        'doubleChance',
        'totals',
      ]);
      expect(sections.map((s) => s.title).toList(), [
        'Résultat 1X2',
        'Double chance',
        'Total de buts',
      ]);

      final result = sections[0].options;
      expect(result.map((o) => o.selection).toList(), ['home', 'draw', 'away']);
      expect(result.map((o) => o.label).toList(), [
        'Victoire Horoya AC',
        'Match nul',
        'Victoire Hafia FC',
      ]);
      expect(result.map((o) => o.odds).toList(), [1.85, 3.4, 4.2]);
      expect(result.every((o) => o.market == 'matchResult'), isTrue);

      final doubleChance = sections[1].options;
      expect(doubleChance.map((o) => o.selection).toList(), [
        'homeOrDraw',
        'homeOrAway',
        'drawOrAway',
      ]);
      expect(doubleChance.map((o) => o.label).toList(), [
        'Horoya AC ou nul',
        'Horoya AC ou Hafia FC',
        'Nul ou Hafia FC',
      ]);

      final totals = sections[2].options;
      expect(totals.map((o) => o.selection).toList(), ['over', 'under']);
      expect(totals.map((o) => o.label).toList(), [
        'Plus de 2,5 buts',
        'Moins de 2,5 buts',
      ]);
      expect(totals.map((o) => o.odds).toList(), [1.9, 1.9]);
    });

    test('les marchés désactivés ou sans cote sont masqués', () {
      final disabled = FootballMatch.fromJson(
        matchJson(
          markets: marketsJson(
            matchResult: true,
            doubleChance: false,
            totals: true,
            totalsLine: 3.5,
          ),
        ),
      )!;
      final sections = footballMarketSections(disabled);
      expect(sections.map((s) => s.market).toList(), ['matchResult', 'totals']);
      expect(sections.last.options.map((o) => o.label).toList(), [
        'Plus de 3,5 buts',
        'Moins de 3,5 buts',
      ]);

      final partial = FootballMatch.fromJson(
        matchJson(
          markets: marketsJson(
            matchResult: true,
            doubleChance: true,
            totals: true,
            odds: {'home': 1.85, 'away': 4.2, 'homeOrDraw': 1.25, 'over': 1.9},
          ),
        ),
      )!;
      final partialSections = footballMarketSections(partial);
      expect(partialSections.map((s) => s.market).toList(), [
        'matchResult',
        'doubleChance',
        'totals',
      ]);
      expect(partialSections.first.options.map((o) => o.selection).toList(), [
        'home',
        'away',
      ]);
      expect(partialSections[1].options.map((o) => o.selection).toList(), [
        'homeOrDraw',
      ]);
      expect(partialSections.last.options.map((o) => o.selection).toList(), [
        'over',
      ]);

      final noLine = FootballMatch.fromJson(
        matchJson(
          markets: marketsJson(matchResult: false, doubleChance: false),
        ),
      )!;
      final noLineSections = footballMarketSections(noLine);
      expect(noLineSections.map((s) => s.market).toList(), ['totals']);
      expect(noLineSections.single.options.map((o) => o.label).toList(), [
        'Plus de 2,5 buts',
        'Moins de 2,5 buts',
      ]);

      final totalsWithoutLine = FootballMatch.fromJson(
        matchJson(
          markets: {
            'totals': {
              'enabled': true,
              'odds': {'over': 1.9, 'under': 1.9},
            },
          },
        ),
      )!;
      expect(footballMarketSections(totalsWithoutLine), isEmpty);

      final none = FootballMatch.fromJson(
        matchJson(
          markets: marketsJson(
            matchResult: false,
            doubleChance: false,
            totals: false,
          ),
        ),
      )!;
      expect(footballMarketSections(none), isEmpty);
    });
  });

  group('paris du joueur', () {
    test('lecture d’un pari et de son match', () {
      final bets = footballBetsFromResponse({
        'success': true,
        'balanceGNF': 99000,
        'bets': [
          {
            'id': 'fbbet_1',
            'matchId': 'match_1',
            'userId': 'user_1',
            'market': 'totals',
            'selection': 'over',
            'selectionLabel': 'Plus de 2,5 buts',
            'odds': 1.9,
            'line': 2.5,
            'stakeGNF': 1000,
            'potentialPayoutGNF': 1900,
            'status': 'won',
            'payoutGNF': 1900,
            'netGNF': 900,
            'balanceAfterGNF': 99900,
            'createdAt': '2026-12-20T17:00:00.000Z',
            'settledAt': '2026-12-20T20:00:00.000Z',
            'match': {
              'id': 'match_1',
              'homeTeam': 'Horoya AC',
              'awayTeam': 'Hafia FC',
              'competition': 'Ligue 1 Guinée',
              'startsAt': '2026-12-20T18:00:00.000Z',
              'status': 'settled',
              'score': {'homeGoals': 2, 'awayGoals': 1},
            },
          },
          {'id': 'incomplet'},
          null,
        ],
      });
      expect(bets, hasLength(1));
      final bet = bets.first;
      expect(bet.id, 'fbbet_1');
      expect(bet.matchId, 'match_1');
      expect(bet.market, 'totals');
      expect(bet.selection, 'over');
      expect(bet.selectionLabel, 'Plus de 2,5 buts');
      expect(bet.odds, 1.9);
      expect(bet.line, 2.5);
      expect(bet.stakeGNF, 1000);
      expect(bet.potentialPayoutGNF, 1900);
      expect(bet.status, 'won');
      expect(bet.isWon, isTrue);
      expect(bet.isPending, isFalse);
      expect(bet.payoutGNF, 1900);
      expect(bet.netGNF, 900);
      expect(bet.balanceAfterGNF, 99900);
      expect(bet.createdAt, DateTime.utc(2026, 12, 20, 17));
      expect(bet.settledAt, DateTime.utc(2026, 12, 20, 20));
      expect(bet.match!.homeTeam, 'Horoya AC');
      expect(bet.match!.competition, 'Ligue 1 Guinée');
      expect(bet.match!.status, 'settled');
      expect(bet.match!.score!.homeGoals, 2);
      expect(bet.match!.score!.totalGoals, 3);
    });

    test('un pari sans libellé ou sans match reste lisible', () {
      final bets = footballBetsFromResponse({
        'bets': [
          {
            'id': 'fbbet_2',
            'matchId': 'match_2',
            'market': 'matchResult',
            'selection': 'draw',
            'odds': 3.4,
            'stakeGNF': 500,
            'potentialPayoutGNF': 1700,
            'status': 'pending',
          },
        ],
      });
      expect(bets, hasLength(1));
      final bet = bets.first;
      expect(bet.selectionLabel, 'draw');
      expect(bet.isPending, isTrue);
      expect(bet.payoutGNF, 0);
      expect(bet.netGNF, 0);
      expect(bet.match, isNull);
      expect(bet.line, isNull);
      expect(bet.createdAt, isNull);

      expect(footballBetsFromResponse(const {'bets': 'x'}), isEmpty);
      expect(footballBetsFromResponse(const {}), isEmpty);
    });
  });

  group('compte à rebours', () {
    final now = DateTime.utc(2026, 12, 20, 16);

    test('heures, jours et minutes', () {
      expect(
        footballCountdownLabel(
          now.add(const Duration(hours: 2, minutes: 15)),
          now: now,
        ),
        'Dans 2 h 15',
      );
      expect(
        footballCountdownLabel(now.add(const Duration(hours: 2)), now: now),
        'Dans 2 h 00',
      );
      expect(
        footballCountdownLabel(now.add(const Duration(days: 1)), now: now),
        'Dans 1 j',
      );
      expect(
        footballCountdownLabel(
          now.add(const Duration(days: 1, hours: 3, minutes: 40)),
          now: now,
        ),
        'Dans 1 j 3 h',
      );
      expect(
        footballCountdownLabel(now.add(const Duration(minutes: 12)), now: now),
        'Dans 12 min',
      );
    });

    test('bords : dernière minute, coup d’envoi et absence de date', () {
      expect(
        footballCountdownLabel(now.add(const Duration(seconds: 30)), now: now),
        'Dans moins d’une minute',
      );
      expect(footballCountdownLabel(now, now: now), 'Coup d’envoi donné');
      expect(
        footballCountdownLabel(
          now.subtract(const Duration(minutes: 5)),
          now: now,
        ),
        'Coup d’envoi donné',
      );
      expect(footballCountdownLabel(null, now: now), '');
    });
  });

  group('multi-sports et marchés étendus', () {
    Map<String, dynamic> extendedMarkets({
      bool handicap = true,
      double? handicapLine = -1.5,
      bool drawNoBet = true,
    }) => {
      ...marketsJson(),
      'handicap': {
        'enabled': handicap,
        'line': handicap ? handicapLine : null,
        'odds': handicap
            ? {'home': 1.95, 'away': 1.87}
            : const <String, double>{},
      },
      'drawNoBet': {
        'enabled': drawNoBet,
        'odds': drawNoBet
            ? {'home': 1.37, 'away': 2.99}
            : const <String, double>{},
      },
    };

    Map<String, dynamic> basketballJson({double? handicapLine = -2.5}) => {
      ...matchJson(
        markets: {
          'matchResult': {
            'enabled': true,
            'odds': {'home': 1.67, 'draw': 12.0, 'away': 2.3},
          },
          'doubleChance': {'enabled': false, 'odds': null},
          'totals': {
            'enabled': true,
            'line': 219.5,
            'odds': {'over': 1.91, 'under': 1.91},
          },
          'handicap': {
            'enabled': true,
            'line': handicapLine,
            'odds': {'home': 1.91, 'away': 1.91},
          },
          'drawNoBet': {'enabled': false, 'odds': null},
        },
      ),
      'sport': 'basketball',
      'competition': 'NBA',
    };

    test('sports, unités et formats de ligne', () {
      expect(footballSports, ['football', 'basketball', 'american_football']);
      expect(footballSportFilters.first, 'all');
      expect(normalizeFootballSport('basketball'), 'basketball');
      expect(normalizeFootballSport(' BASKETBALL '), 'basketball');
      expect(normalizeFootballSport('american_football'), 'american_football');
      expect(normalizeFootballSport('rugby'), 'football');
      expect(normalizeFootballSport(null), 'football');

      expect(footballSportLabel('football'), 'Football');
      expect(footballSportLabel('basketball'), 'Basketball');
      expect(
        footballSportLabel('american_football'),
        'Football américain',
      );
      expect(footballSportFilterLabel('all'), 'Tous');
      expect(footballSportFilterLabel('basketball'), 'Basketball');

      expect(footballSportUnit('football'), 'buts');
      expect(footballSportUnit('basketball'), 'points');
      expect(footballSportUnit('american_football'), 'points');

      expect(footballLineIsWhole(2), isTrue);
      expect(footballLineIsWhole(0), isTrue);
      expect(footballLineIsWhole(2.5), isFalse);
      expect(footballLineIsWhole(null), isFalse);

      expect(formatFootballLineCompact(2.5), '2,5');
      expect(formatFootballLineCompact(220), '220');
      expect(formatFootballLineCompact(-1.5), '-1,5');
      expect(formatFootballLineCompact(null), '');
      expect(formatFootballSignedLine(1.5), '+1,5');
      expect(formatFootballSignedLine(-2.5), '-2,5');
      expect(formatFootballSignedLine(0), '0');
      expect(formatFootballSignedLine(null), '');
    });

    test('un match football expose les cinq marchés dans l’ordre', () {
      final match = FootballMatch.fromJson(
        matchJson(markets: extendedMarkets()),
      )!;
      expect(match.sport, 'football');
      expect(match.sportLabel, 'Football');
      expect(match.markets.handicap.enabled, isTrue);
      expect(match.markets.handicap.line, -1.5);
      expect(match.markets.handicap.odds['home'], 1.95);
      expect(match.markets.drawNoBet.enabled, isTrue);
      expect(match.markets.drawNoBet.odds['away'], 2.99);

      final sections = footballMarketSections(match);
      expect(sections.map((s) => s.market).toList(), [
        'matchResult',
        'doubleChance',
        'totals',
        'handicap',
        'drawNoBet',
      ]);
      expect(sections.map((s) => s.title).toList(), [
        'Résultat 1X2',
        'Double chance',
        'Total de buts',
        'Handicap',
        'Match nul remboursé',
      ]);

      final handicap = sections[3].options;
      expect(handicap.map((o) => o.selection).toList(), ['home', 'away']);
      expect(handicap.map((o) => o.label).toList(), [
        'Handicap Horoya AC (-1,5)',
        'Handicap Hafia FC (+1,5)',
      ]);
      expect(handicap.map((o) => o.line).toList(), [-1.5, 1.5]);
      expect(handicap.map((o) => o.odds).toList(), [1.95, 1.87]);

      final dnb = sections[4].options;
      expect(dnb.map((o) => o.selection).toList(), ['home', 'away']);
      expect(dnb.map((o) => o.label).toList(), [
        'Victoire Horoya AC (nul remboursé)',
        'Victoire Hafia FC (nul remboursé)',
      ]);
      expect(dnb.map((o) => o.line).toList(), [null, null]);
    });

    test('handicap et nul remboursé absents ou incomplets sont masqués', () {
      final legacy = FootballMatch.fromJson(matchJson())!;
      expect(legacy.markets.handicap.enabled, isFalse);
      expect(legacy.markets.drawNoBet.enabled, isFalse);
      expect(
        footballMarketSections(legacy).map((s) => s.market).toList(),
        ['matchResult', 'doubleChance', 'totals'],
      );

      final noLine = FootballMatch.fromJson(
        matchJson(markets: extendedMarkets(handicapLine: null)),
      )!;
      expect(
        footballMarketSections(noLine).map((s) => s.market).toList(),
        ['matchResult', 'doubleChance', 'totals', 'drawNoBet'],
      );

      final partial = FootballMatch.fromJson(
        matchJson(
          markets: {
            ...extendedMarkets(),
            'handicap': {
              'enabled': true,
              'line': -1.5,
              'odds': {'home': 1.95},
            },
            'drawNoBet': {
              'enabled': true,
              'odds': {'home': 1.37},
            },
          },
        ),
      )!;
      final sections = footballMarketSections(partial);
      expect(
        sections.firstWhere((s) => s.market == 'handicap').options
            .map((o) => o.selection)
            .toList(),
        ['home'],
      );
      expect(
        sections.firstWhere((s) => s.market == 'drawNoBet').options
            .map((o) => o.selection)
            .toList(),
        ['home'],
      );
    });

    test('ligne de sélection : totale ou signée du point de vue de l’équipe', () {
      final match = FootballMatch.fromJson(
        matchJson(markets: extendedMarkets()),
      )!;
      expect(footballSelectionLine(match, 'totals', 'over'), 2.5);
      expect(footballSelectionLine(match, 'handicap', 'home'), -1.5);
      expect(footballSelectionLine(match, 'handicap', 'away'), 1.5);
      expect(footballSelectionLine(match, 'matchResult', 'home'), isNull);
      expect(footballSelectionLine(match, 'drawNoBet', 'home'), isNull);
      expect(footballSelectionLine(match, 'inconnu', 'home'), isNull);

      final noHandicap = FootballMatch.fromJson(matchJson())!;
      expect(footballSelectionLine(noHandicap, 'handicap', 'home'), isNull);
      expect(footballSelectionLine(noHandicap, 'totals', 'under'), 2.5);
    });

    test('basket : résultat à deux issues, handicap et total en points', () {
      final match = FootballMatch.fromJson(basketballJson())!;
      expect(match.sport, 'basketball');
      expect(match.sportLabel, 'Basketball');

      final sections = footballMarketSections(match);
      expect(sections.map((s) => s.market).toList(), [
        'matchResult',
        'totals',
        'handicap',
      ]);
      expect(sections.map((s) => s.title).toList(), [
        'Résultat (2 issues)',
        'Total de points',
        'Handicap',
      ]);

      final result = sections[0].options;
      expect(result.map((o) => o.selection).toList(), ['home', 'away']);
      expect(result.map((o) => o.label).toList(), [
        'Victoire Horoya AC',
        'Victoire Hafia FC',
      ]);
      expect(result.map((o) => o.odds).toList(), [1.67, 2.3]);

      final totals = sections[1].options;
      expect(totals.map((o) => o.label).toList(), [
        'Plus de 219,5 points',
        'Moins de 219,5 points',
      ]);
      expect(totals.every((o) => o.line == 219.5), isTrue);

      final handicap = sections[2].options;
      expect(handicap.map((o) => o.label).toList(), [
        'Handicap Horoya AC (-2,5)',
        'Handicap Hafia FC (+2,5)',
      ]);
      expect(handicap.map((o) => o.line).toList(), [-2.5, 2.5]);
    });

    test('cotes rapides 1X2 : trois issues au football, deux ailleurs', () {
      final football = FootballMatch.fromJson(
        matchJson(markets: extendedMarkets()),
      )!;
      final quickFootball = footballQuick1x2(football);
      expect(quickFootball.map((q) => q.code).toList(), ['1', 'N', '2']);
      expect(
        quickFootball.map((q) => q.option.selection).toList(),
        ['home', 'draw', 'away'],
      );

      final basket = FootballMatch.fromJson(basketballJson())!;
      final quickBasket = footballQuick1x2(basket);
      expect(quickBasket.map((q) => q.code).toList(), ['1', '2']);
      expect(
        quickBasket.map((q) => q.option.selection).toList(),
        ['home', 'away'],
      );

      final closed = FootballMatch.fromJson(
        matchJson(markets: marketsJson(matchResult: false)),
      )!;
      expect(footballQuick1x2(closed), isEmpty);
    });

    test('sport lu sur un pari et filtre des matchs par sport', () {
      final basketball = FootballMatch.fromJson(basketballJson())!;
      final football = FootballMatch.fromJson(matchJson())!;
      final nfl = FootballMatch.fromJson({
        ...matchJson(),
        'id': 'match_nfl',
        'sport': 'american_football',
        'competition': 'NFL',
      })!;
      expect(nfl.sport, 'american_football');
      expect(nfl.sportLabel, 'Football américain');

      expect(
        filterFootballMatchesBySport(
          [basketball, football, nfl],
          'all',
        ).length,
        3,
      );
      expect(
        filterFootballMatchesBySport(
          [basketball, football, nfl],
          'basketball',
        ).map((m) => m.id).toList(),
        ['match_1'],
      );
      expect(
        filterFootballMatchesBySport([basketball, football, nfl], 'inconnu')
            .map((m) => m.id)
            .toList(),
        ['match_1'],
      );

      final betMatch = FootballBetMatch.fromJson({
        'id': 'match_nfl',
        'sport': 'american_football',
        'homeTeam': 'Eagles',
        'awayTeam': 'Texans',
        'status': 'open',
      });
      expect(betMatch?.sport, 'american_football');
      final defaultBetMatch = FootballBetMatch.fromJson({
        'id': 'match_old',
        'homeTeam': 'A',
        'awayTeam': 'B',
      });
      expect(defaultBetMatch?.sport, 'football');
    });

    test('combiné : le sport et la ligne handicap sont figés', () {
      final basketball = FootballMatch.fromJson(basketballJson())!;
      final sections = footballMarketSections(basketball);
      final handicap = sections.firstWhere((s) => s.market == 'handicap');
      final awayOption = handicap.options.firstWhere(
        (o) => o.selection == 'away',
      );
      final selection = FootballComboSelection.fromMatch(
        basketball,
        awayOption,
      );
      expect(selection.sport, 'basketball');
      expect(selection.market, 'handicap');
      expect(selection.selection, 'away');
      expect(selection.label, 'Handicap Hafia FC (+2,5)');
      expect(selection.line, 2.5);
      expect(selection.toApiSelection(), {
        'matchId': 'match_1',
        'market': 'handicap',
        'selection': 'away',
      });

      final football = FootballMatch.fromJson(
        matchJson(markets: extendedMarkets()),
      )!;
      final totals = footballMarketSections(football).firstWhere(
        (s) => s.market == 'totals',
      );
      final over = FootballComboSelection.fromMatch(
        football,
        totals.options.first,
      );
      expect(over.sport, 'football');
      expect(over.line, 2.5);

      final dnbSection = footballMarketSections(football).firstWhere(
        (s) => s.market == 'drawNoBet',
      );
      final dnb = FootballComboSelection.fromMatch(
        football,
        dnbSection.options.first,
      );
      expect(dnb.label, 'Victoire Horoya AC (nul remboursé)');
      expect(dnb.line, isNull);
    });
  });

  group('logos d’équipe', () {
    const homeLogo = 'https://a.espncdn.com/i/teamlogos/soccer/500/358.png';
    const awayLogo = 'http://example.com/team/away.png';

    test('les URL http(s) sont lues, nettoyées et validées', () {
      final match = FootballMatch.fromJson(
        matchJson(
          homeTeamLogo: '  $homeLogo  ',
          awayTeamLogo: awayLogo,
        ),
      )!;
      expect(match.homeTeamLogo, homeLogo);
      expect(match.awayTeamLogo, awayLogo);

      final tooLong = 'https://example.com/${'a' * 500}.png';
      for (final invalid in <dynamic>[
        null,
        '',
        '   ',
        'javascript:alert(1)',
        'ftp://example.com/logo.png',
        'https://',
        '/logos/team.png',
        'https://example.com/logo .png',
        42,
        tooLong,
      ]) {
        final parsed = FootballMatch.fromJson({
          ...matchJson(),
          'homeTeamLogo': invalid,
          'awayTeamLogo': invalid,
        })!;
        expect(parsed.homeTeamLogo, isNull, reason: '$invalid');
        expect(parsed.awayTeamLogo, isNull, reason: '$invalid');
      }
    });

    test('les résumés de pari et le combiné conservent les logos', () {
      final betMatch = FootballBetMatch.fromJson({
        'id': 'match_1',
        'homeTeam': 'Arsenal',
        'awayTeam': 'Chelsea',
        'homeTeamLogo': homeLogo,
        'awayTeamLogo': awayLogo,
        'status': 'open',
      })!;
      expect(betMatch.homeTeamLogo, homeLogo);
      expect(betMatch.awayTeamLogo, awayLogo);

      final bet = FootballBet.fromJson({
        'id': 'bet_1',
        'matchId': 'match_1',
        'market': 'matchResult',
        'selection': 'home',
        'selectionLabel': 'Victoire Arsenal',
        'odds': 1.9,
        'stakeGNF': 1000,
        'potentialPayoutGNF': 1900,
        'status': 'pending',
        'match': {
          'id': 'match_1',
          'homeTeam': 'Arsenal',
          'awayTeam': 'Chelsea',
          'homeTeamLogo': homeLogo,
          'awayTeamLogo': awayLogo,
          'status': 'open',
        },
      })!;
      expect(bet.match?.homeTeamLogo, homeLogo);
      expect(bet.match?.awayTeamLogo, awayLogo);

      final combo = FootballBet.fromJson({
        'id': 'combo_1',
        'type': 'combo',
        'market': 'combo',
        'selection': 'combo',
        'selectionLabel': 'Combiné (2)',
        'odds': 3.5,
        'stakeGNF': 1000,
        'potentialPayoutGNF': 3500,
        'status': 'pending',
        'legs': [
          {
            'matchId': 'match_1',
            'position': 0,
            'market': 'matchResult',
            'selection': 'home',
            'selectionLabel': 'Victoire Arsenal',
            'odds': 1.9,
            'status': 'pending',
            'match': {
              'id': 'match_1',
              'homeTeam': 'Arsenal',
              'awayTeam': 'Chelsea',
              'homeTeamLogo': homeLogo,
              'awayTeamLogo': awayLogo,
              'status': 'open',
            },
          },
        ],
      })!;
      expect(combo.legs.single.match?.homeTeamLogo, homeLogo);
      expect(combo.legs.single.match?.awayTeamLogo, awayLogo);

      final match = FootballMatch.fromJson(
        matchJson(homeTeamLogo: homeLogo, awayTeamLogo: awayLogo),
      )!;
      final option = footballQuick1x2(match).first.option;
      final selection = FootballComboSelection.fromMatch(match, option);
      expect(selection.homeTeamLogo, homeLogo);
      expect(selection.awayTeamLogo, awayLogo);
    });
  });
}
