import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const Map<String, int> _pieceValues = {'p': 1, 'n': 3, 'b': 3, 'r': 5, 'q': 9};

/// Plateau d'échecs piloté par l'état du serveur.
///
/// L'écran ne connaît aucune règle : il affiche les cases reçues et ne propose
/// que les coups présents dans [legalMoves]. C'est le serveur qui arbitre.
/// La liste des coups joués ([moves]) sert uniquement à l'affichage : notation
/// algébrique, pièces capturées et avantage matériel.
class ChessBoardScreen extends StatefulWidget {
  const ChessBoardScreen({
    super.key,
    required this.cells,
    required this.sideToMove,
    this.title = 'Échecs',
    this.mySide,
    this.legalMoves = const [],
    this.moves = const [],
    this.lastMove,
    this.playerNames,
    this.onMove,
    this.header,
    this.inCheck = false,
    this.enabled = true,
    this.whiteClock,
    this.blackClock,
    this.footerText,
  });

  /// 64 cases, index 0 = a1, 7 = h1, 56 = a8. Pièces en notation FEN.
  final List<String?> cells;

  /// `white` ou `black`.
  final String sideToMove;

  final String title;

  /// Camp contrôlé par ce téléphone (`null` : les deux).
  final String? mySide;

  /// Coups légaux envoyés par le serveur pour le camp au trait.
  final List<Map<String, dynamic>> legalMoves;

  /// Coups déjà joués, dans l'ordre : `{ from, to, piece, captured, san… }`.
  final List<Map<String, dynamic>> moves;

  final Map<String, dynamic>? lastMove;
  final (String, String)? playerNames;

  /// Appelé quand un coup complet est choisi par le joueur.
  final void Function(int from, int to, String? promotion)? onMove;

  final Widget? header;
  final bool inCheck;
  final bool enabled;

  /// Temps restant du camp au trait (affiché sur sa barre de joueur).
  final String? whiteClock;
  final String? blackClock;

  /// Remplace le message d'aide sous le plateau (résultat, revanche…).
  final String? footerText;

  @override
  State<ChessBoardScreen> createState() => _ChessBoardScreenState();
}

class _ChessBoardScreenState extends State<ChessBoardScreen> {
  int? _selected;

  @override
  void didUpdateWidget(covariant ChessBoardScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sideToMove != widget.sideToMove ||
        oldWidget.cells != widget.cells ||
        oldWidget.legalMoves != widget.legalMoves) {
      _selected = null;
    }
  }

  bool get _canPlay {
    if (!widget.enabled || widget.onMove == null) return false;
    final side = widget.mySide;
    return side == null || side == widget.sideToMove;
  }

  List<Map<String, dynamic>> _targetsFrom(int from) {
    return widget.legalMoves
        .where((move) => move['from'] == from)
        .toList(growable: false);
  }

  Future<void> _onTapSquare(int index) async {
    if (!_canPlay) return;
    final selected = _selected;

    if (selected == index) {
      setState(() => _selected = null);
      return;
    }

    if (selected != null) {
      final candidates = widget.legalMoves
          .where((move) => move['from'] == selected && move['to'] == index)
          .toList(growable: false);
      if (candidates.isNotEmpty) {
        await _completeMove(selected, index, candidates);
        return;
      }
    }

    final piece = widget.cells[index];
    final side = piece == null
        ? null
        : piece == piece.toUpperCase()
        ? 'white'
        : 'black';
    if (side != null && side == widget.sideToMove) {
      HapticFeedback.selectionClick();
      setState(() => _selected = index);
    } else {
      setState(() => _selected = null);
    }
  }

  Future<void> _completeMove(
    int from,
    int to,
    List<Map<String, dynamic>> candidates,
  ) async {
    final promotions = <String>[];
    for (final move in candidates) {
      final promotion = move['promotion'];
      if (promotion is String && !promotions.contains(promotion)) {
        promotions.add(promotion);
      }
    }

    setState(() => _selected = null);
    if (promotions.isEmpty) {
      HapticFeedback.lightImpact();
      widget.onMove?.call(from, to, null);
      return;
    }
    if (promotions.length == 1) {
      HapticFeedback.lightImpact();
      widget.onMove?.call(from, to, promotions.first);
      return;
    }

    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'Choisir la promotion',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
            for (final promotion in const ['Q', 'R', 'B', 'N'])
              if (promotions.contains(promotion))
                ListTile(
                  leading: Text(
                    _glyph(promotion, white: widget.sideToMove == 'white'),
                    style: const TextStyle(fontSize: 30),
                  ),
                  title: Text(_promotionLabel(promotion)),
                  onTap: () => Navigator.of(ctx).pop(promotion),
                ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (choice != null) {
      HapticFeedback.lightImpact();
      widget.onMove?.call(from, to, choice);
    }
  }

  int _materialBalance() {
    var balance = 0;
    for (final piece in widget.cells) {
      if (piece == null) continue;
      final value = _pieceValues[piece.toLowerCase()] ?? 0;
      final white = piece == piece.toUpperCase();
      balance += white ? value : -value;
    }
    return balance;
  }

  List<String> _capturedBy(String side) {
    final captured = <String>[];
    for (final move in widget.moves) {
      final taken = move['captured'];
      final piece = move['piece'];
      if (taken is! String || piece is! String) continue;
      final moverWhite = piece == piece.toUpperCase();
      if ((side == 'white') == moverWhite) captured.add(taken);
    }
    captured.sort(
      (a, b) => (_pieceValues[b.toLowerCase()] ?? 0).compareTo(
        _pieceValues[a.toLowerCase()] ?? 0,
      ),
    );
    return captured;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final names = widget.playerNames ?? ('Blancs', 'Noirs');
    final over = !widget.enabled;
    final balance = _materialBalance();
    final whiteCaptured = _capturedBy('white');
    final blackCaptured = _capturedBy('black');
    // Le camp du joueur local est toujours en bas : les barres de joueurs
    // suivent le même ordre que le plateau.
    final flipped = widget.mySide == 'black';
    final whiteActive = !over && widget.sideToMove == 'white';
    final blackActive = !over && widget.sideToMove == 'black';

    final whiteBar = _PlayerBar(
      name: names.$1,
      side: 'white',
      active: whiteActive,
      captured: whiteCaptured,
      advantage: balance > 0 ? balance : 0,
      clock: whiteActive ? widget.whiteClock : null,
    );
    final blackBar = _PlayerBar(
      name: names.$2,
      side: 'black',
      active: blackActive,
      captured: blackCaptured,
      advantage: balance < 0 ? -balance : 0,
      clock: blackActive ? widget.blackClock : null,
    );

    final footer =
        widget.footerText ??
        (over
            ? 'Partie terminée.'
            : _canPlay
            ? (_selected == null
                  ? 'Touchez une pièce pour voir ses coups.'
                  : 'Touchez une case en surbrillance.')
            : "En attente du coup de l'adversaire…");

    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: SafeArea(
        child: Column(
          children: [
            if (widget.header != null) widget.header!,
            // L'adversaire est toujours en haut, le joueur local en bas.
            flipped ? whiteBar : blackBar,
            Expanded(
              child: Center(
                child: AspectRatio(
                  aspectRatio: 1,
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final size = math.min(
                          constraints.maxWidth,
                          constraints.maxHeight,
                        );
                        final checkSquare = widget.inCheck
                            ? widget.cells.indexOf(
                                widget.sideToMove == 'white' ? 'K' : 'k',
                              )
                            : -1;
                        return SizedBox(
                          width: size,
                          height: size,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(8),
                              boxShadow: const [
                                BoxShadow(
                                  color: Colors.black26,
                                  blurRadius: 14,
                                  offset: Offset(0, 6),
                                ),
                              ],
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: GestureDetector(
                                onTapDown: (details) {
                                  if (size <= 0) return;
                                  final cell = size / 8;
                                  final col = (details.localPosition.dx / cell)
                                      .floor()
                                      .clamp(0, 7);
                                  final row = (details.localPosition.dy / cell)
                                      .floor()
                                      .clamp(0, 7);
                                  final index = flipped
                                      ? row * 8 + (7 - col)
                                      : (7 - row) * 8 + col;
                                  _onTapSquare(index);
                                },
                                child: CustomPaint(
                                  key: const Key('chess-board'),
                                  painter: _ChessBoardPainter(
                                    cells: widget.cells,
                                    selected: _selected,
                                    targets: _selected == null
                                        ? const {}
                                        : {
                                            for (final move in _targetsFrom(
                                              _selected!,
                                            ))
                                              if (move['to'] is int)
                                                move['to'] as int,
                                          },
                                    lastMove: widget.lastMove,
                                    flipped: flipped,
                                    checkSquare: checkSquare,
                                    darkSquare: const Color(0xFF5E35B1),
                                    lightSquare: const Color(0xFFEDE7F6),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 2),
            _MoveStrip(moves: widget.moves),
            if (widget.inCheck && !over)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Chip(
                  avatar: Icon(
                    Icons.priority_high,
                    size: 16,
                    color: Colors.red.shade700,
                  ),
                  label: const Text('Échec au roi'),
                  labelStyle: TextStyle(
                    color: Colors.red.shade700,
                    fontSize: 12,
                  ),
                  visualDensity: VisualDensity.compact,
                ),
              ),
            flipped ? blackBar : whiteBar,
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
              child: Text(
                footer,
                style: TextStyle(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontSize: 12,
                ),
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PlayerBar extends StatelessWidget {
  const _PlayerBar({
    required this.name,
    required this.side,
    required this.active,
    this.captured = const [],
    this.advantage = 0,
    this.clock,
  });

  final String name;
  final String side;
  final bool active;
  final List<String> captured;
  final int advantage;
  final String? clock;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final white = side == 'white';
    final glyphs = captured
        .map((piece) => _glyph(piece, white: piece == piece.toUpperCase()))
        .join(' ');
    final showClock = clock != null && clock!.isNotEmpty;

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: active
            ? theme.colorScheme.primaryContainer
            : theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Container(
            width: 18,
            height: 18,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: white ? Colors.white : Colors.black87,
              border: Border.all(
                color: white ? Colors.grey.shade400 : Colors.black,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            flex: 3,
            child: Text(
              name,
              style: TextStyle(
                fontWeight: active ? FontWeight.bold : FontWeight.normal,
                fontSize: 14,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (glyphs.isNotEmpty)
            Expanded(
              flex: 4,
              child: Text(
                glyphs,
                key: Key('captured-$side'),
                maxLines: 1,
                overflow: TextOverflow.clip,
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontSize: 14,
                  letterSpacing: 0.4,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          if (advantage > 0)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Text(
                '+$advantage',
                key: Key('advantage-$side'),
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
          const SizedBox(width: 8),
          if (showClock)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: active ? Colors.black87 : Colors.black54,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                clock!,
                key: Key('clock-$side'),
                style: const TextStyle(
                  color: Colors.white,
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
            )
          else if (active)
            Text(
              'Au trait',
              style: TextStyle(
                color: theme.colorScheme.primary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
        ],
      ),
    );
  }
}

class _MoveStrip extends StatelessWidget {
  const _MoveStrip({required this.moves});

  final List<Map<String, dynamic>> moves;

  static String _squareName(dynamic index) {
    if (index is! int || index < 0 || index > 63) return '?';
    return '${String.fromCharCode('a'.codeUnitAt(0) + index % 8)}'
        '${index ~/ 8 + 1}';
  }

  static String _fallback(Map<String, dynamic> move) {
    final piece = move['piece'];
    final from = _squareName(move['from']);
    final to = _squareName(move['to']);
    final capture = move['captured'] != null;
    final promotion = move['promotion'] is String
        ? '=${move['promotion']}'
        : '';
    if (piece is! String || piece.toLowerCase() == 'p') {
      return capture ? '${from[0]}x$to$promotion' : '$from-$to$promotion';
    }
    return '${piece.toUpperCase()}$from${capture ? 'x' : '-'}$to$promotion';
  }

  static String _label(Map<String, dynamic> move, int index) {
    final san = move['san'];
    final notation = san is String && san.isNotEmpty ? san : _fallback(move);
    return index.isEven ? '${index ~/ 2 + 1}. $notation' : notation;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      key: const Key('chess-moves'),
      height: 32,
      margin: const EdgeInsets.symmetric(horizontal: 12),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(10),
      ),
      child: moves.isEmpty
          ? Row(
              children: [
                Icon(
                  Icons.menu_book_outlined,
                  size: 14,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Text(
                  'La liste des coups apparaîtra ici.',
                  style: TextStyle(
                    fontSize: 12,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            )
          : SingleChildScrollView(
              key: const Key('chess-move-list'),
              scrollDirection: Axis.horizontal,
              reverse: true,
              child: Row(
                children: [
                  for (var i = 0; i < moves.length; i++)
                    Padding(
                      padding: EdgeInsets.only(left: i == 0 ? 0 : 10),
                      child: Text(
                        _label(moves[i], i),
                        style: TextStyle(
                          fontSize: 13,
                          fontFamily: 'monospace',
                          fontWeight: i == moves.length - 1
                              ? FontWeight.bold
                              : FontWeight.normal,
                          color: i == moves.length - 1
                              ? theme.colorScheme.primary
                              : theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ),
            ),
    );
  }
}

class _ChessBoardPainter extends CustomPainter {
  _ChessBoardPainter({
    required this.cells,
    required this.selected,
    required this.targets,
    required this.lastMove,
    required this.flipped,
    required this.checkSquare,
    required this.darkSquare,
    required this.lightSquare,
  });

  final List<String?> cells;
  final int? selected;
  final Set<int> targets;
  final Map<String, dynamic>? lastMove;
  final bool flipped;
  final int checkSquare;
  final Color darkSquare;
  final Color lightSquare;

  int _indexAt(int row, int col) {
    // row/col sont des coordonnées visuelles (0,0 en haut à gauche).
    return flipped ? row * 8 + (7 - col) : (7 - row) * 8 + col;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final cell = size.width / 8;
    final paint = Paint();

    final lastFrom = lastMove?['from'];
    final lastTo = lastMove?['to'];

    for (var row = 0; row < 8; row++) {
      for (var col = 0; col < 8; col++) {
        final index = _indexAt(row, col);
        final file = index % 8;
        final rank = index ~/ 8;
        final isDark = (file + rank).isEven;
        final rect = Rect.fromLTWH(col * cell, row * cell, cell, cell);

        paint.color = isDark ? darkSquare : lightSquare;
        canvas.drawRect(rect, paint);

        if (index == lastFrom || index == lastTo) {
          paint.color = const Color(0xFFFFE082).withValues(alpha: 0.45);
          canvas.drawRect(rect, paint);
        }

        if (index == selected) {
          paint.color = const Color(0xFFFFC107).withValues(alpha: 0.6);
          canvas.drawRect(rect, paint);
          final border = Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = cell * 0.05
            ..color = const Color(0xFFB26A00);
          canvas.drawRect(rect.deflate(cell * 0.025), border);
        }

        if (index == checkSquare) {
          final glow = Paint()
            ..shader = RadialGradient(
              colors: [
                Colors.red.withValues(alpha: 0.75),
                Colors.red.withValues(alpha: 0.0),
              ],
            ).createShader(rect);
          canvas.drawRect(rect, glow);
        }

        _paintCoordinate(canvas, rect, index, isDark, file, rank);
        _paintPiece(canvas, rect, cells[index], cell);

        if (targets.contains(index)) {
          if (cells[index] == null) {
            // Case vide : point central discret.
            paint.color = Colors.black.withValues(alpha: 0.28);
            canvas.drawCircle(rect.center, cell * 0.14, paint);
          } else {
            // Capture : anneau autour de la pièce visée.
            final ring = Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = cell * 0.075
              ..color = const Color(0xFFD32F2F).withValues(alpha: 0.75);
            canvas.drawCircle(rect.center, cell * 0.42, ring);
          }
        }
      }
    }
  }

  void _paintCoordinate(
    Canvas canvas,
    Rect rect,
    int index,
    bool dark,
    int file,
    int rank,
  ) {
    // Les coordonnées restent discrètes : rangée à gauche, colonne en bas.
    final color = (dark ? Colors.white : darkSquare).withValues(alpha: 0.55);
    if (rect.left == 0) {
      final label = TextPainter(
        text: TextSpan(
          text: '${rank + 1}',
          style: TextStyle(
            color: color,
            fontSize: rect.width * 0.17,
            fontWeight: FontWeight.w600,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      label.paint(canvas, rect.topLeft + const Offset(3, 2));
    }
    if (rect.bottom >= rect.height * 8 - 1) {
      final letter = String.fromCharCode('a'.codeUnitAt(0) + file);
      final label = TextPainter(
        text: TextSpan(
          text: letter,
          style: TextStyle(
            color: color,
            fontSize: rect.width * 0.17,
            fontWeight: FontWeight.w600,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      label.paint(
        canvas,
        rect.bottomRight - Offset(label.width + 3, label.height + 1),
      );
    }
  }

  void _paintPiece(Canvas canvas, Rect rect, String? piece, double cell) {
    if (piece == null) return;
    final white = piece == piece.toUpperCase();
    final painter = TextPainter(
      text: TextSpan(
        text: _glyph(piece, white: white),
        style: TextStyle(
          fontSize: cell * 0.78,
          height: 1,
          color: white ? Colors.white : const Color(0xFF1A1A1A),
          shadows: [
            Shadow(
              color: white ? Colors.black87 : Colors.white70,
              blurRadius: 2,
              offset: const Offset(0.6, 0.6),
            ),
            Shadow(
              color: white ? Colors.black45 : Colors.black45,
              blurRadius: 4,
              offset: const Offset(0, 1),
            ),
          ],
        ),
      ),
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.center,
    )..layout();
    painter.paint(
      canvas,
      rect.center - Offset(painter.width / 2, painter.height / 2),
    );
  }

  @override
  bool shouldRepaint(covariant _ChessBoardPainter oldDelegate) {
    return oldDelegate.cells != cells ||
        oldDelegate.selected != selected ||
        oldDelegate.targets != targets ||
        oldDelegate.lastMove != lastMove ||
        oldDelegate.flipped != flipped ||
        oldDelegate.checkSquare != checkSquare;
  }
}

String _glyph(String piece, {required bool white}) {
  final lower = piece.toLowerCase();
  final symbol = switch (lower) {
    'k' => white ? '\u2654' : '\u265A',
    'q' => white ? '\u2655' : '\u265B',
    'r' => white ? '\u2656' : '\u265C',
    'b' => white ? '\u2657' : '\u265D',
    'n' => white ? '\u2658' : '\u265E',
    'p' => white ? '\u2659' : '\u265F',
    _ => '?',
  };
  return symbol;
}

String _promotionLabel(String piece) => switch (piece) {
  'Q' => 'Dame',
  'R' => 'Tour',
  'B' => 'Fou',
  'N' => 'Cavalier',
  _ => piece,
};
