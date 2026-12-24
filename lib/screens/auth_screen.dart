import 'package:flutter/material.dart';

import '../api_service.dart';
import '../routes.dart';
import '../services/firebase_auth_client.dart';
import '../services/server_settings.dart';
import '../theme/app_theme.dart';
import '../widgets/server_dialog.dart';

enum _FirebaseMode { signIn, signUp, reset }

/// Connexion / inscription par e-mail avec mot de passe Firebase.
///
/// C'est la seule connexion proposée par cet écran : la connexion par code
/// OTP e-mail et l'onglet SMS ont été retirés. Le téléphone Mobile Money est
/// collecté au KYC.
class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key, this.firebaseConfig});

  /// Configuration injectée par les tests ou un aperçu. En production, la
  /// configuration vient de `/auth/config` et ce champ reste nul.
  final FirebasePublicConfig? firebaseConfig;

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _confirmPasswordController =
      TextEditingController();

  // Firebase Authentication : seule connexion de cet écran, activée quand
  // /auth/config renvoie un projet configuré. Tant que la configuration n'est
  // pas arrivée, l'écran affiche un indicateur au lieu d'un formulaire.
  FirebasePublicConfig? _firebaseConfig;
  FirebaseAuthClient? _firebaseClient;
  bool _configLoading = true;
  _FirebaseMode _firebaseMode = _FirebaseMode.signIn;
  bool _firebaseBusy = false;
  bool _obscurePassword = true;
  bool _obscureConfirmation = true;
  String? _firebaseError;
  String? _firebaseMessage;

  @override
  void initState() {
    super.initState();
    final override = widget.firebaseConfig;
    if (override != null) {
      _firebaseConfig = override;
      _firebaseClient = FirebaseAuthClient(config: override);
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
    _firebaseClient?.close();
    super.dispose();
  }

  Future<void> _loadConfig() async {
    FirebasePublicConfig? firebase;
    FirebaseAuthClient? client;
    try {
      final result = await ApiService.fetchAuthConfig();
      if (result['success'] == true) {
        try {
          firebase = FirebasePublicConfig.tryFromAuthConfig(result);
        } on FormatException {
          firebase = null;
        }
        client = firebase == null ? null : FirebaseAuthClient(config: firebase);
      }
    } catch (_) {
      firebase = null;
      client = null;
    }
    if (!mounted) {
      client?.close();
      return;
    }
    setState(() {
      _configLoading = false;
      if (!identical(firebase, _firebaseConfig)) {
        _firebaseClient?.close();
        _firebaseClient = client;
        _firebaseConfig = firebase;
        _firebaseError = null;
        _firebaseMessage = null;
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
    ];
  }

  String get _title {
    if (_firebaseConfig != null) return _firebaseTitle;
    return 'Bienvenue dans l’arène';
  }

  String get _subtitle {
    if (_firebaseConfig != null) return _firebaseSubtitle;
    return 'La connexion par e-mail est indisponible pour le moment. '
        'Réessaie plus tard.';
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
                              color: Color(0xFF21180A),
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
                            ] else if (_firebaseConfig != null) ...[
                              ..._buildFirebaseSection(),
                            ] else ...[
                              const _BlockedNotice(
                                message: 'La connexion est indisponible pour le moment. Réessaie plus tard.',
                              ),
                            ],
                            if (_firebaseMessage != null) ...[
                              const SizedBox(height: 12),
                              _BlockedNotice(message: _firebaseMessage!),
                            ],
                            if (_firebaseError != null) ...[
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
        color: Color(0xFF21180A),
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
