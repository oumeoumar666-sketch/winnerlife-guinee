import 'package:flutter/material.dart';

import 'casino/aviator_screen.dart';
import 'casino/jackpot_screen.dart';
import 'casino/loto_screen.dart';
import 'casino/mines_screen.dart';
import 'casino/penalty_screen.dart';
import 'casino/plinko_screen.dart';
import 'casino/roulette_screen.dart';
import 'casino/slots_screen.dart';
import 'casino/virtual_screen.dart';
import 'casino/wheel_screen.dart';
import 'challenges/challenges_screen.dart';
import 'football/football_screen.dart';
import 'game/online_chess_screen.dart';
import 'pronostics/pronostic_detail_screen.dart';
import 'pronostics/pronostics_screen.dart';
import 'routes.dart';
import 'screens/auth_screen.dart';
import 'screens/competition_screen.dart';
import 'screens/demo_screen.dart';
import 'screens/game_room_screen.dart';
import 'screens/embedded_game_screen.dart';
import 'screens/games_screen.dart';
import 'screens/game_history_screen.dart';
import 'screens/kyc_screen.dart';
import 'screens/leaderboard_screen.dart';
import 'screens/legal_screen.dart';
import 'screens/main_navigation_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/tournament_detail_screen.dart';
import 'screens/tournaments_screen.dart';
import 'screens/wallet_screen.dart';

/// Table de navigation de l'application.
class AppRouter {
  static Route<dynamic> onGenerateRoute(RouteSettings settings) {
    switch (settings.name) {
      case AppRoutes.demo:
        return _page(const DemoScreen(), settings);

      case AppRoutes.auth:
        // `arguments: true` (ou 'signUp') ouvre directement l'inscription.
        final arguments = settings.arguments;
        final startInSignUp = arguments == true || arguments == 'signUp';
        return _page(AuthScreen(startInSignUp: startInSignUp), settings);

      case AppRoutes.legal:
        final arguments = settings.arguments;
        final document = arguments is LegalDocument
            ? arguments
            : LegalDocument.mentions;
        return _page(LegalScreen(document: document), settings);

      case AppRoutes.kyc:
        final arguments = settings.arguments;
        final onboarding = arguments is bool ? arguments : true;
        return _page(KycVerificationScreen(onboarding: onboarding), settings);

      case AppRoutes.home:
        return _page(const MainNavigationScreen(), settings);

      case AppRoutes.wallet:
        final tab = settings.arguments;
        return _page(WalletScreen(initialTab: tab is int ? tab : 0), settings);

      case AppRoutes.settings:
        return _page(const SettingsScreen(), settings);

      case AppRoutes.history:
        return _page(const GameHistoryScreen(), settings);

      case AppRoutes.leaderboard:
        return _page(const LeaderboardScreen(), settings);

      case AppRoutes.tournaments:
        return _page(const TournamentsScreen(), settings);

      case AppRoutes.tournament:
        final id = settings.arguments;
        if (id is String && id.isNotEmpty) {
          return _page(TournamentDetailScreen(tournamentId: id), settings);
        }
        return _page(const CompetitionScreen(), settings);

      case AppRoutes.gameRoom:
        final args = settings.arguments;
        if (args is GameRoomArgs) {
          return _page(
            GameRoomScreen(
              gameId: args.gameId,
              gameTitle: args.gameTitle,
              gameType: args.gameType,
            ),
            settings,
          );
        }
        return _page(
          const GameRoomScreen(
            gameId: 'chess_online',
            gameTitle: 'Échecs',
            gameType: 'chess',
          ),
          settings,
        );

      case AppRoutes.onlineChess:
        final args = settings.arguments;
        if (args is OnlineChessArgs) {
          return _page(
            OnlineChessScreen(gameId: args.gameId, perMoveMs: args.perMoveMs),
            settings,
          );
        }
        return _page(
          OnlineChessScreen(gameId: args is String ? args : null),
          settings,
        );

      case AppRoutes.roulette:
        return _page(const RouletteScreen(), settings);

      case AppRoutes.slots:
        return _page(const SlotsScreen(), settings);

      case AppRoutes.aviator:
        return _page(const AviatorScreen(), settings);

      case AppRoutes.mines:
        return _page(const MinesScreen(), settings);

      case AppRoutes.plinko:
        return _page(const PlinkoScreen(), settings);

      case AppRoutes.wheel:
        return _page(const WheelScreen(), settings);

      case AppRoutes.penalty:
        return _page(const PenaltyScreen(), settings);

      case AppRoutes.virtual:
        return _page(const VirtualScreen(), settings);

      case AppRoutes.loto:
        return _page(const LotoScreen(), settings);

      case AppRoutes.jackpot:
        return _page(const JackpotScreen(), settings);

      case AppRoutes.football:
        return _page(const FootballScreen(), settings);

      case AppRoutes.challenges:
        return _page(const ChallengesScreen(), settings);

      case AppRoutes.pronostics:
        return _page(const PronosticsScreen(), settings);

      case AppRoutes.pronostic:
        final id = settings.arguments;
        if (id is String && id.isNotEmpty) {
          return _page(PronosticDetailScreen(contestId: id), settings);
        }
        return _page(const PronosticsScreen(), settings);

      case AppRoutes.gdevelop:
        final args = settings.arguments;
        if (args is EmbeddedGameArgs) {
          return _page(
            EmbeddedGameScreen(gameTitle: args.title, gameUrl: args.url),
            settings,
          );
        }
        return _page(const GamesScreen(), settings);

      default:
        return _page(const AuthScreen(), settings);
    }
  }

  static MaterialPageRoute<dynamic> _page(
    Widget child,
    RouteSettings settings,
  ) {
    return MaterialPageRoute<dynamic>(
      builder: (_) => child,
      settings: settings,
    );
  }
}
