/// Vue d'un jeu HTML5 / WebGL embarqué (GDevelop), choisie selon
/// la plateforme à la compilation.
///
/// - Android, iOS, bureaux : WebView native (`webview_flutter`) ;
/// - navigateur (PC, iPhone) : iframe HTML intégrée au DOM.
///
/// `webview_flutter` n'a pas d'implémentation web : importer la vue web
/// conditionnellement permet à `flutter build web` de compiler sans WebView.
library;

export 'embedded_game_view_stub.dart'
    if (dart.library.io) 'embedded_game_view_io.dart'
    if (dart.library.js_interop) 'embedded_game_view_web.dart';
