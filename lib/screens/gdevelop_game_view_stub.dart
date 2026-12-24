import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../theme/app_theme.dart';

/// Repli pour les plateformes sans WebView ni DOM (cas rare) : le jeu s'ouvre
/// dans le navigateur du système.
class GDevelopGameView extends StatelessWidget {
  const GDevelopGameView({
    super.key,
    required this.url,
    required this.onBridgeMessage,
  });

  final String url;
  final ValueChanged<String> onBridgeMessage;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.open_in_browser, size: 48, color: AppColors.gold),
            const SizedBox(height: 12),
            const Text(
              'Ce jeu s’ouvre dans votre navigateur.',
              textAlign: TextAlign.center,
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: () => launchUrl(
                Uri.parse(url),
                mode: LaunchMode.externalApplication,
              ),
              icon: const Icon(Icons.open_in_new),
              label: const Text('Ouvrir le jeu'),
            ),
          ],
        ),
      ),
    );
  }
}
