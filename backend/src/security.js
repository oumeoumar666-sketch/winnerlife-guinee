'use strict';

// Durcissement HTTP commun à toutes les réponses de l'API et du build web.
//
// Les en-têtes sont posés avant le routage pour couvrir aussi les erreurs
// (401, 404, 429, 500) et les fichiers statiques. La CSP autorise le bootstrap
// Flutter, CanvasKit (gstatic) et Firebase Auth, tout en bloquant les plugins,
// les cadres non HTTPS et le détournement de <base>.

const crypto = require('node:crypto');

const CONTENT_SECURITY_POLICY = [
  "default-src 'self'",
  "base-uri 'self'",
  "object-src 'none'",
  "frame-ancestors 'none'",
  "form-action 'self'",
  "script-src 'self' 'unsafe-inline' 'unsafe-eval' 'wasm-unsafe-eval' https://www.gstatic.com https://www.google.com https://apis.google.com https://*.googleapis.com https://*.firebaseio.com",
  "style-src 'self' 'unsafe-inline' https://fonts.googleapis.com",
  "font-src 'self' data: https://fonts.gstatic.com",
  "img-src 'self' data: blob: https:",
  "connect-src 'self' https: wss: http: ws:",
  "frame-src 'self' https:",
  "worker-src 'self' blob:",
  "media-src 'self' blob: https:",
].join('; ');

/**
 * Compare deux secrets en temps constant, sans révéler leur longueur : les
 * deux valeurs sont d'abord réduites par SHA-256 avant `timingSafeEqual`.
 */
function safeSecretEquals(provided, expected) {
  if (typeof provided !== 'string' || typeof expected !== 'string') return false;
  if (!provided || !expected) return false;
  const left = crypto.createHash('sha256').update(provided, 'utf8').digest();
  const right = crypto.createHash('sha256').update(expected, 'utf8').digest();
  return crypto.timingSafeEqual(left, right);
}

function createSecurityHeaders({ production = process.env.NODE_ENV === 'production' } = {}) {
  return function securityHeaders(req, res, next) {
    res.setHeader('X-Content-Type-Options', 'nosniff');
    res.setHeader('X-Frame-Options', 'DENY');
    res.setHeader('Referrer-Policy', 'strict-origin-when-cross-origin');
    res.setHeader(
      'Permissions-Policy',
      'camera=(), microphone=(), geolocation=(), payment=(), usb=()',
    );
    res.setHeader('Cross-Origin-Opener-Policy', 'same-origin-allow-popups');
    res.setHeader('X-Permitted-Cross-Domain-Policies', 'none');
    res.setHeader('Content-Security-Policy', CONTENT_SECURITY_POLICY);
    // HSTS n'est honoré par les navigateurs qu'en HTTPS ; on ne l'envoie
    // qu'en production ou derrière une connexion déjà sécurisée.
    if (production || req.secure) {
      res.setHeader(
        'Strict-Transport-Security',
        'max-age=31536000; includeSubDomains',
      );
    }
    next();
  };
}

module.exports = {
  CONTENT_SECURITY_POLICY,
  createSecurityHeaders,
  safeSecretEquals,
};
