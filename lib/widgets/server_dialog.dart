import 'package:flutter/material.dart';

import '../services/server_settings.dart';
import '../theme/app_theme.dart';

/// Demande l'adresse du serveur WinnerLife.
///
/// Renvoie `true` si l'adresse a été enregistrée ou réinitialisée. Les écrans
/// appelants rafraîchissent alors l'adresse affichée.
Future<bool> showServerDialog(BuildContext context) async {
  final controller = TextEditingController(
    text: ServerSettings.isCustom ? ServerSettings.apiBaseUrl : '',
  );
  String? error;
  var busy = false;

  final changed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setState) {
        Future<void> submit({bool reset = false}) async {
          if (busy) return;
          if (reset) {
            setState(() => busy = true);
            await ServerSettings.reset();
            if (dialogContext.mounted) Navigator.of(dialogContext).pop(true);
            return;
          }
          if (ServerSettings.parse(controller.text) == null) {
            setState(() {
              error = 'Adresse invalide. Exemple : 192.168.1.177:3000';
            });
            return;
          }
          setState(() {
            busy = true;
            error = null;
          });
          await ServerSettings.save(controller.text);
          if (dialogContext.mounted) Navigator.of(dialogContext).pop(true);
        }

        return AlertDialog(
          title: const Text('Serveur WinnerLife'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Adresse du backend sur votre réseau. Le suffixe /api est '
                  'ajouté automatiquement. API et parties en ligne utilisent '
                  'le même serveur.',
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: controller,
                  autofocus: true,
                  autocorrect: false,
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(
                    labelText: 'Adresse du serveur',
                    hintText: 'http://192.168.1.177:3000',
                    errorText: error,
                    border: const OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => submit(),
                ),
                const SizedBox(height: 10),
                Text(
                  'Adresse par défaut du build : '
                  '${ServerSettings.defaultApiBaseUrl}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => submit(reset: true),
              child: const Text('Adresse par défaut'),
            ),
            TextButton(
              onPressed: busy
                  ? null
                  : () => Navigator.of(dialogContext).pop(false),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: busy ? null : () => submit(),
              child: busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AppColors.onPrimary,
                      ),
                    )
                  : const Text('Enregistrer'),
            ),
          ],
        );
      },
    ),
  );

  controller.dispose();
  return changed ?? false;
}
