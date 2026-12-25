import 'package:flutter/foundation.dart';

import 'football_logic.dart';

/// Panier de sélections du coupon. Une seule sélection est gardée par match :
/// ajouter une autre cote du même match remplace la précédente. Le panier vit
/// le temps de la session de paris ; le serveur reste seul juge des cotes
/// réelles, du débit et du règlement.
class FootballComboCart extends ChangeNotifier {
  final Map<String, FootballComboSelection> _selections =
      <String, FootballComboSelection>{};

  /// Sélections dans leur ordre d'ajout.
  List<FootballComboSelection> get selections =>
      List<FootballComboSelection>.unmodifiable(_selections.values);

  int get count => _selections.length;
  bool get isEmpty => _selections.isEmpty;
  bool get isNotEmpty => _selections.isNotEmpty;
  bool get isFull => _selections.length >= footballComboMaxLegs;

  /// Cote estimée du combiné à partir des cotes affichées.
  double get odds =>
      footballComboOdds(_selections.values.map((selection) => selection.odds));

  bool get oddsTooHigh => odds > footballMaxComboOdds;

  FootballComboSelection? selectionForMatch(String matchId) =>
      _selections[matchId];

  /// Vrai si la sélection indiquée est déjà celle retenue pour ce match.
  bool selectionMatches(String matchId, String market, String selection) {
    final existing = _selections[matchId];
    return existing != null &&
        existing.market == market &&
        existing.selection == selection;
  }

  /// Ajoute la sélection ou remplace celle déjà choisie pour ce match.
  void add(FootballComboSelection selection) {
    if (!_selections.containsKey(selection.matchId) && isFull) return;
    _selections[selection.matchId] = selection;
    notifyListeners();
  }

  void remove(String matchId) {
    if (_selections.remove(matchId) != null) notifyListeners();
  }

  void clear() {
    if (_selections.isEmpty) return;
    _selections.clear();
    notifyListeners();
  }
}

/// Panier partagé par la session de paris : l'accueil, la liste des matchs, la
/// fiche match et l'onglet Coupon manipulent le même coupon. Les tests le
/// vident dans leur `setUp` pour repartir d'un coupon vide.
final FootballComboCart footballCouponCart = FootballComboCart();
