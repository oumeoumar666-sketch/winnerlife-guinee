import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Identité d'une compétition de paris sportifs suivie par WinnerLife.
///
/// Les libellés, codes et sports sont identiques à ceux du service IA et de
/// Gestion WinnerLife ; l'emblème officiel est embarqué dans l'application
/// (`assets/competitions/`, source ESPN) pour s'afficher même hors ligne.
class CompetitionIdentity {
  const CompetitionIdentity({
    required this.name,
    required this.region,
    required this.code,
    required this.sport,
    required this.slug,
  });

  final String name;
  final String region;
  final String code;
  final String sport;
  final String slug;

  /// Chemin de l'emblème officiel de la compétition.
  String get emblemAsset => 'assets/competitions/$slug.png';

  String get lookupKey => competitionLookupKey(name);
}

/// Les 25 compétitions suivies : 21 de football, 2 de basketball et 2 de
/// football américain.
const List<CompetitionIdentity> competitionIdentities = [
  // Football — compétitions historiques.
  CompetitionIdentity(
    name: 'Premier League',
    region: 'Championnat d’Angleterre',
    code: 'ENG',
    sport: 'football',
    slug: 'premier-league',
  ),
  CompetitionIdentity(
    name: 'Ligue 1',
    region: 'Championnat de France',
    code: 'FRA',
    sport: 'football',
    slug: 'ligue-1',
  ),
  CompetitionIdentity(
    name: 'Bundesliga',
    region: 'Championnat d’Allemagne',
    code: 'GER',
    sport: 'football',
    slug: 'bundesliga',
  ),
  CompetitionIdentity(
    name: 'LaLiga',
    region: 'Championnat d’Espagne',
    code: 'ESP',
    sport: 'football',
    slug: 'laliga',
  ),
  CompetitionIdentity(
    name: 'Serie A',
    region: 'Championnat d’Italie',
    code: 'ITA',
    sport: 'football',
    slug: 'serie-a',
  ),
  CompetitionIdentity(
    name: 'Ligue des champions',
    region: 'Coupe d’Europe',
    code: 'UCL',
    sport: 'football',
    slug: 'ligue-des-champions',
  ),
  CompetitionIdentity(
    name: 'Ligue Europa',
    region: 'Coupe d’Europe',
    code: 'UEL',
    sport: 'football',
    slug: 'ligue-europa',
  ),
  CompetitionIdentity(
    name: 'Ligue Conférence',
    region: 'Coupe d’Europe',
    code: 'UECL',
    sport: 'football',
    slug: 'ligue-conference',
  ),
  // Football — championnats et coupes supplémentaires.
  CompetitionIdentity(
    name: 'Championship',
    region: 'Championnat d’Angleterre (D2)',
    code: 'CHA',
    sport: 'football',
    slug: 'championship',
  ),
  CompetitionIdentity(
    name: 'FA Cup',
    region: 'Coupe d’Angleterre',
    code: 'FAC',
    sport: 'football',
    slug: 'fa-cup',
  ),
  CompetitionIdentity(
    name: 'Serie B',
    region: 'Championnat d’Italie (D2)',
    code: 'IT2',
    sport: 'football',
    slug: 'serie-b',
  ),
  CompetitionIdentity(
    name: 'LaLiga 2',
    region: 'Championnat d’Espagne (D2)',
    code: 'ES2',
    sport: 'football',
    slug: 'laliga-2',
  ),
  CompetitionIdentity(
    name: 'Ligue 2',
    region: 'Championnat de France (D2)',
    code: 'FR2',
    sport: 'football',
    slug: 'ligue-2',
  ),
  CompetitionIdentity(
    name: 'Eredivisie',
    region: 'Championnat des Pays-Bas',
    code: 'NED',
    sport: 'football',
    slug: 'eredivisie',
  ),
  CompetitionIdentity(
    name: 'Primeira Liga',
    region: 'Championnat du Portugal',
    code: 'POR',
    sport: 'football',
    slug: 'primeira-liga',
  ),
  CompetitionIdentity(
    name: 'Süper Lig',
    region: 'Championnat de Turquie',
    code: 'TUR',
    sport: 'football',
    slug: 'super-lig',
  ),
  CompetitionIdentity(
    name: 'Belgian Pro League',
    region: 'Championnat de Belgique',
    code: 'BEL',
    sport: 'football',
    slug: 'belgian-pro-league',
  ),
  CompetitionIdentity(
    name: 'Scottish Premiership',
    region: 'Championnat d’Écosse',
    code: 'SCO',
    sport: 'football',
    slug: 'scottish-premiership',
  ),
  CompetitionIdentity(
    name: 'Liga MX',
    region: 'Championnat du Mexique',
    code: 'MEX',
    sport: 'football',
    slug: 'liga-mx',
  ),
  CompetitionIdentity(
    name: 'Saudi Pro League',
    region: 'Championnat d’Arabie saoudite',
    code: 'KSA',
    sport: 'football',
    slug: 'saudi-pro-league',
  ),
  CompetitionIdentity(
    name: 'CAF Champions League',
    region: 'Ligue des champions africaine',
    code: 'CAF',
    sport: 'football',
    slug: 'caf-champions-league',
  ),
  // Basketball.
  CompetitionIdentity(
    name: 'NBA',
    region: 'Championnat des États-Unis',
    code: 'USA',
    sport: 'basketball',
    slug: 'nba',
  ),
  CompetitionIdentity(
    name: 'NCAA Men’s Basketball',
    region: 'Championnat universitaire américain',
    code: 'NCAA',
    sport: 'basketball',
    slug: 'ncaa-basketball',
  ),
  // Football américain.
  CompetitionIdentity(
    name: 'NFL',
    region: 'Championnat des États-Unis',
    code: 'USA',
    sport: 'american_football',
    slug: 'nfl',
  ),
  CompetitionIdentity(
    name: 'NCAA Football',
    region: 'Championnat universitaire américain',
    code: 'NCAA',
    sport: 'american_football',
    slug: 'ncaa-football',
  ),
];

const Map<String, String> _letterFoldings = {
  'à': 'a',
  'á': 'a',
  'â': 'a',
  'ã': 'a',
  'ä': 'a',
  'å': 'a',
  'ç': 'c',
  'è': 'e',
  'é': 'e',
  'ê': 'e',
  'ë': 'e',
  'ì': 'i',
  'í': 'i',
  'î': 'i',
  'ï': 'i',
  'ñ': 'n',
  'ò': 'o',
  'ó': 'o',
  'ô': 'o',
  'õ': 'o',
  'ö': 'o',
  'ù': 'u',
  'ú': 'u',
  'û': 'u',
  'ü': 'u',
  'ý': 'y',
  'ÿ': 'y',
  'œ': 'oe',
  'æ': 'ae',
  '’': "'",
  '‘': "'",
  '´': "'",
  '`': "'",
};

/// Normalise un libellé de compétition : casse, accents, apostrophes et
/// espaces multiples sont ignorés pour retrouver la compétition côté serveur.
String competitionLookupKey(String value) {
  final buffer = StringBuffer();
  for (final rune in value.toLowerCase().runes) {
    final char = String.fromCharCode(rune);
    buffer.write(_letterFoldings[char] ?? char);
  }
  return buffer.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
}

final Map<String, CompetitionIdentity> _identitiesByKey = {
  for (final identity in competitionIdentities) identity.lookupKey: identity,
};

/// Retrouve la compétition correspondant à un libellé (celui du serveur ou de
/// l'onglet Compétitions), ou `null` si elle n'est pas suivie.
CompetitionIdentity? competitionIdentityFor(String? name) {
  if (name == null) return null;
  final key = competitionLookupKey(name);
  if (key.isEmpty) return null;
  return _identitiesByKey[key];
}

/// Emblème officiel d'une compétition, sur une pastille claire pour rester
/// lisible sur le thème sombre (même principe que les logos des clubs).
///
/// Sans compétition connue, affiche un trophée doré ; si l'image ne se charge
/// pas, le code court (ENG, UCL, NBA…) sert de repli.
class CompetitionEmblem extends StatelessWidget {
  const CompetitionEmblem({super.key, required this.identity, this.size = 44});

  final CompetitionIdentity? identity;
  final double size;

  @override
  Widget build(BuildContext context) {
    final info = identity;
    final radius = BorderRadius.circular(size * 0.28);
    if (info == null) {
      return Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: AppColors.gold.withValues(alpha: 0.12),
          borderRadius: radius,
          border: Border.all(color: AppColors.gold.withValues(alpha: 0.25)),
        ),
        child: Icon(
          Icons.emoji_events_rounded,
          color: AppColors.gold,
          size: size * 0.52,
        ),
      );
    }
    return Semantics(
      image: true,
      label: 'Emblème ${info.name}',
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        padding: EdgeInsets.all(size * 0.13),
        decoration: BoxDecoration(
          color: AppColors.cream,
          borderRadius: radius,
          border: Border.all(color: AppColors.border),
        ),
        child: Image.asset(
          info.emblemAsset,
          fit: BoxFit.contain,
          filterQuality: FilterQuality.medium,
          cacheWidth: (size * 4).round(),
          errorBuilder: (context, error, stackTrace) => FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              info.code,
              maxLines: 1,
              style: TextStyle(
                color: AppColors.midnight,
                fontWeight: FontWeight.w900,
                fontSize: size * 0.28,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
