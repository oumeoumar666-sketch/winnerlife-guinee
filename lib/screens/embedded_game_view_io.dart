import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../theme/app_theme.dart';

/// Jeu HTML5 / WebGL embarqué dans une WebView native (Android, iOS).
///
/// Le pont JavaScript `WinnerLifeBridge` permettra au jeu de remonter un
/// résultat au natif ; le serveur reste l'autorité sur les gains éventuels.
class EmbeddedGameView extends StatefulWidget {
  const EmbeddedGameView({
    super.key,
    required this.url,
    required this.onBridgeMessage,
  });

  final String url;
  final ValueChanged<String> onBridgeMessage;

  @override
  State<EmbeddedGameView> createState() => _EmbeddedGameViewState();
}

class _EmbeddedGameViewState extends State<EmbeddedGameView> {
  late final WebViewController _controller;
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0x00000000))
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            if (!mounted) return;
            setState(() {
              _isLoading = true;
              _error = null;
            });
          },
          onPageFinished: (_) {
            if (!mounted) return;
            setState(() => _isLoading = false);
          },
          onWebResourceError: (error) {
            if (!mounted || error.isForMainFrame != true) return;
            setState(() {
              _isLoading = false;
              _error = error.description;
            });
          },
          // Seuls HTTP(S) sont autorisés dans la WebView : un lien du jeu ne
          // peut pas déclencher un schéma externe (intent:, file:, tel:…).
          // Le pont JavaScript ne donne aucun accès au portefeuille : le
          // serveur reste l'autorité sur les gains.
          onNavigationRequest: (request) {
            final uri = Uri.tryParse(request.url);
            if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
              return NavigationDecision.prevent;
            }
            return NavigationDecision.navigate;
          },
        ),
      )
      ..addJavaScriptChannel(
        'WinnerLifeBridge',
        onMessageReceived: (message) {
          widget.onBridgeMessage(message.message);
        },
      )
      ..loadRequest(Uri.parse(widget.url));
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        WebViewWidget(controller: _controller),
        if (_isLoading) const Center(child: CircularProgressIndicator()),
        if (_error != null)
          ColoredBox(
            color: Theme.of(context).scaffoldBackgroundColor,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.cloud_off, size: 48, color: Colors.orange),
                    const SizedBox(height: 12),
                    const Text(
                      'Impossible de charger le jeu.',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.muted,
                      ),
                    ),
                    const SizedBox(height: 16),
                    OutlinedButton.icon(
                      onPressed: () {
                        setState(() {
                          _error = null;
                          _isLoading = true;
                        });
                        _controller.loadRequest(Uri.parse(widget.url));
                      },
                      icon: const Icon(Icons.refresh),
                      label: const Text('Réessayer'),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
