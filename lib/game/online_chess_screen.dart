import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api_service.dart';
import '../socket_service.dart';
import 'chess_board_screen.dart';

/// Partie d'échecs **en ligne**, arbitrée par le serveur.
///
/// Le téléphone n'envoie qu'un départ, une arrivée et éventuellement une
/// promotion. Le serveur vérifie la légalité, tient l'horloge, détecte l'échec
/// et mat et décide du résultat. L'écran affiche l'état reçu.
class OnlineChessScreen extends StatefulWidget {
  const OnlineChessScreen({super.key, this.gameId, this.perMoveMs});

  /// Code d'une partie à rejoindre. `null` : on en crée une.
  final String? gameId;

  /// Temps par coup demandé à la création (le serveur reste maître du délai).
  final int? perMoveMs;

  @override
  State<OnlineChessScreen> createState() => _OnlineChessScreenState();
}

enum _Phase { connecting, waiting, playing, over, unauthenticated, failed }

class _OnlineChessScreenState extends State<OnlineChessScreen> {
  final SocketService _socket = SocketService();
  static const List<String> _events = [
    'game_state',
    'game_over',
    'game_error',
    'move_played',
    'player_joined',
    'rematch_created',
    'game_expired',
    'draw_offer',
    'draw_declined',
    'connect',
    'disconnect',
  ];

  static const Map<String, String> _reasonLabels = {
    'checkmate': 'Échec et mat.',
    'stalemate': "Pat : le roi n'a plus aucun coup légal.",
    'fiftyMoveRule': '50 coups sans pion joué ni prise.',
    'threefoldRepetition': 'Trois répétitions de la position.',
    'insufficientMaterial': 'Matériel insuffisant pour mater.',
    'timeout': 'Temps écoulé.',
    'resignation': 'Abandon.',
    'abandonment': 'Joueur déconnecté.',
    'agreement': 'Nulle par accord mutuel.',
  };

  _Phase _phase = _Phase.connecting;
  String? _gameId;
  Map<String, dynamic>? _state;
  List<String?> _cells = List<String?>.filled(64, null);
  String _sideToMove = 'white';
  List<Map<String, dynamic>> _legalMoves = const [];
  List<Map<String, dynamic>> _moves = const [];
  Map<String, dynamic>? _lastMove;
  Map<String, dynamic>? _outcome;
  Map<String, dynamic>? _drawOffer;
  String? _mySide;
  bool _inCheck = false;
  String? _error;

  Timer? _ticker;
  int? _deadlineAt;
  int _serverOffsetMs = 0;
  String _countdown = '';
  bool _resultShown = false;
  bool _rematchRequested = false;
  bool _drawDialogOpen = false;
  BuildContext? _drawDialogContext;
  BuildContext? _resultDialogContext;

  @override
  void initState() {
    super.initState();
    if (!ApiService.isAuthenticated) {
      _phase = _Phase.unauthenticated;
      return;
    }
    _connect();
  }

  void _connect() {
    setState(() {
      _phase = _Phase.connecting;
      _error = null;
    });

    _socket.connect(token: ApiService.authToken);

    _socket.onConnect(() {
      if (!mounted) return;
      setState(() => _phase = _Phase.waiting);
      // La partie courante prime : après une revanche, `_gameId` a changé et
      // ne correspond plus au code passé à l'ouverture de l'écran.
      final id = _gameId ?? widget.gameId;
      if (id == null) {
        _createGame();
      } else {
        _gameId = id;
        _joinGame(id);
      }
    });

    _socket.onGameState(_applyState);
    _socket.onPlayerJoined((_) {
      // Seule l'attente d'un adversaire a besoin de resynchroniser : pendant
      // une partie (ou une revanche), l'état arrive déjà par `game_state`.
      if (_phase != _Phase.waiting) return;
      final id = _gameId;
      if (id != null) _socket.syncGame(id);
    });
    _socket.onGameError(_onGameError);
    _socket.onGameOver((data) {
      final id = _gameId;
      if (id != null) _socket.syncGame(id);
    });
    _socket.onRematchCreated(_onRematchCreated);
    _socket.onGameExpired(_onGameExpired);
    _socket.onDisconnect(() {
      if (!mounted) return;
      setState(() => _error = 'Connexion perdue. Reconnexion…');
      // Une reconnexion Socket.IO relance `onConnect`, qui resynchronise.
    });
  }

  void _createGame() {
    _socket.createGame(
      gameType: 'chess',
      perMoveMs: widget.perMoveMs,
      onResult: (response) {
        if (!mounted) return;
        if (response['success'] != true) {
          _fail(response);
          return;
        }
        final game = Map<String, dynamic>.from(response['game'] as Map);
        _gameId = game['gameId'] as String?;
        _applyState(game);
      },
    );
  }

  void _joinGame(String id) {
    _socket.joinGame(
      id,
      onResult: (response) {
        if (!mounted) return;
        if (response['success'] != true) {
          _fail(response);
          return;
        }
        _applyState(Map<String, dynamic>.from(response['game'] as Map));
      },
    );
  }

  void _fail(Map<String, dynamic> response) {
    final code = response['code'];
    setState(() {
      _error =
          response['message'] as String? ?? 'Action refusée par le serveur.';
      _phase = code == 'auth_required' ? _Phase.unauthenticated : _Phase.failed;
    });
  }

  void _onGameError(Map<String, dynamic> data) {
    if (!mounted) return;
    // Un coup refusé signifie que notre plateau a divergé : on redemande
    // l'état au serveur au lieu de continuer sur une position fausse.
    final id = _gameId;
    if (id != null) _socket.syncGame(id);
    _toast(data['message'] as String? ?? 'Action refusée.');
  }

  void _onGameExpired(Map<String, dynamic> data) {
    if (!mounted) return;
    if (_phase != _Phase.waiting) return;
    setState(() {
      _phase = _Phase.failed;
      _error =
          data['message'] as String? ??
          "La partie a expiré : aucun adversaire ne l'a rejointe.";
    });
  }

  void _onRematchCreated(Map<String, dynamic> data) {
    final newId = data['rematchGameId'];
    if (!mounted || newId is! String || newId.isEmpty || newId == _gameId) {
      return;
    }
    _joinRematch(newId);
  }

  void _joinRematch(String newId) {
    _socket.joinGame(
      newId,
      onResult: (response) {
        if (!mounted) return;
        if (response['success'] != true) {
          _fail(response);
          return;
        }
        _startRematch(Map<String, dynamic>.from(response['game'] as Map));
      },
    );
  }

  void _startRematch(Map<String, dynamic> state) {
    if (!mounted) return;
    final nextId = state['gameId'];
    if (nextId is String && nextId == _gameId && _phase == _Phase.playing) {
      return;
    }
    _closeResultDialog();
    _resultShown = false;
    _rematchRequested = false;
    _outcome = null;
    _drawOffer = null;
    _moves = const [];
    _applyState(state);
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }

  // ---------------------------------------------------------------------
  // Application de l'état serveur
  // ---------------------------------------------------------------------

  void _applyState(Map<String, dynamic> state) {
    if (!mounted) return;
    if (state['gameType'] != null && state['gameType'] != 'chess') return;

    final rawCells = state['cells'];
    if (rawCells is! List || rawCells.length != 64) return;
    final cells = rawCells
        .map<String?>((cell) => cell is String ? cell : null)
        .toList(growable: false);

    final moves = <Map<String, dynamic>>[];
    final rawMoves = state['legalMoves'];
    if (rawMoves is List) {
      for (final raw in rawMoves) {
        if (raw is! Map) continue;
        final move = Map<String, dynamic>.from(raw);
        if (move['from'] is int && move['to'] is int) moves.add(move);
      }
    }

    final history = <Map<String, dynamic>>[];
    final rawHistory = state['moves'] ?? state['history'];
    if (rawHistory is List) {
      for (final raw in rawHistory) {
        if (raw is Map) history.add(Map<String, dynamic>.from(raw));
      }
    }

    final players = state['players'] is Map
        ? Map<String, dynamic>.from(state['players'] as Map)
        : const <String, dynamic>{};
    final me = ApiService.userId;
    final mySide = players['white'] == me
        ? 'white'
        : players['black'] == me
        ? 'black'
        : null;

    final serverTime = state['serverTime'];
    if (serverTime is num) {
      _serverOffsetMs =
          serverTime.toInt() - DateTime.now().millisecondsSinceEpoch;
    }
    final deadline = state['deadlineAt'];
    _deadlineAt = deadline is num ? deadline.toInt() : null;

    final status = state['status'] as String?;
    final played = players['white'] != null && players['black'] != null;
    final nextGameId = state['gameId'] as String? ?? _gameId;
    final isNewGame =
        nextGameId != null && _gameId != null && nextGameId != _gameId;
    final rawOffer = state['drawOffer'];
    final drawOffer = rawOffer is Map
        ? Map<String, dynamic>.from(rawOffer)
        : null;

    final previousOffer = _drawOffer;
    final previousMoveCount = _moves.length;

    setState(() {
      _state = state;
      _gameId = nextGameId;
      _cells = cells;
      _sideToMove = state['sideToMove'] == 'black' ? 'black' : 'white';
      _legalMoves = moves;
      _moves = history;
      _lastMove = state['lastMove'] is Map
          ? Map<String, dynamic>.from(state['lastMove'] as Map)
          : null;
      _outcome = state['outcome'] is Map
          ? Map<String, dynamic>.from(state['outcome'] as Map)
          : null;
      _drawOffer = drawOffer;
      _inCheck = state['check'] == true;
      _mySide = mySide;
      _error = null;
      _phase = switch (status) {
        'finished' => _Phase.over,
        'playing' => _Phase.playing,
        _ => played ? _Phase.playing : _Phase.waiting,
      };
      if (isNewGame) {
        _resultShown = false;
        _rematchRequested = false;
      }
    });

    _startCountdown();

    if (_phase == _Phase.over) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _showResult());
      return;
    }

    if (drawOffer == null) {
      if (_drawDialogOpen) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _closeDrawDialog());
      }
      if (previousOffer != null &&
          previousOffer['by'] == me &&
          previousMoveCount == history.length) {
        // Proposition retirée sans coup joué : l'adversaire l'a refusée.
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _toast('Proposition de nulle refusée.'),
        );
      }
      return;
    }

    if (drawOffer['by'] != me) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _promptDrawOffer());
    }
  }

  void _startCountdown() {
    _ticker?.cancel();
    _updateCountdown();
    if (_phase != _Phase.playing) return;
    _ticker = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!mounted) return;
      _updateCountdown();
    });
  }

  void _updateCountdown() {
    final deadline = _deadlineAt;
    if (deadline == null) {
      if (_countdown.isNotEmpty) setState(() => _countdown = '');
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch + _serverOffsetMs;
    final remaining = (deadline - now).clamp(0, 24 * 3600 * 1000);
    final seconds = (remaining / 1000).ceil();
    final label =
        '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
    if (label != _countdown) setState(() => _countdown = label);
  }

  // ---------------------------------------------------------------------
  // Actions
  // ---------------------------------------------------------------------

  void _sendMove(int from, int to, String? promotion) {
    final id = _gameId;
    if (id == null) return;
    _socket.sendChessMove(
      id,
      from: from,
      to: to,
      promotion: promotion,
      onResult: (response) {
        if (!mounted) return;
        if (response['success'] != true) {
          // Refus (coup illégal, temps écoulé…) : on se resynchronise.
          _socket.syncGame(id);
        }
      },
    );
  }

  void _offerDraw() {
    final id = _gameId;
    if (id == null) return;
    _socket.offerDraw(
      id,
      onResult: (response) {
        if (!mounted) return;
        if (response['success'] != true) {
          _toast(response['message'] as String? ?? 'Proposition impossible.');
          _socket.syncGame(id);
        }
      },
    );
  }

  void _closeDrawDialog() {
    final ctx = _drawDialogContext;
    _drawDialogContext = null;
    _drawDialogOpen = false;
    if (ctx != null && Navigator.of(ctx).canPop()) {
      Navigator.of(ctx).pop();
    }
  }

  void _answerDrawDialog(BuildContext ctx, bool accept) {
    // On oublie le contexte avant de fermer : une diffusion serveur arrivant
    // entre-temps ne doit pas tenter de fermer une seconde fois la boîte.
    if (_drawDialogContext == ctx) _drawDialogContext = null;
    _drawDialogOpen = false;
    Navigator.of(ctx).pop(accept);
  }

  Future<void> _promptDrawOffer() async {
    if (!mounted || _drawDialogOpen || _phase != _Phase.playing) return;
    final offer = _drawOffer;
    if (offer == null || offer['by'] == ApiService.userId) return;

    _drawDialogOpen = true;
    final accept = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        _drawDialogContext = ctx;
        // Répondre est obligatoire : une offre sans réponse resterait bloquée
        // côté serveur (le proposeur ne peut pas la retirer lui-même).
        return PopScope(
          canPop: false,
          child: AlertDialog(
            icon: const Icon(Icons.handshake_outlined, size: 36),
            title: const Text('Proposition de nulle'),
            content: const Text(
              "Votre adversaire propose la partie nulle. L'acceptez-vous ?",
            ),
            actions: [
              TextButton(
                onPressed: () => _answerDrawDialog(ctx, false),
                child: const Text('Refuser'),
              ),
              FilledButton(
                onPressed: () => _answerDrawDialog(ctx, true),
                child: const Text('Accepter'),
              ),
            ],
          ),
        );
      },
    );
    _drawDialogContext = null;
    _drawDialogOpen = false;
    if (!mounted || accept == null) return;

    final id = _gameId;
    if (id == null) return;
    _socket.respondDraw(
      id,
      accept: accept,
      onResult: (response) {
        if (!mounted) return;
        if (response['success'] != true) {
          _socket.syncGame(id);
        }
      },
    );
  }

  void _requestRematch() {
    final id = _gameId;
    if (id == null) return;
    _closeResultDialog();
    setState(() => _rematchRequested = true);
    _socket.rematch(
      id,
      onResult: (response) {
        if (!mounted) return;
        final game = response['game'];
        if (response['success'] == true && game is Map) {
          _startRematch(Map<String, dynamic>.from(game));
        } else {
          setState(() => _rematchRequested = false);
          _toast(response['message'] as String? ?? 'Revanche indisponible.');
        }
      },
    );
  }

  void _cancelWaiting() {
    final id = _gameId;
    if (id == null) return;
    _socket.leaveGame(
      id,
      onResult: (response) {
        if (!mounted) return;
        if (response['success'] == true) {
          Navigator.of(context).maybePop();
        } else {
          setState(
            () => _error =
                response['message'] as String? ?? 'Annulation impossible.',
          );
        }
      },
    );
  }

  Future<void> _resign() async {
    final id = _gameId;
    if (id == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Abandonner la partie ?'),
        content: const Text('La victoire sera donnée à votre adversaire.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Continuer'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Abandonner'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    _socket.resign(
      id,
      onResult: (response) {
        if (!mounted) return;
        if (response['success'] == true) {
          Navigator.of(context).pop();
        } else {
          _fail(response);
        }
      },
    );
  }

  (String, String, String?) _resultInfo() {
    final outcome = _outcome ?? const <String, dynamic>{};
    final status = outcome['status'] as String?;
    final reason = outcome['reason'] as String?;
    final winner = status == 'whiteWins'
        ? 'white'
        : status == 'blackWins'
        ? 'black'
        : null;
    final (white, black) = _names();
    final title = switch (status) {
      'whiteWins' => 'Les blancs gagnent',
      'blackWins' => 'Les noirs gagnent',
      'draw' => 'Partie nulle',
      _ => 'Partie terminée',
    };
    final detail = _reasonLabels[reason] ?? '';
    final who = winner == null
        ? ''
        : '\n${winner == 'white' ? white : black} l\'emporte.';
    return (title, '$detail$who', status);
  }

  String _footerStatus() {
    if (_rematchRequested) {
      return "Revanche proposée — en attente de l'adversaire…";
    }
    final (title, detail, _) = _resultInfo();
    final summary = detail.replaceAll('\n', ' ').trim();
    return summary.isEmpty ? title : '$title — $summary';
  }

  void _closeResultDialog() {
    final ctx = _resultDialogContext;
    _resultDialogContext = null;
    if (ctx != null && Navigator.of(ctx).canPop()) {
      Navigator.of(ctx).pop();
    }
  }

  void _showResult() {
    if (_resultShown || !mounted || _phase != _Phase.over) return;
    _closeDrawDialog();
    _resultShown = true;

    final (title, body, status) = _resultInfo();
    final players = _state?['players'];
    final canRematch =
        players is Map && players['white'] != null && players['black'] != null;

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        _resultDialogContext = ctx;
        return AlertDialog(
          icon: Icon(
            status == 'draw' ? Icons.handshake : Icons.emoji_events,
            size: 40,
            color: Colors.amber.shade700,
          ),
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () {
                _resultDialogContext = null;
                Navigator.of(ctx).pop();
                Navigator.of(context).maybePop();
              },
              child: const Text('Quitter'),
            ),
            if (canRematch)
              FilledButton.icon(
                onPressed: _requestRematch,
                icon: const Icon(Icons.replay, size: 18),
                label: const Text('Revanche'),
              ),
          ],
        );
      },
    ).whenComplete(() {
      _resultDialogContext = null;
    });
  }

  (String, String) _names() {
    final players = _state?['players'];
    final map = players is Map ? players : const {};
    final me = ApiService.userId;
    String label(dynamic player, String fallback) {
      if (player == null) return fallback;
      return player == me ? 'Vous' : 'Adversaire';
    }

    return (label(map['white'], 'Blancs'), label(map['black'], 'Noirs'));
  }

  // ---------------------------------------------------------------------
  // Interface
  // ---------------------------------------------------------------------

  @override
  void dispose() {
    _ticker?.cancel();
    _socket.clearHandlers(_events);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_phase == _Phase.connecting ||
        _phase == _Phase.waiting ||
        _phase == _Phase.unauthenticated ||
        _phase == _Phase.failed) {
      return _statusScaffold();
    }

    final (white, black) = _names();
    final playing = _phase == _Phase.playing;
    return PopScope(
      // Une partie en cours ne se quitte pas par mégarde : le retour propose
      // l'abandon. Une fois la partie finie, le retour est libre.
      canPop: !playing,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        await _resign();
      },
      child: ChessBoardScreen(
        title: 'Échecs',
        cells: _cells,
        sideToMove: _sideToMove,
        mySide: _mySide,
        legalMoves: _legalMoves,
        moves: _moves,
        lastMove: _lastMove,
        inCheck: _inCheck,
        enabled: playing,
        playerNames: (white, black),
        onMove: _sendMove,
        header: _header(),
        whiteClock: playing && _sideToMove == 'white' ? _countdown : null,
        blackClock: playing && _sideToMove == 'black' ? _countdown : null,
        footerText: _phase == _Phase.over ? _footerStatus() : null,
      ),
    );
  }

  Widget _header() {
    final playing = _phase == _Phase.playing;
    final myId = ApiService.userId;
    final offer = _drawOffer;
    final myOfferPending = offer != null && offer['by'] == myId;
    final opponentOfferPending = offer != null && offer['by'] != myId;
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      color: theme.colorScheme.surfaceContainerHighest,
      child: Row(
        children: [
          Icon(
            _socket.isConnected ? Icons.wifi : Icons.wifi_off,
            size: 16,
            color: _socket.isConnected ? Colors.green.shade700 : Colors.red,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              'Partie ${_gameId ?? ''}',
              style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (myOfferPending)
            Padding(
              padding: const EdgeInsets.only(left: 6, right: 4),
              child: Text(
                'Nulle proposée…',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: theme.colorScheme.primary,
                ),
              ),
            )
          else if (playing)
            IconButton(
              tooltip: 'Proposer la nulle',
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
              onPressed: opponentOfferPending ? null : _offerDraw,
              icon: const Icon(Icons.handshake_outlined, size: 20),
            ),
          if (playing)
            IconButton(
              tooltip: 'Abandonner',
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
              onPressed: _resign,
              icon: const Icon(Icons.flag_outlined, size: 20),
            ),
        ],
      ),
    );
  }

  Widget _statusScaffold() {
    if (_phase == _Phase.unauthenticated) {
      return Scaffold(
        appBar: AppBar(title: const Text('Échecs')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Connectez-vous pour jouer en ligne.\n'
              'Le serveur doit pouvoir identifier le joueur pour arbitrer la partie.',
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    }

    if (_phase == _Phase.failed) {
      return Scaffold(
        appBar: AppBar(title: const Text('Échecs')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.error_outline, size: 48, color: Colors.red),
                const SizedBox(height: 12),
                Text(
                  _error ?? 'Impossible de rejoindre la partie.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () {
                    setState(() {
                      _error = null;
                      _phase = _Phase.connecting;
                    });
                    _connect();
                  },
                  child: const Text('Réessayer'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final waitingOpponent = _phase == _Phase.waiting;
    return Scaffold(
      appBar: AppBar(title: const Text('Échecs')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 24),
              Text(
                waitingOpponent
                    ? 'En attente d\'un adversaire…'
                    : 'Connexion au serveur…',
                style: const TextStyle(fontSize: 16),
              ),
              if (_gameId != null) ...[
                const SizedBox(height: 24),
                const Text(
                  'Code de la partie',
                  style: TextStyle(color: Colors.grey),
                ),
                const SizedBox(height: 4),
                SelectableText(
                  _gameId!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                TextButton.icon(
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: _gameId!));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Code copié.')),
                    );
                  },
                  icon: const Icon(Icons.copy, size: 16),
                  label: const Text('Copier le code'),
                ),
              ],
              if (waitingOpponent && _gameId != null) ...[
                const SizedBox(height: 4),
                TextButton.icon(
                  onPressed: _cancelWaiting,
                  icon: const Icon(Icons.close, size: 16),
                  label: const Text('Annuler la partie'),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 16),
                Text(_error!, style: const TextStyle(color: Colors.red)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
