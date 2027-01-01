import 'dart:convert';

import 'package:http/http.dart' as http;

import 'services/server_settings.dart';
import 'services/session_service.dart';

/// Accès à l'API WinnerLife.
///
/// Toutes les opérations d'argent passent par le serveur : l'application ne
/// décide jamais d'un solde. Le jeton renvoyé par la connexion e-mail est exigé
/// par chaque appel (en-tête `Authorization: Bearer …`).
class ApiService {
  /// Chemin officiel de l'API (le backend est monté sous `/api`).
  ///
  /// L'adresse vient de [ServerSettings] : valeur du build, remplaçable par le
  /// joueur dans l'application quand son réseau change.
  static String get baseUrl => ServerSettings.apiBaseUrl;

  static const Duration _timeout = Duration(seconds: 20);

  /// Jeton de session, obtenu par [verifyCode].
  static String? authToken;

  /// Identifiant du joueur connecté.
  static String? userId;

  /// Nom affiché du joueur connecté.
  static String displayName = '';

  /// Numéro de téléphone du joueur connecté.
  static String phone = '';

  /// Adresse e-mail de connexion du joueur (nouvelle authentification).
  static String email = '';

  static bool get isAuthenticated => authToken != null && userId != null;

  static Map<String, String> _headers({String? idempotencyKey}) => {
    'Content-Type': 'application/json',
    if (authToken != null) 'Authorization': 'Bearer $authToken',
    'Idempotency-Key': ?idempotencyKey,
  };

  /// Clé d'idempotence : deux clics sur « Valider » ne doivent produire
  /// qu'un seul débit. La clé doit être créée une fois par action utilisateur.
  static String newIdempotencyKey(String prefix) =>
      '$prefix-${DateTime.now().microsecondsSinceEpoch}';

  // ---------------------------------------------------------------------
  // Session locale
  // ---------------------------------------------------------------------

  /// Recharge la session enregistrée sur l'appareil, si elle existe.
  ///
  /// Appelée une seule fois au démarrage. Une erreur de stockage local ne doit
  /// pas bloquer l'application : on repart simplement sur l'écran de connexion.
  static Future<void> restoreSession() async {
    final session = await SessionService.restore();
    if (session == null) return;
    authToken = session.token;
    userId = session.userId;
    displayName = session.displayName;
    phone = session.phone;
    email = session.email;
  }

  static Future<void> _persistSession() async {
    final token = authToken;
    final id = userId;
    if (token == null || id == null) return;
    await SessionService.save(
      SessionData(
        token: token,
        userId: id,
        displayName: displayName,
        phone: phone,
        email: email,
      ),
    );
  }

  /// Ferme la session : efface immédiatement le jeton de l'appareil et
  /// révoque le jeton côté serveur (au mieux, si le réseau répond).
  ///
  /// La révocation serveur garantit qu'une copie du jeton dérobée avant la
  /// déconnexion cesse d'être utilisable.
  static Future<void> logout() async {
    final token = authToken;
    _clearLocalSession();
    if (token != null && token.isNotEmpty) {
      try {
        await http
            .post(
              Uri.parse('$baseUrl/auth/logout'),
              headers: {
                'Content-Type': 'application/json',
                'Authorization': 'Bearer $token',
              },
            )
            .timeout(const Duration(seconds: 5));
      } catch (_) {
        // Hors ligne : le jeton local est déjà effacé et le jeton serveur
        // expirera de lui-même (30 jours) ou sera remplacé à la reconnexion.
      }
    }
    await SessionService.clear();
  }

  static void _clearLocalSession() {
    authToken = null;
    userId = null;
    displayName = '';
    phone = '';
    email = '';
  }

  /// Le serveur a refusé le jeton (expiré ou révoqué) : on purge la session
  /// locale pour revenir proprement à l'écran de connexion.
  static Future<void> _handleExpiredSession() async {
    _clearLocalSession();
    await SessionService.clear();
  }

  // ---------------------------------------------------------------------
  // Authentification
  // ---------------------------------------------------------------------

  /// Configuration publique de la connexion (SMS actif ou non).
  static Future<Map<String, dynamic>> fetchAuthConfig() => _get('/auth/config');

  /// Réglages publics de l'application : maintenance, annonce et jeux actifs.
  static Future<Map<String, dynamic>> fetchPublicSettings() =>
      _get('/settings/public');

  /// Statistiques publiques réelles (joueurs, paris, gains, derniers gagnants).
  /// Le serveur seul calcule ces chiffres ; en cas d'échec la réponse contient
  /// `success: false` et les écrans n'affichent aucune preuve sociale.
  static Future<Map<String, dynamic>> fetchPublicStats() =>
      _get('/stats/public');

  /// Publicités actives (image et texte) gérées depuis Gestion WinnerLife.
  /// Le serveur ne renvoie que les publicités activées, triées par ordre.
  static Future<Map<String, dynamic>> fetchAds() => _get('/ads');

  /// Demande un code de connexion par e-mail.
  static Future<Map<String, dynamic>> requestEmailCode(String address) =>
      _post('/auth/request-email-code', {'email': address.trim()});

  /// Valide le code reçu par e-mail et ouvre la session.
  static Future<Map<String, dynamic>> verifyEmailCode(
    String address,
    String code,
  ) async {
    final response = await _post('/auth/verify-email-code', {
      'email': address.trim(),
      'code': code.trim(),
    });
    if (response['success'] == true) {
      authToken = response['token'] as String?;
      userId = response['userId'] as String?;
      displayName = (response['displayName'] as String?) ?? '';
      email = (response['email'] as String?) ?? address.trim();
      final phoneNumber = response['phone'];
      if (phoneNumber is String && phoneNumber.isNotEmpty) {
        phone = phoneNumber;
      }
      await _persistSession();
    }
    return response;
  }

  /// Échange un jeton d'identité Firebase contre une session WinnerLife.
  ///
  /// Le backend vérifie la signature, le projet, l'expiration et l'adresse
  /// vérifiée avant de créer la session. Tant que Firebase n'est pas configuré
  /// côté serveur, cette méthode est inutilisée et l'OTP reste le chemin actif.
  static Future<Map<String, dynamic>> loginWithFirebase(String idToken) async {
    final response = await _post('/auth/firebase', {'idToken': idToken});
    if (response['success'] == true) {
      authToken = response['token'] as String?;
      userId = response['userId'] as String?;
      displayName = (response['displayName'] as String?) ?? '';
      final address = response['email'];
      if (address is String) email = address;
      final phoneNumber = response['phone'];
      if (phoneNumber is String && phoneNumber.isNotEmpty) {
        phone = phoneNumber;
      }
      await _persistSession();
    }
    return response;
  }

  /// Demande un code de connexion / inscription par téléphone (Sakitoo SMS).
  ///
  /// Le backend envoie le SMS et renvoie `challengeId` ; le numéro normalisé
  /// est dans `phone`, la durée de validité dans `expiresIn`.
  static Future<Map<String, dynamic>> requestPhoneCode(String phoneNumber) =>
      _post('/auth/phone/request-code', {'phone': phoneNumber.trim()});

  /// Vérifie le code SMS auprès du backend et ouvre la session.
  ///
  /// Un numéro sans compte en crée un automatiquement (`isNewAccount: true`).
  static Future<Map<String, dynamic>> verifyPhoneCode(
    String challengeId,
    String code,
  ) async {
    final response = await _post('/auth/phone/verify-code', {
      'challengeId': challengeId,
      'code': code.trim(),
    });
    if (response['success'] == true) {
      authToken = response['token'] as String?;
      userId = response['userId'] as String?;
      displayName = (response['displayName'] as String?) ?? '';
      final linkedPhone = response['phone'];
      phone = linkedPhone is String ? linkedPhone : '';
      final address = response['email'];
      email = address is String ? address : '';
      await _persistSession();
    }
    return response;
  }

  /// Demande un code SMS pour rattacher un numéro au compte connecté.
  static Future<Map<String, dynamic>> requestPhoneLinkCode(
    String phoneNumber,
  ) => _post('/auth/phone/link/request-code', {'phone': phoneNumber.trim()});

  /// Valide le code SMS et rattache le numéro au compte connecté.
  static Future<Map<String, dynamic>> verifyPhoneLinkCode(
    String challengeId,
    String code,
  ) async {
    final response = await _post('/auth/phone/link/verify-code', {
      'challengeId': challengeId,
      'code': code.trim(),
    });
    if (response['success'] == true) {
      final linkedPhone = response['phone'];
      if (linkedPhone is String && linkedPhone.isNotEmpty) {
        phone = linkedPhone;
      }
      final address = response['email'];
      if (address is String && address.isNotEmpty) email = address;
      await _persistSession();
    }
    return response;
  }

  /// Demande un code par e-mail pour rattacher une adresse au compte connecté.
  static Future<Map<String, dynamic>> requestEmailLinkCode(String address) =>
      _post('/auth/email/link/request-code', {'email': address.trim()});

  /// Valide le code reçu par e-mail et rattache l'adresse au compte connecté.
  static Future<Map<String, dynamic>> verifyEmailLinkCode(
    String address,
    String code,
  ) async {
    final response = await _post('/auth/email/link/verify-code', {
      'email': address.trim(),
      'code': code.trim(),
    });
    if (response['success'] == true) {
      final linkedEmail = response['email'];
      if (linkedEmail is String && linkedEmail.isNotEmpty) {
        email = linkedEmail;
      }
      await _persistSession();
    }
    return response;
  }

  /// Demande un code de connexion par SMS (conservé mais désactivé).
  static Future<Map<String, dynamic>> requestCode(String phoneNumber) =>
      _post('/auth/request-code', {'phone': phoneNumber.trim()});

  /// Valide le code SMS et ouvre la session. En cas de succès, [authToken] et
  /// [userId] sont renseignés puis conservés sur l'appareil.
  static Future<Map<String, dynamic>> verifyCode(
    String phoneNumber,
    String code,
  ) async {
    final response = await _post('/auth/verify-code', {
      'phone': phoneNumber.trim(),
      'code': code.trim(),
    });
    if (response['success'] == true) {
      authToken = response['token'] as String?;
      userId = response['userId'] as String?;
      displayName = (response['displayName'] as String?) ?? '';
      phone = phoneNumber.trim();
      await _persistSession();
    }
    return response;
  }

  /// Profil du joueur connecté : nom, e-mail, téléphone et solde réels.
  static Future<Map<String, dynamic>> fetchProfile() async {
    if (!isAuthenticated) {
      return const {'success': false, 'error': 'Vous n\'êtes pas connecté.'};
    }
    final response = await _get('/me');
    if (response['success'] == true) {
      final name = response['displayName'];
      final phoneNumber = response['phone'];
      final address = response['email'];
      var changed = false;
      if (name is String && name.isNotEmpty && name != displayName) {
        displayName = name;
        changed = true;
      }
      if (phoneNumber is String &&
          phoneNumber.isNotEmpty &&
          phoneNumber != phone) {
        phone = phoneNumber;
        changed = true;
      }
      if (address is String && address.isNotEmpty && address != email) {
        email = address;
        changed = true;
      }
      if (changed) await _persistSession();
    }
    return response;
  }

  // ---------------------------------------------------------------------
  // Portefeuille
  // ---------------------------------------------------------------------

  /// Solde du joueur connecté, ou null si l'API ne répond pas.
  ///
  /// Renvoyer null (et non un faux montant) est délibéré : un solde inventé
  /// ferait croire à de l'argent disponible.
  static Future<int?> getBalance() async {
    final id = userId;
    if (!isAuthenticated || id == null) return null;
    final response = await _get('/wallet/$id');
    if (response['success'] != true) return null;
    final value = response['balanceGNF'];
    if (value is num) return value.toInt();
    return int.tryParse('$value');
  }

  /// Journal des mouvements du portefeuille (dépôts, retraits, inscriptions).
  static Future<Map<String, dynamic>> fetchTransactions() async {
    final id = userId;
    if (!isAuthenticated || id == null) {
      return const {
        'success': false,
        'error': 'Vous n\'êtes pas connecté.',
        'transactions': <Map<String, dynamic>>[],
      };
    }
    final response = await _get('/wallet/$id/transactions');
    final raw = response['transactions'];
    final transactions = raw is List
        ? raw
              .whereType<Map>()
              .map((item) => Map<String, dynamic>.from(item))
              .toList()
        : <Map<String, dynamic>>[];
    return {...response, 'transactions': transactions};
  }

  /// Retrouve une transaction du joueur par son identifiant dans l'historique
  /// (sert à actualiser le statut d'un dépôt automatique en attente).
  static Future<Map<String, dynamic>?> findWalletTransaction(
    String transactionId,
  ) async {
    final response = await fetchTransactions();
    if (response['success'] != true) return null;
    final raw = response['transactions'];
    if (raw is! List) return null;
    for (final item in raw) {
      if (item is Map && item['id'] == transactionId) {
        return Map<String, dynamic>.from(item);
      }
    }
    return null;
  }

  /// Enregistre une demande de dépôt Mobile Money.
  ///
  /// Le solde n'est PAS crédité immédiatement : le dépôt reste « en attente »
  /// jusqu'à confirmation du paiement. La réponse décrit le mode retenu :
  /// - flux manuel (repli) : `automatic: false` et `payment` (numéro marchand
  ///   et code USSD) ; l'identifiant de transaction est ensuite saisi via
  ///   [attachDepositReference] ;
  /// - flux automatique : `automatic: true`, `paymentStatus`, `paymentUrl`
  ///   (page de paiement sécurisée de l'opérateur), `paymentIntentId`,
  ///   `paymentReference`, `paymentExpiresAt`, `paymentInstructions` et
  ///   `paymentError` éventuel. Le backend crédite le portefeuille dès que
  ///   l'opérateur confirme (webhook signé ou rapprochement).
  static Future<Map<String, dynamic>> deposit({
    required int amountGNF,
    required String operator,
    required String phoneNumber,
    String? idempotencyKey,
  }) {
    return _post('/wallet/deposit', {
      'amountGNF': amountGNF,
      'operator': operator,
      'phoneNumber': phoneNumber,
    }, idempotencyKey: idempotencyKey);
  }

  /// Enregistre l'identifiant de la transaction Mobile Money d'un dépôt.
  ///
  /// Cet identifiant permet à l'administrateur de vérifier l'encaissement sur
  /// le compte marchand. Il ne remplace jamais le code secret de l'opérateur.
  static Future<Map<String, dynamic>> attachDepositReference({
    required String transactionId,
    required String reference,
  }) {
    return _post(
      '/wallet/deposits/${Uri.encodeComponent(transactionId)}/reference',
      {'reference': reference.trim()},
    );
  }

  /// Demande un retrait : les fonds sont retenus immédiatement.
  ///
  /// En flux automatique (`automatic: true`), la réponse contient
  /// `paymentStatus` (`processing`, `succeeded`, `manual_review`, ...),
  /// `paymentIntentId`, `paymentReference`, `paymentInstructions` et
  /// `paymentError` éventuel. Un refus définitif annule le retrait et
  /// recrédite le joueur (`newBalanceGNF` à jour).
  static Future<Map<String, dynamic>> withdraw({
    required int amountGNF,
    required String phoneNumber,
    String? idempotencyKey,
  }) {
    return _post('/wallet/withdraw', {
      'amountGNF': amountGNF,
      'phoneNumber': phoneNumber,
    }, idempotencyKey: idempotencyKey);
  }

  // ---------------------------------------------------------------------
  // Tournois
  // ---------------------------------------------------------------------

  /// Liste des tournois avec leurs nombres d'inscrits.
  static Future<Map<String, dynamic>> fetchTournaments() async {
    final response = await _get('/tournaments');
    final raw = response['tournaments'];
    final tournaments = raw is List
        ? raw
              .whereType<Map>()
              .map((item) => Map<String, dynamic>.from(item))
              .toList()
        : <Map<String, dynamic>>[];
    return {...response, 'tournaments': tournaments};
  }

  /// Détail d'un tournoi.
  static Future<Map<String, dynamic>> fetchTournament(String tournamentId) =>
      _get('/tournaments/${Uri.encodeComponent(tournamentId)}');

  /// Inscription à un tournoi : le serveur débite les frais et vérifie la
  /// place disponible.
  static Future<Map<String, dynamic>> joinTournament(
    String tournamentId, {
    String? idempotencyKey,
  }) {
    return _post(
      '/tournaments/${Uri.encodeComponent(tournamentId)}/join',
      const {},
      idempotencyKey: idempotencyKey,
    );
  }

  // ---------------------------------------------------------------------
  // Casino
  // ---------------------------------------------------------------------

  /// Configuration publique du casino (bornes de mise, payouts).
  static Future<Map<String, dynamic>> fetchCasinoConfig() =>
      _get('/casino/config');

  /// Joue un tour de roulette. `bets` place plusieurs jetons sur le tapis
  /// (`{ betType, betValue?, amountGNF }`) : un seul tirage les règle tous.
  /// Le format historique à un seul pari reste accepté pour compatibilité.
  static Future<Map<String, dynamic>> playRoulette({
    List<Map<String, dynamic>>? bets,
    String? betType,
    int? betValue,
    int? amountGNF,
    String? idempotencyKey,
  }) {
    final body = bets != null
        ? <String, dynamic>{'bets': bets}
        : <String, dynamic>{
            'betType': betType,
            'betValue': ?betValue,
            'amountGNF': amountGNF,
          };
    return _post('/casino/roulette/bet', body, idempotencyKey: idempotencyKey);
  }

  /// Tourne les trois rouleaux de la machine à sous côté serveur.
  static Future<Map<String, dynamic>> spinSlots({
    required int amountGNF,
    String? idempotencyKey,
  }) {
    return _post('/casino/slots/spin', {
      'amountGNF': amountGNF,
    }, idempotencyKey: idempotencyKey);
  }

  /// Lâche une bille dans la grille Plinko. Le chemin, la case et le gain
  /// sont tirés et calculés côté serveur.
  static Future<Map<String, dynamic>> dropPlinko({
    required int amountGNF,
    required String risk,
    String? idempotencyKey,
  }) {
    return _post('/casino/plinko/drop', {
      'amountGNF': amountGNF,
      'risk': risk,
    }, idempotencyKey: idempotencyKey);
  }

  /// Tourne la roue de la fortune. L'index du segment gagnant vient du serveur.
  static Future<Map<String, dynamic>> spinWheel({
    required int amountGNF,
    String? idempotencyKey,
  }) {
    return _post('/casino/wheel/spin', {
      'amountGNF': amountGNF,
    }, idempotencyKey: idempotencyKey);
  }

  /// Tire un penalty dans la zone choisie. Le plongeon du gardien est décidé
  /// par le serveur.
  static Future<Map<String, dynamic>> kickPenalty({
    required int amountGNF,
    required String zone,
    String? idempotencyKey,
  }) {
    return _post('/casino/penalty/kick', {
      'amountGNF': amountGNF,
      'zone': zone,
    }, idempotencyKey: idempotencyKey);
  }

  /// Manche de Mines en cours, ou `round: null` s'il n'y en a pas.
  static Future<Map<String, dynamic>> fetchActiveMinesRound() async {
    if (!isAuthenticated) {
      return const {
        'success': false,
        'error': 'Vous n\'êtes pas connecté.',
      };
    }
    return _get('/casino/mines/active');
  }

  /// Ouvre une manche de Mines : la mise est débitée et les mines sont
  /// placées côté serveur, sans jamais être envoyées au client.
  static Future<Map<String, dynamic>> startMines({
    required int amountGNF,
    required int mines,
    String? idempotencyKey,
  }) {
    return _post('/casino/mines/start', {
      'amountGNF': amountGNF,
      'mines': mines,
    }, idempotencyKey: idempotencyKey);
  }

  /// Révèle une case de la manche en cours. Le serveur seul connaît le contenu
  /// de la case et met à jour le multiplicateur ou clôt la manche.
  static Future<Map<String, dynamic>> revealMinesCell({
    required String roundId,
    required int cell,
    String? idempotencyKey,
  }) {
    return _post('/casino/mines/reveal', {
      'roundId': roundId,
      'cell': cell,
    }, idempotencyKey: idempotencyKey);
  }

  /// Encaisse le gain courant de la manche de Mines.
  static Future<Map<String, dynamic>> cashoutMines({
    required String roundId,
    String? idempotencyKey,
  }) {
    return _post('/casino/mines/cashout', {
      'roundId': roundId,
    }, idempotencyKey: idempotencyKey);
  }

  /// État courant d'Aviator : manche, multiplicateur, historique et pari du
  /// joueur. L'heure serveur permet d'interpoler l'affichage sans décider du
  /// crash côté client.
  static Future<Map<String, dynamic>> fetchAviatorState() =>
      _get('/casino/aviator/state');

  /// Engage une mise sur la manche en attente. Un encaissement automatique
  /// peut être fixé en multiplicateur (1,01× à 10 000×).
  static Future<Map<String, dynamic>> placeAviatorBet({
    required int amountGNF,
    double? autoCashout,
    String? idempotencyKey,
  }) {
    return _post('/casino/aviator/bet', {
      'amountGNF': amountGNF,
      'autoCashout': ?autoCashout,
    }, idempotencyKey: idempotencyKey);
  }

  /// Encaisse le pari au multiplicateur courant. Le serveur refuse si
  /// l'avion s'est déjà écrasé : le client ne peut pas devancer le crash.
  static Future<Map<String, dynamic>> cashoutAviator() =>
      _post('/casino/aviator/cashout', const {});

  // ---------------------------------------------------------------------
  // Lot 2 : Ligue virtuelle, Loto / Tombola, Jackpot progressif
  // ---------------------------------------------------------------------

  /// État de la journée virtuelle en cours : configuration, matchs, classement
  /// sur les 30 dernières journées et paris du joueur.
  static Future<Map<String, dynamic>> fetchVirtualState() =>
      _get('/casino/virtual/state');

  /// Parie sur le résultat final d'un match virtuel. Les cotes et le scénario
  /// du match restent côté serveur ; la clé d'idempotence est obligatoire.
  static Future<Map<String, dynamic>> placeVirtualBet({
    required String roundId,
    required String matchId,
    required String selection,
    required int amountGNF,
    String? idempotencyKey,
  }) {
    return _post('/casino/virtual/bet', {
      'roundId': roundId,
      'matchId': matchId,
      'selection': selection,
      'amountGNF': amountGNF,
    }, idempotencyKey: idempotencyKey);
  }

  /// État public du Loto : configuration, prochain tirage (empreinte de la
  /// graine, sans graine ni numéros avant le tirage) et derniers résultats.
  static Future<Map<String, dynamic>> fetchLotoState() =>
      _get('/casino/loto/state');

  /// Achète un ticket de Loto (5 numéros distincts, 100 à 500 GNF) rattaché au
  /// prochain tirage. La clé d'idempotence est obligatoire.
  static Future<Map<String, dynamic>> purchaseLotoTicket({
    required List<int> numbers,
    required int amountGNF,
    String? idempotencyKey,
  }) {
    return _post('/casino/loto/tickets', {
      'numbers': numbers,
      'amountGNF': amountGNF,
    }, idempotencyKey: idempotencyKey);
  }

  /// Tickets de Loto du joueur connecté, avec leur tirage.
  static Future<Map<String, dynamic>> fetchMyLotoTickets() async {
    if (!isAuthenticated) {
      return const {
        'success': false,
        'error': 'Vous n\'êtes pas connecté.',
      };
    }
    return _get('/casino/loto/tickets/mine');
  }

  /// Vérifie publiquement un tirage tiré : l'empreinte publiée avant le tirage
  /// est recoupée avec la graine et les numéros publiés après.
  static Future<Map<String, dynamic>> verifyLotoDraw(String drawId) =>
      _get('/casino/loto/draws/$drawId/verify');

  /// Cagnotte publique du jackpot progressif et derniers gagnants.
  static Future<Map<String, dynamic>> fetchJackpot() =>
      _get('/casino/jackpot');

  // ---------------------------------------------------------------------
  // Défis 1v1 sur échecs (Lot 3)
  // ---------------------------------------------------------------------

  /// Configuration publique des défis (mise min/max, temps par coup, commission).
  static Future<Map<String, dynamic>> fetchChallengeConfig() =>
      _get('/challenges/config');

  /// Défis ouverts des autres joueurs, défis du joueur et solde à jour.
  static Future<Map<String, dynamic>> fetchChallenges({int limit = 50}) async {
    if (!isAuthenticated) {
      return const {
        'success': false,
        'error': 'Connectez-vous pour voir les défis.',
        'open': <Map<String, dynamic>>[],
        'mine': <Map<String, dynamic>>[],
      };
    }
    return _get('/challenges?limit=$limit');
  }

  /// Détail d'un défi.
  static Future<Map<String, dynamic>> fetchChallenge(String challengeId) async {
    if (!isAuthenticated) {
      return const {'success': false, 'error': 'Vous n\'êtes pas connecté.'};
    }
    return _get('/challenges/${Uri.encodeComponent(challengeId)}');
  }

  /// Crée un défi 1v1 : la mise est mise sous séquestre par le serveur.
  /// La clé d'idempotence est obligatoire.
  static Future<Map<String, dynamic>> createChallenge({
    required int stakeGNF,
    int? perMoveMs,
    String? idempotencyKey,
  }) {
    return _post(
      '/challenges',
      {'stakeGNF': stakeGNF, 'perMoveMs': ?perMoveMs},
      idempotencyKey: idempotencyKey,
    );
  }

  /// Accepte un défi ouvert : la mise de l'adversaire est débitée et la partie
  /// d'échecs est créée côté serveur (`gameId` renvoyé). La clé d'idempotence
  /// est obligatoire.
  static Future<Map<String, dynamic>> acceptChallenge(
    String challengeId, {
    String? idempotencyKey,
  }) {
    return _post(
      '/challenges/${Uri.encodeComponent(challengeId)}/accept',
      const {},
      idempotencyKey: idempotencyKey,
    );
  }

  /// Annule un défi encore ouvert : la mise du créateur est remboursée.
  static Future<Map<String, dynamic>> cancelChallenge(String challengeId) {
    return _post(
      '/challenges/${Uri.encodeComponent(challengeId)}/cancel',
      const {},
    );
  }

  // ---------------------------------------------------------------------
  // Concours de pronostics football (Lot 3)
  // ---------------------------------------------------------------------

  /// Configuration publique des concours (points par pronostic exact, parts).
  static Future<Map<String, dynamic>> fetchPronosticConfig() =>
      _get('/pronostics/config');

  /// Concours de pronostics publics, filtrables par statut.
  static Future<Map<String, dynamic>> fetchPronosticContests({
    String? status,
    int limit = 50,
  }) {
    final query = StringBuffer('?limit=$limit');
    if (status != null && status.isNotEmpty) {
      query.write('&status=${Uri.encodeQueryComponent(status)}');
    }
    return _get('/pronostics$query');
  }

  /// Bulletins du joueur connecté (statut et titre du concours inclus).
  static Future<Map<String, dynamic>> fetchMyPronosticEntries({
    int limit = 50,
  }) async {
    if (!isAuthenticated) {
      return const {
        'success': false,
        'error': 'Vous n\'êtes pas connecté.',
        'entries': <Map<String, dynamic>>[],
      };
    }
    return _get('/pronostics/mine?limit=$limit');
  }

  /// Détail d'un concours : matchs, bulletin du joueur et classement (dévoilé
  /// uniquement une fois le concours réglé).
  static Future<Map<String, dynamic>> fetchPronosticContest(String contestId) =>
      _get('/pronostics/${Uri.encodeComponent(contestId)}');

  /// Enregistre un bulletin 1/X/2 couvrant tous les matchs du concours. La clé
  /// d'idempotence est obligatoire : le serveur ne débite jamais deux fois.
  static Future<Map<String, dynamic>> enterPronosticContest({
    required String contestId,
    required Map<String, String> predictions,
    String? idempotencyKey,
  }) {
    return _post(
      '/pronostics/${Uri.encodeComponent(contestId)}/entries',
      {'predictions': predictions},
      idempotencyKey: idempotencyKey,
    );
  }

  // ---------------------------------------------------------------------
  // Paris sportifs football
  // ---------------------------------------------------------------------

  /// Matchs de football saisis par l'administration. `status` accepte
  /// `upcoming` (par défaut côté écran), `settled`, `cancelled` ou `open`.
  static Future<Map<String, dynamic>> fetchFootballMatches({
    String? status,
    int limit = 50,
  }) {
    final query = StringBuffer('?limit=$limit');
    if (status != null && status.isNotEmpty) {
      query.write('&status=${Uri.encodeQueryComponent(status)}');
    }
    return _get('/football/matches$query');
  }

  /// Fiche d'un match : marchés ouverts, cotes, statut et score éventuel.
  static Future<Map<String, dynamic>> fetchFootballMatch(String matchId) =>
      _get('/football/matches/${Uri.encodeComponent(matchId)}');

  /// Paris football du joueur connecté et solde à jour.
  static Future<Map<String, dynamic>> fetchMyFootballBets() async {
    if (!isAuthenticated) {
      return const {
        'success': false,
        'error': 'Vous n\'êtes pas connecté.',
        'bets': <Map<String, dynamic>>[],
      };
    }
    return _get('/football/bets/mine');
  }

  /// Engage une mise sur une sélection. Le serveur vérifie que le match est
  /// encore ouvert, fige la cote du moment, débite la mise et refuse tout
  /// double débit grâce à la clé d'idempotence.
  static Future<Map<String, dynamic>> placeFootballBet({
    required String matchId,
    required String market,
    required String selection,
    required int amountGNF,
    String? idempotencyKey,
  }) {
    return _post('/football/bets', {
      'matchId': matchId,
      'market': market,
      'selection': selection,
      'amountGNF': amountGNF,
    }, idempotencyKey: idempotencyKey);
  }

  /// Engage un pari combiné : 2 à 8 sélections sur des matchs différents pour
  /// une mise unique. Le serveur recalcule la cote combinée à partir de ses
  /// propres cotes, débite une seule fois et refuse tout double débit grâce à
  /// la clé d'idempotence.
  static Future<Map<String, dynamic>> placeFootballCombo({
    required List<Map<String, String>> selections,
    required int amountGNF,
    String? idempotencyKey,
  }) {
    return _post('/football/combos', {
      'selections': selections,
      'amountGNF': amountGNF,
    }, idempotencyKey: idempotencyKey);
  }

  /// Encaisse un pari football en attente (cashout) au montant calculé par le
  /// serveur. La réponse renvoie `bet`, `amountGNF`, `newBalanceGNF`,
  /// `transaction` et `duplicated` (rejeu sans second crédit).
  static Future<Map<String, dynamic>> cashoutFootballBet(
    String betId, {
    String? idempotencyKey,
  }) {
    return _post(
      '/football/bets/${Uri.encodeComponent(betId)}/cashout',
      const {},
      idempotencyKey: idempotencyKey,
    );
  }

  // ---------------------------------------------------------------------
  // Code promo
  // ---------------------------------------------------------------------

  /// Applique un code promo au compte connecté. Le serveur vérifie le code,
  /// son expiration et son plafond, et crédite une seule fois par joueur.
  static Future<Map<String, dynamic>> redeemPromo(String code) async {
    if (!isAuthenticated) {
      return const {'success': false, 'error': 'Vous n\'êtes pas connecté.'};
    }
    final trimmed = code.trim();
    if (trimmed.isEmpty) {
      return const {'success': false, 'error': 'Saisissez un code promo.'};
    }
    return _post('/promo/redeem', {'code': trimmed});
  }

  // ---------------------------------------------------------------------
  // Vérification d'identité (KYC)
  // ---------------------------------------------------------------------

  /// Statut KYC et dernier dossier transmis (sans la pièce jointe).
  static Future<Map<String, dynamic>> fetchKycStatus() async {
    if (!isAuthenticated) {
      return const {'success': false, 'error': 'Vous n\'êtes pas connecté.'};
    }
    return _get('/kyc');
  }

  /// Transmet un dossier KYC. La pièce est envoyée en base64 au serveur, qui
  /// vérifie sa signature réelle et ne la renvoie jamais au joueur.
  static Future<Map<String, dynamic>> submitKyc({
    required String fullName,
    required String dateOfBirth,
    required String idType,
    required String idNumber,
    required String documentBase64,
    String? documentMimeType,
    required String phoneNumber,
  }) async {
    final response = await _post('/kyc', {
      'fullName': fullName,
      'dateOfBirth': dateOfBirth,
      'idType': idType,
      'idNumber': idNumber,
      'phone': phoneNumber,
      'documentBase64': documentBase64,
      'documentMimeType': ?documentMimeType,
    }, timeout: const Duration(seconds: 90));
    // Le numéro Mobile Money saisi au KYC préremplit dépôts et retraits.
    final submission = response['submission'];
    if (submission is Map) {
      final saved = submission['phone'];
      if (saved is String && saved.isNotEmpty && saved != phone) {
        phone = saved;
        await _persistSession();
      }
    }
    return response;
  }

  /// Liste des tournois ouverts (compatibilité avec l'ancien écran).
  static Future<List<Map<String, dynamic>>> listTournaments() async {
    final response = await fetchTournaments();
    final tournaments = response['tournaments'];
    if (tournaments is List<Map<String, dynamic>>) return tournaments;
    return const [];
  }

  // ---------------------------------------------------------------------
  // Parties
  // ---------------------------------------------------------------------

  /// Parties ouvertes (en attente d'un adversaire). En cas de panne réseau on
  /// renvoie une liste vide : le salon reste utilisable, la création et le
  /// code manuel continuent de fonctionner.
  static Future<List<Map<String, dynamic>>> listOpenGames({
    int limit = 20,
    String? gameType,
  }) async {
    if (!isAuthenticated) return const [];
    final type = gameType == null || gameType.isEmpty
        ? ''
        : '&gameType=${Uri.encodeQueryComponent(gameType)}';
    final response = await _get('/games/open?limit=$limit$type');
    final raw = response['games'];
    if (response['success'] != true || raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((game) => Map<String, dynamic>.from(game))
        .toList();
  }

  /// Parties terminées du joueur, archivées par le serveur.
  static Future<Map<String, dynamic>> fetchGameHistory({int limit = 30}) async {
    if (!isAuthenticated) {
      return const {
        'success': false,
        'error': 'Vous n\'êtes pas connecté.',
        'games': <Map<String, dynamic>>[],
      };
    }
    final response = await _get('/games/mine/history?limit=$limit');
    final raw = response['games'];
    final games = raw is List
        ? raw
              .whereType<Map>()
              .map((game) => Map<String, dynamic>.from(game))
              .toList()
        : <Map<String, dynamic>>[];
    return {...response, 'games': games};
  }

  /// Statistiques du joueur et rang dans le classement.
  static Future<Map<String, dynamic>> fetchMyStats() async {
    if (!isAuthenticated) {
      return const {'success': false, 'error': 'Vous n\'êtes pas connecté.'};
    }
    return _get('/games/mine/stats');
  }

  /// Classement général (victoire = 3 points, nulle = 1 point).
  static Future<Map<String, dynamic>> fetchLeaderboard({int limit = 50}) async {
    final response = await _get('/games/leaderboard?limit=$limit');
    final raw = response['leaderboard'];
    final leaderboard = raw is List
        ? raw
              .whereType<Map>()
              .map((row) => Map<String, dynamic>.from(row))
              .toList()
        : <Map<String, dynamic>>[];
    return {...response, 'leaderboard': leaderboard};
  }

  // ---------------------------------------------------------------------
  // Transport HTTP
  // ---------------------------------------------------------------------

  static Future<Map<String, dynamic>> _get(String path) async {
    final sentToken = authToken;
    try {
      final response = await http
          .get(Uri.parse('$baseUrl$path'), headers: _headers())
          .timeout(_timeout);
      if (response.statusCode == 401 && sentToken != null) {
        await _handleExpiredSession();
      }
      return _parseResponse(response);
    } catch (error) {
      return {
        'success': false,
        'error': 'Connexion au serveur impossible. Vérifiez votre réseau.',
      };
    }
  }

  static Future<Map<String, dynamic>> _post(
    String path,
    Map<String, dynamic> body, {
    String? idempotencyKey,
    Duration? timeout,
  }) async {
    final sentToken = authToken;
    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl$path'),
            headers: _headers(idempotencyKey: idempotencyKey),
            body: jsonEncode(body),
          )
          .timeout(timeout ?? _timeout);
      if (response.statusCode == 401 && sentToken != null) {
        await _handleExpiredSession();
      }
      return _parseResponse(response);
    } catch (error) {
      return {
        'success': false,
        'error': 'Connexion au serveur impossible. Vérifiez votre réseau.',
      };
    }
  }

  static Map<String, dynamic> _parseResponse(http.Response response) {
    final body = response.body.trim();
    final status = response.statusCode;

    // Render (ou un proxy) renvoie une page HTML quand le service est en
    // veille, mal déployé ou derrière une mauvaise adresse. On ne montre
    // jamais ce HTML brut au joueur.
    if (body.startsWith('<')) {
      final message = switch (status) {
        404 =>
          "Le serveur de jeu est introuvable (404). "
              "L'adresse de l'API n'est pas à jour.",
        >= 500 => 'Le serveur redémarre. Réessayez dans 30 secondes.',
        _ => 'Le serveur a renvoyé une réponse inattendue (HTTP $status).',
      };
      return {'success': false, 'error': message, 'httpStatus': status};
    }

    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) return decoded;
      return {
        'success': false,
        'error': 'Réponse inattendue du serveur',
        'httpStatus': status,
      };
    } catch (_) {
      return {
        'success': false,
        'error':
            'Le serveur est temporairement indisponible. '
            'Réessayez dans un instant.',
        'httpStatus': status,
      };
    }
  }
}
