import 'package:socket_io_client/socket_io_client.dart' as io;

import 'services/server_settings.dart';

/// Client temps réel WinnerLife.
///
/// Depuis l'ajout de l'autorité de jeu, le serveur ne relaie plus les coups :
/// il les valide. Ce service ne fait donc qu'envoyer des intentions et
/// recevoir l'état décidé par le serveur — il ne décide jamais du résultat
/// d'une partie.
///
/// Le jeton de session est transmis à la connexion : c'est lui qui identifie
/// le joueur. Un identifiant envoyé dans le corps d'un événement est ignoré.
class SocketService {
  static final SocketService _instance = SocketService._internal();
  factory SocketService() => _instance;
  SocketService._internal();

  /// Serveur Socket.IO du backend WinnerLife (même hôte que l'API HTTP).
  ///
  /// L'adresse suit [ServerSettings] : elle peut être changée dans
  /// l'application sans recompiler.
  static String get serverUrl => ServerSettings.socketUrl;

  io.Socket? _socket;

  io.Socket? get socket => _socket;

  bool get isConnected => _socket?.connected ?? false;

  /// Ouvre une connexion authentifiée. Rappeler [connect] ferme la précédente.
  void connect({String? token}) {
    disconnect();
    _socket = io.io(serverUrl, <String, dynamic>{
      'transports': ['websocket'],
      'autoConnect': false,
      // Le jeton identifie le joueur dès la connexion : le serveur n'accorde
      // aucune action de jeu à un socket anonyme.
      'auth': {'token': token ?? ''},
    });
    _socket!.connect();
  }

  // ---------------------------------------------------------------------
  // Envoi
  // ---------------------------------------------------------------------

  /// Crée une partie (le créateur joue les blancs).
  void createGame({
    String? opponentId,
    String? gameType,
    int? perMoveMs,
    void Function(Map<String, dynamic> response)? onResult,
  }) {
    _emitWithAck('game_create', {
      'opponentId': ?opponentId,
      'gameType': ?gameType,
      'perMoveMs': ?perMoveMs,
    }, onResult);
  }

  /// Rejoint une partie existante. Idempotent : se reconnecter ne change pas
  /// de camp.
  void joinGame(
    String gameId, {
    void Function(Map<String, dynamic>)? onResult,
  }) {
    _emitWithAck('game_join', {'gameId': gameId}, onResult);
  }

  /// Demande l'état courant (après une coupure réseau, par exemple).
  void syncGame(
    String gameId, {
    void Function(Map<String, dynamic>)? onResult,
  }) {
    _emitWithAck('game_sync', {'gameId': gameId}, onResult);
  }

  /// Propose un coup d'échecs. Le serveur valide départ, arrivée et promotion.
  void sendChessMove(
    String gameId, {
    required int from,
    required int to,
    String? promotion,
    void Function(Map<String, dynamic>)? onResult,
  }) {
    _emitWithAck('game_move', {
      'gameId': gameId,
      'move': {'from': from, 'to': to, 'promotion': ?promotion},
    }, onResult);
  }

  /// Propose la nulle : le serveur enregistre l'offre et la diffuse.
  void offerDraw(
    String gameId, {
    void Function(Map<String, dynamic>)? onResult,
  }) {
    _emitWithAck('game_draw', {'gameId': gameId, 'action': 'offer'}, onResult);
  }

  /// Répond à une proposition de nulle : accepte ou refuse.
  void respondDraw(
    String gameId, {
    required bool accept,
    void Function(Map<String, dynamic>)? onResult,
  }) {
    _emitWithAck('game_draw', {
      'gameId': gameId,
      'action': accept ? 'accept' : 'decline',
    }, onResult);
  }

  void resign(String gameId, {void Function(Map<String, dynamic>)? onResult}) {
    _emitWithAck('game_resign', {'gameId': gameId}, onResult);
  }

  /// Demande une revanche : nouvelle partie, couleurs inversées.
  void rematch(String gameId, {void Function(Map<String, dynamic>)? onResult}) {
    _emitWithAck('game_rematch', {'gameId': gameId}, onResult);
  }

  /// Annule une partie encore en attente d'adversaire.
  void leaveGame(
    String gameId, {
    void Function(Map<String, dynamic>)? onResult,
  }) {
    _emitWithAck('game_leave', {'gameId': gameId}, onResult);
  }

  // ---------------------------------------------------------------------
  // Aviator (temps réel)
  // ---------------------------------------------------------------------

  /// Abonne le socket à la salle Aviator : l'état courant est renvoyé
  /// immédiatement puis poussé à chaque transition, mise et encaissement.
  void subscribeAviator({void Function(Map<String, dynamic>)? onResult}) {
    _emitWithAck('aviator_subscribe', const <String, dynamic>{}, onResult);
  }

  /// Quitte la salle Aviator (le polling HTTP reste un secours).
  void unsubscribeAviator({void Function(Map<String, dynamic>)? onResult}) {
    _emitWithAck('aviator_unsubscribe', const <String, dynamic>{}, onResult);
  }

  void _emitWithAck(
    String event,
    Map<String, dynamic> payload,
    void Function(Map<String, dynamic>)? onResult,
  ) {
    final socket = _socket;
    if (socket == null) {
      onResult?.call({
        'success': false,
        'code': 'socket_down',
        'message': 'Connexion au serveur indisponible.',
      });
      return;
    }
    socket.emitWithAck(
      event,
      payload,
      ack: (dynamic data) {
        if (data is Map) {
          onResult?.call(Map<String, dynamic>.from(data));
        } else {
          onResult?.call({
            'success': false,
            'message': 'Réponse invalide du serveur.',
          });
        }
      },
    );
  }

  // ---------------------------------------------------------------------
  // Réception
  // ---------------------------------------------------------------------

  /// État complet de la partie, décidé par le serveur.
  void onGameState(void Function(Map<String, dynamic> state) handler) =>
      _on('game_state', handler);

  /// Un coup a été validé et appliqué.
  void onMovePlayed(void Function(Map<String, dynamic> data) handler) =>
      _on('move_played', handler);

  /// Fin de partie (résultat officiel).
  void onGameOver(void Function(Map<String, dynamic> data) handler) =>
      _on('game_over', handler);

  /// Refus d'une action (coup illégal, pas votre tour, non authentifié…).
  void onGameError(void Function(Map<String, dynamic> data) handler) =>
      _on('game_error', handler);

  /// Un adversaire a rejoint le salon.
  void onPlayerJoined(void Function(Map<String, dynamic> data) handler) =>
      _on('player_joined', handler);

  /// Une revanche a été créée : contient `rematchGameId`.
  void onRematchCreated(void Function(Map<String, dynamic> data) handler) =>
      _on('rematch_created', handler);

  /// La partie en attente a expiré ou a été annulée.
  void onGameExpired(void Function(Map<String, dynamic> data) handler) =>
      _on('game_expired', handler);

  /// État Aviator poussé par le serveur (public + `myBet` et `balanceGNF`
  /// personnalisés quand le jeton est valide).
  void onAviatorState(void Function(Map<String, dynamic> state) handler) =>
      _on('aviator_state', handler);

  /// Erreur de la salle Aviator (le secours HTTP prend le relais).
  void onAviatorError(void Function(Map<String, dynamic> data) handler) =>
      _on('aviator_error', handler);

  void onConnect(void Function() handler) {
    _socket?.on('connect', (_) => handler());
  }

  void onDisconnect(void Function() handler) {
    _socket?.on('disconnect', (_) => handler());
  }

  void _on(String event, void Function(Map<String, dynamic>) handler) {
    _socket?.on(event, (dynamic data) {
      if (data is Map) handler(Map<String, dynamic>.from(data));
    });
  }

  /// Retire les abonnements d'un écran avant de le quitter.
  void clearHandlers(List<String> events) {
    for (final event in events) {
      _socket?.off(event);
    }
  }

  void disconnect() {
    _socket?.disconnect();
    _socket?.dispose();
    _socket = null;
  }
}
