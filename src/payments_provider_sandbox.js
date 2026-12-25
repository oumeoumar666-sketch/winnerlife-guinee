'use strict';

// Passerelle sandbox : simule Orange Money sans mouvement d'argent réel.
//
// Portage JavaScript de `payments/app/providers/sandbox.py`. Elle sert à
// tester tout le parcours (dépôt, retrait, webhook, rapprochement) avant
// l'ouverture des accès API officiels. Le lien de paiement pointe vers une
// page de validation locale signée (servie par le backend).
//
// Le mode sandbox crédite de vrais GNF dans le portefeuille : il n'est actif
// que si PAYMENTS_ALLOW_SANDBOX=1 est défini explicitement.

const crypto = require('node:crypto');

const {
  ProviderError,
  extractWebhookFields,
  signaturesMatch,
  hmacSha256Hex,
} = require('./payments_provider_base');

const COLLECTION_INSTRUCTIONS = [
  "Paiement en mode test (sandbox) : aucun argent réel n'est débité.",
  'Ouvrez la page de paiement sécurisée et validez ou refusez le paiement simulé.',
  'Le portefeuille sera crédité automatiquement dès la validation.',
];

class SandboxProvider {
  constructor(config) {
    this.name = 'sandbox';
    this.mode = 'sandbox';
    this.webhookMode = 'signature';
    this.signatureHeader = 'X-Sandbox-Signature';
    this.config = config;
    this.publicUrl = String(config.publicUrl || '').replace(/\/+$/, '');
    this.webhookSecret = config.sandboxWebhookSecret;
  }

  get isConfigured() {
    return Boolean(this.config.allowSandbox);
  }

  get missingConfig() {
    return this.config.allowSandbox ? [] : ['PAYMENTS_ALLOW_SANDBOX'];
  }

  get payoutConfigured() {
    return Boolean(this.config.allowSandbox);
  }

  checkoutToken(reference) {
    return crypto
      .createHmac('sha256', String(this.webhookSecret))
      .update(`sandbox-checkout:${reference}`)
      .digest('hex')
      .slice(0, 40);
  }

  verifyCheckoutToken(reference, token) {
    return signaturesMatch(String(token || ''), this.checkoutToken(reference));
  }

  checkoutUrl(reference) {
    const token = this.checkoutToken(reference);
    return `${this.publicUrl}/sandbox/checkout/${encodeURIComponent(reference)}?token=${token}`;
  }

  async requestCollection(req) {
    return {
      status: 'pending',
      providerRef: `sandbox-${req.reference}`,
      providerToken: null,
      paymentUrl: this.checkoutUrl(req.reference),
      instructions: [...COLLECTION_INSTRUCTIONS],
      metadata: { sandbox: true },
    };
  }

  async requestPayout(req) {
    const outcome = this.config.sandboxPayoutOutcome;
    const providerRef = `sandbox-payout-${req.reference}`;
    if (outcome === 'success') {
      return {
        status: 'succeeded',
        providerRef,
        providerToken: null,
        paymentUrl: null,
        instructions: ['Retrait sandbox accepté immédiatement.'],
        metadata: { sandbox: true },
      };
    }
    if (outcome === 'failed') {
      return {
        status: 'failed',
        providerRef,
        providerToken: null,
        paymentUrl: null,
        instructions: [],
        failureCode: 'sandbox_failed',
        failureMessage: 'Retrait sandbox refusé (simulation).',
        metadata: { sandbox: true },
      };
    }
    return {
      status: 'processing',
      providerRef,
      providerToken: null,
      paymentUrl: null,
      instructions: [
        'Retrait sandbox en attente : validez-le depuis Gestion WinnerLife (Paiements → Agrégateur).',
      ],
      metadata: { sandbox: true },
    };
  }

  async getStatus(intent) {
    // Pas de statut externe en sandbox : seules les simulations et les
    // webhooks changent l'état. On renvoie donc l'état courant.
    const amount = Number(intent.amount_gnf || 0);
    return {
      status: String(intent.status || 'pending'),
      providerRef: intent.provider_ref ?? null,
      amountGnf: amount > 0 ? amount : null,
      currency: intent.currency || 'GNF',
      rawStatus: 'sandbox',
      message: 'Statut sandbox local',
      metadata: {},
    };
  }

  verifyWebhook(rawBody, headers) {
    const lowered = {};
    for (const [key, value] of Object.entries(headers || {})) {
      lowered[String(key).toLowerCase()] = value;
    }
    let provided = String(lowered['x-sandbox-signature'] || '').trim();
    if (provided.toLowerCase().startsWith('sha256=')) provided = provided.slice(7);
    if (!provided) return false;
    const expected = hmacSha256Hex(this.webhookSecret, rawBody);
    return signaturesMatch(provided, expected);
  }

  parseWebhook(payload, rawBody = Buffer.alloc(0)) {
    const fields = extractWebhookFields(payload, rawBody);
    if (!fields.reference) {
      throw new ProviderError('Webhook sandbox sans référence de commande', {
        code: 'invalid_webhook',
        retryable: false,
      });
    }
    return {
      reference: fields.reference,
      status: fields.status,
      providerRef: fields.provider_ref,
      amountGnf: fields.amount_gnf,
      currency: fields.currency,
      rawStatus: fields.raw_status,
      eventKey: String(fields.event_key || ''),
      message: fields.message,
      metadata: fields.metadata || {},
    };
  }

  async getFloat() {
    return {
      availableGnf: Number(this.config.sandboxFloatGnf) || 0,
      currency: 'GNF',
      source: 'sandbox',
    };
  }
}

module.exports = { SandboxProvider, COLLECTION_INSTRUCTIONS };
