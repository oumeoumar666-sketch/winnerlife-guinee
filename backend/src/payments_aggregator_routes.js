'use strict';

// Routes HTTP publiques de l'agrégateur de paiements interne :
//   - POST/PUT /webhooks/:provider (et /api/webhooks/:provider) : webhooks
//     opérateurs (MTN utilise PUT), corps brut (Buffer) pour vérifier la
//     signature HMAC ;
//   - GET  /payment/return, /payment/cancel : pages de retour navigateur
//     (aucun crédit n'y est jamais appliqué) ;
//   - GET/POST /sandbox/checkout/:reference : page de paiement simulée,
//     uniquement en mode sandbox (PAYMENTS_ALLOW_SANDBOX=1).
//
// Portage JavaScript des routes de `payments/app/main.py`.

const express = require('express');

const { ApiError } = require('./errors');

const SANDBOX_STATUS_LABELS = {
  succeeded: 'Paiement simulé validé',
  failed: 'Paiement simulé refusé',
  expired: 'Demande expirée',
  manual_review: 'Vérification manuelle requise',
};

function escapeHtml(value) {
  return String(value ?? '').replace(/[&<>"']/g, (char) => {
    switch (char) {
      case '&':
        return '&amp;';
      case '<':
        return '&lt;';
      case '>':
        return '&gt;';
      case '"':
        return '&quot;';
      default:
        return '&#39;';
    }
  });
}

function formatGnf(amount) {
  return String(Math.trunc(Number(amount) || 0)).replace(
    /\B(?=(\d{3})+(?!\d))/g,
    ' ',
  );
}

function renderPage(title, body) {
  return `<!doctype html>
<html lang="fr">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${escapeHtml(title)}</title>
<style>
  :root { color-scheme: light; }
  body { margin: 0; min-height: 100vh; display: flex; align-items: center;
         justify-content: center; background: #fff7ed; color: #1f2937;
         font-family: system-ui, -apple-system, "Segoe UI", sans-serif; }
  main { width: min(440px, 92vw); background: #ffffff; border-radius: 18px;
          padding: 28px; box-shadow: 0 18px 45px rgba(124, 45, 18, .18);
          border-top: 6px solid #f97316; }
  h1 { margin: 0 0 8px; font-size: 21px; }
  .hint { color: #6b7280; font-size: 13px; margin: 0 0 18px; }
  dl { display: grid; grid-template-columns: auto 1fr; gap: 8px 14px;
        margin: 0 0 20px; font-size: 14px; }
  dt { color: #6b7280; }
  dd { margin: 0; font-weight: 600; word-break: break-word; }
  .amount { font-size: 26px; font-weight: 800; color: #c2410c; }
  button { width: 100%; padding: 13px 16px; border: 0; border-radius: 12px;
            font-size: 15px; font-weight: 700; cursor: pointer; }
  .ok { background: #16a34a; color: white; margin-bottom: 10px; }
  .ko { background: #fee2e2; color: #991b1b; }
  .note { margin-top: 18px; padding: 12px; border-radius: 12px;
           background: #eff6ff; color: #1e3a8a; font-size: 12px; }
  .badge { display: inline-block; padding: 4px 10px; border-radius: 999px;
            background: #ffedd5; color: #9a3412; font-size: 12px;
            font-weight: 700; margin-bottom: 14px; }
</style>
</head>
<body><main>${body}</main></body></html>`;
}

function sendHtml(res, statusCode, title, body) {
  res.status(statusCode).type('html').send(renderPage(title, body));
}

function sandboxDisabledPage(res) {
  sendHtml(
    res,
    404,
    'Page indisponible',
    "<h1>Page indisponible</h1><p class='hint'>Le mode sandbox n’est pas actif sur ce service.</p>",
  );
}

function sandboxReceiptPage(intent) {
  const status = String(intent.status || '');
  const label = SANDBOX_STATUS_LABELS[status] || `Statut : ${status}`;
  const product = intent.kind === 'deposit' ? 'Dépôt' : 'Retrait';
  const amount = Math.trunc(Number(intent.amount_gnf || 0));
  const ok = status === 'succeeded';
  const message =
    ok && intent.kind === 'deposit'
      ? 'Le portefeuille WinnerLife a été mis à jour.'
      : ok
        ? 'Le retrait a été confirmé côté backend.'
        : (status === 'failed' || status === 'expired') &&
            intent.kind === 'withdrawal'
          ? 'La transaction a été annulée / remboursée.'
          : 'Aucun crédit n’a été ajouté au portefeuille.';
  const body = `
        <span class="badge">Mode sandbox — aucun argent réel</span>
        <h1>${escapeHtml(label)}</h1>
        <p class="hint">${escapeHtml(product)} · référence ${escapeHtml(intent.reference || '')}</p>
        <p class="amount">${formatGnf(amount)} GNF</p>
        <p>${escapeHtml(message)}</p>
        <p class="note">Vous pouvez retourner dans l'application WinnerLife
        et actualiser votre portefeuille.</p>
        `;
  return { title: label, body };
}

function sandboxCheckoutPage(intent, token) {
  const status = String(intent.status || '');
  if (!['initiated', 'pending', 'processing'].includes(status)) {
    return sandboxReceiptPage(intent);
  }
  const reference = String(intent.reference || '');
  const amount = Math.trunc(Number(intent.amount_gnf || 0));
  const phone = String(intent.phone_number || '');
  const safeToken = escapeHtml(token);
  const body = `
        <span class="badge">Mode sandbox — aucun argent réel</span>
        <h1>Paiement de démonstration</h1>
        <p class="hint">Simulez la validation ou le refus de ce paiement
        Orange Money.</p>
        <p class="amount">${formatGnf(amount)} GNF</p>
        <dl>
          <dt>Référence</dt><dd>${escapeHtml(reference)}</dd>
          <dt>Numéro</dt><dd>${escapeHtml(phone)}</dd>
          <dt>Type</dt><dd>${intent.kind === 'deposit' ? 'Dépôt' : 'Retrait'}</dd>
        </dl>
        <form method="post" action="/sandbox/checkout/${encodeURIComponent(reference)}">
          <input type="hidden" name="token" value="${safeToken}">
          <button class="ok" name="outcome" value="success" type="submit">
            Valider le paiement (simulation)
          </button>
          <button class="ko" name="outcome" value="failed" type="submit">
            Refuser le paiement (simulation)
          </button>
        </form>
        <p class="note">Cette page n'existe qu'en mode sandbox. En production,
        le joueur valide son paiement uniquement dans l'interface Orange Money.</p>
        `;
  return { title: 'Paiement sandbox', body };
}

function createWebhooksRouter(aggregator) {
  const router = express.Router();
  const handleWebhook = async (req, res) => {
    let raw;
    if (Buffer.isBuffer(req.body)) raw = req.body;
    else if (typeof req.body === 'string') raw = Buffer.from(req.body, 'utf8');
    else raw = Buffer.alloc(0);
    try {
      const result = await aggregator.handleWebhook(
        req.params.provider,
        raw,
        req.headers,
      );
      res.status(200).json(result);
    } catch (error) {
      if (error instanceof ApiError) {
        return res.status(error.httpStatus).json({
          success: false,
          error: error.message,
          code: error.code,
        });
      }
      console.error('[payments] webhook inattendu :', error?.message ?? error);
      return res.status(500).json({
        success: false,
        error: 'Erreur interne du webhook',
        code: 'webhook_error',
      });
    }
  };
  // MTN MoMo envoie ses callbacks en PUT ; Orange et le sandbox en POST.
  router.post('/:provider', handleWebhook);
  router.put('/:provider', handleWebhook);
  return router;
}

function createPagesRouter(aggregator) {
  const router = express.Router();
  const urlencoded = express.urlencoded({ extended: false, limit: '16kb' });

  router.get('/payment/return', (req, res) => {
    sendHtml(
      res,
      200,
      'Paiement en cours de vérification',
      "<h1>Merci</h1><p class='hint'>Votre paiement est en cours de " +
        'vérification automatique.</p><p>Vous pouvez retourner dans ' +
        "l'application WinnerLife : votre solde sera mis à jour dès " +
        'confirmation de l’opérateur.</p>',
    );
  });

  router.get('/payment/cancel', (req, res) => {
    sendHtml(
      res,
      200,
      'Paiement annulé',
      "<h1>Paiement annulé</h1><p class='hint'>Aucun débit ne sera " +
        'effectué.</p><p>Vous pouvez retourner dans l’application ' +
        'WinnerLife pour reprendre.</p>',
    );
  });

  router.get('/sandbox/checkout/:reference', async (req, res, next) => {
    try {
      if (aggregator.config.provider !== 'sandbox') {
        return sandboxDisabledPage(res);
      }
      const reference = String(req.params.reference || '');
      const token = String(req.query?.token ?? '');
      if (!aggregator.verifySandboxCheckout(reference, token)) {
        return sendHtml(
          res,
          403,
          'Lien invalide',
          "<h1>Lien de paiement invalide</h1><p class='hint'>Le jeton " +
            'de cette page sandbox est incorrect.</p>',
        );
      }
      const intent = await aggregator.findIntentByReference(reference);
      if (!intent) {
        return sendHtml(
          res,
          404,
          'Paiement introuvable',
          "<h1>Paiement introuvable</h1><p class='hint'>Cette référence " +
            "n'existe pas.</p>",
        );
      }
      const view = sandboxCheckoutPage(intent, token);
      return sendHtml(res, 200, view.title, view.body);
    } catch (error) {
      return next(error);
    }
  });

  router.post(
    '/sandbox/checkout/:reference',
    urlencoded,
    async (req, res, next) => {
      try {
        if (aggregator.config.provider !== 'sandbox') {
          return sandboxDisabledPage(res);
        }
        const reference = String(req.params.reference || '');
        const token = String(req.body?.token ?? '');
        const outcome = String(req.body?.outcome ?? '');
        if (!aggregator.verifySandboxCheckout(reference, token)) {
          return sendHtml(
            res,
            403,
            'Lien invalide',
            "<h1>Lien de paiement invalide</h1><p class='hint'>Le jeton " +
              'de cette page sandbox est incorrect.</p>',
          );
        }
        let result;
        try {
          result = await aggregator.simulateReference(reference, outcome);
        } catch (error) {
          if (error instanceof ApiError) {
            return sendHtml(
              res,
              error.httpStatus,
              'Simulation impossible',
              "<h1>Simulation impossible</h1><p class='hint'>" +
                `${escapeHtml(error.message)}</p>`,
            );
          }
          throw error;
        }
        const receipt = sandboxReceiptPage(result.intent);
        return sendHtml(res, 200, receipt.title, receipt.body);
      } catch (error) {
        return next(error);
      }
    },
  );

  // Corps urlencoded illisible sur la page sandbox : réponse HTML 400.
  // eslint-disable-next-line no-unused-vars
  router.use((error, req, res, next) => {
    if (error?.type === 'entity.parse.failed' || error?.status === 400) {
      return sendHtml(
        res,
        400,
        'Requête invalide',
        "<h1>Requête invalide</h1><p class='hint'>Le formulaire envoyé est illisible.</p>",
      );
    }
    return next(error);
  });

  return router;
}

function createPaymentsAggregatorRoutes(aggregator) {
  if (!aggregator) {
    throw new Error('agrégateur de paiements requis');
  }
  return {
    webhooks: createWebhooksRouter(aggregator),
    pages: createPagesRouter(aggregator),
  };
}

module.exports = {
  createPaymentsAggregatorRoutes,
  createWebhooksRouter,
  createPagesRouter,
  renderPage,
  escapeHtml,
};
