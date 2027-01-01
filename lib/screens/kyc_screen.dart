import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../api_service.dart';
import '../routes.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';

/// Vérification d'identité (KYC) réellement transmise au serveur.
///
/// Le dossier et sa pièce jointe sont envoyés par HTTPS, contrôlés par un
/// opérateur, puis le statut est relu depuis `/api/kyc`. Aucune donnée KYC
/// n'est conservée localement sur le téléphone.
class KycVerificationScreen extends StatefulWidget {
  const KycVerificationScreen({super.key, this.onboarding = true});

  /// `true` après la connexion, `false` depuis le profil.
  final bool onboarding;

  @override
  State<KycVerificationScreen> createState() => _KycVerificationScreenState();
}

class _KycVerificationScreenState extends State<KycVerificationScreen> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _idNumberController = TextEditingController();
  final TextEditingController _birthDateController = TextEditingController();
  final TextEditingController _phoneController = TextEditingController();

  String _idType = 'national_id';
  DateTime? _birthDate;
  Uint8List? _documentBytes;
  String? _documentName;
  bool _loading = true;
  bool _submitting = false;
  String? _error;
  String _status = 'not_submitted';
  Map<String, dynamic>? _submission;

  @override
  void initState() {
    super.initState();
    _loadStatus();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _idNumberController.dispose();
    _birthDateController.dispose();
    _phoneController.dispose();
    super.dispose();
  }

  Future<void> _loadStatus() async {
    final response = await ApiService.fetchKycStatus();
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (response['success'] == true) {
        _status = '${response['kycStatus'] ?? 'not_submitted'}';
        final raw = response['submission'];
        _submission = raw is Map ? Map<String, dynamic>.from(raw) : null;
        _error = null;
        final name = _submission?['fullName'];
        if (name is String && name.isNotEmpty && _nameController.text.isEmpty) {
          _nameController.text = name;
        }
        final phone = _submission?['phone'];
        if (_phoneController.text.isEmpty) {
          if (phone is String && phone.isNotEmpty) {
            _phoneController.text = _phoneDigits(phone);
          } else if (ApiService.phone.isNotEmpty) {
            _phoneController.text = _phoneDigits(ApiService.phone);
          }
        }
      } else {
        _error = '${response['error'] ?? 'Statut KYC indisponible'}';
      }
    });
  }

  String _phoneDigits(String raw) {
    var digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.startsWith('224') && digits.length > 9) {
      digits = digits.substring(3);
    }
    return digits;
  }

  String get _phone => _phoneDigits(_phoneController.text);

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _pickBirthDate() async {
    final now = DateTime.now();
    final initial = _birthDate ?? DateTime(now.year - 25, now.month, now.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(1920),
      lastDate: DateTime(now.year - 18, now.month, now.day),
      helpText: 'Date de naissance',
      cancelText: 'Annuler',
      confirmText: 'Valider',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _birthDate = picked;
      _birthDateController.text =
          '${picked.day.toString().padLeft(2, '0')}/'
          '${picked.month.toString().padLeft(2, '0')}/${picked.year}';
    });
  }

  Future<void> _pickDocument() async {
    try {
      final picked = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 2000,
        imageQuality: 85,
      );
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      if (!mounted) return;
      if (bytes.length > 4 * 1024 * 1024) {
        _showMessage(
          'La photo dépasse 4 Mo. Choisissez une image plus légère.',
        );
        return;
      }
      setState(() {
        _documentBytes = bytes;
        _documentName = picked.name;
      });
    } catch (error) {
      if (!mounted) return;
      _showMessage('Impossible de lire cette image : $error');
    }
  }

  String get _isoBirthDate {
    final date = _birthDate;
    if (date == null) return '';
    return '${date.year.toString().padLeft(4, '0')}-'
        '${date.month.toString().padLeft(2, '0')}-'
        '${date.day.toString().padLeft(2, '0')}';
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final fullName = _nameController.text.trim();
    final idNumber = _idNumberController.text.trim();
    if (fullName.length < 3) {
      _showMessage('Renseignez votre nom et prénom(s) complets');
      return;
    }
    if (_birthDate == null) {
      _showMessage('Choisissez votre date de naissance');
      return;
    }
    final phone = _phone;
    if (phone.length < 8) {
      _showMessage('Renseignez votre numéro Mobile Money');
      return;
    }
    if (idNumber.length < 4) {
      _showMessage('Renseignez le numéro de la pièce');
      return;
    }
    final document = _documentBytes;
    if (document == null) {
      _showMessage('Ajoutez une photo de votre pièce d\'identité');
      return;
    }

    setState(() => _submitting = true);
    final response = await ApiService.submitKyc(
      fullName: fullName,
      dateOfBirth: _isoBirthDate,
      idType: _idType,
      idNumber: idNumber,
      phoneNumber: phone,
      documentBase64: base64Encode(document),
    );
    if (!mounted) return;
    setState(() => _submitting = false);

    if (response['success'] == true) {
      final raw = response['submission'];
      setState(() {
        _status = '${response['kycStatus'] ?? 'pending'}';
        _submission = raw is Map ? Map<String, dynamic>.from(raw) : null;
        _documentBytes = null;
        _documentName = null;
      });
      _showMessage(
        '${response['message'] ?? 'Dossier transmis : en attente de vérification'}',
      );
    } else {
      _showMessage('${response['error'] ?? 'Envoi du dossier impossible'}');
    }
  }

  void _continue() {
    if (widget.onboarding) {
      Navigator.pushNamedAndRemoveUntil(
        context,
        AppRoutes.home,
        (route) => false,
      );
    } else {
      Navigator.pop(context, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Vérification d\'identité (KYC)'),
        actions: [
          IconButton(
            tooltip: 'Actualiser le statut',
            onPressed: _loading ? null : _loadStatus,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Icon(
                      Icons.verified_user,
                      size: 48,
                      color: AppColors.gold,
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Conformité & Sécurité (Guinée)',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _introText,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 13,
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 16),
                      _MessageBox(
                        icon: Icons.cloud_off,
                        color: Colors.orange,
                        child: Text(
                          _error!,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ],
                    const SizedBox(height: 20),
                    ..._buildStatusSection(),
                  ],
                ),
              ),
      ),
    );
  }

  String get _introText {
    return switch (_status) {
      'verified' =>
        'Votre identité est vérifiée. Vous pouvez demander des retraits '
            'Mobile Money en toute sécurité.',
      'pending' =>
        'Votre dossier a bien été transmis. Un opérateur contrôle la pièce '
            'd\'identité avant de valider les retraits.',
      'rejected' =>
        'Votre précédent dossier n\'a pas été accepté. Corrigez les '
            'informations ci-dessous et transmettez un nouveau dossier.',
      _ =>
        'Pour autoriser les retraits d\'argent réel et sécuriser votre '
            'compte, renseignez vos informations légales et votre numéro '
            'Mobile Money (dépôts et retraits).',
    };
  }

  List<Widget> _buildStatusSection() {
    if (_status == 'verified') {
      return [
        _MessageBox(
          icon: Icons.check_circle,
          color: Colors.green,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Identité vérifiée',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              if (_submission?['fullName'] != null)
                Text(
                  '${_submission!['fullName']}',
                  style: const TextStyle(fontSize: 13),
                ),
              if (_submission?['phone'] != null)
                Text(
                  'Mobile Money : ${_submission!['phone']}',
                  style: const TextStyle(fontSize: 12),
                ),
              if (_submission?['reviewedAt'] != null)
                Text(
                  'Validée le ${formatDateTime('${_submission!['reviewedAt']}')}',
                  style: const TextStyle(fontSize: 12),
                ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        FilledButton.icon(
          onPressed: _continue,
          icon: const Icon(Icons.arrow_forward),
          label: Text(
            widget.onboarding ? 'Continuer vers l\'application' : 'Fermer',
          ),
        ),
      ];
    }

    if (_status == 'pending') {
      return [
        _MessageBox(
          icon: Icons.hourglass_top,
          color: Colors.blue,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Dossier en cours de vérification',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 4),
              if (_submission?['idType'] != null)
                Text(
                  '${kycIdTypeLabel('${_submission!['idType']}')} '
                  '•••• ${_submission?['idNumberLast4'] ?? ''}',
                  style: const TextStyle(fontSize: 13),
                ),
              if (_submission?['submittedAt'] != null)
                Text(
                  'Transmis le ${formatDateTime('${_submission!['submittedAt']}')}',
                  style: const TextStyle(fontSize: 12),
                ),
              const SizedBox(height: 6),
              const Text(
                'Vous n\'avez rien d\'autre à faire pour le moment.',
                style: TextStyle(fontSize: 12),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        FilledButton.icon(
          onPressed: _continue,
          icon: const Icon(Icons.arrow_forward),
          label: Text(
            widget.onboarding ? 'Continuer vers l\'application' : 'Fermer',
          ),
        ),
      ];
    }

    final rejection = _submission?['rejectionReason'];
    return [
      if (_status == 'rejected' && rejection is String && rejection.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: _MessageBox(
            icon: Icons.error_outline,
            color: Colors.red,
            child: Text(
              'Motif du refus : $rejection',
              style: const TextStyle(fontSize: 13),
            ),
          ),
        ),
      _MessageBox(
        icon: Icons.lock_outline,
        color: AppColors.gold,
        child: const Text(
          'Vos informations sont transmises par HTTPS au serveur WinnerLife. '
          'La photo de votre pièce est contrôlée par un opérateur et n\'est '
          'jamais visible par les autres joueurs. Le numéro de pièce est '
          'conservé sous forme d\'empreinte, jamais en clair.',
          style: TextStyle(fontSize: 12),
        ),
      ),
      const SizedBox(height: 24),
      const Text(
        'Nom & Prénom(s)',
        style: TextStyle(fontWeight: FontWeight.bold),
      ),
      const SizedBox(height: 8),
      TextField(
        controller: _nameController,
        textCapitalization: TextCapitalization.words,
        textInputAction: TextInputAction.next,
        decoration: InputDecoration(
          hintText: 'Ex: Oumar Camara',
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      const SizedBox(height: 20),
      const Text(
        'Date de naissance',
        style: TextStyle(fontWeight: FontWeight.bold),
      ),
      const SizedBox(height: 8),
      TextField(
        controller: _birthDateController,
        readOnly: true,
        onTap: _pickBirthDate,
        decoration: InputDecoration(
          hintText: 'JJ/MM/AAAA',
          suffixIcon: const Icon(Icons.calendar_today),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      const SizedBox(height: 20),
      const Text(
        'Numéro Mobile Money',
        style: TextStyle(fontWeight: FontWeight.bold),
      ),
      const SizedBox(height: 4),
      const Text(
        'Utilisé pour les dépôts et les retraits (Orange Money / MTN).',
        style: TextStyle(fontSize: 11.5, color: AppColors.muted),
      ),
      const SizedBox(height: 8),
      TextField(
        controller: _phoneController,
        keyboardType: TextInputType.phone,
        autofillHints: const [AutofillHints.telephoneNumber],
        decoration: InputDecoration(
          prefixText: '+224  ',
          prefixStyle: const TextStyle(
            fontWeight: FontWeight.w700,
            color: AppColors.gold,
          ),
          hintText: '62X XX XX XX',
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      const SizedBox(height: 20),
      const Text(
        'Type de Pièce d\'Identité',
        style: TextStyle(fontWeight: FontWeight.bold),
      ),
      const SizedBox(height: 8),
      DropdownButtonFormField<String>(
        initialValue: _idType,
        items: const [
          DropdownMenuItem(
            value: 'national_id',
            child: Text('Carte nationale d\'identité'),
          ),
          DropdownMenuItem(value: 'passport', child: Text('Passeport')),
          DropdownMenuItem(
            value: 'driving_license',
            child: Text('Permis de conduire'),
          ),
          DropdownMenuItem(
            value: 'consular_card',
            child: Text('Carte consulaire'),
          ),
        ],
        onChanged: (value) {
          if (value == null) return;
          setState(() => _idType = value);
        },
        decoration: InputDecoration(
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      const SizedBox(height: 20),
      const Text(
        'Numéro de la Pièce',
        style: TextStyle(fontWeight: FontWeight.bold),
      ),
      const SizedBox(height: 8),
      TextField(
        controller: _idNumberController,
        textCapitalization: TextCapitalization.characters,
        decoration: InputDecoration(
          hintText: 'Ex: CNI-12345678',
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      const SizedBox(height: 20),
      const Text(
        'Photo de la pièce',
        style: TextStyle(fontWeight: FontWeight.bold),
      ),
      const SizedBox(height: 8),
      InkWell(
        onTap: _submitting ? null : _pickDocument,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: _documentBytes == null ? AppColors.border : AppColors.gold,
            ),
            color: _documentBytes == null
                ? null
                : AppColors.gold.withValues(alpha: 0.08),
          ),
          child: Row(
            children: [
              Icon(
                _documentBytes == null
                    ? Icons.add_photo_alternate
                    : Icons.check_circle,
                color: AppColors.gold,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  _documentName ??
                      'Choisir une photo (JPEG, PNG ou WebP, 4 Mo max)',
                  style: const TextStyle(fontSize: 13),
                ),
              ),
            ],
          ),
        ),
      ),
      if (_documentBytes != null) ...[
        const SizedBox(height: 12),
        ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Image.memory(
            _documentBytes!,
            height: 140,
            width: double.infinity,
            fit: BoxFit.cover,
          ),
        ),
      ],
      const SizedBox(height: 28),
      FilledButton(
        onPressed: _submitting ? null : _submit,
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        child: _submitting
            ? const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: AppColors.onPrimary,
                ),
              )
            : const Text(
                'Transmettre mon dossier',
                style: TextStyle(fontSize: 16),
              ),
      ),
      TextButton(
        onPressed: _submitting ? null : _continue,
        child: Text(widget.onboarding ? 'Plus tard' : 'Annuler'),
      ),
      const SizedBox(height: 8),
      const Text(
        'La vérification est obligatoire avant tout retrait en production. '
        'Vous pouvez continuer à jouer et à déposer en attendant.',
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 11, color: AppColors.muted),
      ),
    ];
  }
}

class _MessageBox extends StatelessWidget {
  const _MessageBox({
    required this.icon,
    required this.color,
    required this.child,
  });

  final IconData icon;
  final Color color;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.32)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: color),
          const SizedBox(width: 10),
          Expanded(child: child),
        ],
      ),
    );
  }
}
