import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Documents légaux de WinnerLife, consultables sans compte depuis la page démo
/// et depuis les paramètres.
enum LegalDocument { mentions, terms, privacy, responsibleGaming }

extension LegalDocumentView on LegalDocument {
  String get title => switch (this) {
    LegalDocument.mentions => 'Mentions légales',
    LegalDocument.terms => 'Conditions d’utilisation',
    LegalDocument.privacy => 'Politique de confidentialité',
    LegalDocument.responsibleGaming => 'Jeu responsable',
  };

  String get subtitle => switch (this) {
    LegalDocument.mentions =>
      'Éditeur, hébergement, propriété intellectuelle et droit applicable.',
    LegalDocument.terms => 'Les règles qui encadrent l’ouverture d’un compte et l’utilisation de WinnerLife.',
    LegalDocument.privacy =>
      'Quelles données sont traitées, pourquoi et comment exercer tes droits.',
    LegalDocument.responsibleGaming =>
      'Prévenir les risques liés aux jeux d’argent : 18 ans minimum.',
  };

  IconData get icon => switch (this) {
    LegalDocument.mentions => Icons.gavel_rounded,
    LegalDocument.terms => Icons.description_outlined,
    LegalDocument.privacy => Icons.privacy_tip_outlined,
    LegalDocument.responsibleGaming => Icons.health_and_safety_outlined,
  };

  String get keyName => switch (this) {
    LegalDocument.mentions => 'mentions',
    LegalDocument.terms => 'terms',
    LegalDocument.privacy => 'privacy',
    LegalDocument.responsibleGaming => 'responsible-gaming',
  };
}

/// Informations d'identification de l'éditeur.
///
/// À compléter avec les données officielles (raison sociale, RCCM, NIF,
/// adresse et coordonnées de contact) avant le lancement commercial. Ces
/// valeurs sont volontairement neutres tant que l'immatriculation n'est pas
/// finalisée : ne jamais inventer un numéro ou une adresse.
class LegalInfo {
  LegalInfo._();

  static const String brand = 'WinnerLife';
  static const String country = 'République de Guinée';
  static const String operatorStatus = 'plateforme en cours de lancement';
  static const String registration =
      'Immatriculation (RCCM / NIF) en cours de finalisation';
  static const String address = 'Conakry, République de Guinée';
  static const String contact =
      'Coordonnées de contact à publier prochainement';
  static const String lastUpdate = '29 décembre 2026';
}

class LegalSection {
  const LegalSection({
    this.heading,
    this.paragraphs = const [],
    this.bullets = const [],
  });

  final String? heading;
  final List<String> paragraphs;
  final List<String> bullets;
}

/// Contenu d'un document légal. Fonction pure : facile à tester et à réutiliser.
List<LegalSection> legalSections(LegalDocument document) {
  return switch (document) {
    LegalDocument.mentions => _mentionsSections(),
    LegalDocument.terms => _termsSections(),
    LegalDocument.privacy => _privacySections(),
    LegalDocument.responsibleGaming => _responsibleGamingSections(),
  };
}

List<LegalSection> _mentionsSections() {
  return const [
    LegalSection(
      heading: 'Éditeur de la plateforme',
      paragraphs: [
        'WinnerLife est une plateforme de jeux et de paris en ligne destinée '
            'aux utilisateurs majeurs (+18 ans), accessible depuis la Guinée et '
            'la diaspora. Éditeur : WinnerLife. Statut : '
            '${LegalInfo.operatorStatus}. Siège : ${LegalInfo.address}. '
            '${LegalInfo.registration}. Contact : ${LegalInfo.contact}.',
      ],
    ),
    LegalSection(
      heading: 'Hébergement et prestataires techniques',
      paragraphs: [
        'Le site est hébergé par Firebase Hosting (Google) et son backend '
            'applicatif par Render. Les paiements Mobile Money sont opérés par '
            'les opérateurs partenaires (Orange Money Guinée, MTN MoMo Guinée) '
            'ou leurs prestataires autorisés. WinnerLife n’a jamais accès à ton '
            'code secret Mobile Money.',
      ],
    ),
    LegalSection(
      heading: 'Propriété intellectuelle',
      paragraphs: [
        'La marque WinnerLife, les textes, visuels, logos, interfaces et '
            'éléments de jeu sont protégés par les règles applicables en '
            'matière de propriété intellectuelle. Toute reproduction, '
            'représentation ou utilisation non autorisée est interdite.',
      ],
    ),
    LegalSection(
      heading: 'Public et avertissement',
      paragraphs: [
        'L’accès à WinnerLife est strictement réservé aux personnes âgées de '
            '18 ans ou plus. Les jeux d’argent et les paris comportent des '
            'risques d’endettement, d’isolement et de dépendance. Ne joue que '
            'ce que tu peux te permettre de perdre.',
      ],
    ),
    LegalSection(
      heading: 'Droit applicable',
      paragraphs: [
        'Les présentes mentions sont soumises au droit guinéen. En cas de '
            'litige, les juridictions compétentes de Conakry sont saisies, sous '
            'réserve des règles impératives applicables aux consommateurs.',
      ],
    ),
  ];
}

List<LegalSection> _termsSections() {
  return const [
    LegalSection(
      heading: '1. Objet et acceptation',
      paragraphs: [
        'Les présentes conditions d’utilisation régissent l’accès à WinnerLife '
            'et l’utilisation de ses services. En créant un compte ou en '
            'utilisant la plateforme, tu acceptes ces conditions et tu déclares '
            'avoir au moins 18 ans et la capacité juridique de contracter.',
      ],
    ),
    LegalSection(
      heading: '2. Compte joueur',
      bullets: [
        'Un seul compte par personne : les comptes multiples sont interdits.',
        'Les informations fournies (nom, téléphone, e-mail) doivent être exactes '
            'et tenues à jour.',
        'Tu es responsable de la confidentialité de tes identifiants. Ne '
            'partage jamais ton code secret Mobile Money ni tes mots de passe.',
        'Toute fraude, usurpation d’identité ou ouverture de compte pour un '
            'mineur peut entraîner la suspension du compte.',
      ],
    ),
    LegalSection(
      heading: '3. Vérification d’identité (KYC)',
      paragraphs: [
        'Les dépôts, retraits et certaines actions peuvent être soumis à une '
            'vérification d’identité. Les documents transmis doivent être '
            'valides, lisibles et authentiques. Un compte non vérifié peut '
            'voir ses retraits limités ou suspendus jusqu’à validation.',
      ],
    ),
    LegalSection(
      heading: '4. Portefeuille, dépôts et retraits',
      bullets: [
        'Les soldes sont exprimés en francs guinéens (GNF).',
        'Les dépôts s’effectuent par Mobile Money (Orange Money, MTN MoMo) ou '
            'par tout autre moyen affiché sur la plateforme.',
        'Le portefeuille est crédité uniquement après confirmation officielle '
            'de l’opérateur de paiement : un retour de navigateur ou une '
            'capture d’écran ne suffit jamais.',
        'Les retraits peuvent être soumis à vérification et à validation '
            'manuelle, notamment pour prévenir la fraude.',
      ],
    ),
    LegalSection(
      heading: '5. Jeux et paris',
      paragraphs: [
        'Les cotes, résultats, coups et gains sont validés par le serveur de '
            'WinnerLife, qui fait foi en cas d’écart d’affichage. Les gains ne '
            'sont jamais garantis et les pertes sont possibles. Les jeux sont '
            'réservés aux personnes majeures et doivent être pratiqués de '
            'manière responsable.',
      ],
    ),
    LegalSection(
      heading: '6. Usage interdit',
      bullets: [
        'Frapper, modifier ou contourner le fonctionnement technique de la '
            'plateforme.',
        'Utiliser des moyens de paiement volés, frauduleux ou obtenus '
            'irrégulièrement.',
        'Blanchir des fonds ou participer à une activité illicite.',
        'Jouer pour le compte d’un tiers, d’un mineur ou avec de l’argent '
            'emprunté.',
      ],
    ),
    LegalSection(
      heading: '7. Suspension et clôture',
      paragraphs: [
        'WinnerLife peut suspendre ou clôturer un compte en cas de violation '
            'des présentes conditions, de suspicion de fraude ou d’obligation '
            'légale. Tu peux demander la fermeture de ton compte à tout moment '
            'auprès du support ; les fonds légitimement acquis sont traités '
            'selon les vérifications applicables.',
      ],
    ),
    LegalSection(
      heading: '8. Responsabilité et disponibilité',
      paragraphs: [
        'WinnerLife met en œuvre des moyens raisonnables pour assurer la '
            'disponibilité et la sécurité du service, sans garantir une absence '
            'totale d’interruption, de maintenance ou d’erreur technique. '
            'L’utilisation du service se fait sous la responsabilité du joueur, '
            'dans le respect des lois applicables.',
      ],
    ),
    LegalSection(
      heading: '9. Modification et droit applicable',
      paragraphs: [
        'Ces conditions peuvent être mises à jour ; la version applicable est '
            'celle publiée sur la plateforme. Elles sont soumises au droit '
            'guinéen. En cas de litige, les juridictions compétentes de Conakry '
            'sont saisies, sous réserve des règles impératives applicables aux '
            'consommateurs.',
      ],
    ),
  ];
}

List<LegalSection> _privacySections() {
  return const [
    LegalSection(
      heading: '1. Données collectées',
      bullets: [
        'Compte : nom ou pseudo, numéro de téléphone, adresse e-mail, '
            'identifiant joueur.',
        'Vérification d’identité (KYC) : pièce d’identité, adresse, documents '
            'justificatifs.',
        'Transactions : dépôts, retraits, paris, gains, références de paiement '
            'Mobile Money.',
        'Données techniques : adresse IP, logs de connexion, type d’appareil, '
            'données de sécurité.',
      ],
    ),
    LegalSection(
      heading: '2. Finalités du traitement',
      bullets: [
        'Gérer ton compte, tes dépôts, tes retraits et tes parties.',
        'Vérifier ton identité et prévenir la fraude, le blanchiment et les '
            'usages abusifs.',
        'Assurer le support, la sécurité et l’amélioration du service.',
        'Respecter les obligations légales et réglementaires applicables.',
      ],
    ),
    LegalSection(
      heading: '3. Bases légales et consentement',
      paragraphs: [
        'Les données sont traitées pour exécuter le contrat qui te lie à '
            'WinnerLife, pour respecter nos obligations légales et, lorsque '
            'cela est requis, sur la base de ton consentement. Tu peux retirer '
            'ton consentement à tout moment pour les traitements qui en '
            'dépendent.',
      ],
    ),
    LegalSection(
      heading: '4. Destinataires',
      paragraphs: [
        'Les données sont accessibles aux prestataires techniques qui '
            'hébergent la plateforme (Firebase/Google, Render), aux opérateurs '
            'de paiement Mobile Money partenaires et aux autorités légalement '
            'habilitées. WinnerLife ne vend pas tes données personnelles.',
      ],
    ),
    LegalSection(
      heading: '5. Durée de conservation et sécurité',
      paragraphs: [
        'Les données sont conservées pendant la durée de vie de ton compte, '
            'puis archivées ou supprimées conformément aux obligations légales '
            'applicables. Des mesures techniques et organisationnelles '
            'raisonnables protègent les accès (jetons de session, accès '
            'restreint aux données, échanges sécurisés). Aucun système n’est '
            'infaillible : ne communique jamais ton code secret Mobile Money.',
      ],
    ),
    LegalSection(
      heading: '6. Tes droits',
      paragraphs: [
        'Conformément à la réglementation guinéenne applicable, tu peux '
            'demander l’accès, la rectification, la suppression ou la '
            'limitation du traitement de tes données, et t’opposer à certains '
            'traitements. Pour exercer ces droits, contacte l’éditeur aux '
            'coordonnées indiquées dans les mentions légales.',
      ],
    ),
    LegalSection(
      heading: '7. Stockage local et cookies',
      paragraphs: [
        'L’application utilise le stockage local de ton navigateur ou de ton '
            'appareil pour conserver ta session, tes préférences et le bon '
            'fonctionnement du service. WinnerLife n’utilise pas de cookies '
            'publicitaires tiers.',
      ],
    ),
  ];
}

List<LegalSection> _responsibleGamingSections() {
  return const [
    LegalSection(
      heading: '18 ans et plus, sans exception',
      paragraphs: [
        'L’accès à WinnerLife est strictement interdit aux personnes de moins '
            'de 18 ans. Ne crée jamais de compte pour un mineur et ne lui prête '
            'jamais ton téléphone ou tes identifiants.',
      ],
    ),
    LegalSection(
      heading: 'Les risques à connaître',
      paragraphs: [
        'Les jeux d’argent et les paris ne sont pas un moyen de gagner sa vie. '
            'Ils comportent des risques d’endettement, d’isolement et de '
            'dépendance. Les gains ne sont jamais garantis et tu peux perdre '
            'tout ce que tu mises.',
      ],
    ),
    LegalSection(
      heading: 'Bonnes pratiques',
      bullets: [
        'Fixe-toi un budget et une durée de jeu avant de commencer, et ne les '
            'dépasse pas.',
        'Ne mise jamais de l’argent emprunté, destiné au loyer, à la nourriture '
            'ou à ta famille.',
        'Ne joue pas sous l’effet de l’alcool, de la colère, de la fatigue ou '
            'de la pression.',
        'Fais des pauses régulières et garde du temps pour d’autres activités.',
      ],
    ),
    LegalSection(
      heading: 'Demander de l’aide',
      paragraphs: [
        'Si le jeu cesse d’être un loisir ou si tu ressens le besoin de jouer '
            'pour te refaire, éloigne-toi de la plateforme et parles-en à une '
            'personne de confiance ou à un professionnel de santé. Tu peux '
            'demander la fermeture de ton compte auprès du support.',
      ],
    ),
  ];
}

/// Écran d'affichage d'un document légal.
class LegalScreen extends StatelessWidget {
  const LegalScreen({super.key, required this.document});

  final LegalDocument document;

  @override
  Widget build(BuildContext context) {
    final sections = legalSections(document);
    return Scaffold(
      key: const Key('legal-screen'),
      appBar: AppBar(
        title: Text(document.title),
        leading: IconButton(
          key: const Key('legal-back'),
          icon: const Icon(Icons.arrow_back_rounded),
          tooltip: 'Retour',
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ),
      body: Stack(
        children: [
          const Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(gradient: AppColors.glow),
              ),
            ),
          ),
          ListView(
            key: Key('legal-scroll-${document.keyName}'),
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 36),
            children: [
              _LegalHeader(document: document),
              const SizedBox(height: 14),
              for (final section in sections)
                _LegalSectionCard(section: section),
              const SizedBox(height: 4),
              const _LegalFooterNote(),
            ],
          ),
        ],
      ),
    );
  }
}

class _LegalHeader extends StatelessWidget {
  const _LegalHeader({required this.document});

  final LegalDocument document;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: AppColors.gold.withValues(alpha: 0.28)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: AppColors.gold.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(document.icon, color: AppColors.gold, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  document.title,
                  style: const TextStyle(
                    color: AppColors.cream,
                    fontSize: 19,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.4,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            document.subtitle,
            style: const TextStyle(
              color: AppColors.muted,
              fontSize: 13,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              const Icon(
                Icons.update_rounded,
                color: AppColors.muted,
                size: 14,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Dernière mise à jour : ${LegalInfo.lastUpdate}',
                  style: const TextStyle(
                    color: AppColors.muted,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _LegalSectionCard extends StatelessWidget {
  const _LegalSectionCard({required this.section});

  final LegalSection section;

  @override
  Widget build(BuildContext context) {
    const bodyStyle = TextStyle(
      color: Color(0xFFE7E0D2),
      fontSize: 13.5,
      height: 1.52,
    );
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (section.heading != null) ...[
            Text(
              section.heading!,
              style: const TextStyle(
                color: AppColors.gold,
                fontSize: 14.5,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.2,
              ),
            ),
            const SizedBox(height: 8),
          ],
          for (final paragraph in section.paragraphs)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(paragraph, style: bodyStyle),
            ),
          for (final bullet in section.bullets)
            Padding(
              padding: const EdgeInsets.only(bottom: 7),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 1),
                    child: Text(
                      '•',
                      style: TextStyle(
                        color: AppColors.gold,
                        fontSize: 15,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Text(bullet, style: bodyStyle)),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _LegalFooterNote extends StatelessWidget {
  const _LegalFooterNote();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.gold.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.gold.withValues(alpha: 0.22)),
      ),
      child: const Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.warning_amber_rounded, color: AppColors.gold, size: 18),
          SizedBox(width: 9),
          Expanded(
            child: Text(
              'Réservé aux personnes majeures (+18 ans). Jouer comporte des '
              'risques : endettement, isolement, dépendance.',
              style: TextStyle(
                color: AppColors.cream,
                fontSize: 12,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
