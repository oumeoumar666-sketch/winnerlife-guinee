"""Connecteur ComptwaPay (Mobile Money & carte bancaire, Guinée).

API v1 : https://comptwapay.com/api/v1
- POST /paiements : crée un paiement et renvoie un lien de caisse
  (https://checkout.comptwapay.com/p/pay_…), montant en F CFA (XOF).
- GET /paiements/{id} : statut officiel (en_attente, reussi, expire…).
- GET /api/moyens (public) : opérateurs et taux de change GNF par XOF.

Le joueur guinéen paie en GNF au taux du jour ; le montant est converti en
XOF à la création (arrondi supérieur pour ne jamais créditer plus que le
montant payé) et le retour webhook/statut est vérifié en XOF avant d'être
ramené dans le référentiel GNF de l'intention.

Les retraits (payouts) ComptwaPay ne couvrent pas la Guinée : le connecteur
refuse les décaissements (`payout_not_configured`), qui restent en validation
manuelle côté backend. Aucun secret n'est journalisé ni renvoyé.
"""

from __future__ import annotations

import hashlib
import hmac
import json
import math
import time
from dataclasses import replace
from decimal import ROUND_CEILING, Decimal
from typing import Any, Callable, Mapping
from urllib.parse import quote, urlparse

import httpx

from .base import (
    CollectionRequest,
    FloatSnapshot,
    PayoutRequest,
    ProviderError,
    ProviderNotConfigured,
    ProviderResult,
    ProviderStatus,
    WebhookEvent,
    normalize_status,
    parse_amount,
)

COMPTWAPAY_CURRENCY = "XOF"
COMPTWAPAY_MIN_XOF = 100
COMPTWAPAY_MAX_XOF = 10_000_000
COMPTWAPAY_RATE_TTL_SECONDS = 600.0
COMPTWAPAY_WEBHOOK_TOLERANCE_SECONDS = 300
WEBHOOK_TEST_EVENT = "test"

_SCOPE_KEYS = ("paiement", "vente", "donnees", "data", "objet", "resultat")
_SUCCESS_EVENTS = ("vente.payee", "paiement.paye", "paiement.reussi")
_FAILED_EVENTS = (
    "vente.echouee",
    "vente.echoue",
    "paiement.echoue",
    "paiement.echouee",
)


def _extract_message(payload: Any, fallback: str) -> str:
    if isinstance(payload, Mapping):
        for key in ("message", "erreur", "error", "detail", "description"):
            value = payload.get(key)
            if isinstance(value, str) and value.strip():
                return value.strip()[:240]
            if isinstance(value, Mapping):
                nested = (
                    value.get("message")
                    or value.get("erreur")
                    or value.get("error")
                )
                if isinstance(nested, str) and nested.strip():
                    return nested.strip()[:240]
    return fallback


def _is_https_url(value: Any) -> bool:
    if not isinstance(value, str) or not value.strip():
        return False
    parsed = urlparse(value.strip())
    return parsed.scheme == "https" and bool(parsed.netloc)


def _as_float(value: Any) -> float | None:
    if isinstance(value, bool) or value is None:
        return None
    try:
        number = float(str(value).strip())
    except (TypeError, ValueError):
        return None
    return number if math.isfinite(number) and number > 0 else None


def gnf_to_xof(amount_gnf: int, rate_gnf_per_xof: float) -> int:
    """Convertit des GNF en F CFA en arrondissant au F CFA supérieur.

    L'arrondi supérieur garantit que le montant affiché sur la caisse
    ComptwaPay (en GNF au taux du jour) n'est jamais inférieur au montant
    crédité au portefeuille.
    """
    rate = Decimal(str(rate_gnf_per_xof))
    if rate <= 0:
        raise ValueError("Taux GNF/XOF invalide")
    return int(
        (Decimal(int(amount_gnf)) / rate).to_integral_value(rounding=ROUND_CEILING)
    )


def xof_to_gnf(amount_xof: int, rate_gnf_per_xof: float) -> int:
    """Équivalent GNF d'un montant en F CFA, arrondi supérieur."""
    rate = Decimal(str(rate_gnf_per_xof))
    if rate <= 0:
        raise ValueError("Taux GNF/XOF invalide")
    return int(
        (Decimal(int(amount_xof)) * rate).to_integral_value(rounding=ROUND_CEILING)
    )


def _webhook_scopes(payload: Mapping[str, Any]) -> list[Mapping[str, Any]]:
    """Objets où chercher les champs d'un webhook ComptwaPay.

    Selon le produit (paiement API ou vente), les champs utiles sont à la
    racine, sous `paiement`, sous `vente` ou sous `donnees`.
    """
    scopes: list[Mapping[str, Any]] = [payload]
    for key in _SCOPE_KEYS:
        nested = payload.get(key)
        if isinstance(nested, Mapping) and all(nested is not s for s in scopes):
            scopes.append(nested)
            for inner_key in ("paiement", "vente", "donnees", "data"):
                deeper = nested.get(inner_key)
                if isinstance(deeper, Mapping) and all(deeper is not s for s in scopes):
                    scopes.append(deeper)
    return scopes


def _first_in_scopes(
    scopes: list[Mapping[str, Any]], keys: tuple[str, ...]
) -> Any:
    for scope in scopes:
        for key in keys:
            value = scope.get(key)
            if value not in (None, "") and not isinstance(value, (dict, list)):
                return value
    return None


def _payment_object(payload: Mapping[str, Any]) -> Mapping[str, Any]:
    for key in ("donnees", "paiement", "data", "resultat"):
        nested = payload.get(key)
        if isinstance(nested, Mapping):
            return nested
    return payload


class ComptwaPayProvider:
    name = "comptwapay"
    mode = "live"

    def __init__(
        self,
        config,
        *,
        transport: httpx.AsyncBaseTransport | None = None,
        wall_clock: Callable[[], float] | None = None,
        monotonic_clock: Callable[[], float] | None = None,
    ) -> None:
        self.config = config
        self.transport = transport
        self._wall_clock = wall_clock or time.time
        self._monotonic_clock = monotonic_clock or time.monotonic
        self._rate_cache: tuple[float, float] | None = None

    @property
    def is_configured(self) -> bool:
        return not self.config.comptwapay_missing_config()

    @property
    def missing_config(self) -> list[str]:
        return self.config.comptwapay_missing_config()

    def _ensure_configured(self) -> None:
        missing = self.config.comptwapay_missing_config()
        if missing:
            raise ProviderNotConfigured(
                "ComptwaPay n'est pas configuré : renseignez "
                + ", ".join(missing)
            )

    def _client(self) -> httpx.AsyncClient:
        return httpx.AsyncClient(
            timeout=self.config.comptwapay_timeout_seconds,
            transport=self.transport,
            follow_redirects=False,
        )

    def _auth_headers(self, *, json_body: bool = False) -> dict[str, str]:
        self._ensure_configured()
        headers = {
            "authorization": f"Bearer {self.config.comptwapay_api_key}",
            "accept": "application/json",
        }
        if json_body:
            headers["content-type"] = "application/json"
        return headers

    @staticmethod
    async def _read_json(response: httpx.Response) -> dict[str, Any]:
        try:
            payload = response.json()
        except ValueError:
            return {}
        return payload if isinstance(payload, dict) else {}

    def _raise_for_status(
        self,
        response: httpx.Response,
        payload: dict[str, Any],
        *,
        operation: str,
    ) -> None:
        if 200 <= response.status_code < 300:
            return
        message = _extract_message(
            payload, f"ComptwaPay a répondu HTTP {response.status_code}"
        )
        if response.status_code == 429:
            raise ProviderError(
                "ComptwaPay limite les requêtes (réessayer plus tard)",
                code="provider_rate_limited",
                retryable=True,
                uncertain=False,
            )
        if response.status_code >= 500:
            raise ProviderError(
                f"Erreur ComptwaPay ({operation}) : {message}",
                code="provider_unavailable",
                retryable=True,
                uncertain=False,
            )
        raise ProviderError(
            f"ComptwaPay a refusé l'opération ({operation}) : {message}",
            code="provider_rejected",
            retryable=False,
            uncertain=False,
        )

    # --- Taux de change GNF / XOF -----------------------------------------

    def _parse_rate(self, payload: Mapping[str, Any]) -> float | None:
        candidates: list[Mapping[str, Any]] = [payload]
        for key in ("donnees", "data"):
            nested = payload.get(key)
            if isinstance(nested, Mapping):
                candidates.append(nested)
        for candidate in candidates:
            change = candidate.get("change")
            if not isinstance(change, Mapping):
                continue
            entry: Any = change.get(self.config.comptwapay_country)
            if entry is None:
                for key, value in change.items():
                    if str(key).lower() == self.config.comptwapay_country:
                        entry = value
                        break
            if isinstance(entry, Mapping):
                rate = _as_float(entry.get("taux"))
            else:
                rate = _as_float(entry)
            if rate is not None:
                return rate
        return None

    async def _gnf_per_xof(self) -> float:
        fixed = _as_float(self.config.comptwapay_fixed_rate_gnf_per_xof)
        if fixed is not None:
            return fixed
        now = self._monotonic_clock()
        if self._rate_cache is not None and self._rate_cache[0] > now:
            return self._rate_cache[1]
        url = (self.config.comptwapay_rates_url or "").strip()
        if not url:
            raise ProviderError(
                "Taux de change ComptwaPay indisponible (COMPTWAPAY_RATES_URL vide)",
                code="provider_rate_unavailable",
                retryable=True,
                uncertain=False,
            )
        try:
            async with self._client() as client:
                response = await client.get(
                    url, headers={"accept": "application/json"}
                )
        except httpx.TimeoutException as error:
            raise ProviderError(
                "ComptwaPay ne répond pas (taux de change, délai dépassé)",
                code="provider_timeout",
                retryable=True,
                uncertain=False,
            ) from error
        except httpx.HTTPError as error:
            raise ProviderError(
                "ComptwaPay injoignable (taux de change)",
                code="provider_unreachable",
                retryable=True,
                uncertain=False,
            ) from error
        if response.status_code < 200 or response.status_code >= 300:
            raise ProviderError(
                "ComptwaPay n'a pas fourni le taux de change "
                f"(HTTP {response.status_code})",
                code="provider_rate_unavailable",
                retryable=True,
                uncertain=False,
            )
        payload = await self._read_json(response)
        rate = self._parse_rate(payload)
        if rate is None:
            raise ProviderError(
                "Taux GNF/XOF introuvable dans la réponse ComptwaPay",
                code="provider_rate_unavailable",
                retryable=True,
                uncertain=False,
            )
        self._rate_cache = (now + COMPTWAPAY_RATE_TTL_SECONDS, rate)
        return rate

    # --- Encaissement ------------------------------------------------------

    @staticmethod
    def _description(amount_gnf: int) -> str:
        text = f"Dépôt WinnerLife ({amount_gnf:,} GNF)".replace(",", " ")
        return text[:120]

    async def request_collection(self, req: CollectionRequest) -> ProviderResult:
        self._ensure_configured()
        try:
            amount_gnf = int(req.amount_gnf)
        except (TypeError, ValueError):
            amount_gnf = 0
        if amount_gnf <= 0:
            raise ProviderError(
                "Montant GNF invalide", code="invalid_amount", retryable=False
            )
        rate = await self._gnf_per_xof()
        try:
            amount_xof = gnf_to_xof(amount_gnf, rate)
        except ValueError as error:
            raise ProviderError(
                str(error),
                code="provider_rate_unavailable",
                retryable=True,
                uncertain=False,
            ) from error
        if not (COMPTWAPAY_MIN_XOF <= amount_xof <= COMPTWAPAY_MAX_XOF):
            raise ProviderError(
                "Montant hors limites ComptwaPay : "
                f"{amount_xof} F CFA demandés (autorisé : {COMPTWAPAY_MIN_XOF} à "
                f"{COMPTWAPAY_MAX_XOF:,} F CFA)".replace(",", " "),
                code="amount_out_of_range",
                retryable=False,
                uncertain=False,
            )
        payable_gnf = xof_to_gnf(amount_xof, rate)
        metadata: dict[str, Any] = {
            "reference": req.reference,
            "transactionId": req.transaction_id,
            "userId": req.user_id,
            "amountGNF": amount_gnf,
        }
        operator = (req.metadata or {}).get("operator")
        if operator:
            metadata["operator"] = str(operator)[:40]
        body: dict[str, Any] = {
            "montant": amount_xof,
            "description": self._description(amount_gnf),
            "reference": req.reference,
            "frais": self.config.comptwapay_frais,
            "metadonnees": metadata,
        }
        return_url = (
            req.return_url or self.config.comptwapay_return_url or ""
        ).strip()
        # ComptwaPay n'accepte qu'une adresse HTTPS ; en local (http) on
        # l'omet, le champ étant facultatif.
        if _is_https_url(return_url):
            body["retour"] = return_url
        url = f"{self.config.comptwapay_base_url}/paiements"
        headers = self._auth_headers(json_body=True)
        headers["idempotency-key"] = req.reference
        try:
            async with self._client() as client:
                response = await client.post(url, json=body, headers=headers)
        except httpx.TimeoutException as error:
            raise ProviderError(
                "ComptwaPay ne répond pas (création du paiement, délai dépassé)",
                code="provider_timeout",
                retryable=True,
                uncertain=False,
            ) from error
        except httpx.HTTPError as error:
            raise ProviderError(
                "ComptwaPay injoignable (création du paiement)",
                code="provider_unreachable",
                retryable=True,
                uncertain=False,
            ) from error
        payload = await self._read_json(response)
        self._raise_for_status(
            response, payload, operation="création du paiement"
        )
        obj = _payment_object(payload)
        payment_id = obj.get("id")
        if not isinstance(payment_id, str) or not payment_id.strip():
            raise ProviderError(
                "Réponse ComptwaPay incomplète : identifiant du paiement absent",
                code="provider_invalid_response",
                retryable=False,
                uncertain=False,
            )
        payment_id = payment_id.strip()
        lien = obj.get("lien") or obj.get("payment_url") or obj.get("url")
        if not _is_https_url(lien):
            raise ProviderError(
                "Réponse ComptwaPay incomplète : lien de paiement absent",
                code="provider_invalid_response",
                retryable=False,
                uncertain=False,
            )
        lien = str(lien).strip()
        raw_status = (
            obj.get("statut")
            if obj.get("statut") is not None
            else obj.get("status")
        )
        status = normalize_status(raw_status) if raw_status is not None else "pending"
        provider_metadata = {
            "comptwapay": {
                "paymentId": payment_id,
                "amountXof": amount_xof,
                "payableGNF": payable_gnf,
                "gnfPerXof": rate,
                "fraisPayesPar": self.config.comptwapay_frais,
                "test": obj.get("test") is True,
                "expireLe": obj.get("expire_le"),
                "lien": lien,
            }
        }
        amount_xof_text = f"{amount_xof:,}".replace(",", " ")
        payable_text = f"{payable_gnf:,}".replace(",", " ")
        instructions = [
            "Ouvrez la page de paiement ComptwaPay pour régler par Mobile Money "
            "(MTN MoMo, Soutra Money, Orange Money) ou par carte bancaire.",
            f"Le montant est affiché en F CFA : {amount_xof_text} F CFA "
            f"(soit {payable_text} GNF au taux du jour).",
            "Ne communiquez jamais votre code secret Mobile Money en dehors de "
            "la page de votre opérateur.",
            "Le portefeuille sera crédité automatiquement dès confirmation de "
            "ComptwaPay.",
        ]
        if self.config.comptwapay_frais == "client":
            instructions.insert(
                2,
                "Les frais d'encaissement sont ajoutés au montant réglé par le "
                "joueur (frais à la charge du client).",
            )
        if status == "failed":
            return ProviderResult(
                status="failed",
                provider_ref=payment_id,
                failure_code="provider_rejected",
                failure_message="Paiement refusé par ComptwaPay",
                metadata=provider_metadata,
            )
        if status == "expired":
            return ProviderResult(
                status="failed",
                provider_ref=payment_id,
                failure_code="provider_expired",
                failure_message="Lien de paiement ComptwaPay expiré",
                metadata=provider_metadata,
            )
        return ProviderResult(
            status="succeeded" if status == "succeeded" else "pending",
            provider_ref=payment_id,
            provider_token=None,
            payment_url=lien,
            instructions=instructions,
            metadata=provider_metadata,
        )

    async def request_payout(self, req: PayoutRequest) -> ProviderResult:
        raise ProviderNotConfigured(
            "Les retraits automatiques ComptwaPay ne couvrent pas la Guinée : "
            "le retrait reste en validation manuelle.",
            code="payout_not_configured",
        )

    async def get_status(self, intent: Mapping[str, Any]) -> ProviderStatus:
        self._ensure_configured()
        payment_id = intent.get("provider_ref")
        if not payment_id:
            metadata = intent.get("metadata") or {}
            details = metadata.get("comptwapay") if isinstance(metadata, Mapping) else {}
            if isinstance(details, Mapping):
                payment_id = details.get("paymentId")
        if not payment_id:
            raise ProviderError(
                "Identifiant de paiement ComptwaPay manquant pour le rapprochement",
                code="provider_ref_missing",
                retryable=False,
                uncertain=False,
            )
        url = (
            f"{self.config.comptwapay_base_url}/paiements/"
            f"{quote(str(payment_id), safe='')}"
        )
        try:
            async with self._client() as client:
                response = await client.get(url, headers=self._auth_headers())
        except httpx.TimeoutException as error:
            raise ProviderError(
                "ComptwaPay ne répond pas (consultation de statut, délai dépassé)",
                code="provider_timeout",
                retryable=True,
                uncertain=False,
            ) from error
        except httpx.HTTPError as error:
            raise ProviderError(
                "ComptwaPay injoignable (consultation de statut)",
                code="provider_unreachable",
                retryable=True,
                uncertain=False,
            ) from error
        payload = await self._read_json(response)
        self._raise_for_status(
            response, payload, operation="consultation de statut"
        )
        obj = _payment_object(payload)
        raw_status = (
            obj.get("statut")
            if obj.get("statut") is not None
            else obj.get("status")
        )
        status = normalize_status(raw_status) if raw_status is not None else "unknown"
        provider_ref = obj.get("id") or payment_id
        amount = parse_amount(obj.get("montant"))
        currency_raw = (
            obj.get("devise") or obj.get("currency") or COMPTWAPAY_CURRENCY
        )
        message = (
            obj.get("message")
            or obj.get("motif")
            or obj.get("raison_echec")
            or obj.get("motif_echec")
        )
        # Le montant/la devise restent en XOF (référentiel ComptwaPay) :
        # `align_event_amount` les vérifie puis les ramène en GNF.
        return ProviderStatus(
            status=status,
            provider_ref=str(provider_ref) if provider_ref else None,
            amount_gnf=amount,
            currency=str(currency_raw).strip().upper(),
            raw_status=str(raw_status) if raw_status is not None else None,
            message=str(message)[:240] if isinstance(message, str) and message else None,
            metadata={"payment": dict(obj)},
        )

    async def get_float(self) -> FloatSnapshot | None:
        # Le solde du portefeuille ComptwaPay exige une clé d'envoi
        # (`cpt_envoi_…`, niveau 2) : non disponible avec la clé
        # d'encaissement, donc aucun solde affiché dans Gestion.
        return None

    # --- Webhooks ----------------------------------------------------------

    @staticmethod
    def _headers_lower(headers: Mapping[str, str] | None) -> dict[str, str]:
        return {
            str(key).lower(): str(value)
            for key, value in (headers or {}).items()
        }

    def verify_webhook(self, raw_body: bytes, headers: Mapping[str, str]) -> bool:
        secret = self.config.comptwapay_webhook_secret
        if not secret:
            return False
        lowered = self._headers_lower(headers)
        signature = lowered.get("x-comptwa-signature", "").strip()
        stamp = lowered.get("x-comptwa-horodatage", "").strip()
        if not signature or not stamp:
            return False
        try:
            stamp_value = int(stamp)
        except ValueError:
            return False
        if (
            abs(int(self._wall_clock()) - stamp_value)
            > COMPTWAPAY_WEBHOOK_TOLERANCE_SECONDS
        ):
            return False
        if signature.lower().startswith("sha256="):
            signature = signature[7:].strip()
        if not signature:
            return False
        expected = hmac.new(
            secret.encode("utf-8"),
            stamp.encode("utf-8") + b"." + raw_body,
            hashlib.sha256,
        ).hexdigest()
        return hmac.compare_digest(signature.lower(), expected.lower())

    def _event_key(
        self,
        payload: Mapping[str, Any],
        raw_body: bytes,
        headers_lower: Mapping[str, str],
    ) -> str:
        envoi = headers_lower.get("x-comptwa-envoi", "").strip()
        if envoi:
            return f"envoi:{envoi}"[:200]
        for key in ("id", "evenement_id", "envoi", "livraison_id"):
            value = payload.get(key)
            if isinstance(value, (str, int)) and str(value).strip():
                return f"event:{str(value).strip()}"[:200]
        canonical = raw_body or json.dumps(
            payload, sort_keys=True, ensure_ascii=False, separators=(",", ":")
        ).encode("utf-8")
        return "sha256:" + hashlib.sha256(canonical).hexdigest()[:48]

    def parse_webhook(
        self, payload: Mapping[str, Any], raw_body: bytes = b""
    ) -> WebhookEvent:
        return self.parse_webhook_with_headers(payload, raw_body, {})

    def parse_webhook_with_headers(
        self,
        payload: Mapping[str, Any],
        raw_body: bytes = b"",
        headers: Mapping[str, str] | None = None,
    ) -> WebhookEvent:
        scopes = _webhook_scopes(payload)
        lowered = self._headers_lower(headers)
        evenement = str(
            _first_in_scopes(scopes, ("evenement", "event", "type")) or ""
        ).strip().lower()
        if not evenement:
            evenement = lowered.get("x-comptwa-evenement", "").strip().lower()
        event_key = self._event_key(payload, raw_body, lowered)
        envoi = lowered.get("x-comptwa-envoi", "").strip() or None

        if evenement == WEBHOOK_TEST_EVENT:
            return WebhookEvent(
                reference=None,
                status="unknown",
                raw_status=WEBHOOK_TEST_EVENT,
                event_key=event_key,
                message="Événement de test ComptwaPay (aucun paiement)",
                metadata={"evenement": evenement, "envoi": envoi},
            )

        reference = _first_in_scopes(
            scopes,
            (
                "reference",
                "reference_paiement",
                "reference_commande",
                "order_id",
                "orderId",
                "external_id",
                "externalId",
                "merchant_reference",
            ),
        )
        if reference is None:
            for scope in scopes:
                meta = scope.get("metadonnees")
                if not isinstance(meta, Mapping):
                    meta = scope.get("metadata")
                if isinstance(meta, Mapping):
                    candidate = meta.get("reference")
                    if isinstance(candidate, str) and candidate.strip():
                        reference = candidate.strip()
                        break
        if reference is not None:
            reference = str(reference).strip() or None

        provider_ref = _first_in_scopes(
            scopes, ("paiement_id", "payment_id", "pay_id")
        )
        if provider_ref is None:
            for scope in scopes:
                candidate = scope.get("id")
                if isinstance(candidate, str) and candidate.strip().startswith("pay_"):
                    provider_ref = candidate.strip()
                    break
        if provider_ref is not None:
            provider_ref = str(provider_ref).strip() or None

        raw_amount = _first_in_scopes(scopes, ("montant", "amount", "montant_xof"))
        amount_xof = parse_amount(raw_amount)
        currency_raw = _first_in_scopes(scopes, ("devise", "currency"))
        currency = (
            str(currency_raw).strip().upper()
            if currency_raw
            else COMPTWAPAY_CURRENCY
        )

        raw_status_value = _first_in_scopes(scopes, ("statut", "status"))
        inner_status = (
            normalize_status(raw_status_value)
            if raw_status_value is not None
            else "unknown"
        )
        if evenement in _SUCCESS_EVENTS:
            status = (
                "succeeded"
                if inner_status in ("succeeded", "pending", "processing", "unknown")
                else "unknown"
            )
        elif evenement in _FAILED_EVENTS:
            status = (
                "failed"
                if inner_status in ("failed", "expired", "pending", "processing", "unknown")
                else "unknown"
            )
        elif evenement.startswith("payout.") or evenement.startswith("abonnement."):
            status = "unknown"
        else:
            status = inner_status

        message = _first_in_scopes(
            scopes,
            ("motif", "motif_echec", "raison", "raison_echec", "message", "erreur"),
        )
        if isinstance(message, Mapping):
            message = message.get("message") or message.get("code")
        return WebhookEvent(
            reference=reference,
            status=status,
            provider_ref=provider_ref,
            amount_gnf=amount_xof,
            currency=currency,
            raw_status=(
                str(raw_status_value).strip()
                if raw_status_value is not None
                else (evenement or None)
            ),
            event_key=event_key,
            message=str(message)[:240] if message not in (None, "") else None,
            metadata={"evenement": evenement or None, "envoi": envoi},
        )

    def align_event_amount(
        self, intent: Mapping[str, Any], event: WebhookEvent
    ) -> WebhookEvent:
        """Vérifie le montant XOF reçu puis le ramène dans le cadre GNF.

        Si le montant/la devise ne correspondent pas exactement à ceux
        enregistrés à la création (`metadata.comptwapay.amountXof`), l'événement
        est laissé tel quel : le contrôle générique du service détecte
        l'incohérence et passe l'intention en revue manuelle sans créditer.
        """
        if str(event.currency or "").strip().upper() != COMPTWAPAY_CURRENCY:
            return event
        metadata = intent.get("metadata") or {}
        details = metadata.get("comptwapay") if isinstance(metadata, Mapping) else {}
        if not isinstance(details, Mapping):
            details = {}
        expected_xof = parse_amount(details.get("amountXof"))
        if expected_xof is None or event.amount_gnf != expected_xof:
            return event
        return replace(
            event,
            amount_gnf=int(intent.get("amount_gnf") or 0),
            currency=str(intent.get("currency") or "GNF").upper(),
        )


__all__ = [
    "COMPTWAPAY_CURRENCY",
    "COMPTWAPAY_MAX_XOF",
    "COMPTWAPAY_MIN_XOF",
    "ComptwaPayProvider",
    "gnf_to_xof",
    "xof_to_gnf",
]
