import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api_service.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import 'casino_common.dart';

/// Loto / Tombola biquotidien : deux tirages par jour (12:00 et 20:00 UTC),
/// 5 numéros parmi 36, ticket de 100 à 500 GNF. L'empreinte SHA-256 de la
/// graine est publiée avant le tirage ; la graine et les numéros ne sont
/// dévoilés qu'après, et chacun peut vérifier que les numéros en découlent.
class LotoScreen extends StatefulWidget {
  const LotoScreen({super.key});

  @override
  State<LotoScreen> createState() => _LotoScreenState();
}

Map<String, dynamic>? _asMap(dynamic value) =>
    value is Map ? Map<String, dynamic>.from(value) : null;

List<Map<String, dynamic>> _asMapList(dynamic value) {
  if (value is! List) return const <Map<String, dynamic>>[];
  return value
      .whereType<Map>()
      .map(Map<String, dynamic>.from)
      .toList(growable: false);
}

int _asInt(dynamic value, int fallback) {
  if (value is num) return value.toInt();
  return int.tryParse('${value ?? ''}') ?? fallback;
}

List<int> _intList(dynamic value) {
  if (value is! List) return const <int>[];
  return value.map((item) => _asInt(item, 0)).where((v) => v > 0).toList();
}

class _LotoScreenState extends State<LotoScreen> {
  static const List<int> _presetStakes = [100, 200, 300, 400, 500];

  final CasinoIdempotencyGuard _guard = CasinoIdempotencyGuard();
  Timer? _ticker;

  int? _balance;
  bool _balanceLoading = true;
  bool _loading = true;
  bool _refreshing = false;
  String? _error;

  int _pickCount = 5;
  int _numbersMin = 1;
  int _numbersMax = 36;
  int _minTicket = 100;
  int _maxTicket = 500;
  int _prizePoolPercent = 50;

  Map<String, dynamic>? _upcoming;
  List<Map<String, dynamic>> _recent = const [];
  List<Map<String, dynamic>> _tickets = const [];
  final Set<int> _selected = <int>{};
  int _amount = 100;
  bool _buying = false;
  Map<String, dynamic>? _result;
  String? _verifyingId;
  final Map<String, Map<String, dynamic>> _verifyResults = {};

  @override
  void initState() {
    super.initState();
    _load();
    _loadBalance();
    _ticker = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) _load(silent: true);
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  Future<void> _loadBalance() async {
    final balance = await ApiService.getBalance();
    if (!mounted) return;
    setState(() {
      _balance = balance ?? _balance;
      _balanceLoading = false;
    });
  }

  Future<void> _load({bool silent = false}) async {
    if (_refreshing) return;
    _refreshing = true;
    if (!silent && mounted && !_loading) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    final responses = await Future.wait<Map<String, dynamic>>([
      ApiService.fetchLotoState(),
      if (ApiService.isAuthenticated) ApiService.fetchMyLotoTickets(),
    ]);
    if (!mounted) {
      _refreshing = false;
      return;
    }
    _refreshing = false;
    final response = responses.first;
    if (response['success'] != true) {
      if (!silent) {
        setState(() {
          _loading = false;
          _error = '${response['error'] ?? 'Le Loto est momentanément indisponible.'}';
        });
      }
      return;
    }

    final config = _asMap(response['config']);
    final upcoming = _asMap(response['upcoming']);
    final recent = _asMapList(response['recent']);
    final ticketsResponse = responses.length > 1 ? responses[1] : null;
    final ticketsOk = ticketsResponse?['success'] == true;
    final tickets = ticketsOk
        ? _asMapList(ticketsResponse?['tickets'])
        : null;
    final ticketsBalance = ticketsResponse?['balanceGNF'];

    setState(() {
      _loading = false;
      _error = null;
      if (config != null) {
        _pickCount = _asInt(config['pickCount'], _pickCount);
        _numbersMin = _asInt(config['numbersMin'], _numbersMin);
        _numbersMax = _asInt(config['numbersMax'], _numbersMax);
        _minTicket = _asInt(config['minTicketGNF'], _minTicket);
        _maxTicket = _asInt(config['maxTicketGNF'], _maxTicket);
        _prizePoolPercent = _asInt(config['prizePoolPercent'], _prizePoolPercent);
        if (_amount < _minTicket) _amount = _minTicket;
        if (_amount > _maxTicket) _amount = _maxTicket;
      }
      _upcoming = upcoming;
      _recent = recent;
      if (tickets != null) _tickets = tickets;
      if (ticketsBalance is num) {
        _balance = ticketsBalance.toInt();
        _balanceLoading = false;
      }
    });
  }

  void _toggleNumber(int number) {
    if (_buying) return;
    if (_selected.contains(number)) {
      setState(() => _selected.remove(number));
      return;
    }
    if (_selected.length >= _pickCount) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              'Votre grille contient déjà $_pickCount numéros. '
              'Retirez-en un pour le remplacer.',
            ),
          ),
        );
      return;
    }
    setState(() {
      _selected.add(number);
    });
  }

  void _randomPick() {
    if (_buying) return;
    final random = math.Random.secure();
    final pool = [
      for (var value = _numbersMin; value <= _numbersMax; value += 1) value,
    ]..shuffle(random);
    setState(() {
      _selected
        ..clear()
        ..addAll(pool.take(_pickCount));
    });
  }

  Future<void> _openAmountSheet() async {
    if (_buying) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) {
        return _LotoAmountSheet(
          initialAmount: _amount,
          minAmount: _minTicket,
          maxAmount: _maxTicket,
          presets: _presetStakes
              .where((value) => value >= _minTicket && value <= _maxTicket)
              .toList(growable: false),
          onChanged: (value) {
            if (mounted) setState(() => _amount = value);
          },
        );
      },
    );
  }

  Future<void> _buyTicket() async {
    if (_buying) return;
    final upcoming = _upcoming;
    final drawId = '${upcoming?['id'] ?? ''}';
    final numbers = _selected.toList()..sort();
    if (upcoming == null || '${upcoming['status']}' != 'open') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Aucun tirage ouvert : revenez dans quelques instants.'),
        ),
      );
      return;
    }
    if (numbers.length != _pickCount) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Choisissez $_pickCount numéros : ${numbers.length}/$_pickCount '
            'sélectionnés.',
          ),
        ),
      );
      return;
    }
    if (_amount < _minTicket || _amount > _maxTicket) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Prix du ticket invalide : entre '
            '${formatGnf(_minTicket)} et ${formatGnf(_maxTicket)}.',
          ),
        ),
      );
      return;
    }
    if (!ApiService.isAuthenticated) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Connectez-vous pour jouer au Loto.'),
        ),
      );
      return;
    }
    final balance = _balance;
    if (balance != null && _amount > balance) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Solde insuffisant : ${formatGnf(balance)} disponibles pour un '
            'ticket de ${formatGnf(_amount)}.',
          ),
        ),
      );
      return;
    }

    final key = _guard.keyFor('loto', '$drawId|${numbers.join(',')}|$_amount');
    setState(() {
      _buying = true;
      _result = null;
    });
    final response = await ApiService.purchaseLotoTicket(
      numbers: numbers,
      amountGNF: _amount,
      idempotencyKey: key,
    );
    if (!mounted) return;
    if (response['success'] != true) {
      setState(() => _buying = false);
      showCasinoError(context, response);
      return;
    }

    _guard.reset();
    final newBalance = response['newBalanceGNF'];
    setState(() {
      _buying = false;
      _result = response;
      if (newBalance is num) _balance = newBalance.toInt();
      _selected.clear();
      final draw = _asMap(response['draw']);
      if (draw != null) _upcoming = draw;
    });
    await _load(silent: true);
  }

  Future<void> _verifyDraw(String drawId) async {
    if (_verifyingId != null) return;
    setState(() => _verifyingId = drawId);
    final response = await ApiService.verifyLotoDraw(drawId);
    if (!mounted) return;
    setState(() {
      _verifyingId = null;
      _verifyResults[drawId] = response;
    });
    if (response['success'] != true) {
      showCasinoError(context, response);
    }
  }

  Widget _buildUpcomingCard() {
    final upcoming = _upcoming;
    if (upcoming == null) {
      return Container(
        key: const Key('loto-upcoming-card'),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: AppColors.border),
        ),
        child: const Text(
          'Aucun tirage programmé pour le moment.',
          style: TextStyle(fontSize: 12, color: AppColors.muted),
        ),
      );
    }
    final sales = _asInt(upcoming['salesGNF'], 0);
    final prizePool = _asInt(upcoming['prizePoolGNF'], 0);
    final carryIn = _asInt(upcoming['carryInGNF'], 0);
    final ticketsCount = upcoming['ticketsCount'];
    final seedHash = '${upcoming['seedHash'] ?? ''}';
    return Container(
      key: const Key('loto-upcoming-card'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF3A2030), Color(0xFF171120)],
        ),
        border: Border.all(color: AppColors.gold.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: AppColors.gold.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.confirmation_number_rounded,
                  color: AppColors.gold,
                  size: 21,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Prochain tirage',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.5,
                        color: AppColors.muted,
                      ),
                    ),
                    Text(
                      formatDateTime('${upcoming['scheduledAt'] ?? ''}'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: AppColors.cream,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: AppColors.green.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  ticketsCount == null ? 'En cours' : '$ticketsCount tickets',
                  style: const TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w800,
                    color: AppColors.green,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 9),
          Wrap(
            spacing: 6,
            runSpacing: 5,
            children: [
              _LotoStat(
                key: const Key('loto-prize-pool'),
                label: 'Cagnotte',
                value: formatGnf(prizePool),
                highlight: true,
              ),
              _LotoStat(label: 'Ventes', value: formatGnf(sales)),
              if (carryIn > 0)
                _LotoStat(label: 'Report', value: formatGnf(carryIn)),
            ],
          ),
          if (seedHash.isNotEmpty) ...[
            const SizedBox(height: 7),
            Text(
              'Empreinte SHA-256 publiée avant le tirage :',
              style: TextStyle(
                fontSize: 9.5,
                color: AppColors.muted.withValues(alpha: 0.95),
              ),
            ),
            Text(
              seedHash,
              key: const Key('loto-seed-hash'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 9,
                height: 1.25,
                color: AppColors.muted,
                fontFamily: 'monospace',
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSelectionStrip() {
    final selected = _selected.toList()..sort();
    return Container(
      key: const Key('loto-selection'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: selected.isEmpty
                ? Text(
                    'Choisissez $_pickCount numéros sur '
                    '${_numbersMax - _numbersMin + 1}.',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppColors.muted,
                      fontWeight: FontWeight.w600,
                    ),
                  )
                : Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: [
                      for (final value in selected)
                        Container(
                          width: 25,
                          height: 25,
                          alignment: Alignment.center,
                          decoration: const BoxDecoration(
                            color: AppColors.gold,
                            shape: BoxShape.circle,
                          ),
                          child: Text(
                            '$value',
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w900,
                              color: Color(0xFF21180A),
                            ),
                          ),
                        ),
                    ],
                  ),
          ),
          const SizedBox(width: 6),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '${selected.length}/$_pickCount',
                key: const Key('loto-selection-count'),
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w900,
                  color: AppColors.gold,
                ),
              ),
              InkWell(
                key: const Key('loto-random'),
                onTap: _buying ? null : _randomPick,
                child: const Padding(
                  padding: EdgeInsets.symmetric(vertical: 2),
                  child: Text(
                    'Hasard',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      color: AppColors.violet,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildGrid() {
    final count = _numbersMax - _numbersMin + 1;
    return GridView.builder(
      key: const Key('loto-grid'),
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: count,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 6,
        mainAxisSpacing: 5,
        crossAxisSpacing: 5,
        childAspectRatio: 1.18,
      ),
      itemBuilder: (context, index) {
        final value = _numbersMin + index;
        final selected = _selected.contains(value);
        final full = _selected.length >= _pickCount && !selected;
        return _LotoNumberCell(
          key: Key('loto-number-$value'),
          value: value,
          selected: selected,
          dimmed: full,
          enabled: !_buying,
          onTap: () => _toggleNumber(value),
        );
      },
    );
  }

  Widget _buildTicketConfirmation(Map<String, dynamic> result) {
    final ticket = _asMap(result['ticket']);
    final numbers = _intList(ticket?['numbers']);
    final draw = _asMap(result['draw']);
    final stake = _asInt(ticket?['stakeGNF'], _amount);
    return Container(
      key: const Key('loto-ticket-result'),
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: AppColors.green.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.green.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Ticket enregistré • ${formatGnf(stake)}',
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w800,
              color: AppColors.green,
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 5,
            runSpacing: 5,
            children: [
              for (final value in numbers)
                Container(
                  width: 27,
                  height: 27,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AppColors.green.withValues(alpha: 0.16),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: AppColors.green.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Text(
                    '$value',
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w900,
                      color: AppColors.cream,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            'Rattaché au tirage du ${formatDateTime('${draw?['scheduledAt'] ?? ''}')}. '
            'Bonne chance !',
            style: const TextStyle(
              fontSize: 10.5,
              color: AppColors.muted,
              height: 1.35,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRecentDraws() {
    return Column(
      key: const Key('loto-recent'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Derniers tirages',
          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 6),
        if (_recent.isEmpty)
          const Text(
            'Aucun tirage publié pour le moment.',
            style: TextStyle(fontSize: 11.5, color: AppColors.muted),
          )
        else
          for (final draw in _recent) _buildDrawCard(draw),
      ],
    );
  }

  Widget _buildDrawCard(Map<String, dynamic> draw) {
    final id = '${draw['id'] ?? ''}';
    final numbers = _intList(draw['numbers']);
    final parsedTiers = _asMapList(draw['tiers']);
    final seed = '${draw['seed'] ?? ''}';
    final seedHash = '${draw['seedHash'] ?? ''}';
    final verify = _verifyResults[id];
    final verifying = _verifyingId == id;
    return Container(
      key: Key('loto-draw-$id'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  formatDateTime('${draw['scheduledAt'] ?? ''}'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: AppColors.cream,
                  ),
                ),
              ),
              const Text(
                'Tirage effectué',
                style: TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w800,
                  color: AppColors.muted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 7),
          Wrap(
            spacing: 5,
            runSpacing: 5,
            children: [
              for (final value in numbers)
                Container(
                  width: 28,
                  height: 28,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AppColors.gold.withValues(alpha: 0.16),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: AppColors.gold.withValues(alpha: 0.55),
                    ),
                  ),
                  child: Text(
                    '$value',
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w900,
                      color: AppColors.gold,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 10,
            runSpacing: 3,
            children: [
              Text(
                'Cagnotte ${formatGnf(_asInt(draw['prizePoolGNF'], 0))}',
                style: const TextStyle(
                  fontSize: 10.5,
                  color: AppColors.muted,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                'Versés ${formatGnf(_asInt(draw['paidGNF'], 0))}',
                style: const TextStyle(
                  fontSize: 10.5,
                  color: AppColors.green,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                'Report ${formatGnf(_asInt(draw['carryOutGNF'], 0))}',
                style: const TextStyle(
                  fontSize: 10.5,
                  color: AppColors.muted,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          if (parsedTiers.isNotEmpty) ...[
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 3,
              children: [
                for (final tier in parsedTiers)
                  Text(
                    '${tier['matches']}/5 : ${tier['winners']} gagnant${_asInt(tier['winners'], 0) > 1 ? 's' : ''}'
                    '${_asInt(tier['winners'], 0) > 0 ? ' • ${formatGnf(_asInt(tier['prizePerTicketGNF'], 0))}/ticket' : ''}',
                    style: const TextStyle(
                      fontSize: 10,
                      color: AppColors.muted,
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 5),
          if (seed.isNotEmpty)
            Text(
              'Graine : $seed',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 9,
                color: AppColors.muted,
                fontFamily: 'monospace',
              ),
            ),
          if (seedHash.isNotEmpty)
            Text(
              'Empreinte : $seedHash',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 9,
                color: AppColors.muted,
                fontFamily: 'monospace',
              ),
            ),
          const SizedBox(height: 6),
          Row(
            children: [
              OutlinedButton.icon(
                key: Key('loto-verify-$id'),
                onPressed: verifying ? null : () => _verifyDraw(id),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  minimumSize: const Size(0, 32),
                  textStyle: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                icon: verifying
                    ? const SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.verified_rounded, size: 15),
                label: const Text('Vérifier le tirage'),
              ),
            ],
          ),
          if (verify != null)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Text(
                verify['success'] == true
                    ? verify['valid'] == true
                          ? '✓ Tirage vérifié : les numéros découlent bien de la graine et de l’empreinte publiée.'
                          : '✗ Vérification échouée : les numéros ne correspondent pas à l’empreinte publiée.'
                    : '${verify['error'] ?? 'Vérification impossible pour le moment.'}',
                key: Key('loto-verify-result-$id'),
                style: TextStyle(
                  fontSize: 10.5,
                  height: 1.35,
                  fontWeight: FontWeight.w700,
                  color: verify['success'] == true && verify['valid'] == true
                      ? AppColors.green
                      : AppColors.red,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildMyTickets() {
    return Container(
      key: const Key('loto-tickets'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Mes tickets',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          if (!ApiService.isAuthenticated)
            const Text(
              'Connectez-vous pour suivre vos tickets.',
              style: TextStyle(fontSize: 11.5, color: AppColors.muted),
            )
          else if (_tickets.isEmpty)
            const Text(
              'Aucun ticket acheté pour le moment.',
              style: TextStyle(fontSize: 11.5, color: AppColors.muted),
            )
          else
            for (final ticket in _tickets) _buildTicketRow(ticket),
        ],
      ),
    );
  }

  Widget _buildTicketRow(Map<String, dynamic> ticket) {
    final status = '${ticket['status'] ?? 'pending'}';
    final numbers = _intList(ticket['numbers']);
    final prize = _asInt(ticket['prizeGNF'], 0);
    final matches = _asInt(ticket['matches'], 0);
    final draw = _asMap(ticket['draw']);
    final (label, color) = switch (status) {
      'won' => ('Gagné +${formatGnf(prize)} ($matches/5)', AppColors.green),
      'lost' => ('Perdu', AppColors.muted),
      _ => ('En attente du tirage', AppColors.gold),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  numbers.join(' • '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    color: AppColors.cream,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  '${formatDateTime('${draw?['scheduledAt'] ?? ticket['createdAt'] ?? ''}')} '
                  '• ${formatGnf(_asInt(ticket['stakeGNF'], 0))}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 10.5,
                    color: AppColors.muted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 140),
            child: Text(
              label,
              maxLines: 2,
              textAlign: TextAlign.end,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_loading && _upcoming == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _upcoming == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.cloud_off_rounded,
                color: AppColors.muted,
                size: 40,
              ),
              const SizedBox(height: 10),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.muted, fontSize: 12.5),
              ),
              const SizedBox(height: 12),
              FilledButton(
                key: const Key('loto-retry'),
                onPressed: _loading
                    ? null
                    : () {
                        _load();
                        _loadBalance();
                      },
                child: const Text('Réessayer'),
              ),
            ],
          ),
        ),
      );
    }
    final result = _result;
    return ListView(
      key: const Key('loto-scroll'),
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      children: [
        _buildUpcomingCard(),
        const SizedBox(height: 8),
        _buildSelectionStrip(),
        const SizedBox(height: 8),
        _buildGrid(),
        if (result != null) _buildTicketConfirmation(result),
        const SizedBox(height: 12),
        _buildRecentDraws(),
        const SizedBox(height: 10),
        _buildMyTickets(),
        const SizedBox(height: 10),
        Text(
          'Grille de $_pickCount numéros sur '
          '${_numbersMax - _numbersMin + 1} • $_prizePoolPercent % des ventes '
          'reversés aux gagnants (5/5 : 60 %, 4/5 : 25 %, 3/5 : 15 %). '
          'Le reste est reporté au tirage suivant. Jouez avec modération. '
          'Interdit aux moins de 18 ans.',
          textAlign: TextAlign.center,
          style: const TextStyle(
            fontSize: 10.5,
            height: 1.4,
            color: AppColors.muted,
          ),
        ),
      ],
    );
  }

  Widget _buildDock() {
    final upcoming = _upcoming;
    final open = upcoming != null && '${upcoming['status']}' == 'open';
    final canBuy = open && !_buying;
    final presets = _presetStakes
        .where((value) => value >= _minTicket && value <= _maxTicket)
        .toList(growable: false);
    return CasinoDock(
      children: [
        SizedBox(
          height: 32,
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: [
              for (final value in presets) ...[
                _LotoStakeChip(
                  key: Key('loto-stake-$value'),
                  label: formatAmount(value),
                  selected: _amount == value,
                  enabled: canBuy,
                  onTap: () => setState(() => _amount = value),
                ),
                const SizedBox(width: 6),
              ],
            ],
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            CasinoAmountButton(
              key: const Key('loto-amount-button'),
              title: 'Ticket',
              icon: Icons.toll_rounded,
              label: formatGnf(_amount),
              onTap: canBuy ? _openAmountSheet : null,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: SizedBox(
                height: 50,
                child: FilledButton(
                  key: const Key('loto-buy'),
                  onPressed: canBuy ? _buyTicket : null,
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    textStyle: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_buying)
                          const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        else
                          const Icon(Icons.confirmation_number_rounded),
                        const SizedBox(width: 6),
                        Text(
                          _buying
                              ? 'Achat…'
                              : 'Jouer · ${formatGnf(_amount)}',
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Loto / Tombola'),
        actions: [
          IconButton(
            key: const Key('loto-refresh'),
            tooltip: 'Actualiser',
            onPressed: _loading
                ? null
                : () {
                    _load();
                    _loadBalance();
                  },
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: SizedBox(
            width: double.infinity,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
                  child: CasinoBalanceBanner(
                    balance: _balance,
                    loading: _balanceLoading,
                    onRefresh: _loadBalance,
                    compact: true,
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(child: _buildBody()),
                _buildDock(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _LotoStat extends StatelessWidget {
  const _LotoStat({
    super.key,
    required this.label,
    required this.value,
    this.highlight = false,
  });

  final String label;
  final String value;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: highlight
            ? AppColors.gold.withValues(alpha: 0.14)
            : AppColors.surfaceHigh,
        borderRadius: BorderRadius.circular(9),
      ),
      child: Text(
        '$label : $value',
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
          color: highlight ? AppColors.gold : AppColors.cream,
        ),
      ),
    );
  }
}

class _LotoNumberCell extends StatelessWidget {
  const _LotoNumberCell({
    super.key,
    required this.value,
    required this.selected,
    required this.dimmed,
    required this.enabled,
    required this.onTap,
  });

  final int value;
  final bool selected;
  final bool dimmed;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final background = selected
        ? AppColors.gold
        : AppColors.surfaceHigh.withValues(alpha: dimmed ? 0.5 : 1);
    final foreground = selected
        ? const Color(0xFF21180A)
        : dimmed
        ? AppColors.muted.withValues(alpha: 0.55)
        : AppColors.cream;
    return Material(
      color: background,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? AppColors.gold : AppColors.border,
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Text(
            '$value',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w900,
              color: foreground,
            ),
          ),
        ),
      ),
    );
  }
}

class _LotoStakeChip extends StatelessWidget {
  const _LotoStakeChip({
    super.key,
    required this.label,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(20),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: selected
                ? AppColors.gold.withValues(alpha: 0.18)
                : AppColors.surfaceHigh,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: selected ? AppColors.gold : AppColors.border,
              width: selected ? 1.4 : 1,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: enabled
                  ? (selected
                        ? AppColors.cream
                        : AppColors.cream.withValues(alpha: 0.86))
                  : AppColors.muted,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }
}

class _LotoAmountSheet extends StatefulWidget {
  const _LotoAmountSheet({
    required this.initialAmount,
    required this.minAmount,
    required this.maxAmount,
    required this.presets,
    required this.onChanged,
  });

  final int initialAmount;
  final int minAmount;
  final int maxAmount;
  final List<int> presets;
  final ValueChanged<int> onChanged;

  @override
  State<_LotoAmountSheet> createState() => _LotoAmountSheetState();
}

class _LotoAmountSheetState extends State<_LotoAmountSheet> {
  late final TextEditingController _controller;
  late int _amount;

  @override
  void initState() {
    super.initState();
    _amount = widget.initialAmount;
    _controller = TextEditingController(text: '${widget.initialAmount}');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _select(int value) {
    setState(() => _amount = value);
    _controller.text = '$value';
    widget.onChanged(value);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
          child: Column(
            key: const Key('loto-settings-sheet'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white24,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Prix du ticket',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    tooltip: 'Fermer',
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              Text(
                '${formatGnf(widget.minAmount)} à ${formatGnf(widget.maxAmount)}',
                style: const TextStyle(fontSize: 11, color: AppColors.muted),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final value in widget.presets)
                    ChoiceChip(
                      label: Text(formatAmount(value)),
                      selected: _amount == value,
                      onSelected: (_) => _select(value),
                      labelStyle: const TextStyle(fontSize: 12),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('loto-amount-field'),
                controller: _controller,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                onChanged: (text) {
                  final value = int.tryParse(text) ?? 0;
                  setState(() => _amount = value);
                  widget.onChanged(value);
                },
                decoration: InputDecoration(
                  labelText: 'Montant personnalisé',
                  helperText:
                      'Entre ${formatAmount(widget.minAmount)} et '
                      '${formatAmount(widget.maxAmount)} GNF',
                  suffixText: 'GNF',
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: FilledButton(
                  key: const Key('loto-settings-done'),
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Terminé'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
