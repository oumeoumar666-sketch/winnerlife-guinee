import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:web/web.dart' as web;

import '../theme/app_theme.dart';

/// Jeu HTML5 / WebGL intégré dans le navigateur via une iframe.
///
/// `webview_flutter` n'existe pas sur le web : le jeu est chargé dans une
/// `<iframe>` posée par-dessus le canevas Flutter (`HtmlElementView`). Si le
/// site du jeu interdit l'intégration (en-tête `X-Frame-Options` ou CSP) ou
/// tarde à répondre, un bouton propose de l'ouvrir dans un nouvel onglet.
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
  static const Duration _slowAfter = Duration(seconds: 8);

  bool _loading = true;
  bool _slow = false;
  int _reloadToken = 0;
  Timer? _slowTimer;

  @override
  void initState() {
    super.initState();
    _startSlowTimer();
  }

  @override
  void didUpdateWidget(covariant EmbeddedGameView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) _reload();
  }

  @override
  void dispose() {
    _slowTimer?.cancel();
    super.dispose();
  }

  void _startSlowTimer() {
    _slowTimer?.cancel();
    _slowTimer = Timer(_slowAfter, () {
      if (!mounted || !_loading) return;
      setState(() => _slow = true);
    });
  }

  void _reload() {
    setState(() {
      _reloadToken += 1;
      _loading = true;
      _slow = false;
    });
    _startSlowTimer();
  }

  void _onLoaded() {
    if (!mounted || !_loading) return;
    _slowTimer?.cancel();
    setState(() {
      _loading = false;
      _slow = false;
    });
  }

  Future<void> _openExternally() async {
    await launchUrl(
      Uri.parse(widget.url),
      mode: LaunchMode.externalApplication,
    );
  }

  void _onElementCreated(Object element) {
    final iframe = element as web.HTMLIFrameElement;
    iframe.src = widget.url;
    iframe.setAttribute('allowfullscreen', 'true');
    // Le jeu tourne dans son propre document : le bac à sable autorise le
    // script, les formulaires et les fenêtres surgissantes, mais interdit la
    // navigation de la page WinnerLife et les schémas exotiques.
    iframe.setAttribute(
      'sandbox',
      'allow-scripts allow-same-origin allow-forms allow-popups '
          'allow-popups-to-escape-sandbox allow-presentation',
    );
    iframe.setAttribute(
      'allow',
      'autoplay; fullscreen; gamepad; clipboard-write; '
          'accelerometer; gyroscope',
    );
    iframe.style
      ..setProperty('width', '100%')
      ..setProperty('height', '100%')
      ..setProperty('border', '0')
      ..setProperty('display', 'block');
    iframe.addEventListener('load', ((web.Event _) => _onLoaded()).toJS);
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        HtmlElementView.fromTagName(
          key: ValueKey<int>(_reloadToken),
          tagName: 'iframe',
          onElementCreated: _onElementCreated,
        ),
        if (_loading && !_slow)
          const ColoredBox(
            color: AppColors.midnight,
            child: Center(child: CircularProgressIndicator()),
          ),
        if (_slow)
          ColoredBox(
            color: AppColors.midnight.withValues(alpha: 0.94),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.hourglass_empty_rounded,
                      size: 44,
                      color: AppColors.gold,
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Le jeu met plus de temps que prévu à se charger.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Le site du jeu refuse peut-être de s’afficher dans '
                      'cette fenêtre. Vous pouvez l’ouvrir dans un nouvel '
                      'onglet du navigateur.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12.5, color: AppColors.muted),
                    ),
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      alignment: WrapAlignment.center,
                      children: [
                        OutlinedButton.icon(
                          onPressed: _reload,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Réessayer'),
                        ),
                        FilledButton.icon(
                          onPressed: _openExternally,
                          icon: const Icon(Icons.open_in_new),
                          label: const Text('Ouvrir dans un onglet'),
                        ),
                      ],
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
