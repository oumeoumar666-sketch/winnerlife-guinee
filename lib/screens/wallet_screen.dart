import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api_service.dart';
import '../routes.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import '../utils/payment_feedback.dart';

/// Portefeuille : dépôt, retrait et historique réels des transactions.
class WalletScreen extends StatefulWidget {
  const WalletScreen({super.key, this.initialTab = 0});

  /// 0 = dépôt, 1 = retrait, 2 = historique.
  final int initialTab;

  @override
  State<WalletScreen> createState() => _WalletScreenState();
}

class _WalletScreenState extends State<WalletScreen>
    with WidgetsBindingObserver {
  final TextEditingController _depositPhone = TextEditingController();
  final TextEditingController _depositAmount = TextEditingController();
  final TextEditingController _depositReference = TextEditingController();
  final TextEditingController _withdrawPhone = TextEditingController();
  final TextEditingController _withdrawAmount = TextEditingController();
  final _IdempotencyGuard _depositGuard = _IdempotencyGuard();
  final _IdempotencyGuard _withdrawGuard = _IdempotencyGuard();

  String _operator = 'Orange Money';
  int? _balance;
  List<Map<String, dynamic>> _transactions = const [];
  bool _loading = true;
  bool _submittingDeposit = false;
  bool _submittingReference = false;
  bool _submittingWithdraw = false;
  bool _refreshingPending = false;
  String? _historyError;
  _PendingDeposit? _pendingDeposit;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _depositPhone.text = ApiService.phone;
    _withdrawPhone.text = ApiService.phone;
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _depositPhone.dispose();
    _depositAmount.dispose();
    _depositReference.dispose();
    _withdrawPhone.dispose();
    _withdrawAmount.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Au retour de la page de paiement de l'opérateur, on actualise le solde
    // et le statut du dépôt automatique en attente.
    if (state != AppLifecycleState.resumed) return;
    final pending = _pendingDeposit;
    if (pending != null && pending.automatic) {
      _refreshPendingDeposit(announcePending: false);
    }
  }

  Future<void> _load() async {
    final results = await Future.wait<dynamic>([
      ApiService.getBalance(),
      ApiService.fetchTransactions(),
    ]);
    if (!mounted) return;
    final balance = results[0] as int?;
    final transactionsResponse = results[1] as Map<String, dynamic>;
    final raw = transactionsResponse['transactions'];
    setState(() {
      _loading = false;
      _balance = balance;
      _historyError = transactionsResponse['success'] == true
          ? null
          : '${transactionsResponse['error'] ?? 'Historique indisponible'}';
      _transactions = raw is List
          ? raw
                .whereType<Map>()
                .map((item) => Map<String, dynamic>.from(item))
                .toList()
          : const [];
    });
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _submitDeposit() async {
    if (_submittingDeposit) return;
    final amount = int.tryParse(_depositAmount.text.trim());
    final phoneNumber = _depositPhone.text.trim();
    if (phoneNumber.isEmpty) {
      _showMessage('Entrez le numéro Mobile Money');
      return;
    }
    if (amount == null || amount <= 0) {
      _showMessage('Montant invalide');
      return;
    }

    setState(() => _submittingDeposit = true);
    final key = _depositGuard.keyFor(
      'depot',
      '$_operator|$phoneNumber|$amount',
    );
    final response = await ApiService.deposit(
      amountGNF: amount,
      operator: _operator,
      phoneNumber: phoneNumber,
      idempotencyKey: key,
    );
    if (!mounted) return;
    setState(() => _submittingDeposit = false);

    if (response['success'] == true) {
      _depositGuard.reset();
      _depositAmount.clear();
      final newBalance = response['newBalanceGNF'];
      if (newBalance is num) {
        setState(() => _balance = newBalance.toInt());
      }
      final transactionId = response['transactionId'];
      final automatic = isAutomaticPayment(response);
      final paymentStatus = paymentStatusOf(response);
      final followsAutomatic =
          automatic &&
          (paymentStatus == 'pending' ||
              paymentStatus == 'processing' ||
              paymentStatus == 'manual_review');
      if (followsAutomatic && transactionId is String) {
        setState(() {
          _pendingDeposit = _PendingDeposit.fromAutomaticResponse(
            response,
            operator: _operator,
            amountGNF: amount,
          );
          _depositReference.clear();
        });
        _showMessage(depositResultMessage(response));
      } else if (response['status'] == 'pending' &&
          transactionId is String &&
          !automatic) {
        // Repli sur le flux Mobile Money manuel : code USSD puis référence.
        setState(() {
          _pendingDeposit = _PendingDeposit.fromResponse(
            response,
            operator: _operator,
            amountGNF: amount,
          );
          _depositReference.clear();
        });
        _showMessage(depositResultMessage(response));
      } else {
        _showMessage(depositResultMessage(response));
      }
      await _load();
    } else {
      _showMessage('${response['error'] ?? 'Dépôt impossible'}');
    }
  }

  Future<void> _copyUssd(String code) async {
    await Clipboard.setData(ClipboardData(text: code));
    if (!mounted) return;
    _showMessage('Code USSD copié');
  }

  Future<void> _openUssd(String code) async {
    // Le code est prérempli dans le composeur téléphonique. La validation et
    // le code secret restent dans l'interface Orange Money, jamais ici.
    final uri = Uri.parse('tel:${Uri.encodeComponent(code)}');
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened && mounted) {
        _showMessage(
          'Impossible d’ouvrir le clavier. Copiez le code et composez-le.',
        );
      }
    } catch (_) {
      if (!mounted) return;
      _showMessage(
        'Impossible d’ouvrir le clavier. Copiez le code et composez-le.',
      );
    }
  }

  Future<void> _openPaymentUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !(uri.scheme == 'https' || uri.scheme == 'http')) {
      _showMessage('Lien de paiement invalide');
      return;
    }
    try {
      // La page de l'opérateur s'ouvre dans le navigateur : le code secret
      // n'est jamais saisi dans WinnerLife.
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened && mounted) {
        _showMessage(
          'Impossible d’ouvrir la page de paiement. Copiez le lien ci-dessous.',
        );
      }
    } catch (_) {
      if (!mounted) return;
      _showMessage(
        'Impossible d’ouvrir la page de paiement. Copiez le lien ci-dessous.',
      );
    }
  }

  Future<void> _copyPaymentLink(String url) async {
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    _showMessage('Lien de paiement copié');
  }

  /// Actualise le solde et l'historique puis vérifie l'état du dépôt
  /// automatique en attente. Si la transaction est validée ou annulée côté
  /// backend (webhook ou rapprochement), l'écran d'attente est fermé.
  Future<void> _refreshPendingDeposit({bool announcePending = true}) async {
    if (_refreshingPending) return;
    final pending = _pendingDeposit;
    if (pending == null) return;
    setState(() => _refreshingPending = true);
    final results = await Future.wait<dynamic>([
      _load(),
      ApiService.findWalletTransaction(pending.transactionId),
    ]);
    if (!mounted) return;
    final transaction = results[1] as Map<String, dynamic>?;
    final status = transaction?['status'] as String?;
    final settled = status == 'completed' || status == 'cancelled';
    setState(() {
      _refreshingPending = false;
      if (settled) _pendingDeposit = null;
    });
    if (!announcePending && !settled) return;
    _showMessage(pendingDepositRefreshMessage(status));
  }

  Future<void> _submitReference() async {
    if (_submittingReference) return;
    final pending = _pendingDeposit;
    if (pending == null) return;
    final reference = _depositReference.text.trim();
    if (reference.isEmpty) {
      _showMessage('Saisissez l’identifiant de la transaction Mobile Money');
      return;
    }

    setState(() => _submittingReference = true);
    final response = await ApiService.attachDepositReference(
      transactionId: pending.transactionId,
      reference: reference,
    );
    if (!mounted) return;
    setState(() => _submittingReference = false);

    if (response['success'] == true) {
      setState(() {
        _pendingDeposit = null;
        _depositReference.clear();
      });
      _showMessage(
        '${response['message'] ?? 'Référence enregistrée. Vérification en cours.'}',
      );
      await _load();
    } else {
      _showMessage('${response['error'] ?? 'Référence refusée'}');
      if (response['code'] == 'invalid_state') {
        setState(() => _pendingDeposit = null);
        await _load();
      }
    }
  }

  Future<void> _addReferenceFromHistory(
    Map<String, dynamic> transaction,
  ) async {
    final id = transaction['id'];
    if (id is! String) return;
    final amountRaw = transaction['amountGNF'];
    final amount = amountRaw is num
        ? amountRaw.toInt()
        : int.tryParse('$amountRaw') ?? 0;
    final reference = await showDialog<String>(
      context: context,
      builder: (dialogContext) => _ReferenceDialog(amountGNF: amount.abs()),
    );
    if (reference == null || !mounted) return;

    final response = await ApiService.attachDepositReference(
      transactionId: id,
      reference: reference,
    );
    if (!mounted) return;
    if (response['success'] == true) {
      if (_pendingDeposit?.transactionId == id) {
        setState(() {
          _pendingDeposit = null;
          _depositReference.clear();
        });
      }
      _showMessage(
        '${response['message'] ?? 'Référence enregistrée. Vérification en cours.'}',
      );
      await _load();
    } else {
      _showMessage('${response['error'] ?? 'Référence refusée'}');
    }
  }

  Future<void> _submitWithdraw() async {
    if (_submittingWithdraw) return;
    final amount = int.tryParse(_withdrawAmount.text.trim());
    final phoneNumber = _withdrawPhone.text.trim();
    if (phoneNumber.isEmpty) {
      _showMessage('Entrez le numéro Mobile Money');
      return;
    }
    if (amount == null || amount <= 0) {
      _showMessage('Montant invalide');
      return;
    }
    if (_balance != null && amount > _balance!) {
      _showMessage('Solde insuffisant');
      return;
    }

    setState(() => _submittingWithdraw = true);
    final key = _withdrawGuard.keyFor('retrait', '$phoneNumber|$amount');
    final response = await ApiService.withdraw(
      amountGNF: amount,
      phoneNumber: phoneNumber,
      idempotencyKey: key,
    );
    if (!mounted) return;
    setState(() => _submittingWithdraw = false);

    if (response['success'] == true) {
      _withdrawGuard.reset();
      _withdrawAmount.clear();
      final newBalance = response['newBalanceGNF'];
      if (newBalance is num) {
        setState(() => _balance = newBalance.toInt());
      }
      _showMessage(withdrawalResultMessage(response));
      await _load();
    } else {
      if (response['code'] == 'kyc_required') {
        await _showKycRequired();
      } else {
        _showMessage('${response['error'] ?? 'Retrait impossible'}');
      }
    }
  }

  Future<void> _openPromoDialog() async {
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => const _PromoCodeDialog(),
    );
    if (result == null || !mounted) return;
    final rawBalance = result['newBalanceGNF'];
    if (rawBalance is num) {
      setState(() => _balance = rawBalance.toInt());
    }
    final rawMessage = result['message'];
    final rawAmount = result['amountGNF'];
    final amount = rawAmount is num
        ? rawAmount.toInt()
        : int.tryParse('${rawAmount ?? ''}');
    final message = rawMessage is String && rawMessage.trim().isNotEmpty
        ? rawMessage.trim()
        : amount == null
        ? 'Code promo appliqué.'
        : 'Code promo appliqué : +${formatGnf(amount)} offerts.';
    _showMessage(message);
    await _load();
  }

  Future<void> _showKycRequired() async {
    final goToKyc = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Vérification requise'),
        content: const Text(
          'Pour retirer de l\'argent, votre identité doit d\'abord être '
          'vérifiée. Le dépôt et le jeu restent disponibles.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Plus tard'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Vérifier mon identité'),
          ),
        ],
      ),
    );
    if (goToKyc != true || !mounted) return;
    await Navigator.pushNamed(context, AppRoutes.kyc, arguments: false);
    if (!mounted) return;
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final initialTab = widget.initialTab.clamp(0, 2).toInt();
    return DefaultTabController(
      length: 3,
      initialIndex: initialTab,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Portefeuille'),
          backgroundColor: AppColors.night,
          actions: [
            TextButton.icon(
              key: const Key('wallet-promo-button'),
              onPressed: _openPromoDialog,
              style: TextButton.styleFrom(foregroundColor: AppColors.gold),
              icon: const Icon(Icons.card_giftcard_outlined, size: 18),
              label: const Text('Code promo'),
            ),
          ],
        ),
        body: Column(
          children: [
            _BalanceCard(
              balance: _balance,
              loading: _loading,
              onRefresh: _load,
            ),
            const TabBar(
              tabs: [
                Tab(text: 'Dépôt'),
                Tab(text: 'Retrait'),
                Tab(text: 'Historique'),
              ],
            ),
            Expanded(
              child: TabBarView(
                children: [
                  _buildDepositTab(),
                  _buildWithdrawTab(),
                  _buildHistoryTab(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDepositTab() {
    final pending = _pendingDeposit;
    if (pending == null) return _buildDepositForm();
    return pending.automatic
        ? _buildAutomaticPendingDeposit(pending)
        : _buildPendingDeposit(pending);
  }

  Widget _buildDepositForm() {
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.all(16),
      children: [
        const Text(
          'Dépôt Mobile Money',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 4),
        const Text(
          'Choisissez le montant : une page de paiement sécurisée s’ouvre '
          'pour valider le débit, ou le code Orange Money à composer s’affiche. '
          'Vous validez toujours dans l’interface de l’opérateur.',
          style: TextStyle(fontSize: 13, color: AppColors.muted),
        ),
        const SizedBox(height: 20),
        DropdownButtonFormField<String>(
          initialValue: _operator,
          decoration: const InputDecoration(
            labelText: 'Opérateur',
            border: OutlineInputBorder(),
          ),
          items: const [
            DropdownMenuItem(
              value: 'Orange Money',
              child: Text('Orange Money'),
            ),
            DropdownMenuItem(
              value: 'MTN Mobile Money',
              child: Text('MTN Mobile Money'),
            ),
          ],
          onChanged: (value) {
            if (value == null) return;
            setState(() => _operator = value);
          },
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _depositPhone,
          keyboardType: TextInputType.phone,
          decoration: const InputDecoration(
            labelText: 'Numéro Mobile Money',
            hintText: '+224 62X XX XX XX',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _depositAmount,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: const InputDecoration(
            labelText: 'Montant',
            suffixText: 'GNF',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 20),
        SizedBox(
          height: 48,
          child: FilledButton.icon(
            onPressed: _submittingDeposit ? null : _submitDeposit,
            icon: _submittingDeposit
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.add_card),
            label: const Text('Continuer vers le paiement'),
          ),
        ),
        const SizedBox(height: 12),
        const Text(
          'Le paiement est vérifié automatiquement auprès de l’opérateur '
          'lorsque le service est disponible ; sinon, un administrateur '
          'contrôle votre dépôt avant de créditer votre compte.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, color: AppColors.muted),
        ),
      ],
    );
  }

  Widget _buildAutomaticPendingDeposit(_PendingDeposit pending) {
    final status = pending.status;
    final inReview = status == 'manual_review';
    final statusColor = inReview
        ? Colors.deepPurple.shade700
        : Colors.orange.shade800;
    final instructions = pending.instructions.isEmpty
        ? const [
            'Ouvrez la page de paiement sécurisée de l’opérateur.',
            'Validez le paiement uniquement dans l’interface de l’opérateur.',
            'Le portefeuille est crédité automatiquement après confirmation.',
          ]
        : pending.instructions;
    final url = pending.paymentUrl;
    final details = [
      pending.operator,
      if (pending.paymentReference != null)
        'Réf. ${pending.paymentReference}'
      else if (pending.paymentIntentId != null)
        'Paiement ${shortId(pending.paymentIntentId, length: 12)}',
    ].join(' • ');
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Paiement Mobile Money sécurisé',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
            ),
            Chip(
              label: Text(paymentStatusLabel(status)),
              backgroundColor: statusColor.withValues(alpha: 0.16),
              side: BorderSide.none,
              labelStyle: TextStyle(
                color: statusColor,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFFE65100), Color(0xFFFF8F00)],
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Montant à payer',
                style: TextStyle(color: Colors.white70, fontSize: 13),
              ),
              const SizedBox(height: 4),
              Text(
                formatGnf(pending.amountGNF),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 28,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                details,
                style: const TextStyle(color: Colors.white70, fontSize: 13),
              ),
            ],
          ),
        ),
        if (pending.expiresAt != null) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              const Icon(
                Icons.timer_outlined,
                size: 18,
                color: AppColors.muted,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Lien valable jusqu’au ${formatDateTime(pending.expiresAt)}',
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppColors.muted,
                  ),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 16),
        if (inReview) ...[
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.deepPurple.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: Colors.deepPurple.withValues(alpha: 0.35),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.fact_check_outlined,
                  color: Colors.deepPurple,
                  size: 18,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${pending.notice != null ? '${pending.notice}\n' : ''}'
                    'Votre paiement est en cours de vérification par notre '
                    'équipe. Aucun nouveau paiement n’est nécessaire : le '
                    'portefeuille sera crédité dès validation.',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],
        if (url != null) ...[
          SizedBox(
            height: 48,
            child: FilledButton.icon(
              onPressed: () => _openPaymentUrl(url),
              icon: const Icon(Icons.open_in_browser),
              label: const Text('Ouvrir la page de paiement'),
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () => _copyPaymentLink(url),
            icon: const Icon(Icons.link, size: 18),
            label: const Text('Copier le lien de paiement'),
          ),
          const SizedBox(height: 6),
          SelectableText(
            url,
            style: const TextStyle(fontSize: 11, color: AppColors.muted),
          ),
          const SizedBox(height: 16),
        ],
        ...instructions.asMap().entries.map(
          (entry) => Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CircleAvatar(
                  radius: 11,
                  backgroundColor: Colors.orange.withValues(alpha: 0.18),
                  child: Text(
                    '${entry.key + 1}',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: Colors.orange.shade800,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    entry.value,
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.blue.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.blue.withValues(alpha: 0.3)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.lock_outline, color: Colors.blue.shade700, size: 18),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Ne saisissez jamais votre code secret dans WinnerLife. '
                  'Il se saisit uniquement dans l’interface de l’opérateur.',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        SizedBox(
          height: 48,
          child: FilledButton.icon(
            onPressed: _refreshingPending ? null : _refreshPendingDeposit,
            icon: _refreshingPending
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh),
            label: Text(
              status == 'pending'
                  ? 'J’ai payé — actualiser le statut'
                  : 'Actualiser le statut',
            ),
          ),
        ),
        TextButton(
          onPressed: () => setState(() => _pendingDeposit = null),
          child: const Text('Plus tard (retrouver dans l’historique)'),
        ),
      ],
    );
  }

  Widget _buildPendingDeposit(_PendingDeposit pending) {
    final ussdCode = pending.ussdCode;
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Paiement Mobile Money',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
            ),
            Chip(
              label: const Text('En attente'),
              backgroundColor: Colors.orange.withValues(alpha: 0.16),
              side: BorderSide.none,
              labelStyle: TextStyle(
                color: Colors.orange.shade800,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (pending.notice != null) ...[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.orange.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.orange.withValues(alpha: 0.35)),
            ),
            child: Text(
              'Paiement automatique indisponible : ${pending.notice}\n'
              'Vous pouvez régler manuellement ci-dessous.',
              style: const TextStyle(fontSize: 12.5),
            ),
          ),
          const SizedBox(height: 12),
        ],
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFFE65100), Color(0xFFFF8F00)],
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Montant à transférer',
                style: TextStyle(color: Colors.white70, fontSize: 13),
              ),
              const SizedBox(height: 4),
              Text(
                formatGnf(pending.amountGNF),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 28,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '${pending.operator} • ${pending.merchantNumber ?? 'numéro marchand'}',
                style: const TextStyle(color: Colors.white70, fontSize: 13),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (ussdCode != null) ...[
          Card(
            elevation: 0,
            color: AppColors.surfaceHigh,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: Colors.orange.withValues(alpha: 0.35)),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Code à composer',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  SelectableText(
                    ussdCode,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.5,
                    ),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: () => _openUssd(ussdCode),
                    icon: const Icon(Icons.phone_in_talk),
                    label: const Text('Ouvrir Orange Money'),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () => _copyUssd(ussdCode),
                    icon: const Icon(Icons.copy, size: 18),
                    label: const Text('Copier le code USSD'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
        ],
        ...pending.instructions.asMap().entries.map(
          (entry) => Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CircleAvatar(
                  radius: 11,
                  backgroundColor: Colors.orange.withValues(alpha: 0.18),
                  child: Text(
                    '${entry.key + 1}',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: Colors.orange.shade800,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    entry.value,
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.blue.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.blue.withValues(alpha: 0.3)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.lock_outline, color: Colors.blue.shade700, size: 18),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Ne saisissez jamais votre code secret dans WinnerLife. '
                  'Il se saisit uniquement dans l’écran Orange Money.',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        TextField(
          controller: _depositReference,
          textCapitalization: TextCapitalization.characters,
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9._-]')),
            LengthLimitingTextInputFormatter(64),
          ],
          onSubmitted: (_) => _submitReference(),
          decoration: const InputDecoration(
            labelText: 'Identifiant de la transaction',
            hintText: 'Ex. OM1234567890',
            helperText: 'Indiqué dans le SMS de confirmation Orange Money',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 14),
        SizedBox(
          height: 48,
          child: FilledButton.icon(
            onPressed: _submittingReference ? null : _submitReference,
            icon: _submittingReference
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.verified_outlined),
            label: const Text('J’ai payé — enregistrer la référence'),
          ),
        ),
        TextButton(
          onPressed: () => setState(() => _pendingDeposit = null),
          child: const Text('Plus tard (retrouver dans l’historique)'),
        ),
      ],
    );
  }

  Widget _buildWithdrawTab() {
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.all(16),
      children: [
        const Text(
          'Retrait Mobile Money',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 4),
        const Text(
          'Les fonds sont retenus immédiatement. Le versement est transmis '
          'automatiquement à l’opérateur lorsque le service est disponible, '
          'ou validé après contrôle par un administrateur.',
          style: TextStyle(fontSize: 13, color: AppColors.muted),
        ),
        const SizedBox(height: 20),
        TextField(
          controller: _withdrawPhone,
          keyboardType: TextInputType.phone,
          decoration: const InputDecoration(
            labelText: 'Numéro Mobile Money',
            hintText: '+224 62X XX XX XX',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _withdrawAmount,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: const InputDecoration(
            labelText: 'Montant',
            suffixText: 'GNF',
            border: OutlineInputBorder(),
          ),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            onPressed: (_balance == null || _balance! <= 0)
                ? null
                : () => _withdrawAmount.text = '${_balance!}',
            child: Text(
              _balance == null
                  ? 'Solde indisponible'
                  : 'Tout retirer (${formatGnf(_balance)})',
            ),
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 48,
          child: OutlinedButton.icon(
            onPressed: _submittingWithdraw ? null : _submitWithdraw,
            icon: _submittingWithdraw
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.arrow_upward),
            label: const Text('Demander le retrait'),
          ),
        ),
      ],
    );
  }

  Widget _buildHistoryTab() {
    if (_loading && _transactions.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_historyError != null && _transactions.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off, size: 40, color: Colors.orange),
              const SizedBox(height: 8),
              Text(
                _historyError!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.muted),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _load,
                icon: const Icon(Icons.refresh),
                label: const Text('Réessayer'),
              ),
            ],
          ),
        ),
      );
    }
    if (_transactions.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Aucune transaction pour le moment.\n'
            'Votre premier dépôt apparaîtra ici.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.muted),
          ),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(12),
        itemCount: _transactions.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (context, index) {
          final transaction = _transactions[index];
          return _TransactionTile(
            transaction: transaction,
            onAddReference: () => _addReferenceFromHistory(transaction),
          );
        },
      ),
    );
  }
}

class _BalanceCard extends StatelessWidget {
  const _BalanceCard({
    required this.balance,
    required this.loading,
    required this.onRefresh,
  });

  final int? balance;
  final bool loading;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.all(16),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: AppColors.heroGradient,
        border: Border.all(color: Colors.white.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                'Solde disponible',
                style: TextStyle(color: AppColors.heroMuted, fontSize: 13),
              ),
              const Spacer(),
              IconButton(
                onPressed: onRefresh,
                tooltip: 'Rafraîchir',
                icon: const Icon(
                  Icons.refresh_rounded,
                  color: AppColors.heroMuted,
                  size: 20,
                ),
              ),
            ],
          ),
          if (loading && balance == null)
            const SizedBox(
              width: 22,
              height: 22,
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
                fontSize: 28,
                fontWeight: FontWeight.bold,
              ),
            ),
        ],
      ),
    );
  }
}

class _TransactionTile extends StatelessWidget {
  const _TransactionTile({
    required this.transaction,
    required this.onAddReference,
  });

  final Map<String, dynamic> transaction;
  final VoidCallback onAddReference;

  @override
  Widget build(BuildContext context) {
    final rawAmount = transaction['amountGNF'];
    final amount = rawAmount is num
        ? rawAmount.toInt()
        : int.tryParse('$rawAmount') ?? 0;
    final kind = transaction['kind'] as String?;
    final status = transaction['status'] as String?;
    final positive = amount >= 0;
    final icon = switch (kind) {
      'deposit' => Icons.add_circle_outline,
      'withdrawal' => Icons.remove_circle_outline,
      'entry_fee' => Icons.emoji_events_outlined,
      'prize' => Icons.workspace_premium,
      'casino_bet' => Icons.casino,
      'football_cashout' => Icons.price_check_outlined,
      'signup_bonus' => Icons.card_giftcard_outlined,
      'promo_code' => Icons.confirmation_number_outlined,
      _ => Icons.swap_horiz,
    };
    final color = positive ? AppColors.green : AppColors.red;
    final createdAt = transaction['createdAt'];
    final rawReference = transaction['reference'];
    final reference = rawReference is String && rawReference.trim().isNotEmpty
        ? rawReference.trim()
        : null;
    final needsReference =
        kind == 'deposit' && status == 'pending' && reference == null;
    final subtitle = StringBuffer(
      '${formatDateTime(createdAt is String ? createdAt : null)}'
      ' • ${transactionStatusLabel(status)}',
    );
    if (reference != null) {
      subtitle.write('\nRéférence : $reference');
    } else if (needsReference) {
      subtitle.write('\nRéférence de paiement manquante');
    }

    return Card(
      margin: EdgeInsets.zero,
      child: ListTile(
        onTap: needsReference ? onAddReference : null,
        leading: CircleAvatar(
          backgroundColor: color.withValues(alpha: 0.12),
          child: Icon(icon, color: color, size: 22),
        ),
        title: Text(
          transactionKindLabel(kind),
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
        ),
        subtitle: Text(
          subtitle.toString(),
          maxLines: 3,
          style: const TextStyle(fontSize: 12),
        ),
        isThreeLine: needsReference || reference != null,
        trailing: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              '${positive ? '+' : ''}${formatGnf(amount)}',
              style: TextStyle(
                color: color,
                fontWeight: FontWeight.bold,
                fontSize: 13,
              ),
            ),
            if (needsReference) ...[
              const SizedBox(height: 4),
              Text(
                'Ajouter réf.',
                style: TextStyle(
                  color: Colors.orange.shade800,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Réutilise la même clé d'idempotence tant que la requête n'a pas abouti,
/// et en crée une nouvelle dès que les champs changent. Un double clic ou un
/// retry réseau ne peut donc pas débiter deux fois.
class _IdempotencyGuard {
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

/// Dépôt en attente de paiement : soit automatique (page de paiement de
/// l'opérateur, crédit par webhook/rapprochement), soit manuel (code USSD +
/// identifiant de transaction à saisir).
class _PendingDeposit {
  const _PendingDeposit({
    required this.transactionId,
    required this.amountGNF,
    required this.operator,
    required this.merchantNumber,
    required this.ussdCode,
    required this.available,
    required this.instructions,
    this.automatic = false,
    this.status = 'manual',
    this.paymentIntentId,
    this.paymentReference,
    this.paymentUrl,
    this.expiresAt,
    this.notice,
  });

  final String transactionId;
  final int amountGNF;
  final String operator;
  final String? merchantNumber;
  final String? ussdCode;
  final bool available;
  final List<String> instructions;
  final bool automatic;
  final String status;
  final String? paymentIntentId;
  final String? paymentReference;
  final String? paymentUrl;
  final String? expiresAt;
  final String? notice;

  factory _PendingDeposit.fromResponse(
    Map<String, dynamic> response, {
    required String operator,
    required int amountGNF,
  }) {
    final rawPayment = response['payment'];
    final payment = rawPayment is Map
        ? Map<String, dynamic>.from(rawPayment)
        : const <String, dynamic>{};
    final rawInstructions = payment['instructions'];
    final instructions = rawInstructions is List
        ? rawInstructions.whereType<String>().toList(growable: false)
        : const <String>[];
    final rawAmount = payment['amountGNF'];
    return _PendingDeposit(
      transactionId: '${response['transactionId']}',
      amountGNF: rawAmount is num ? rawAmount.toInt() : amountGNF,
      operator: payment['operator'] is String
          ? payment['operator'] as String
          : operator,
      merchantNumber: payment['merchantNumber'] as String?,
      ussdCode: payment['ussdCode'] as String?,
      available: payment['available'] == true,
      instructions: instructions.isEmpty
          ? const [
              'Effectuez le transfert Mobile Money.',
              'Revenez saisir l’identifiant de la transaction.',
              'Un administrateur vérifiera le paiement avant de créditer votre compte.',
            ]
          : instructions,
      notice: paymentText(response['paymentError']),
    );
  }

  /// Dépôt pris en charge par l'agrégateur : le joueur valide le paiement
  /// sur la page sécurisée de l'opérateur (`paymentUrl`).
  factory _PendingDeposit.fromAutomaticResponse(
    Map<String, dynamic> response, {
    required String operator,
    required int amountGNF,
  }) {
    return _PendingDeposit(
      transactionId: '${response['transactionId']}',
      amountGNF: amountGNF,
      operator: operator,
      merchantNumber: null,
      ussdCode: null,
      available: true,
      instructions: paymentInstructionsOf(response),
      automatic: true,
      status: paymentStatusOf(response),
      paymentIntentId: paymentText(response['paymentIntentId']),
      paymentReference: paymentText(response['paymentReference']),
      paymentUrl: paymentUrlOf(response),
      expiresAt: paymentExpiresAtOf(response),
      notice: paymentText(response['paymentError']),
    );
  }
}

/// Saisie de l'identifiant de transaction pour un dépôt déjà créé.
class _ReferenceDialog extends StatefulWidget {
  const _ReferenceDialog({required this.amountGNF});

  final int amountGNF;

  @override
  State<_ReferenceDialog> createState() => _ReferenceDialogState();
}

class _ReferenceDialogState extends State<_ReferenceDialog> {
  final TextEditingController _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final reference = _controller.text.trim();
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{3,63}$').hasMatch(reference)) {
      setState(() {
        _error = 'Identifiant invalide (4 à 64 lettres ou chiffres).';
      });
      return;
    }
    Navigator.pop(context, reference.toUpperCase());
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Identifiant du paiement'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Dépôt de ${formatGnf(widget.amountGNF)}. Saisissez l’identifiant '
            'indiqué dans le SMS de confirmation Mobile Money.',
            style: const TextStyle(fontSize: 13),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _controller,
            autofocus: true,
            textCapitalization: TextCapitalization.characters,
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9._-]')),
              LengthLimitingTextInputFormatter(64),
            ],
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: 'Identifiant de transaction',
              hintText: 'Ex. OM1234567890',
              errorText: _error,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          const Text(
            'Ne saisissez jamais votre code secret ici.',
            style: TextStyle(fontSize: 11, color: AppColors.muted),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Annuler'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Enregistrer')),
      ],
    );
  }
}

/// Saisie d'un code promo : le serveur seul valide le code, les limites
/// d'utilisation et crédite le portefeuille.
class _PromoCodeDialog extends StatefulWidget {
  const _PromoCodeDialog();

  @override
  State<_PromoCodeDialog> createState() => _PromoCodeDialogState();
}

class _PromoCodeDialogState extends State<_PromoCodeDialog> {
  final TextEditingController _controller = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final code = _controller.text.trim().toUpperCase();
    if (!RegExp(r'^[A-Z0-9_-]{3,32}$').hasMatch(code)) {
      setState(() {
        _error = 'Code invalide (3 à 32 lettres, chiffres, - ou _).';
      });
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    Map<String, dynamic> response;
    try {
      response = await ApiService.redeemPromo(code);
    } catch (_) {
      response = const {
        'success': false,
        'error': 'Connexion au serveur impossible. Vérifiez votre réseau.',
      };
    }
    if (!mounted) return;
    if (response['success'] == true) {
      Navigator.pop(context, response);
      return;
    }
    final rawError = response['error'];
    setState(() {
      _busy = false;
      _error = rawError is String && rawError.trim().isNotEmpty
          ? rawError.trim()
          : 'Code invalide ou expiré.';
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Code promo'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Saisissez votre code pour recevoir son montant sur votre solde.',
            style: TextStyle(fontSize: 13),
          ),
          const SizedBox(height: 14),
          TextField(
            key: const Key('promo-code-field'),
            controller: _controller,
            autofocus: true,
            enabled: !_busy,
            textCapitalization: TextCapitalization.characters,
            autocorrect: false,
            enableSuggestions: false,
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9_-]')),
              LengthLimitingTextInputFormatter(32),
            ],
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: 'Code promo',
              hintText: 'WINNER2026',
              errorText: _error,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          const Text(
            'Chaque code ne peut être utilisé qu’une seule fois par joueur, '
            'dans la limite des places disponibles.',
            style: TextStyle(fontSize: 11, color: AppColors.muted),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Annuler'),
        ),
        FilledButton(
          key: const Key('promo-code-submit'),
          onPressed: _busy ? null : _submit,
          child: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Appliquer'),
        ),
      ],
    );
  }
}
