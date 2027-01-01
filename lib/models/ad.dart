/// Publicité (image et texte) diffusée par Gestion WinnerLife.
///
/// Seules les publicités actives renvoyées par `GET /api/ads` sont affichées.
/// L'image reste optionnelle et distante (`/ads/<id>/image`) : si elle échoue,
/// la publicité s'affiche en texte seul. Aucune publicité n'est inventée côté
/// application.
class Ad {
  const Ad({
    required this.id,
    required this.title,
    required this.body,
    this.sortOrder = 0,
    this.imagePath,
  });

  /// Nombre maximal de publicités renvoyées par le serveur.
  static const int maxCount = 20;

  final String id;
  final String title;
  final String body;
  final int sortOrder;

  /// Chemin relatif contrôlé de l'image (`/ads/<id>/image?v=…`) ou `null`.
  final String? imagePath;

  bool get hasImage => imagePath != null;

  /// Construit une publicité depuis un élément de `ads` ; renvoie `null` si
  /// l'entrée est inutilisable (titre ou texte vide).
  static Ad? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final id = '${raw['id'] ?? ''}'.trim();
    final title = '${raw['title'] ?? ''}'.trim();
    final body = '${raw['body'] ?? ''}'.trim();
    if (id.isEmpty || title.isEmpty || body.isEmpty) return null;
    final order = raw['sortOrder'];
    final sortOrder = order is num
        ? order.toInt()
        : int.tryParse('${order ?? ''}') ?? 0;
    final imageAllowed = raw['hasImage'] != false;
    final imagePath = imageAllowed ? _safeImagePath(raw['imageUrl']) : null;
    return Ad(
      id: id,
      title: title,
      body: body,
      sortOrder: sortOrder,
      imagePath: imagePath,
    );
  }

  /// N'accepte qu'un chemin relatif servi par l'API
  /// (`/ads/<identifiant>/image` avec un éventuel `?v=<horodatage>`) : jamais
  /// d'URL externe, de schéma ni de paramètre injecté depuis la réponse.
  static final RegExp _safeImagePattern = RegExp(
    r'^/ads/[A-Za-z0-9_-]+/image(?:\?v=[0-9]+)?$',
  );

  static String? _safeImagePath(Object? raw) {
    if (raw is! String) return null;
    final value = raw.trim();
    if (!_safeImagePattern.hasMatch(value)) return null;
    return value;
  }

  /// Extrait et trie les publicités de la réponse de `GET /api/ads`.
  ///
  /// Toute réponse en échec renvoie une liste vide : l'application n'affiche
  /// alors aucun bloc publicitaire.
  static List<Ad> listFromResponse(Map<String, dynamic> response) {
    if (response['success'] != true) return const <Ad>[];
    final raw = response['ads'];
    if (raw is! List) return const <Ad>[];
    final ads = raw.map(Ad.tryParse).whereType<Ad>().toList();
    ads.sort((a, b) {
      final byOrder = a.sortOrder.compareTo(b.sortOrder);
      return byOrder != 0 ? byOrder : a.id.compareTo(b.id);
    });
    return List<Ad>.unmodifiable(ads.take(maxCount));
  }
}
