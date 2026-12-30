/// Modèles et règles d'affichage des paris sportifs football, sans dépendance
/// Flutter.
///
/// Le serveur reste seul juge de l'ouverture des paris, des cotes figées sur
/// chaque pari et des gains. Ces fonctions se contentent de lire les réponses
/// de l'API, de préparer les libellés français et d'estimer le gain potentiel
/// affiché avant la validation.
library;

/// Bornes de mise identiques à `backend/src/football.js`.
const int footballMinStakeGNF = 100;
const int footballMaxStakeGNF = 500000;

/// Limites des paris combinés, identiques à `backend/src/football.js` :
/// 2 à 8 sélections sur des matchs différents, cote totale plafonnée à 1000,00.
const int footballComboMinLegs = 2;
const int footballComboMaxLegs = 8;
const double footballMaxComboOdds = 1000.0;

/// Ordre d'affichage des marchés (les marchés historiques restent en tête).
const List<String> footballMarketOrder = [
  'matchResult',
  'doubleChance',
  'totals',
  'handicap',
  'drawNoBet',
  'btts',
  'oddEven',
  'firstHalfResult',
  'goalsBands',
];

/// Sports gérés par le module paris sportifs, dans l'ordre d'affichage.
const List<String> footballSports = [
  'football',
  'basketball',
  'american_football',
];

/// Filtres de sport de la liste des matchs (`all` = tous les sports).
const List<String> footballSportFilters = ['all', ...footballSports];

/// Normalise le sport reçu du serveur (`football` par défaut).
String normalizeFootballSport(dynamic value) {
  final raw = value is String ? value.trim().toLowerCase() : '';
  return footballSports.contains(raw) ? raw : 'football';
}

/// Libellé français d'un sport.
String footballSportLabel(String sport) {
  return switch (normalizeFootballSport(sport)) {
    'basketball' => 'Basketball',
    'american_football' => 'Football américain',
    _ => 'Football',
  };
}

/// Libellé d'un filtre de sport (« Tous », « Football »…).
String footballSportFilterLabel(String filter) {
  if (filter == 'all') return 'Tous';
  return footballSportLabel(filter);
}

/// Unité de score et de total : buts au football, points ailleurs.
String footballSportUnit(String sport) =>
    normalizeFootballSport(sport) == 'football' ? 'buts' : 'points';

/// Une ligne entière (handicap ou total) est remboursée si elle tombe juste.
bool footballLineIsWhole(double? line) {
  if (line == null || !line.isFinite) return false;
  return (line - line.roundToDouble()).abs() < 0.0001;
}

Map<String, dynamic>? footballMap(dynamic value) =>
    value is Map ? Map<String, dynamic>.from(value) : null;

double? _doubleOf(dynamic value) =>
    value is num && value.isFinite ? value.toDouble() : null;

int _intOf(dynamic value, [int fallback = 0]) =>
    value is num && value.isFinite ? value.toInt() : fallback;

int? _intOfOrNull(dynamic value) =>
    value is num && value.isFinite ? value.toInt() : null;

DateTime? _dateOf(dynamic value) {
  if (value is! String || value.isEmpty) return null;
  return DateTime.tryParse(value);
}

String _stringOf(dynamic value, [String fallback = '']) =>
    value is String ? value : fallback;

/// URL de logo d'équipe (http/https uniquement), ou null si absente/invalide.
String? _logoOf(dynamic value) {
  if (value is! String) return null;
  final text = value.trim();
  if (text.isEmpty || text.length > 500) return null;
  final lower = text.toLowerCase();
  if (!lower.startsWith('https://') && !lower.startsWith('http://')) {
    return null;
  }
  if (RegExp(r'[\s\u0000-\u001f\u007f]').hasMatch(text)) return null;
  final uri = Uri.tryParse(text);
  if (uri == null || !uri.hasAuthority || uri.host.isEmpty) return null;
  return text;
}

bool isValidFootballStake(int amount) =>
    amount >= footballMinStakeGNF && amount <= footballMaxStakeGNF;

/// Convertit une saisie (« 1 000 », « 2500 ») en entier dans les bornes.
int? parseFootballStake(String raw) {
  final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.isEmpty) return null;
  final value = int.tryParse(digits);
  if (value == null || !isValidFootballStake(value)) return null;
  return value;
}

/// Cote décimale en millièmes, comme le stockage serveur (1,85 → 1850).
int footballOddsMilli(double odds) => (odds * 1000).round();

/// Gain total (mise comprise) arrondi à l'entier, comme le serveur.
int footballPotentialPayoutGNF(int stakeGNF, double odds) {
  if (stakeGNF <= 0 || !odds.isFinite || odds <= 0) return 0;
  return ((stakeGNF * footballOddsMilli(odds)) / 1000).round();
}

/// Cote combinée en millièmes : produit exact des cotes, arrondi unique au
/// millième le plus proche, comme `comboOddsMilli` côté serveur. Sans
/// sélection active (toutes annulées), la cote vaut 1,00 (1000).
int footballComboOddsMilli(Iterable<double> odds) {
  final millis = <int>[];
  for (final value in odds) {
    if (!value.isFinite || value <= 0) return 0;
    final milli = footballOddsMilli(value);
    if (milli <= 0) return 0;
    millis.add(milli);
  }
  if (millis.isEmpty) return 1000;
  var numerator = BigInt.one;
  for (final milli in millis) {
    numerator *= BigInt.from(milli);
  }
  final denominator = BigInt.from(1000).pow(millis.length - 1);
  final rounded = (numerator + denominator ~/ BigInt.two) ~/ denominator;
  return rounded.isValidInt ? rounded.toInt() : 0;
}

/// Cote estimée d'un combiné à partir des cotes affichées. Le serveur reste
/// seul juge de la cote réellement figée au moment de la validation.
double footballComboOdds(Iterable<double> odds) =>
    footballComboOddsMilli(odds) / 1000;

/// Libellé français d'un combiné, cohérent avec celui figé par le serveur.
String footballComboSelectionLabel(int legsCount) =>
    'Combiné $legsCount sélections';

/// `1.85` → `1,85`.
String formatFootballOdds(double? odds) {
  if (odds == null || !odds.isFinite) return '—';
  return odds.toStringAsFixed(2).replaceAll('.', ',');
}

/// `2.5` → `2,5` (toujours une décimale, comme l'affichage historique).
String formatFootballLine(double? line) {
  if (line == null || !line.isFinite) return '';
  return line.toStringAsFixed(1).replaceAll('.', ',');
}

/// Ligne compacte pour les libellés de sélection, comme le serveur :
/// `2.5` → `2,5`, `220` → `220`, `-1.5` → `-1,5`.
String formatFootballLineCompact(double? line) {
  if (line == null || !line.isFinite) return '';
  final fixed = line.toStringAsFixed(1).replaceAll('.', ',');
  return fixed.endsWith(',0') ? fixed.substring(0, fixed.length - 2) : fixed;
}

/// Ligne signée pour le handicap : `+2,5`, `-1,5` ou `0`.
String formatFootballSignedLine(double? line) {
  if (line == null || !line.isFinite) return '';
  final text = formatFootballLineCompact(line);
  return line > 0 ? '+$text' : text;
}

/// Un score final.
class FootballScore {
  const FootballScore({required this.homeGoals, required this.awayGoals});

  final int homeGoals;
  final int awayGoals;

  int get totalGoals => homeGoals + awayGoals;

  static FootballScore? fromJson(dynamic raw) {
    final map = footballMap(raw);
    if (map == null) return null;
    final home = _doubleOf(map['homeGoals']);
    final away = _doubleOf(map['awayGoals']);
    if (home == null || away == null) return null;
    return FootballScore(homeGoals: home.toInt(), awayGoals: away.toInt());
  }
}

/// Score courant d'un match en direct, tenu à jour par le service IA via le
/// backend. Indicatif : seuls le score final et le statut réglé font foi.
class FootballLiveState {
  const FootballLiveState({
    required this.homeGoals,
    required this.awayGoals,
    this.minute,
    this.period,
    this.updatedAt,
  });

  final int homeGoals;
  final int awayGoals;
  final int? minute;
  final String? period;
  final DateTime? updatedAt;

  FootballScore get score =>
      FootballScore(homeGoals: homeGoals, awayGoals: awayGoals);

  static FootballLiveState? fromJson(dynamic raw) {
    final map = footballMap(raw);
    if (map == null) return null;
    final home = _doubleOf(map['homeGoals']);
    final away = _doubleOf(map['awayGoals']);
    if (home == null || away == null) return null;
    final minute = _doubleOf(map['minute']);
    final period = _stringOf(map['period']);
    return FootballLiveState(
      homeGoals: home.toInt(),
      awayGoals: away.toInt(),
      minute: minute?.toInt(),
      period: period.isEmpty ? null : period,
      updatedAt: _dateOf(map['updatedAt']),
    );
  }
}

/// Libellé court du direct : « En direct · 67' » ou « En direct · Mi-temps ».
String footballLiveLabel(FootballLiveState? live) {
  if (live == null) return 'En direct';
  final minute = live.minute;
  if (minute != null) return "En direct · $minute'";
  final period = live.period?.trim() ?? '';
  if (period.isEmpty) return 'En direct';
  return 'En direct · $period';
}

/// Cotes d'un marché, telles que renvoyées par l'API (`null` si désactivé).
class FootballMarketOdds {
  const FootballMarketOdds({
    required this.enabled,
    this.odds = const {},
    this.line,
  });

  final bool enabled;
  final Map<String, double> odds;

  /// Ligne du marché : totale en buts/points (`totals`) ou ligne du domicile
  /// (`handicap`, du point de vue de l'équipe à domicile).
  final double? line;

  double? oddsFor(String selection) => odds[selection];

  static FootballMarketOdds fromJson(dynamic raw, List<String> selections) {
    final map = footballMap(raw);
    if (map == null) return const FootballMarketOdds(enabled: false);
    final enabled = map['enabled'] == true;
    if (!enabled) return const FootballMarketOdds(enabled: false);
    final rawOdds = footballMap(map['odds']) ?? const <String, dynamic>{};
    final odds = <String, double>{};
    for (final selection in selections) {
      final value = _doubleOf(rawOdds[selection]);
      if (value != null && value > 0) odds[selection] = value;
    }
    return FootballMarketOdds(
      enabled: true,
      odds: odds,
      line: _doubleOf(map['line']),
    );
  }
}

/// Les marchés d'un match, activables séparément par l'administrateur.
class FootballMarkets {
  const FootballMarkets({
    required this.matchResult,
    required this.doubleChance,
    required this.totals,
    this.handicap = const FootballMarketOdds(enabled: false),
    this.drawNoBet = const FootballMarketOdds(enabled: false),
    this.btts = const FootballMarketOdds(enabled: false),
    this.oddEven = const FootballMarketOdds(enabled: false),
    this.firstHalfResult = const FootballMarketOdds(enabled: false),
    this.goalsBands = const FootballMarketOdds(enabled: false),
  });

  final FootballMarketOdds matchResult;
  final FootballMarketOdds doubleChance;
  final FootballMarketOdds totals;
  final FootballMarketOdds handicap;
  final FootballMarketOdds drawNoBet;

  /// « Les deux équipes marquent » (football uniquement).
  final FootballMarketOdds btts;

  /// Total de buts pair ou impair (football uniquement).
  final FootballMarketOdds oddEven;

  /// Résultat à la mi-temps (football uniquement).
  final FootballMarketOdds firstHalfResult;

  /// Tranches de buts : 0-1, 2-3, 4+ (football uniquement).
  final FootballMarketOdds goalsBands;

  FootballMarketOdds forMarket(String market) {
    return switch (market) {
      'matchResult' => matchResult,
      'doubleChance' => doubleChance,
      'totals' => totals,
      'handicap' => handicap,
      'drawNoBet' => drawNoBet,
      'btts' => btts,
      'oddEven' => oddEven,
      'firstHalfResult' => firstHalfResult,
      'goalsBands' => goalsBands,
      _ => const FootballMarketOdds(enabled: false),
    };
  }

  static const FootballMarkets empty = FootballMarkets(
    matchResult: FootballMarketOdds(enabled: false),
    doubleChance: FootballMarketOdds(enabled: false),
    totals: FootballMarketOdds(enabled: false),
  );

  static FootballMarkets fromJson(dynamic raw) {
    final map = footballMap(raw);
    if (map == null) return empty;
    return FootballMarkets(
      matchResult: FootballMarketOdds.fromJson(map['matchResult'], const [
        'home',
        'draw',
        'away',
      ]),
      doubleChance: FootballMarketOdds.fromJson(map['doubleChance'], const [
        'homeOrDraw',
        'homeOrAway',
        'drawOrAway',
      ]),
      totals: FootballMarketOdds.fromJson(map['totals'], const [
        'over',
        'under',
      ]),
      handicap: FootballMarketOdds.fromJson(map['handicap'], const [
        'home',
        'away',
      ]),
      drawNoBet: FootballMarketOdds.fromJson(map['drawNoBet'], const [
        'home',
        'away',
      ]),
      btts: FootballMarketOdds.fromJson(map['btts'], const ['yes', 'no']),
      oddEven: FootballMarketOdds.fromJson(map['oddEven'], const [
        'odd',
        'even',
      ]),
      firstHalfResult: FootballMarketOdds.fromJson(
        map['firstHalfResult'],
        const ['home', 'draw', 'away'],
      ),
      goalsBands: FootballMarketOdds.fromJson(map['goalsBands'], const [
        'band0to1',
        'band2to3',
        'band4plus',
      ]),
    );
  }
}

/// Un match de football tel que saisi par l'administration.
class FootballMatch {
  const FootballMatch({
    required this.id,
    required this.homeTeam,
    required this.awayTeam,
    this.homeTeamLogo,
    this.awayTeamLogo,
    this.competition,
    this.startsAt,
    required this.status,
    required this.bettingOpen,
    required this.markets,
    this.sport = 'football',
    this.score,
    this.halfTimeScore,
    this.live,
    this.liveBettingEnabled = false,
    this.cashoutEnabled = true,
    this.outcome,
    this.cancelReason,
    this.createdAt,
    this.closedAt,
    this.settledAt,
    this.cancelledAt,
  });

  final String id;
  final String homeTeam;
  final String awayTeam;

  /// Logos officiels des clubs (URL ESPN), null pour un match sans logo.
  final String? homeTeamLogo;
  final String? awayTeamLogo;
  final String? competition;
  final DateTime? startsAt;

  /// `football`, `basketball` ou `american_football`.
  final String sport;

  /// Libellé français du sport.
  String get sportLabel => footballSportLabel(sport);

  /// `open`, `closed`, `live`, `settled` ou `cancelled` (décidé par le serveur).
  final String status;

  /// Ouverture des paris au moment de la réponse serveur.
  final bool bettingOpen;

  final FootballMarkets markets;
  final FootballScore? score;

  /// Score officiel à la mi-temps (optionnel, fourni au règlement).
  final FootballScore? halfTimeScore;

  /// Score et minute du direct (statut `live`), sinon `null`.
  final FootballLiveState? live;

  /// Paris en direct ouverts par l'administration pour ce match.
  final bool liveBettingEnabled;

  /// Cashout autorisé par l'administration sur ce match (vrai par défaut).
  final bool cashoutEnabled;

  /// `home`, `draw` ou `away` quand le match est réglé.
  final String? outcome;
  final String? cancelReason;
  final DateTime? createdAt;
  final DateTime? closedAt;
  final DateTime? settledAt;
  final DateTime? cancelledAt;

  bool get isOpen => status == 'open';
  bool get isClosed => status == 'closed';
  bool get isLive => status == 'live';
  bool get isSettled => status == 'settled';
  bool get isCancelled => status == 'cancelled';

  /// Score à afficher : celui du direct quand le match est en cours, sinon le
  /// score final une fois réglé.
  FootballScore? get displayScore => isLive ? live?.score : score;

  /// Paris live ouverts : match en direct et interrupteur activé par le
  /// serveur (les paris live sont suspendus au moindre changement de score).
  bool get isLiveBettingOpen =>
      status == 'live' && bettingOpen && liveBettingEnabled;

  /// Les paris ne sont possibles que si le serveur a ouvert le match et que
  /// le coup d'envoi n'est pas encore passé, ou en direct quand
  /// l'administration a explicitement ouvert les paris live.
  bool isBettingOpenAt(DateTime now) {
    if (status == 'live') return isLiveBettingOpen;
    if (!bettingOpen || status != 'open') return false;
    final start = startsAt;
    return start == null || now.isBefore(start);
  }

  bool get isBettingOpen => isBettingOpenAt(DateTime.now());

  static FootballMatch? fromJson(dynamic raw) {
    final map = footballMap(raw);
    if (map == null) return null;
    final id = _stringOf(map['id']);
    final home = _stringOf(map['homeTeam']);
    final away = _stringOf(map['awayTeam']);
    if (id.isEmpty || home.isEmpty || away.isEmpty) return null;
    final result = footballMap(map['result']);
    final statusRaw = _stringOf(map['status']);
    final outcomeRaw = result == null ? '' : _stringOf(result['outcome']);
    return FootballMatch(
      id: id,
      homeTeam: home,
      awayTeam: away,
      homeTeamLogo: _logoOf(map['homeTeamLogo']),
      awayTeamLogo: _logoOf(map['awayTeamLogo']),
      competition: _stringOf(map['competition']).isEmpty
          ? null
          : _stringOf(map['competition']),
      startsAt: _dateOf(map['startsAt']),
      status: statusRaw.isEmpty ? 'open' : statusRaw,
      bettingOpen: map['bettingOpen'] == true,
      markets: FootballMarkets.fromJson(map['markets']),
      sport: normalizeFootballSport(map['sport']),
      score: FootballScore.fromJson(map['score']),
      halfTimeScore: FootballScore.fromJson(map['halfTimeScore']),
      live: FootballLiveState.fromJson(map['live']),
      liveBettingEnabled: map['liveBettingEnabled'] == true,
      cashoutEnabled: map['cashoutEnabled'] != false,
      outcome: outcomeRaw.isEmpty ? null : outcomeRaw,
      cancelReason: _stringOf(map['cancelReason']).isEmpty
          ? null
          : _stringOf(map['cancelReason']),
      createdAt: _dateOf(map['createdAt']),
      closedAt: _dateOf(map['closedAt']),
      settledAt: _dateOf(map['settledAt']),
      cancelledAt: _dateOf(map['cancelledAt']),
    );
  }
}

/// Résumé du match rattaché à un pari du joueur.
class FootballBetMatch {
  const FootballBetMatch({
    required this.id,
    required this.homeTeam,
    required this.awayTeam,
    this.homeTeamLogo,
    this.awayTeamLogo,
    this.competition,
    this.startsAt,
    required this.status,
    this.sport = 'football',
    this.score,
    this.live,
  });

  final String id;
  final String homeTeam;
  final String awayTeam;
  final String? homeTeamLogo;
  final String? awayTeamLogo;
  final String? competition;
  final DateTime? startsAt;
  final String status;
  final String sport;
  final FootballScore? score;
  final FootballLiveState? live;

  static FootballBetMatch? fromJson(dynamic raw) {
    final map = footballMap(raw);
    if (map == null) return null;
    final id = _stringOf(map['id']);
    if (id.isEmpty) return null;
    return FootballBetMatch(
      id: id,
      homeTeam: _stringOf(map['homeTeam']),
      awayTeam: _stringOf(map['awayTeam']),
      homeTeamLogo: _logoOf(map['homeTeamLogo']),
      awayTeamLogo: _logoOf(map['awayTeamLogo']),
      competition: _stringOf(map['competition']).isEmpty
          ? null
          : _stringOf(map['competition']),
      startsAt: _dateOf(map['startsAt']),
      status: _stringOf(map['status']).isEmpty
          ? 'open'
          : _stringOf(map['status']),
      sport: normalizeFootballSport(map['sport']),
      score: FootballScore.fromJson(map['score']),
      live: FootballLiveState.fromJson(map['live']),
    );
  }
}

/// Une sélection (jambe) d'un pari combiné, figée par le serveur à la mise.
class FootballBetLeg {
  const FootballBetLeg({
    required this.matchId,
    required this.position,
    required this.market,
    required this.selection,
    required this.selectionLabel,
    required this.odds,
    this.line,
    required this.status,
    this.settledAt,
    this.match,
  });

  final String matchId;
  final int position;
  final String market;
  final String selection;
  final String selectionLabel;
  final double odds;
  final double? line;

  /// `pending`, `won`, `lost` ou `void` (match annulé, cote 1,00).
  final String status;
  final DateTime? settledAt;
  final FootballBetMatch? match;

  static FootballBetLeg? fromJson(dynamic raw) {
    final map = footballMap(raw);
    if (map == null) return null;
    final matchId = _stringOf(map['matchId']);
    if (matchId.isEmpty) return null;
    final selection = _stringOf(map['selection']);
    final label = _stringOf(map['selectionLabel']);
    return FootballBetLeg(
      matchId: matchId,
      position: _intOf(map['position']),
      market: _stringOf(map['market']),
      selection: selection,
      selectionLabel: label.isEmpty ? selection : label,
      odds: _doubleOf(map['odds']) ?? 0,
      line: _doubleOf(map['line']),
      status: _stringOf(map['status'], 'pending'),
      settledAt: _dateOf(map['settledAt']),
      match: FootballBetMatch.fromJson(map['match']),
    );
  }
}

/// Un pari sportif enregistré par le serveur : pari simple (`single`) ou
/// combiné (`combo`, avec ses jambes `legs` et une mise unique).
class FootballBet {
  const FootballBet({
    required this.id,
    required this.matchId,
    required this.market,
    required this.selection,
    required this.selectionLabel,
    required this.odds,
    this.line,
    required this.stakeGNF,
    required this.potentialPayoutGNF,
    required this.status,
    required this.payoutGNF,
    required this.netGNF,
    required this.balanceAfterGNF,
    this.isLive = false,
    this.cashoutOfferGNF,
    this.createdAt,
    this.settledAt,
    this.match,
    this.type = 'single',
    this.legs = const [],
  });

  final String id;

  /// `type` : `single` (pari simple) ou `combo` (pari combiné).
  final String type;

  /// Vide pour un combiné : chaque jambe porte son propre match.
  final String matchId;
  final String market;
  final String selection;
  final String selectionLabel;
  final double odds;
  final double? line;
  final int stakeGNF;
  final int potentialPayoutGNF;

  /// `pending`, `won`, `lost`, `refunded` ou `cashed_out` (encaissé avant la
  /// fin du match via cashout).
  final String status;
  final int payoutGNF;
  final int netGNF;
  final int balanceAfterGNF;

  /// Vrai si au moins une sélection a été placée alors que le match était en
  /// direct.
  final bool isLive;

  /// Offre de cashout calculée par le serveur (GNF), uniquement pour un pari
  /// encore en attente ; `null` sinon.
  final int? cashoutOfferGNF;

  final DateTime? createdAt;
  final DateTime? settledAt;
  final FootballBetMatch? match;

  /// Jambes d'un combiné (vide pour un pari simple).
  final List<FootballBetLeg> legs;

  bool get isCombo => type == 'combo' || legs.isNotEmpty;
  bool get isPending => status == 'pending';
  bool get isWon => status == 'won';
  bool get isLost => status == 'lost';
  bool get isRefunded => status == 'refunded';
  bool get isCashedOut => status == 'cashed_out';

  /// Le pari peut être encaissé (cashout) si le serveur propose un montant.
  bool get canCashout =>
      isPending && cashoutOfferGNF != null && cashoutOfferGNF! > 0;

  static FootballBet? fromJson(dynamic raw) {
    final map = footballMap(raw);
    if (map == null) return null;
    final id = _stringOf(map['id']);
    final matchId = _stringOf(map['matchId']);
    final label = _stringOf(map['selectionLabel']);
    final rawLegs = map['legs'];
    final legs = rawLegs is List
        ? rawLegs
              .map(FootballBetLeg.fromJson)
              .whereType<FootballBetLeg>()
              .toList(growable: false)
        : const <FootballBetLeg>[];
    final rawType = _stringOf(map['type']);
    final type = rawType.isNotEmpty
        ? rawType
        : legs.isNotEmpty
        ? 'combo'
        : 'single';
    if (id.isEmpty) return null;
    if (matchId.isEmpty && type != 'combo' && legs.isEmpty) return null;
    return FootballBet(
      id: id,
      type: type,
      matchId: matchId,
      market: _stringOf(map['market']),
      selection: _stringOf(map['selection']),
      selectionLabel: label.isEmpty ? _stringOf(map['selection']) : label,
      odds: _doubleOf(map['odds']) ?? 0,
      line: _doubleOf(map['line']),
      stakeGNF: _intOf(map['stakeGNF']),
      potentialPayoutGNF: _intOf(map['potentialPayoutGNF']),
      status: _stringOf(map['status'], 'pending'),
      payoutGNF: _intOf(map['payoutGNF']),
      netGNF: _intOf(map['netGNF']),
      balanceAfterGNF: _intOf(map['balanceAfterGNF']),
      isLive: map['isLive'] == true,
      cashoutOfferGNF: _intOfOrNull(map['cashoutOfferGNF']),
      createdAt: _dateOf(map['createdAt']),
      settledAt: _dateOf(map['settledAt']),
      match: FootballBetMatch.fromJson(map['match']),
      legs: legs,
    );
  }
}

/// Lecture tolérante des listes renvoyées par l'API.
List<FootballMatch> footballMatchesFromResponse(Map<String, dynamic> response) {
  final raw = response['matches'];
  if (raw is! List) return const [];
  return raw
      .map(FootballMatch.fromJson)
      .whereType<FootballMatch>()
      .toList(growable: false);
}

FootballMatch? footballMatchFromResponse(Map<String, dynamic> response) =>
    FootballMatch.fromJson(response['match']);

List<FootballBet> footballBetsFromResponse(Map<String, dynamic> response) {
  final raw = response['bets'];
  if (raw is! List) return const [];
  return raw
      .map(FootballBet.fromJson)
      .whereType<FootballBet>()
      .toList(growable: false);
}

String footballMarketLabel(String market, {String sport = 'football'}) {
  final isFootball = normalizeFootballSport(sport) == 'football';
  return switch (market) {
    'matchResult' => isFootball ? 'Résultat 1X2' : 'Résultat (2 issues)',
    'doubleChance' => 'Double chance',
    'totals' => isFootball ? 'Total de buts' : 'Total de points',
    'handicap' => 'Handicap',
    'drawNoBet' => 'Match nul remboursé',
    'btts' => 'Les deux équipes marquent',
    'oddEven' => 'Nombre de buts pair / impair',
    'firstHalfResult' => 'Résultat à la mi-temps',
    'goalsBands' => 'Tranches de buts',
    _ => market,
  };
}

String footballBetStatusLabel(String status) {
  return switch (status) {
    'pending' => 'En attente',
    'won' => 'Gagné',
    'lost' => 'Perdu',
    'refunded' => 'Remboursé',
    'cashed_out' => 'Encaissé (cashout)',
    _ => status,
  };
}

/// Statut lisible d'une jambe de combiné (`void` = match annulé, cote 1,00).
String footballLegStatusLabel(String status) {
  return switch (status) {
    'pending' => 'En attente',
    'won' => 'Gagné',
    'lost' => 'Perdu',
    'void' => 'Annulé',
    _ => status,
  };
}

String footballOutcomeLabel(String? outcome) {
  return switch (outcome) {
    'home' => 'Victoire à domicile',
    'draw' => 'Match nul',
    'away' => 'Victoire à l’extérieur',
    _ => '—',
  };
}

/// Statut lisible d'un match, calculé à partir de l'état serveur.
String footballMatchStatusLabel(FootballMatch match, {DateTime? now}) {
  final moment = now ?? DateTime.now();
  if (match.isCancelled) return 'Annulé';
  if (match.isSettled) return 'Terminé';
  if (match.isLive) {
    final live = match.live;
    final minute = live?.minute;
    if (minute != null) return "En direct · $minute'";
    return 'En direct';
  }
  if (match.isClosed) return 'Paris fermés';
  if (match.status == 'open') {
    if (match.isBettingOpenAt(moment)) return 'Paris ouverts';
    final start = match.startsAt;
    if (start != null && !moment.isBefore(start)) return 'En cours';
    return 'Paris fermés';
  }
  return match.status;
}

/// Libellé français d'une sélection, cohérent avec celui figé par le serveur.
String footballSelectionLabel({
  required FootballMatch match,
  required String market,
  required String selection,
  double? line,
}) {
  final home = match.homeTeam;
  final away = match.awayTeam;
  if (market == 'matchResult') {
    if (selection == 'home') return 'Victoire $home';
    if (selection == 'draw') return 'Match nul';
    if (selection == 'away') return 'Victoire $away';
  }
  if (market == 'doubleChance') {
    if (selection == 'homeOrDraw') return '$home ou nul';
    if (selection == 'homeOrAway') return '$home ou $away';
    if (selection == 'drawOrAway') return 'Nul ou $away';
  }
  if (market == 'totals') {
    final prefix = selection == 'over' ? 'Plus' : 'Moins';
    final unit = footballSportUnit(match.sport);
    if (line == null) return '$prefix de $unit';
    return '$prefix de ${formatFootballLineCompact(line)} $unit';
  }
  if (market == 'handicap') {
    final team = selection == 'home' ? home : away;
    if (line == null) return 'Handicap $team';
    return 'Handicap $team (${formatFootballSignedLine(line)})';
  }
  if (market == 'drawNoBet') {
    final team = selection == 'home' ? home : away;
    return 'Victoire $team (nul remboursé)';
  }
  if (market == 'btts') {
    if (selection == 'yes') return 'Les deux équipes marquent : Oui';
    if (selection == 'no') return 'Les deux équipes marquent : Non';
  }
  if (market == 'oddEven') {
    if (selection == 'odd') return 'Nombre de buts : Impair';
    if (selection == 'even') return 'Nombre de buts : Pair';
  }
  if (market == 'firstHalfResult') {
    if (selection == 'home') return 'Mi-temps : Victoire $home';
    if (selection == 'draw') return 'Mi-temps : Match nul';
    if (selection == 'away') return 'Mi-temps : Victoire $away';
  }
  if (market == 'goalsBands') {
    if (selection == 'band0to1') return '0 à 1 but';
    if (selection == 'band2to3') return '2 à 3 buts';
    if (selection == 'band4plus') return '4 buts ou plus';
  }
  return selection;
}

/// Compte à rebours lisible avant le coup d'envoi.
String footballCountdownLabel(DateTime? startsAt, {DateTime? now}) {
  if (startsAt == null) return '';
  final moment = now ?? DateTime.now();
  final remaining = startsAt.difference(moment);
  if (remaining <= Duration.zero) return 'Coup d’envoi donné';
  if (remaining.inDays >= 1) {
    final hours = remaining.inHours % 24;
    return hours == 0
        ? 'Dans ${remaining.inDays} j'
        : 'Dans ${remaining.inDays} j $hours h';
  }
  if (remaining.inHours >= 1) {
    final minutes = remaining.inMinutes % 60;
    return 'Dans ${remaining.inHours} h ${minutes.toString().padLeft(2, '0')}';
  }
  if (remaining.inMinutes >= 1) return 'Dans ${remaining.inMinutes} min';
  return 'Dans moins d’une minute';
}

/// Une sélection proposée à la mise avec sa cote.
class FootballSelectionOption {
  const FootballSelectionOption({
    required this.market,
    required this.selection,
    required this.label,
    required this.odds,
    this.line,
  });

  final String market;
  final String selection;
  final String label;
  final double odds;

  /// Ligne figée pour le marché : totale (`totals`) ou ligne de l'équipe
  /// choisie (`handicap`, signée du point de vue de cette équipe).
  final double? line;
}

/// Ligne d'une sélection pour un marché donné, ou `null` s'il n'y en a pas.
/// Le handicap est stocké du point de vue du domicile : l'extérieur reçoit
/// la ligne opposée.
double? footballSelectionLine(
  FootballMatch match,
  String market,
  String selection,
) {
  if (market == 'totals') return match.markets.totals.line;
  if (market == 'handicap') {
    final line = match.markets.handicap.line;
    if (line == null) return null;
    return selection == 'home' ? line : -line;
  }
  return null;
}

/// Sélection retenue dans le panier de combiné (avant validation serveur).
/// Une seule sélection est conservée par match ; la cote affichée est une
/// estimation, le serveur fige la cote réelle au moment de la mise.
class FootballComboSelection {
  const FootballComboSelection({
    required this.matchId,
    required this.homeTeam,
    required this.awayTeam,
    this.homeTeamLogo,
    this.awayTeamLogo,
    this.competition,
    this.startsAt,
    this.sport = 'football',
    required this.market,
    required this.selection,
    required this.label,
    required this.odds,
    this.line,
  });

  final String matchId;
  final String homeTeam;
  final String awayTeam;
  final String? homeTeamLogo;
  final String? awayTeamLogo;
  final String? competition;
  final DateTime? startsAt;
  final String sport;
  final String market;
  final String selection;
  final String label;
  final double odds;
  final double? line;

  String get matchTitle => '$homeTeam – $awayTeam';

  /// Sélection au format attendu par `POST /api/football/combos`.
  Map<String, String> toApiSelection() => {
    'matchId': matchId,
    'market': market,
    'selection': selection,
  };

  factory FootballComboSelection.fromMatch(
    FootballMatch match,
    FootballSelectionOption option,
  ) {
    return FootballComboSelection(
      matchId: match.id,
      homeTeam: match.homeTeam,
      awayTeam: match.awayTeam,
      homeTeamLogo: match.homeTeamLogo,
      awayTeamLogo: match.awayTeamLogo,
      competition: match.competition,
      startsAt: match.startsAt,
      sport: match.sport,
      market: option.market,
      selection: option.selection,
      label: option.label,
      odds: option.odds,
      line:
          option.line ??
          footballSelectionLine(match, option.market, option.selection),
    );
  }
}

/// Un marché prêt à afficher (options et cotes valides uniquement).
class FootballMarketSection {
  const FootballMarketSection({
    required this.market,
    required this.title,
    required this.options,
  });

  final String market;
  final String title;
  final List<FootballSelectionOption> options;
}

/// Prépare les marchés activés d'un match, dans un ordre stable. Les marchés
/// désactivés ou sans cote sont ignorés : l'écran n'affiche jamais une cote
/// que le serveur refuserait.
List<FootballMarketSection> footballMarketSections(FootballMatch match) {
  final sections = <FootballMarketSection>[];
  final twoWayResult = normalizeFootballSport(match.sport) != 'football';
  for (final market in footballMarketOrder) {
    final data = match.markets.forMarket(market);
    if (!data.enabled) continue;
    final selections = switch (market) {
      'matchResult' =>
        twoWayResult ? const ['home', 'away'] : const ['home', 'draw', 'away'],
      'doubleChance' => const ['homeOrDraw', 'homeOrAway', 'drawOrAway'],
      'totals' => const ['over', 'under'],
      'handicap' => const ['home', 'away'],
      'drawNoBet' => const ['home', 'away'],
      'btts' => const ['yes', 'no'],
      'oddEven' => const ['odd', 'even'],
      'firstHalfResult' => const ['home', 'draw', 'away'],
      'goalsBands' => const ['band0to1', 'band2to3', 'band4plus'],
      _ => const <String>[],
    };
    final marketLine = data.line;
    if ((market == 'totals' || market == 'handicap') && marketLine == null) {
      continue;
    }
    final options = <FootballSelectionOption>[];
    for (final selection in selections) {
      final odds = data.oddsFor(selection);
      if (odds == null) continue;
      final line = switch (market) {
        'totals' => marketLine,
        'handicap' => selection == 'home' ? marketLine : -marketLine!,
        _ => null,
      };
      options.add(
        FootballSelectionOption(
          market: market,
          selection: selection,
          label: footballSelectionLabel(
            match: match,
            market: market,
            selection: selection,
            line: line,
          ),
          odds: odds,
          line: line,
        ),
      );
    }
    if (options.isEmpty) continue;
    sections.add(
      FootballMarketSection(
        market: market,
        title: footballMarketLabel(market, sport: match.sport),
        options: options,
      ),
    );
  }
  return sections;
}

/// Filtre les matchs par sport (`all` ou sport précis).
List<FootballMatch> filterFootballMatchesBySport(
  Iterable<FootballMatch> matches,
  String sport,
) {
  if (sport == 'all' || sport.isEmpty) return matches.toList(growable: false);
  final target = normalizeFootballSport(sport);
  return matches
      .where((match) => normalizeFootballSport(match.sport) == target)
      .toList(growable: false);
}

/// Code court d'une issue du résultat : 1, N (nul, football) ou 2.
String footballQuickOddCode(String selection) {
  return switch (selection) {
    'home' => '1',
    'draw' => 'N',
    'away' => '2',
    _ => '',
  };
}

/// Issues 1X2 prêtes à afficher sur une carte match, dans l'ordre 1, N, 2.
/// Vide si le marché est désactivé ou sans cote : aucune cote n'est inventée.
List<({String code, FootballSelectionOption option})> footballQuick1x2(
  FootballMatch match,
) {
  final data = match.markets.matchResult;
  if (!data.enabled) return const [];
  final selections = normalizeFootballSport(match.sport) == 'football'
      ? const ['home', 'draw', 'away']
      : const ['home', 'away'];
  final quick = <({String code, FootballSelectionOption option})>[];
  for (final selection in selections) {
    final odds = data.oddsFor(selection);
    if (odds == null) continue;
    final code = footballQuickOddCode(selection);
    if (code.isEmpty) continue;
    quick.add((
      code: code,
      option: FootballSelectionOption(
        market: 'matchResult',
        selection: selection,
        label: footballSelectionLabel(
          match: match,
          market: 'matchResult',
          selection: selection,
        ),
        odds: odds,
      ),
    ));
  }
  return quick;
}

/// Jour calendaire local (minuit) d'une date.
DateTime footballLocalDay(DateTime value) {
  final local = value.toLocal();
  return DateTime(local.year, local.month, local.day);
}

/// Vrai si deux instants tombent le même jour calendaire local.
bool isSameFootballDay(DateTime a, DateTime b) {
  final first = a.toLocal();
  final second = b.toLocal();
  return first.year == second.year &&
      first.month == second.month &&
      first.day == second.day;
}

const List<String> _footballWeekdaysFr = [
  'lun.',
  'mar.',
  'mer.',
  'jeu.',
  'ven.',
  'sam.',
  'dim.',
];

const List<String> _footballMonthsFr = [
  'janv.',
  'févr.',
  'mars',
  'avr.',
  'mai',
  'juin',
  'juil.',
  'août',
  'sept.',
  'oct.',
  'nov.',
  'déc.',
];

/// Libellé de jour lisible pour une date de match (heure locale) :
/// « Aujourd’hui », « Demain », « Hier » ou « Lun. 28 déc. ».
String footballDayLabel(DateTime? startsAt, {DateTime? now}) {
  if (startsAt == null) return 'Date à confirmer';
  final moment = (now ?? DateTime.now()).toLocal();
  final day = startsAt.toLocal();
  final today = DateTime(moment.year, moment.month, moment.day);
  final target = DateTime(day.year, day.month, day.day);
  final days = target.difference(today).inDays;
  if (days == 0) return 'Aujourd’hui';
  if (days == 1) return 'Demain';
  if (days == -1) return 'Hier';
  final weekday = _footballWeekdaysFr[day.weekday - 1];
  final month = _footballMonthsFr[day.month - 1];
  final capitalized = weekday[0].toUpperCase() + weekday.substring(1);
  return '$capitalized ${day.day} $month';
}

/// Matchs en direct, dédupliqués par identifiant et par affiche horaire.
List<FootballMatch> footballLiveMatches(Iterable<FootballMatch> matches) {
  final seenIds = <String>{};
  final seenSlots = <String>{};
  final result = <FootballMatch>[];
  for (final match in matches) {
    if (!match.isLive) continue;
    final start = match.startsAt?.toUtc().millisecondsSinceEpoch ?? 0;
    final slot =
        '${match.homeTeam.trim().toLowerCase()}|'
        '${match.awayTeam.trim().toLowerCase()}|$start';
    if (!seenIds.add(match.id)) continue;
    if (!seenSlots.add(slot)) continue;
    result.add(match);
  }
  return List<FootballMatch>.unmodifiable(result);
}

/// Matchs à venir dont le coup d'envoi tombe entre [now] et [now] + [window]
/// (48 h par défaut), triés par heure de coup d'envoi et dédupliqués.
///
/// Les matchs terminés, annulés, en direct ou sans date sont ignorés.
List<FootballMatch> footballUpcomingMatches(
  Iterable<FootballMatch> matches, {
  DateTime? now,
  Duration window = const Duration(hours: 48),
}) {
  final moment = (now ?? DateTime.now()).toUtc();
  final limit = moment.add(window);
  final candidates = <FootballMatch>[];
  for (final match in matches) {
    if (match.isLive || match.isSettled || match.isCancelled) continue;
    final startsAt = match.startsAt;
    if (startsAt == null) continue;
    final start = startsAt.toUtc();
    if (start.isBefore(moment) || start.isAfter(limit)) continue;
    candidates.add(match);
  }
  // Ordre déterministe avant déduplication : pour deux enregistrements de la
  // même affiche horaire, l'identifiant le plus petit l'emporte.
  candidates.sort((a, b) {
    final byStart = a.startsAt!.toUtc().compareTo(b.startsAt!.toUtc());
    if (byStart != 0) return byStart;
    return a.id.compareTo(b.id);
  });
  final seenIds = <String>{};
  final seenSlots = <String>{};
  final result = <FootballMatch>[];
  for (final match in candidates) {
    final start = match.startsAt!.toUtc().millisecondsSinceEpoch;
    final slot =
        '${match.homeTeam.trim().toLowerCase()}|'
        '${match.awayTeam.trim().toLowerCase()}|'
        '$start';
    if (!seenIds.add(match.id)) continue;
    if (!seenSlots.add(slot)) continue;
    result.add(match);
  }
  return List<FootballMatch>.unmodifiable(result);
}

/// Groupe de matchs partageant le même jour calendaire local.
class FootballDayGroup {
  const FootballDayGroup({
    required this.key,
    required this.label,
    required this.matches,
  });

  /// Clé stable `AAAA-MM-JJ` (ou `unknown` si la date manque).
  final String key;
  final String label;
  final List<FootballMatch> matches;
}

/// Regroupe des matchs par jour local, du plus tôt au plus tard. Les matchs
/// sans date connue sont placés en dernier dans « Date à confirmer ».
List<FootballDayGroup> footballGroupMatchesByDay(
  Iterable<FootballMatch> matches, {
  DateTime? now,
}) {
  final ordered = <String, FootballDayGroup>{};
  final undated = <FootballMatch>[];
  for (final match in matches) {
    final startsAt = match.startsAt;
    if (startsAt == null) {
      undated.add(match);
      continue;
    }
    final local = startsAt.toLocal();
    final key =
        '${local.year.toString().padLeft(4, '0')}-'
        '${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
    final existing = ordered[key];
    if (existing != null) {
      existing.matches.add(match);
    } else {
      ordered[key] = FootballDayGroup(
        key: key,
        label: footballDayLabel(startsAt, now: now),
        matches: [match],
      );
    }
  }
  final sorted = ordered.values.toList()
    ..sort((a, b) => a.key.compareTo(b.key));
  final groups = [
    for (final group in sorted)
      FootballDayGroup(
        key: group.key,
        label: group.label,
        matches: List<FootballMatch>.unmodifiable(group.matches),
      ),
    if (undated.isNotEmpty)
      FootballDayGroup(
        key: 'unknown',
        label: 'Date à confirmer',
        matches: List<FootballMatch>.unmodifiable(undated),
      ),
  ];
  return List<FootballDayGroup>.unmodifiable(groups);
}

/// Matchs dont le coup d'envoi tombe le jour calendaire local de [day].
List<FootballMatch> footballMatchesOnDay(
  Iterable<FootballMatch> matches,
  DateTime day,
) {
  return matches
      .where(
        (match) =>
            match.startsAt != null && isSameFootballDay(match.startsAt!, day),
      )
      .toList(growable: false);
}

/// Filtres de statut de l'onglet « Mes paris ».
const List<String> footballBetStatusFilters = [
  'all',
  'pending',
  'won',
  'lost',
  'refunded',
  'cashed_out',
];

/// Libellé pluriel d'un filtre de statut de « Mes paris ».
String footballBetFilterLabel(String filter) {
  return switch (filter) {
    'pending' => 'En attente',
    'won' => 'Gagnés',
    'lost' => 'Perdus',
    'refunded' => 'Remboursés',
    'cashed_out' => 'Cashout',
    _ => 'Tous',
  };
}

/// Paris correspondant au filtre de statut (`all` = tous).
List<FootballBet> filterFootballBets(
  Iterable<FootballBet> bets,
  String status,
) {
  if (status == 'all' || status.isEmpty) {
    return bets.toList(growable: false);
  }
  return bets.where((bet) => bet.status == status).toList(growable: false);
}

/// Nombre de paris par statut, toujours avec la clé `all`.
Map<String, int> footballBetStatusCounts(Iterable<FootballBet> bets) {
  final counts = <String, int>{
    'all': 0,
    'pending': 0,
    'won': 0,
    'lost': 0,
    'refunded': 0,
    'cashed_out': 0,
  };
  for (final bet in bets) {
    counts['all'] = counts['all']! + 1;
    if (counts.containsKey(bet.status)) {
      counts[bet.status] = counts[bet.status]! + 1;
    }
  }
  return counts;
}
