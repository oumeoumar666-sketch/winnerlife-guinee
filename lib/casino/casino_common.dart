import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api_service.dart';
import '../routes.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';

/// Bornes de mise identiques à celles du serveur (`src/casino.js`).
const int casinoMinBetGNF = 100;
const int casinoMaxBetGNF = 500000;
const List<int> casinoBetPresets = [500, 1000, 2000, 5000, 10000, 25000];

bool isValidCasinoBet(int amount) =>
    amount >= casinoMinBetGNF && amount <= casinoMaxBetGNF;

/// Convertit une couleur hexadécimale renvoyée par le serveur (`#E53935`).
Color casinoColor(String? value, {Color fallback = Colors.deepPurple}) {
  final cleaned = (value ?? '').replaceFirst('#', '').trim();
  if (cleaned.length != 6) return fallback;
  final parsed = int.tryParse(cleaned, radix: 16);
  if (parsed == null) return fallback;
  return Color(0xFF000000 | parsed);
}

/// Sélecteur de mise partagé par les trois écrans de casino.
class CasinoBetPicker extends StatefulWidget {
  const CasinoBetPicker({
    super.key,
    required this.onAmountChanged,
    this.initialAmount = 1000,
    this.enabled = true,
    this.maxAmount,
  });

  final ValueChanged<int> onAmountChanged;
  final int initialAmount;
  final bool enabled;

  /// Solde disponible : ajoute un raccourci « Max » borné aux plafonds de mise.
  final int? maxAmount;

  @override
  State<CasinoBetPicker> createState() => _CasinoBetPickerState();
}

class _CasinoBetPickerState extends State<CasinoBetPicker> {
  late final TextEditingController _controller;
  int? _amount;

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

  void _selectPreset(int value) {
    if (!widget.enabled) return;
    setState(() => _amount = value);
    _controller.text = '$value';
    widget.onAmountChanged(value);
  }

  void _onTextChanged(String text) {
    final value = int.tryParse(text);
    setState(() => _amount = value);
    widget.onAmountChanged(value ?? 0);
  }

  @override
  Widget build(BuildContext context) {
    final rawMax = widget.maxAmount;
    final maxAll = rawMax == null
        ? null
        : (rawMax > casinoMaxBetGNF ? casinoMaxBetGNF : rawMax);
    final showMax = maxAll != null && maxAll >= casinoMinBetGNF;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Votre mise',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${formatGnf(casinoMinBetGNF)} – ${formatGnf(casinoMaxBetGNF)}',
                textAlign: TextAlign.end,
                style: const TextStyle(fontSize: 11, color: AppColors.muted),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final value in casinoBetPresets)
              ChoiceChip(
                label: Text(formatAmount(value)),
                selected: _amount == value,
                onSelected: widget.enabled ? (_) => _selectPreset(value) : null,
                labelStyle: const TextStyle(fontSize: 12),
                visualDensity: VisualDensity.compact,
              ),
            if (showMax)
              ChoiceChip(
                label: Text('Max ${formatAmount(maxAll)}'),
                selected: _amount == maxAll,
                onSelected: widget.enabled
                    ? (_) => _selectPreset(maxAll)
                    : null,
                labelStyle: const TextStyle(fontSize: 12),
                visualDensity: VisualDensity.compact,
              ),
          ],
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _controller,
          enabled: widget.enabled,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          onChanged: _onTextChanged,
          decoration: const InputDecoration(
            labelText: 'Montant personnalisé',
            suffixText: 'GNF',
            border: OutlineInputBorder(),
            isDense: true,
          ),
        ),
      ],
    );
  }
}

/// Bandeau de solde affiché en haut des écrans de casino.
class CasinoBalanceBanner extends StatelessWidget {
  const CasinoBalanceBanner({
    super.key,
    required this.balance,
    required this.loading,
    this.onRefresh,
  });

  final int? balance;
  final bool loading;
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF4A148C), Color(0xFF7B1FA2)],
        ),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.account_balance_wallet,
            color: Colors.white70,
            size: 20,
          ),
          const SizedBox(width: 8),
          const Text(
            'Solde',
            style: TextStyle(color: Colors.white70, fontSize: 13),
          ),
          const SizedBox(width: 10),
          if (loading && balance == null)
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Colors.white,
              ),
            )
          else
            Text(
              formatGnf(balance),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
            ),
          const Spacer(),
          if (onRefresh != null)
            IconButton(
              onPressed: onRefresh,
              tooltip: 'Rafraîchir le solde',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.refresh, color: Colors.white70, size: 20),
            ),
        ],
      ),
    );
  }
}

/// Carte de résultat commune : gain, perte et nouveau solde.
class CasinoResultCard extends StatelessWidget {
  const CasinoResultCard({
    super.key,
    required this.won,
    required this.title,
    required this.message,
    required this.payoutGNF,
    required this.netGNF,
    this.newBalanceGNF,
    this.accent = AppColors.gold,
  });

  final bool won;
  final String title;
  final String message;
  final int payoutGNF;
  final int netGNF;
  final int? newBalanceGNF;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final background = won
        ? AppColors.green.withValues(alpha: 0.10)
        : AppColors.red.withValues(alpha: 0.10);
    final border = won
        ? AppColors.green.withValues(alpha: 0.35)
        : AppColors.red.withValues(alpha: 0.35);
    final foreground = won ? AppColors.green : AppColors.red;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            backgroundColor: foreground.withValues(alpha: 0.12),
            child: Icon(
              won ? Icons.celebration : Icons.sentiment_dissatisfied,
              color: foreground,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                    color: foreground,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  message,
                  style: const TextStyle(fontSize: 12, color: AppColors.muted),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 2,
                    children: [
                      Text(
                        payoutGNF > 0
                            ? 'Gain : +${formatGnf(payoutGNF)}'
                            : 'Mise perdue : ${formatGnf(netGNF)}',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                          color: foreground,
                        ),
                      ),
                      if (newBalanceGNF != null)
                        Text(
                          'Solde : ${formatGnf(newBalanceGNF)}',
                          style: const TextStyle(
                            fontSize: 11,
                            color: AppColors.muted,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Affiche l'erreur renvoyée par l'API, avec un raccourci vers le portefeuille
/// si le solde est insuffisant.
void showCasinoError(BuildContext context, Map<String, dynamic> response) {
  final message = '${response['error'] ?? 'Action impossible'}';
  final insufficient = response['code'] == 'insufficient_funds';
  final messenger = ScaffoldMessenger.of(context);
  messenger.showSnackBar(
    SnackBar(
      content: Text(message),
      action: insufficient
          ? SnackBarAction(
              label: 'Déposer',
              onPressed: () => Navigator.pushNamed(context, AppRoutes.wallet),
            )
          : null,
    ),
  );
}

/// Réutilise la même clé d'idempotence tant que le pari n'a pas abouti.
/// Un double clic ou un retry réseau ne peut donc jamais débiter deux fois.
class CasinoIdempotencyGuard {
  String? _key;
  String? _fingerprint;

  String keyFor(String prefix, String fingerprint) {
    if (_key == null || _fingerprint != fingerprint) {
      _key = ApiService.newIdempotencyKey(prefix);
      _fingerprint = fingerprint;
    }
    return _key!;
  }

  void reset() {
    _key = null;
    _fingerprint = null;
  }
}
