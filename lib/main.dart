import 'package:flutter/material.dart';

import 'api_service.dart';
import 'app_router.dart';
import 'app_scroll_behavior.dart';
import 'screens/demo_screen.dart';
import 'screens/main_navigation_screen.dart';
import 'services/server_settings.dart';
import 'theme/app_theme.dart';
import 'widgets/app_frame.dart';

export 'app_router.dart';
export 'routes.dart';
export 'screens/auth_screen.dart';
export 'screens/competition_screen.dart';
export 'screens/game_room_screen.dart';
export 'screens/game_history_screen.dart';
export 'screens/games_screen.dart';
export 'screens/embedded_game_screen.dart';
export 'screens/demo_screen.dart';
export 'screens/home_screen.dart';
export 'screens/kyc_screen.dart';
export 'screens/leaderboard_screen.dart';
export 'screens/main_navigation_screen.dart';
export 'screens/profile_screen.dart';
export 'screens/settings_screen.dart';
export 'screens/tournament_detail_screen.dart';
export 'screens/wallet_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Une adresse de serveur choisie par le joueur reste valide d'un lancement
  // à l'autre, même si l'APK a été compilé pour un autre réseau.
  await ServerSettings.load();
  // Restaure le jeton enregistré : un joueur déjà connecté ne ressaisit pas
  // son code e-mail à chaque lancement.
  await ApiService.restoreSession();
  runApp(const WinnerLifeApp());
}

class WinnerLifeApp extends StatelessWidget {
  const WinnerLifeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'WinnerLife Guinée - Gaming & Paris',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      // PC : la souris fait défiler les listes (clic glissé + molette).
      scrollBehavior: const WinnerLifeScrollBehavior(),
      // PC et tablette : contenu centré, largeur limitée à 640 px.
      builder: (context, child) =>
          AppFrame(child: child ?? const SizedBox.shrink()),
      onGenerateRoute: AppRouter.onGenerateRoute,
      // Visiteur non connecté : page démo publique avec boutons Inscription
      // et Connexion en haut. Un joueur connecté arrive sur son accueil.
      home: ApiService.isAuthenticated
          ? const MainNavigationScreen()
          : const DemoScreen(),
    );
  }
}
