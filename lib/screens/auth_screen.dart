import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api_service.dart';
import '../models/public_app_config.dart';
import '../models/public_stats.dart';
import '../routes.dart';
import '../services/firebase_auth_client.dart';
import '../services/server_settings.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import '../widgets/community_proof.dart';
import '../widgets/server_dialog.dart';

enum _FirebaseMode { signIn, signUp, reset }

/// Moyen de connexion affiché : téléphone (Sakitoo SMS) ou e-mail (Firebase).
enum _AuthChannel { phone, firebase }

/// Connexion / inscription par téléphone (code SMS Sakitoo) et, en repli,
/// par e-mail avec mot de passe Firebase.
///
/// Le numéro de téléphone sert d'identifiant de connexion : un numéro inconnu
/// crée automatiquement le compte. L'e-mail et le téléphone peuvent ensuite
/// être liés au compte depuis le profil. Aucune clé Sakitoo n'est embarquée
/// dans l'application : le backend seul envoie et vérifie les codes.
class AuthScreen extends StatefulWidget {
  const AuthScreen({
    super.key,
    this.firebaseConfig,
    this.startInSignUp = false,
  });

  /// Configuration injectée par les tests ou un aperçu. En production, la
  /// configuration vient de `/auth/config` et ce champ reste nul.
  final FirebasePublicConfig? firebaseConfig;

  /// Ouvre directement le formulaire de création de compte (bouton
  /// « Inscription » de la page démo) au lieu de la connexion.
  final bool startInSignUp;

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _confirmPasswordController =
      TextEditingController();

  // Connexion par téléphone : Sakitoo SMS côté serveur.
  final TextEditingController _phoneController = TextEditingController();
  final TextEditingController _phoneCodeController = TextEditingController();

  /// Code promo facultatif saisi à la création de compte. Il est appliqué
  /// après l'ouverture de la session (le serveur seul décide du crédit).
  final TextEditingController _promoController = TextEditingController();
  bool _phoneLoginEnabled = false;
  int _phoneCodeLength = 6;
  _AuthChannel _channel = _AuthChannel.firebase;
  bool _phoneBusy = false;
  String? _phoneError;
  String? _phoneMessage;
  String? _phoneChallengeId;
  String _sentPhone = '';

  // Firebase Authentication (repli e-mail), activée quand /auth/config renvoie
  // un projet configuré. Tant que la configuration n'est pas arrivée, l'écran
  // affiche un indicateur au lieu d'un formulaire.
  FirebasePublicConfig? _firebaseConfig;
  FirebaseAuthClient? _firebaseClient;
  bool _configLoading = true;
  _FirebaseMode _firebaseMode = _FirebaseMode.signIn;
  bool _firebaseBusy = false;
  bool _obscurePassword = true;
  bool _obscureConfirmation = true;
  String? _firebaseError;
  String? _firebaseMessage;
  PublicStats? _stats;
  PublicAppConfig _publicConfig = const PublicAppConfig();

  @override
  void initState() {
    super.initState();
    _loadStats();
    _loadPublicConfig();
    if (widget.startInSignUp) _firebaseMode = _FirebaseMode.signUp;
    final override = widget.firebaseConfig;
    if (override != null) {
      _firebaseConfig = override;
      _firebaseClient = FirebaseAuthClient(config: override);
      _channel = _AuthChannel.firebase;
      _configLoading = false;
    } else {
      _loadConfig();
    }
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    _phoneController.dispose();
    _phoneCodeController.dispose();
    _promoController.dispose();
    _firebaseClient?.close();
    super.dispose();
  }

  /// Charge la preuve sociale réelle sans jamais bloquer le formulaire :
  /// en cas d'échec, aucun bandeau n'est affiché.
  Future<void> _loadStats() async {
    Map<String, dynamic> response;
    try {
      response = await ApiService.fetchPublicStats();
    } catch (_) {
      return;
    }
    if (!mounted) return;
    final stats = PublicStats.fromResponse(response);
    if (stats == null) return;
    setState(() => _stats = stats);
  }

  /// Charge les réglages publics (preuve sociale) sans jamais bloquer le
  /// formulaire ; en cas d'échec, les valeurs par défaut s'appliquent.
  Future<void> _loadPublicConfig() async {
    Map<String, dynamic> response;
    try {
      response = await ApiService.fetchPublicSettings();
    } catch (_) {
      return;
    }
    if (!mounted) return;
    setState(() {
      _publicConfig = PublicAppConfig.fromResponse(response);
    });
  }

  Future<void> _loadConfig() async {
    Map<String, dynamic>? result;
    try {
      result = await ApiService.fetchAuthConfig();
    } catch (_) {
      result = null;
    }
    final configOk = result != null && result['success'] == true;
    var phoneEnabled = false;
    var codeLength = 6;
    FirebasePublicConfig? firebase;
    FirebaseAuthClient? client;
    if (configOk) {
      final provider = result['phoneProvider'];
      phoneEnabled =
          result['phoneLoginEnabled'] == true && provider == 'sakitoo';
      final rawLength = result['phoneCodeLength'];
      if (rawLength is num && rawLength >= 4 && rawLength <= 8) {
        codeLength = rawLength.toInt();
      }
      try {
        firebase = FirebasePublicConfig.tryFromAuthConfig(result);
      } on FormatException {
        firebase = null;
      }
      client = firebase == null ? null : FirebaseAuthClient(config: firebase);
    }
    if (!mounted) {
      client?.close();
      return;
    }
    setState(() {
      _configLoading = false;
      _phoneLoginEnabled = phoneEnabled;
      _phoneCodeLength = codeLength;
      if (!identical(firebase, _firebaseConfig)) {
        _firebaseClient?.close();
        _firebaseClient = client;
        _firebaseConfig = firebase;
        _firebaseError = null;
        _firebaseMessage = null;
      }
      if (phoneEnabled) {
        _channel = _AuthChannel.phone;
      } else if (firebase != null) {
        _channel = _AuthChannel.firebase;
      }
    });
  }

  // ---------------------------------------------------------------------
  // Connexion / inscription par téléphone (Sakitoo SMS)
  // ---------------------------------------------------------------------

  bool get _showPhone => _phoneLoginEnabled && _channel == _AuthChannel.phone;

  String _formatApiError(
    Map<String, dynamic> response, {
    required String fallback,
  }) {
    final raw = response['error'];
    var message = raw is String && raw.trim().isNotEmpty
        ? raw.trim()
        : fallback;
    final attempts = response['attemptsLeft'];
    if (response['code'] == 'invalid_code' && attempts is num) {
      message = '$message Essais restants : ${attempts.toInt()}.';
    }
    final retry = response['retryAfter'];
    final seconds = retry is num
        ? retry.toInt()
        : int.tryParse('${retry ?? ''}');
    if (seconds != null && seconds > 0) {
      final wait = seconds >= 60
          ? '${(seconds / 60).ceil()} min'
          : '$seconds s';
      message = '$message (nouvelle tentative dans $wait)';
    }
    return message;
  }

  void _resetPhoneFlow() {
    setState(() {
      _phoneChallengeId = null;
      _phoneCodeController.clear();
      _phoneError = null;
      _phoneMessage = null;
    });
  }

  /// Applique le code promo saisi (s'il y en a un) une fois la session ouverte.
  /// Renvoie le message à afficher, ou null si aucun code n'a été saisi.
  Future<String?> _redeemPendingPromo() async {
    final code = _promoController.text.trim().toUpperCase();
    if (code.isEmpty) return null;
    Map<String, dynamic> result;
    try {
      result = await ApiService.redeemPromo(code);
    } catch (_) {
      result = const {
        'success': false,
        'error': 'Connexion au serveur impossible. Vérifiez votre réseau.',
      };
    }
    if (result['success'] == true) {
      final rawAmount = result['amountGNF'];
      final amount = rawAmount is num
          ? rawAmount.toInt()
          : int.tryParse('${rawAmount ?? ''}');
      return amount == null
          ? 'Code promo appliqué.'
          : 'Code promo appliqué : +${formatGnf(amount)} offerts.';
    }
    final rawError = result['error'];
    final error = rawError is String && rawError.trim().isNotEmpty
        ? rawError.trim()
        : 'Code invalide ou expiré.';
    return 'Code promo non appliqué : $error';
  }

  void _showAuthNotice(String message) {
    if (message.isEmpty || !mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _requestPhoneCode() async {
    if (_phoneBusy) return;
    final input = _phoneController.text.trim();
    if (input.isEmpty) {
      setState(() {
        _phoneError = 'Veuillez entrer votre numéro de téléphone';
        _phoneMessage = null;
      });
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _phoneBusy = true;
      _phoneError = null;
      _phoneMessage = null;
    });

    Map<String, dynamic> response;
    try {
      response = await ApiService.requestPhoneCode(input);
    } catch (_) {
      response = const {
        'success': false,
        'error': 'Connexion au serveur impossible. Vérifiez votre réseau.',
      };
    }
    if (!mounted) return;
    setState(() {
      _phoneBusy = false;
      if (response['success'] == true) {
        final challengeId = response['challengeId'];
        final sentPhone = response['phone'];
        _phoneChallengeId = challengeId is String && challengeId.isNotEmpty
            ? challengeId
            : null;
        _sentPhone = sentPhone is String && sentPhone.isNotEmpty
            ? sentPhone
            : input;
        final rawLength = response['codeLength'];
        if (rawLength is num && rawLength >= 4 && rawLength <= 8) {
          _phoneCodeLength = rawLength.toInt();
        }
        _phoneCodeController.clear();
        _phoneMessage = _phoneChallengeId == null
            ? 'Code envoyé par SMS au $_sentPhone.'
            : 'Code envoyé par SMS au $_sentPhone. Saisissez-le ci-dessous.';
      } else {
        _phoneError = _formatApiError(
          response,
          fallback: 'Impossible d’envoyer le code SMS. Réessayez.',
        );
      }
    });
  }

  Future<void> _verifyPhoneCode() async {
    if (_phoneBusy) return;
    final challengeId = _phoneChallengeId;
    if (challengeId == null) return;
    final code = _phoneCodeController.text.trim();
    if (!RegExp('^\\d{$_phoneCodeLength}\$').hasMatch(code)) {
      setState(() {
        _phoneError =
            'Saisissez le code à $_phoneCodeLength chiffres reçu par SMS.';
        _phoneMessage = null;
      });
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _phoneBusy = true;
      _phoneError = null;
      _phoneMessage = null;
    });

    Map<String, dynamic> response;
    try {
      response = await ApiService.verifyPhoneCode(challengeId, code);
    } catch (_) {
      response = const {
        'success': false,
        'error': 'Connexion au serveur impossible. Vérifiez votre réseau.',
      };
    }
    if (!mounted) return;
    if (response['success'] == true) {
      final isNewAccount = response['isNewAccount'] == true;
      final rawBalance = response['balanceGNF'];
      final balance = rawBalance is num ? rawBalance.toInt() : 0;
      final promoNotice = await _redeemPendingPromo();
      if (!mounted) return;
      setState(() => _phoneBusy = false);
      final notices = <String>[
        if (isNewAccount && promoNotice == null && balance > 0)
          'Bonus d’inscription : +${formatGnf(balance)} offerts.',
        ?promoNotice,
      ];
      _showAuthNotice(notices.join(' '));
      if (isNewAccount) {
        // Nouveau compte : l'écran KYC prend le relais pour l'accueil.
        Navigator.pushReplacementNamed(context, AppRoutes.kyc);
      } else {
        Navigator.pushNamedAndRemoveUntil(
          context,
          AppRoutes.home,
          (route) => false,
        );
      }
      return;
    }
    final codeError = response['code'];
    setState(() {
      _phoneBusy = false;
      _phoneError = _formatApiError(
        response,
        fallback: 'Code incorrect. Réessayez ou demandez un nouveau code.',
      );
      if (codeError == 'code_expired' ||
          codeError == 'code_already_used' ||
          codeError == 'too_many_attempts' ||
          codeError == 'challenge_not_found') {
        // Défi consommé côté serveur : il faut demander un nouveau code.
        _phoneChallengeId = null;
        _phoneMessage = null;
        _phoneCodeController.clear();
      }
    });
  }

  String get _emailInput => _emailController.text.trim().toLowerCase();

  bool get _emailLooksValid =>
      RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]{2,}$').hasMatch(_emailInput);

  // ---------------------------------------------------------------------
  // Firebase Authentication (e-mail + mot de passe)
  // ---------------------------------------------------------------------

  void _setFirebaseMode(_FirebaseMode mode) {
    if (_firebaseMode == mode) return;
    setState(() {
      _firebaseMode = mode;
      _firebaseError = null;
      _firebaseMessage = null;
      _passwordController.clear();
      _confirmPasswordController.clear();
    });
  }

  bool _validateFirebaseEmail() {
    if (_emailInput.isEmpty) {
      setState(() => _firebaseError = 'Veuillez entrer votre adresse e-mail');
      return false;
    }
    if (!_emailLooksValid) {
      setState(() => _firebaseError = 'Adresse e-mail invalide');
      return false;
    }
    return true;
  }

  Future<void> _firebaseSubmit() async {
    final client = _firebaseClient;
    if (client == null || _firebaseBusy) return;
    if (!_validateFirebaseEmail()) return;

    final reset = _firebaseMode == _FirebaseMode.reset;
    final signUp = _firebaseMode == _FirebaseMode.signUp;
    if (!reset) {
      final password = _passwordController.text;
      if (password.isEmpty) {
        setState(() => _firebaseError = 'Saisissez votre mot de passe');
        return;
      }
      if (password.length < 6) {
        setState(
          () => _firebaseError =
              'Le mot de passe doit contenir au moins 6 caractères',
        );
        return;
      }
      if (signUp && password != _confirmPasswordController.text) {
        setState(
          () => _firebaseError = 'Les deux mots de passe ne correspondent pas',
        );
        return;
      }
    }

    setState(() {
      _firebaseBusy = true;
      _firebaseError = null;
      _firebaseMessage = null;
    });

    try {
      if (reset) {
        await client.sendPasswordResetEmail(_emailInput);
        if (!mounted) return;
        setState(() {
          _firebaseMessage =
              'Si un compte existe pour $_emailInput, un lien de '
              'réinitialisation vient d’être envoyé.';
        });
        return;
      }

      if (signUp) {
        final result = await client.signUpWithPassword(
          email: _emailInput,
          password: _passwordController.text,
        );
        var verificationSent = true;
        try {
          await client.sendEmailVerification(result.idToken);
        } catch (_) {
          verificationSent = false;
        }
        if (!mounted) return;
        setState(() {
          _firebaseMode = _FirebaseMode.signIn;
          _passwordController.clear();
          _confirmPasswordController.clear();
          _firebaseMessage = verificationSent
              ? 'Compte créé. Vérifie ta boîte mail, puis reviens te connecter.'
              : 'Compte créé, mais l’e-mail de vérification n’a pas pu être '
                    'envoyé. Réessaie de te connecter pour le renvoyer.';
        });
        return;
      }

      final result = await client.signInWithPassword(
        email: _emailInput,
        password: _passwordController.text,
      );
      if (!result.emailVerified) {
        var verificationSent = true;
        try {
          await client.sendEmailVerification(result.idToken);
        } catch (_) {
          verificationSent = false;
        }
        if (!mounted) return;
        setState(() {
          _firebaseMessage = verificationSent
              ? 'Ton adresse n’est pas encore vérifiée. Un nouvel e-mail '
                    'vient d’être envoyé.'
              : 'Ton adresse n’est pas encore vérifiée. Vérifie ta boîte mail '
                    'avant de te connecter.';
        });
        return;
      }

      final session = await ApiService.loginWithFirebase(result.idToken);
      if (!mounted) return;
      if (session['success'] == true) {
        final promoNotice = await _redeemPendingPromo();
        if (!mounted) return;
        if (promoNotice != null) _showAuthNotice(promoNotice);
        Navigator.pushReplacementNamed(context, AppRoutes.kyc);
        return;
      }
      setState(() {
        _firebaseError =
            '${session['error'] ?? 'Connexion WinnerLife impossible.'}';
      });
    } on FirebaseAuthException catch (error) {
      if (!mounted) return;
      setState(() {
        if (reset && error.code == 'EMAIL_NOT_FOUND') {
          // Ne jamais révéler si une adresse possède un compte.
          _firebaseMessage =
              'Si un compte existe pour $_emailInput, un lien de '
              'réinitialisation vient d’être envoyé.';
        } else {
          _firebaseError = error.message;
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _firebaseError =
            'Connexion impossible. Vérifie ton réseau et réessaie.';
      });
    } finally {
      if (mounted) setState(() => _firebaseBusy = false);
    }
  }

  String get _firebaseTitle {
    return switch (_firebaseMode) {
      _FirebaseMode.signIn => 'Bienvenue dans l’arène',
      _FirebaseMode.signUp => 'Crée ton compte',
      _FirebaseMode.reset => 'Mot de passe oublié',
    };
  }

  String get _firebaseSubtitle {
    return switch (_firebaseMode) {
      _FirebaseMode.signIn =>
        'Connecte-toi avec ton adresse e-mail et ton mot de passe.',
      _FirebaseMode.signUp =>
        'Un compte sécurisé Firebase. Vérifie ton adresse e-mail avant ta '
            'première connexion.',
      _FirebaseMode.reset =>
        'Saisis ton adresse e-mail : Firebase t’enverra un lien pour choisir '
            'un nouveau mot de passe.',
    };
  }

  List<Widget> _buildPromoField() {
    return [
      const SizedBox(height: 14),
      const _FieldLabel('Code promo (optionnel)'),
      const SizedBox(height: 8),
      TextField(
        key: const Key('auth-promo-field'),
        controller: _promoController,
        textCapitalization: TextCapitalization.characters,
        textInputAction: TextInputAction.next,
        autocorrect: false,
        enableSuggestions: false,
        inputFormatters: [
          FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9_-]')),
          LengthLimitingTextInputFormatter(32),
        ],
        style: const TextStyle(
          color: AppColors.cream,
          fontSize: 16,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.0,
        ),
        decoration: const InputDecoration(
          hintText: 'WINNER2026',
          prefixIcon: Icon(
            Icons.card_giftcard_outlined,
            color: AppColors.gold,
            size: 20,
          ),
          helperText: 'Crédité après l’ouverture du compte',
          helperStyle: TextStyle(color: AppColors.muted, fontSize: 10.5),
        ),
      ),
    ];
  }

  List<Widget> _buildFirebaseSection() {
    final reset = _firebaseMode == _FirebaseMode.reset;
    final signUp = _firebaseMode == _FirebaseMode.signUp;
    final actionLabel = switch (_firebaseMode) {
      _FirebaseMode.signIn => 'Se connecter',
      _FirebaseMode.signUp => 'Créer mon compte',
      _FirebaseMode.reset => 'Envoyer le lien',
    };

    return [
      const _FieldLabel('Adresse e-mail'),
      const SizedBox(height: 8),
      TextField(
        controller: _emailController,
        keyboardType: TextInputType.emailAddress,
        textInputAction: reset ? TextInputAction.done : TextInputAction.next,
        autocorrect: false,
        enableSuggestions: false,
        autofillHints: const [AutofillHints.email],
        onSubmitted: (_) {
          if (!_firebaseBusy) _firebaseSubmit();
        },
        style: const TextStyle(
          color: AppColors.cream,
          fontSize: 16,
          fontWeight: FontWeight.w700,
        ),
        decoration: const InputDecoration(
          hintText: 'ton.nom@gmail.com',
          prefixIcon: Icon(
            Icons.alternate_email,
            color: AppColors.gold,
            size: 20,
          ),
        ),
      ),
      if (!reset) ...[
        const SizedBox(height: 14),
        const _FieldLabel('Mot de passe'),
        const SizedBox(height: 8),
        TextField(
          controller: _passwordController,
          obscureText: _obscurePassword,
          keyboardType: TextInputType.visiblePassword,
          textInputAction: signUp ? TextInputAction.next : TextInputAction.done,
          autofillHints: [
            signUp ? AutofillHints.newPassword : AutofillHints.password,
          ],
          onSubmitted: (_) {
            if (!_firebaseBusy && !signUp) _firebaseSubmit();
          },
          style: const TextStyle(
            color: AppColors.cream,
            fontSize: 16,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.2,
          ),
          decoration: InputDecoration(
            hintText: '••••••••',
            prefixIcon: const Icon(
              Icons.lock_outline,
              color: AppColors.gold,
              size: 20,
            ),
            suffixIcon: IconButton(
              tooltip: _obscurePassword ? 'Afficher' : 'Masquer',
              onPressed: () =>
                  setState(() => _obscurePassword = !_obscurePassword),
              icon: Icon(
                _obscurePassword
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
                color: AppColors.muted,
                size: 20,
              ),
            ),
          ),
        ),
      ],
      if (signUp) ...[
        const SizedBox(height: 14),
        const _FieldLabel('Confirmer le mot de passe'),
        const SizedBox(height: 8),
        TextField(
          controller: _confirmPasswordController,
          obscureText: _obscureConfirmation,
          keyboardType: TextInputType.visiblePassword,
          textInputAction: TextInputAction.done,
          autofillHints: const [AutofillHints.newPassword],
          onSubmitted: (_) {
            if (!_firebaseBusy) _firebaseSubmit();
          },
          style: const TextStyle(
            color: AppColors.cream,
            fontSize: 16,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.2,
          ),
          decoration: InputDecoration(
            hintText: '••••••••',
            prefixIcon: const Icon(
              Icons.lock_reset_outlined,
              color: AppColors.gold,
              size: 20,
            ),
            suffixIcon: IconButton(
              tooltip: _obscureConfirmation ? 'Afficher' : 'Masquer',
              onPressed: () =>
                  setState(() => _obscureConfirmation = !_obscureConfirmation),
              icon: Icon(
                _obscureConfirmation
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
                color: AppColors.muted,
                size: 20,
              ),
            ),
          ),
        ),
      ],
      if (signUp) ..._buildPromoField(),
      const SizedBox(height: 18),
      FilledButton(
        onPressed: _firebaseBusy ? null : _firebaseSubmit,
        child: _firebaseBusy ? const _ButtonSpinner() : Text(actionLabel),
      ),
      if (_firebaseMode == _FirebaseMode.signIn)
        TextButton(
          onPressed: _firebaseBusy
              ? null
              : () => _setFirebaseMode(_FirebaseMode.reset),
          child: const Text('Mot de passe oublié ?'),
        ),
      if (_firebaseMode == _FirebaseMode.signIn)
        TextButton(
          onPressed: _firebaseBusy
              ? null
              : () => _setFirebaseMode(_FirebaseMode.signUp),
          child: const Text('Pas encore de compte ? Créer un compte'),
        ),
      if (_firebaseMode == _FirebaseMode.signUp)
        TextButton(
          onPressed: _firebaseBusy
              ? null
              : () => _setFirebaseMode(_FirebaseMode.signIn),
          child: const Text('Déjà un compte ? Se connecter'),
        ),
      if (reset)
        TextButton(
          onPressed: _firebaseBusy
              ? null
              : () => _setFirebaseMode(_FirebaseMode.signIn),
          child: const Text('Revenir à la connexion'),
        ),
      if (_phoneLoginEnabled)
        TextButton(
          key: const Key('auth-switch-phone'),
          onPressed: _firebaseBusy
              ? null
              : () => setState(() {
                  _channel = _AuthChannel.phone;
                  _firebaseError = null;
                  _firebaseMessage = null;
                }),
          child: const Text('Se connecter par téléphone'),
        ),
    ];
  }

  List<Widget> _buildPhoneSection() {
    final hasChallenge = _phoneChallengeId != null;
    return [
      const _FieldLabel('Numéro de téléphone'),
      const SizedBox(height: 8),
      TextField(
        key: const Key('phone-number-field'),
        controller: _phoneController,
        enabled: !hasChallenge && !_phoneBusy,
        keyboardType: TextInputType.phone,
        textInputAction: TextInputAction.done,
        autofillHints: const [AutofillHints.telephoneNumber],
        inputFormatters: [
          FilteringTextInputFormatter.allow(RegExp(r'[0-9+\s]')),
          LengthLimitingTextInputFormatter(20),
        ],
        onSubmitted: (_) {
          if (!_phoneBusy && !hasChallenge) _requestPhoneCode();
        },
        style: const TextStyle(
          color: AppColors.cream,
          fontSize: 16,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.8,
        ),
        decoration: const InputDecoration(
          hintText: '620 00 00 00',
          prefixIcon: Icon(
            Icons.phone_iphone_rounded,
            color: AppColors.gold,
            size: 20,
          ),
          helperText: 'Guinée (+224) · un numéro inconnu crée ton compte',
          helperStyle: TextStyle(color: AppColors.muted, fontSize: 10.5),
        ),
      ),
      if (!hasChallenge) ...[
        ..._buildPromoField(),
        const SizedBox(height: 16),
        FilledButton(
          key: const Key('phone-request-button'),
          onPressed: _phoneBusy ? null : _requestPhoneCode,
          child: _phoneBusy
              ? const _ButtonSpinner()
              : const Text('Recevoir le code par SMS'),
        ),
      ] else ...[
        if (_phoneMessage != null) ...[
          const SizedBox(height: 14),
          KeyedSubtree(
            key: const Key('phone-message'),
            child: _BlockedNotice(message: _phoneMessage!),
          ),
        ],
        const SizedBox(height: 14),
        const _FieldLabel('Code reçu par SMS'),
        const SizedBox(height: 8),
        TextField(
          key: const Key('phone-code-field'),
          controller: _phoneCodeController,
          enabled: !_phoneBusy,
          keyboardType: TextInputType.number,
          textInputAction: TextInputAction.done,
          autofillHints: const [AutofillHints.oneTimeCode],
          inputFormatters: [
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(_phoneCodeLength),
          ],
          onSubmitted: (_) {
            if (!_phoneBusy) _verifyPhoneCode();
          },
          style: const TextStyle(
            color: AppColors.cream,
            fontSize: 18,
            fontWeight: FontWeight.w800,
            letterSpacing: 4,
          ),
          decoration: InputDecoration(
            hintText: '•' * _phoneCodeLength,
            counterText: '',
            prefixIcon: const Icon(
              Icons.sms_outlined,
              color: AppColors.gold,
              size: 20,
            ),
          ),
        ),
        const SizedBox(height: 16),
        FilledButton(
          key: const Key('phone-verify-button'),
          onPressed: _phoneBusy ? null : _verifyPhoneCode,
          child: _phoneBusy
              ? const _ButtonSpinner()
              : const Text('Valider le code'),
        ),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 4,
          children: [
            TextButton(
              key: const Key('phone-resend-button'),
              onPressed: _phoneBusy ? null : _requestPhoneCode,
              child: const Text('Renvoyer le code'),
            ),
            TextButton(
              key: const Key('phone-change-button'),
              onPressed: _phoneBusy ? null : _resetPhoneFlow,
              child: const Text('Changer de numéro'),
            ),
          ],
        ),
      ],
      if (_phoneError != null) ...[
        const SizedBox(height: 12),
        Text(
          _phoneError!,
          key: const Key('phone-error'),
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: AppColors.red,
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
      if (_firebaseConfig != null) ...[
        const SizedBox(height: 2),
        TextButton(
          key: const Key('auth-switch-email'),
          onPressed: _phoneBusy
              ? null
              : () => setState(() {
                  _channel = _AuthChannel.firebase;
                  _phoneError = null;
                  _phoneMessage = null;
                }),
          child: const Text('Se connecter par e-mail'),
        ),
      ],
    ];
  }

  String get _title {
    if (_showPhone) {
      return widget.startInSignUp
          ? 'Crée ton compte'
          : 'Bienvenue dans l’arène';
    }
    if (_firebaseConfig != null) return _firebaseTitle;
    return 'Bienvenue dans l’arène';
  }

  String get _subtitle {
    if (_showPhone) {
      return widget.startInSignUp
          ? 'Crée ton compte avec ton numéro de téléphone. Un code SMS '
                'sécurisé te sera envoyé.'
          : 'Connecte-toi avec ton numéro de téléphone. Un code SMS '
                'sécurisé te sera envoyé.';
    }
    if (_firebaseConfig != null) return _firebaseSubtitle;
    return 'La connexion est indisponible pour le moment. Réessaie plus tard.';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.midnight,
      body: Stack(
        fit: StackFit.expand,
        children: [
          const DecoratedBox(
            decoration: BoxDecoration(gradient: AppColors.nightGradient),
          ),
          Positioned(
            top: -60,
            right: -80,
            child: Container(
              width: 300,
              height: 300,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    AppColors.violet.withValues(alpha: 0.35),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            left: -60,
            bottom: -40,
            child: Container(
              width: 260,
              height: 260,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    AppColors.gold.withValues(alpha: 0.18),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 440),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (Navigator.of(context).canPop())
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            key: const Key('auth-back'),
                            onPressed: () => Navigator.of(context).maybePop(),
                            icon: const Icon(
                              Icons.arrow_back_rounded,
                              size: 16,
                            ),
                            label: const Text('Retour'),
                          ),
                        ),
                      Center(
                        child: Container(
                          width: 82,
                          height: 82,
                          decoration: BoxDecoration(
                            gradient: AppColors.goldGradient,
                            borderRadius: BorderRadius.circular(26),
                            boxShadow: [
                              BoxShadow(
                                color: AppColors.gold.withValues(alpha: 0.35),
                                blurRadius: 34,
                                offset: const Offset(0, 14),
                              ),
                            ],
                          ),
                          alignment: Alignment.center,
                          child: const Text(
                            'W',
                            style: TextStyle(
                              color: AppColors.onPrimary,
                              fontSize: 44,
                              fontWeight: FontWeight.w900,
                              letterSpacing: -2,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 20),
                      const Text(
                        'WINNERLIFE',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: AppColors.cream,
                          fontSize: 26,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 5,
                        ),
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        'CASINO · STRATÉGIE',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: AppColors.gold,
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 2.4,
                        ),
                      ),
                      const SizedBox(height: 34),
                      Container(
                        padding: const EdgeInsets.all(22),
                        decoration: BoxDecoration(
                          color: AppColors.surface.withValues(alpha: 0.92),
                          borderRadius: BorderRadius.circular(28),
                          border: Border.all(
                            color: AppColors.gold.withValues(alpha: 0.22),
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.45),
                              blurRadius: 34,
                              offset: const Offset(0, 18),
                            ),
                          ],
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              _title,
                              style: const TextStyle(
                                color: AppColors.cream,
                                fontSize: 20,
                                fontWeight: FontWeight.w900,
                                letterSpacing: -0.5,
                              ),
                            ),
                            const SizedBox(height: 5),
                            Text(
                              _subtitle,
                              style: const TextStyle(
                                color: AppColors.muted,
                                fontSize: 12.5,
                                height: 1.4,
                              ),
                            ),
                            const SizedBox(height: 18),
                            if (_configLoading) ...[
                              const SizedBox(height: 30),
                              const Center(
                                child: SizedBox(
                                  height: 24,
                                  width: 24,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.5,
                                    color: AppColors.gold,
                                  ),
                                ),
                              ),
                            ] else if (_showPhone) ...[
                              ..._buildPhoneSection(),
                            ] else if (_firebaseConfig != null) ...[
                              ..._buildFirebaseSection(),
                            ] else ...[
                              const _BlockedNotice(
                                message: 'La connexion est indisponible pour le moment. Réessaie plus tard.',
                              ),
                            ],
                            if (!_showPhone && _firebaseMessage != null) ...[
                              const SizedBox(height: 12),
                              _BlockedNotice(message: _firebaseMessage!),
                            ],
                            if (!_showPhone && _firebaseError != null) ...[
                              const SizedBox(height: 12),
                              Text(
                                _firebaseError!,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: AppColors.red,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                            const SizedBox(height: 18),
                            const Row(
                              children: [
                                Icon(
                                  Icons.shield_outlined,
                                  color: AppColors.muted,
                                  size: 15,
                                ),
                                SizedBox(width: 7),
                                Expanded(
                                  child: Text(
                                    'Soldes, dépôts et retraits validés par le '
                                    'serveur. Ton numéro Mobile Money est '
                                    'demandé au KYC.',
                                    style: TextStyle(
                                      color: AppColors.muted,
                                      fontSize: 10.5,
                                      height: 1.3,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      if (_stats case final stats?
                          when stats.hasCommunity &&
                              _publicConfig.communityEnabled) ...[
                        const SizedBox(height: 14),
                        SocialProofBanner(
                          stats: stats,
                          showWinners: _publicConfig.recentWinnersEnabled,
                        ),
                      ],
                      const SizedBox(height: 18),
                      TextButton.icon(
                        onPressed: () async {
                          final changed = await showServerDialog(context);
                          if (changed && mounted) setState(() {});
                        },
                        icon: const Icon(
                          Icons.dns_outlined,
                          size: 17,
                          color: AppColors.muted,
                        ),
                        label: Text(
                          'Serveur : ${Uri.parse(ServerSettings.apiBaseUrl).authority}',
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: AppColors.muted,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BlockedNotice extends StatelessWidget {
  const _BlockedNotice({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.gold.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.gold.withValues(alpha: 0.32)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.info_outline, color: AppColors.gold, size: 18),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                color: AppColors.cream,
                fontSize: 12,
                height: 1.4,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ButtonSpinner extends StatelessWidget {
  const _ButtonSpinner();

  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      height: 20,
      width: 20,
      child: CircularProgressIndicator(
        strokeWidth: 2,
        color: AppColors.onPrimary,
      ),
    );
  }
}

class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(
        color: AppColors.cream,
        fontSize: 12,
        fontWeight: FontWeight.w800,
        letterSpacing: 0.3,
      ),
    );
  }
}
