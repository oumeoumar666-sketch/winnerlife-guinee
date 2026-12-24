'use strict';

// Envoie un SMS de test avec le fournisseur configuré.
//
// Usage (depuis la racine du projet) :
//   node --env-file=backend/.env scripts/send-test-sms.js +224625339916
//
// Le fichier backend/.env doit contenir au minimum :
//   SMS_PROVIDER=orange
//   ORANGE_SMS_CLIENT_ID=...
//   ORANGE_SMS_CLIENT_SECRET=...
//   ORANGE_SMS_SENDER=+2240000
//   (ORANGE_SMS_SENDER_NAME est optionnel, après validation par Orange)

const path = require('node:path');
const {
  createSmsSenderFromEnv,
} = require(path.join(__dirname, '..', 'backend', 'src', 'sms'));

const to = String(process.argv[2] ?? '').trim();

if (!/^\+[1-9][0-9]{6,14}$/.test(to)) {
  console.error(
    'Usage : node --env-file=backend/.env scripts/send-test-sms.js +224625339916',
  );
  process.exit(1);
}

let sender;
try {
  sender = createSmsSenderFromEnv(process.env);
} catch (error) {
  console.error(`Configuration SMS invalide : ${error.message}`);
  process.exit(1);
}

if (!sender || sender.name === 'dev') {
  console.error(
    'Aucun fournisseur réel configuré. Renseignez backend/.env (SMS_PROVIDER=twilio).',
  );
  process.exit(1);
}

sender
  .send({
    to,
    message: 'WinnerLife : test d’envoi SMS réussi. Vous pouvez ignorer ce message.',
  })
  .then((result) => {
    console.log(`SMS envoyé à ${to} via ${sender.name}.`);
    console.log(JSON.stringify(result));
  })
  .catch((error) => {
    console.error(`Échec de l'envoi : ${error.message}`);
    process.exit(1);
  });
