import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:winnerlife/game/chess_board_screen.dart';

/// Position de départ, index 0 = a1.
List<String?> initialCells() {
  final cells = List<String?>.filled(64, null);
  const backRank = ['R', 'N', 'B', 'Q', 'K', 'B', 'N', 'R'];
  for (var file = 0; file < 8; file++) {
    cells[file] = backRank[file];
    cells[8 + file] = 'P';
    cells[48 + file] = 'p';
    cells[56 + file] = backRank[file].toLowerCase();
  }
  return cells;
}

Future<void> tapSquare(
  WidgetTester tester,
  int index, {
  bool flipped = false,
}) async {
  final rect = tester.getRect(find.byKey(const Key('chess-board')));
  final cell = rect.width / 8;
  final file = index % 8;
  final rank = index ~/ 8;
  final row = flipped ? rank : 7 - rank;
  final col = flipped ? 7 - file : file;
  await tester.tapAt(
    rect.topLeft + Offset((col + 0.5) * cell, (row + 0.5) * cell),
  );
  await tester.pump();
}

Widget app(Widget child) => MaterialApp(home: child);

void main() {
  testWidgets('affiche le plateau et joue un coup légal', (tester) async {
    int? from;
    int? to;
    String? promotion;

    await tester.pumpWidget(
      app(
        ChessBoardScreen(
          cells: initialCells(),
          sideToMove: 'white',
          mySide: 'white',
          legalMoves: const [
            {'from': 12, 'to': 20},
            {'from': 12, 'to': 28},
          ],
          onMove: (f, t, p) {
            from = f;
            to = t;
            promotion = p;
          },
        ),
      ),
    );

    expect(find.byKey(const Key('chess-board')), findsOneWidget);
    expect(find.text('Blancs'), findsOneWidget);
    expect(find.text('Noirs'), findsOneWidget);

    // e2 puis e4.
    await tapSquare(tester, 12);
    await tapSquare(tester, 28);

    expect(from, 12);
    expect(to, 28);
    expect(promotion, isNull);
  });

  testWidgets('un coup de l’adversaire est ignoré', (tester) async {
    var moved = false;

    await tester.pumpWidget(
      app(
        ChessBoardScreen(
          cells: initialCells(),
          sideToMove: 'black',
          mySide: 'white',
          legalMoves: const [
            {'from': 52, 'to': 36},
          ],
          onMove: (_, _, _) => moved = true,
        ),
      ),
    );

    await tapSquare(tester, 52);
    await tapSquare(tester, 36);

    expect(moved, isFalse);
  });

  testWidgets('la promotion propose la dame et les pièces mineures', (
    tester,
  ) async {
    final cells = List<String?>.filled(64, null);
    cells[4] = 'K';
    cells[63] = 'k';
    cells[52] = 'P';

    int? from;
    int? to;
    String? promotion;

    await tester.pumpWidget(
      app(
        ChessBoardScreen(
          cells: cells,
          sideToMove: 'white',
          mySide: 'white',
          legalMoves: const [
            {'from': 52, 'to': 60, 'promotion': 'Q'},
            {'from': 52, 'to': 60, 'promotion': 'R'},
            {'from': 52, 'to': 60, 'promotion': 'B'},
            {'from': 52, 'to': 60, 'promotion': 'N'},
          ],
          onMove: (f, t, p) {
            from = f;
            to = t;
            promotion = p;
          },
        ),
      ),
    );

    await tapSquare(tester, 52);
    await tapSquare(tester, 60);
    await tester.pumpAndSettle();

    expect(find.text('Choisir la promotion'), findsOneWidget);
    await tester.tap(find.text('Dame'));
    await tester.pumpAndSettle();

    expect(from, 52);
    expect(to, 60);
    expect(promotion, 'Q');
  });

  testWidgets('affiche les coups en SAN, les prises et l’avantage matériel', (
    tester,
  ) async {
    final cells = initialCells();
    cells[57] = null; // cavalier noir b8 capturé
    cells[12] = null; // pion blanc e2 capturé

    await tester.pumpWidget(
      app(
        ChessBoardScreen(
          cells: cells,
          sideToMove: 'white',
          mySide: 'white',
          moves: const [
            {'piece': 'N', 'captured': 'n', 'san': 'Nxb8', 'from': 1, 'to': 57},
            {
              'piece': 'p',
              'captured': 'P',
              'san': 'exd4',
              'from': 36,
              'to': 27,
            },
          ],
        ),
      ),
    );

    expect(find.byKey(const Key('chess-moves')), findsOneWidget);
    expect(find.text('1. Nxb8'), findsOneWidget);
    expect(find.text('exd4'), findsOneWidget);

    // Les blancs ont pris un cavalier noir (♞) ; les noirs un pion blanc (♙).
    expect(find.byKey(const Key('captured-white')), findsOneWidget);
    expect(find.text('\u265E'), findsOneWidget);
    expect(find.byKey(const Key('captured-black')), findsOneWidget);
    expect(find.text('\u2659'), findsOneWidget);

    // +2 pour les blancs : cavalier (3) contre pion (1).
    expect(find.byKey(const Key('advantage-white')), findsOneWidget);
    expect(find.text('+2'), findsOneWidget);
    expect(find.byKey(const Key('advantage-black')), findsNothing);
  });

  testWidgets('le temps restant s’affiche sur la barre du joueur au trait', (
    tester,
  ) async {
    await tester.pumpWidget(
      app(
        ChessBoardScreen(
          cells: initialCells(),
          sideToMove: 'white',
          mySide: 'white',
          whiteClock: '0:42',
          blackClock: '0:30',
        ),
      ),
    );

    expect(find.byKey(const Key('clock-white')), findsOneWidget);
    expect(find.text('0:42'), findsOneWidget);
    expect(find.byKey(const Key('clock-black')), findsNothing);
    expect(find.text('Au trait'), findsNothing);
  });

  testWidgets('le message de fin remplace l’aide sous le plateau', (
    tester,
  ) async {
    await tester.pumpWidget(
      app(
        ChessBoardScreen(
          cells: initialCells(),
          sideToMove: 'black',
          mySide: 'white',
          enabled: false,
          footerText: 'Les blancs gagnent — Échec et mat.',
        ),
      ),
    );

    expect(find.text('Les blancs gagnent — Échec et mat.'), findsOneWidget);
    expect(find.text('Partie terminée.'), findsNothing);
  });

  testWidgets('toucher deux fois la même pièce annule la sélection', (
    tester,
  ) async {
    var moved = false;
    await tester.pumpWidget(
      app(
        ChessBoardScreen(
          cells: initialCells(),
          sideToMove: 'white',
          mySide: 'white',
          legalMoves: const [
            {'from': 12, 'to': 20},
            {'from': 12, 'to': 28},
          ],
          onMove: (_, _, _) => moved = true,
        ),
      ),
    );

    await tapSquare(tester, 12);
    await tapSquare(tester, 12);
    await tapSquare(tester, 28);

    expect(moved, isFalse);
  });

  testWidgets('le plateau est retourné pour les noirs', (tester) async {
    int? from;
    int? to;

    await tester.pumpWidget(
      app(
        ChessBoardScreen(
          cells: initialCells(),
          sideToMove: 'black',
          mySide: 'black',
          legalMoves: const [
            {'from': 52, 'to': 36},
          ],
          onMove: (f, t, _) {
            from = f;
            to = t;
          },
        ),
      ),
    );

    // e7 puis e5, avec les noirs en bas.
    await tapSquare(tester, 52, flipped: true);
    await tapSquare(tester, 36, flipped: true);

    expect(from, 52);
    expect(to, 36);
  });

  testWidgets('la barre de l’adversaire reste au-dessus du plateau', (
    tester,
  ) async {
    await tester.pumpWidget(
      app(
        ChessBoardScreen(
          cells: initialCells(),
          sideToMove: 'white',
          mySide: 'white',
        ),
      ),
    );
    var board = tester.getRect(find.byKey(const Key('chess-board')));
    // Blancs en bas : leur barre est sous le plateau, les noirs au-dessus.
    expect(tester.getCenter(find.text('Noirs')).dy, lessThan(board.top));
    expect(tester.getCenter(find.text('Blancs')).dy, greaterThan(board.bottom));

    await tester.pumpWidget(
      app(
        ChessBoardScreen(
          cells: initialCells(),
          sideToMove: 'black',
          mySide: 'black',
        ),
      ),
    );
    board = tester.getRect(find.byKey(const Key('chess-board')));
    // Noirs en bas : leur barre est sous le plateau, les blancs au-dessus.
    expect(tester.getCenter(find.text('Blancs')).dy, lessThan(board.top));
    expect(tester.getCenter(find.text('Noirs')).dy, greaterThan(board.bottom));
  });
}
