"""Configuration du service d'agrégation de paiements.

Toutes les valeurs viennent de l'environnement (Render) ou d'un fichier `.env`
en développement. Aucun secret n'est jamais renvoyé au navigateur ni au
backend Node : seuls le status, le mode et les noms de variables manquantes
sont exposés à l'administration.
"""

from __future__ import annotations

import os
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

PROVIDERS = ("sandbox", "orange_money", "comptwapay")
PAYOUT_OUTCOMES = ("pending", "success", "failed")
DEFAULT_DB_PATH = Path(__file__).resolve().parent.parent / "data" / "payments.sqlite3"
DEFAULT_COMPTWAPAY_BASE_URL = "https://comptwapay.com/api/v1"
DEFAULT_COMPTWAPAY_RATES_URL = "https://comptwapay.com/api/moyens"


class ConfigError(ValueError):
    def __init__(self, message: str, *, code: str = "invalid_config") -> None:
        super().__init__(message)
        self.message = message
        self.code = code


def _env(name: str, default: str = "") -> str:
    value = os.getenv(name)
    if value is None:
        return default
    return str(value).strip()


def _int_env(name: str, default: int, *, minimum: int = 1) -> int:
    raw = _env(name)
    if not raw:
        return default
    try:
        value = int(raw)
    except ValueError:
        return default
    return value if value >= minimum else default


def _float_env(name: str, default: float, *, minimum: float = 0.1) -> float:
    raw = _env(name)
    if not raw:
        return default
    try:
        value = float(raw)
    except ValueError:
        return default
    return value if value >= minimum else default


def _positive_float_env(name: str, default: float = 0.0) -> float:
    """Flottant strictement positif, ou `default` si vide/invalide/nul."""
    raw = _env(name)
    if not raw:
        return default
    try:
        value = float(raw)
    except ValueError:
        return default
    return value if value > 0 else default


def _bool_env(name: str, default: bool = False) -> bool:
    raw = _env(name).lower()
    if not raw:
        return default
    return raw in ("1", "true", "yes", "oui", "on")


@dataclass
class PaymentConfig:
    # --- Général -----------------------------------------------------------
    provider: str = "sandbox"
    service_token: str = ""
    backend_token: str = ""
    backend_url: str = "http://127.0.0.1:3000"
    public_url: str = ""
    db_path: str = str(DEFAULT_DB_PATH)
    disable_scheduler: bool = False
    reconcile_interval_seconds: int = 30
    reconcile_min_age_seconds: int = 20
    callback_retry_base_seconds: int = 5
    callback_max_attempts: int = 12
    collection_ttl_seconds: int = 1800
    payout_review_after_seconds: int = 900
    min_amount_gnf: int = 1
    max_amount_gnf: int = 100_000_000
    allowed_currencies: tuple[str, ...] = ("GNF",)

    # --- Sandbox -----------------------------------------------------------
    # Le mode sandbox crédite le portefeuille sans argent réel : il doit rester
    # désactivé par défaut (jamais de « robinet à faux GNF » sur la base de
    # production). Pour un test de bout en bout uniquement :
    # PAYMENTS_ALLOW_SANDBOX=1, puis revenir à orange_money.
    allow_sandbox: bool = False
    sandbox_webhook_secret: str = "sandbox-webhook-secret"
    sandbox_payout_outcome: str = "pending"
    sandbox_float_gnf: int = 10_000_000

    # --- Orange Money (API officielle) ------------------------------------
    orange_client_id: str = ""
    orange_client_secret: str = ""
    orange_merchant_key: str = ""
    orange_webhook_secret: str = ""
    orange_signature_header: str = "X-Orange-Signature"
    orange_country: str = "gn"
    orange_currency: str = "GNF"
    orange_timeout_seconds: float = 15.0
    orange_token_url: str = "https://api.orange.com/oauth/v3/token"
    orange_collection_url: str = ""
    orange_status_url: str = ""
    orange_status_method: str = "POST"
    orange_payout_url: str = ""
    orange_balance_url: str = ""
    orange_return_url: str = ""
    orange_cancel_url: str = ""
    orange_notif_url: str = ""

    # --- ComptwaPay (Mobile Money & carte, Guinée) --------------------------
    # Dépôts par lien de caisse ComptwaPay (MTN MoMo, Soutra Money, Orange
    # Money, carte). ComptwaPay n'effectue pas encore de retraits vers la
    # Guinée : les retraits restent en validation manuelle. Les montants sont
    # exprimés en F CFA (XOF) côté ComptwaPay et payés en GNF par le joueur au
    # taux du jour ; la conversion GNF → XOF est faite à la création du dépôt.
    comptwapay_api_key: str = ""
    comptwapay_webhook_secret: str = ""
    comptwapay_base_url: str = DEFAULT_COMPTWAPAY_BASE_URL
    comptwapay_rates_url: str = DEFAULT_COMPTWAPAY_RATES_URL
    comptwapay_country: str = "gn"
    comptwapay_timeout_seconds: float = 15.0
    # Frais d'encaissement ComptwaPay : "marchand" (déduits du marchand,
    # défaut ComptwaPay) ou "client" (ajoutés au total payé par le joueur).
    comptwapay_frais: str = "marchand"
    comptwapay_return_url: str = ""
    comptwapay_notif_url: str = ""
    # Taux fixe optionnel (GNF pour 1 XOF). 0 = taux du jour lu sur
    # /api/moyens (recommandé). Utile en cas d'urgence ou pour un test.
    comptwapay_fixed_rate_gnf_per_xof: float = 0.0
    # Une clé de test `cpt_test_…` produit de faux paiements « réussis » sans
    # argent réel : elle est refusée tant que COMPTWAPAY_ALLOW_TEST=1 n'est pas
    # défini explicitement (jamais durablement sur la base de production).
    allow_comptwapay_test: bool = False

    # --- Divers ------------------------------------------------------------
    extra: dict[str, Any] = field(default_factory=dict)

    def __post_init__(self) -> None:
        self.provider = (self.provider or "sandbox").strip().lower()
        self.service_token = (self.service_token or "").strip()
        self.backend_token = (self.backend_token or self.service_token or "").strip()
        self.backend_url = (self.backend_url or "http://127.0.0.1:3000").strip().rstrip("/")
        if self.backend_url.lower().endswith("/api"):
            self.backend_url = self.backend_url[:-4].rstrip("/")
        self.public_url = (self.public_url or "").strip().rstrip("/")
        if not self.public_url:
            self.public_url = "http://127.0.0.1:8000"
        self.orange_country = (self.orange_country or "gn").strip().lower()
        self.orange_currency = (self.orange_currency or "GNF").strip().upper()
        self.sandbox_payout_outcome = (
            self.sandbox_payout_outcome or "pending"
        ).strip().lower()
        base = "https://api.orange.com/orange-money-webpay/" + self.orange_country + "/v1"
        if not self.orange_collection_url:
            self.orange_collection_url = base + "/webpayment"
        if not self.orange_status_url:
            self.orange_status_url = base + "/transactionstatus"
        if not self.orange_notif_url:
            # Doit correspondre à la route POST /webhooks/{provider} avec le nom
            # exact du fournisseur (`orange_money`). L'alias historique
            # `/webhooks/orange` reste accepté côté webhook.
            self.orange_notif_url = f"{self.public_url}/webhooks/orange_money"
        if not self.orange_return_url:
            self.orange_return_url = f"{self.public_url}/payment/return"
        if not self.orange_cancel_url:
            self.orange_cancel_url = f"{self.public_url}/payment/cancel"
        self.comptwapay_api_key = (self.comptwapay_api_key or "").strip()
        self.comptwapay_webhook_secret = (
            self.comptwapay_webhook_secret or ""
        ).strip()
        self.comptwapay_base_url = (
            self.comptwapay_base_url or DEFAULT_COMPTWAPAY_BASE_URL
        ).strip().rstrip("/")
        self.comptwapay_rates_url = (
            self.comptwapay_rates_url or DEFAULT_COMPTWAPAY_RATES_URL
        ).strip()
        self.comptwapay_country = (self.comptwapay_country or "gn").strip().lower()
        self.comptwapay_frais = (self.comptwapay_frais or "marchand").strip().lower()
        if not self.comptwapay_timeout_seconds or self.comptwapay_timeout_seconds <= 0:
            self.comptwapay_timeout_seconds = 15.0
        if not self.comptwapay_return_url:
            self.comptwapay_return_url = f"{self.public_url}/payment/return"
        if not self.comptwapay_notif_url:
            # À déclarer dans le tableau de bord ComptwaPay (onglet
            # Développeurs → Webhooks) : URL publique HTTPS de ce service.
            self.comptwapay_notif_url = f"{self.public_url}/webhooks/comptwapay"

    @classmethod
    def from_env(cls) -> "PaymentConfig":
        return cls(
            provider=_env("PAYMENTS_PROVIDER", "sandbox"),
            service_token=_env("PAYMENTS_SERVICE_TOKEN"),
            backend_token=_env("PAYMENTS_BACKEND_TOKEN"),
            backend_url=_env("BACKEND_URL", "http://127.0.0.1:3000"),
            public_url=_env("PAYMENTS_PUBLIC_URL"),
            db_path=_env("PAYMENTS_DB_PATH", str(DEFAULT_DB_PATH)),
            disable_scheduler=_bool_env("PAYMENTS_DISABLE_SCHEDULER", False),
            reconcile_interval_seconds=_int_env(
                "PAYMENTS_RECONCILE_INTERVAL_SECONDS", 30, minimum=5
            ),
            reconcile_min_age_seconds=_int_env(
                "PAYMENTS_RECONCILE_MIN_AGE_SECONDS", 20, minimum=0
            ),
            callback_retry_base_seconds=_int_env(
                "PAYMENTS_CALLBACK_RETRY_BASE_SECONDS", 5, minimum=1
            ),
            callback_max_attempts=_int_env(
                "PAYMENTS_CALLBACK_MAX_ATTEMPTS", 12, minimum=1
            ),
            collection_ttl_seconds=_int_env(
                "PAYMENTS_COLLECTION_TTL_SECONDS", 1800, minimum=60
            ),
            payout_review_after_seconds=_int_env(
                "PAYMENTS_PAYOUT_REVIEW_AFTER_SECONDS", 900, minimum=60
            ),
            min_amount_gnf=_int_env("PAYMENTS_MIN_AMOUNT_GNF", 1, minimum=1),
            max_amount_gnf=_int_env(
                "PAYMENTS_MAX_AMOUNT_GNF", 100_000_000, minimum=1
            ),
            allow_sandbox=_bool_env("PAYMENTS_ALLOW_SANDBOX", False),
            sandbox_webhook_secret=_env(
                "SANDBOX_WEBHOOK_SECRET", "sandbox-webhook-secret"
            ),
            sandbox_payout_outcome=_env("SANDBOX_PAYOUT_OUTCOME", "pending"),
            sandbox_float_gnf=_int_env(
                "SANDBOX_FLOAT_GNF", 10_000_000, minimum=0
            ),
            orange_client_id=_env("ORANGE_CLIENT_ID"),
            orange_client_secret=_env("ORANGE_CLIENT_SECRET"),
            orange_merchant_key=_env("ORANGE_MERCHANT_KEY"),
            orange_webhook_secret=_env("ORANGE_WEBHOOK_SECRET"),
            orange_signature_header=_env(
                "ORANGE_SIGNATURE_HEADER", "X-Orange-Signature"
            ),
            orange_country=_env("ORANGE_COUNTRY", "gn"),
            orange_currency=_env("ORANGE_CURRENCY", "GNF"),
            orange_timeout_seconds=_float_env(
                "ORANGE_TIMEOUT_SECONDS", 15.0, minimum=1.0
            ),
            orange_token_url=_env(
                "ORANGE_TOKEN_URL", "https://api.orange.com/oauth/v3/token"
            ),
            orange_collection_url=_env("ORANGE_COLLECTION_URL"),
            orange_status_url=_env("ORANGE_STATUS_URL"),
            orange_status_method=_env("ORANGE_STATUS_METHOD", "POST").upper(),
            orange_payout_url=_env("ORANGE_PAYOUT_URL"),
            orange_balance_url=_env("ORANGE_BALANCE_URL"),
            orange_return_url=_env("ORANGE_RETURN_URL"),
            orange_cancel_url=_env("ORANGE_CANCEL_URL"),
            orange_notif_url=_env("ORANGE_NOTIF_URL"),
            comptwapay_api_key=_env("COMPTWAPAY_API_KEY"),
            comptwapay_webhook_secret=_env("COMPTWAPAY_WEBHOOK_SECRET"),
            comptwapay_base_url=_env(
                "COMPTWAPAY_BASE_URL", DEFAULT_COMPTWAPAY_BASE_URL
            ),
            comptwapay_rates_url=_env(
                "COMPTWAPAY_RATES_URL", DEFAULT_COMPTWAPAY_RATES_URL
            ),
            comptwapay_country=_env("COMPTWAPAY_COUNTRY", "gn"),
            comptwapay_frais=_env("COMPTWAPAY_FRAIS", "marchand"),
            comptwapay_timeout_seconds=_float_env(
                "COMPTWAPAY_TIMEOUT_SECONDS", 15.0, minimum=1.0
            ),
            comptwapay_return_url=_env("COMPTWAPAY_RETURN_URL"),
            comptwapay_notif_url=_env("COMPTWAPAY_NOTIF_URL"),
            comptwapay_fixed_rate_gnf_per_xof=_positive_float_env(
                "COMPTWAPAY_FIXED_RATE_GNF_PER_XOF", 0.0
            ),
            allow_comptwapay_test=_bool_env("COMPTWAPAY_ALLOW_TEST", False),
        )

    # --- Validation --------------------------------------------------------

    def validation_errors(self) -> list[str]:
        """Liste les problèmes bloquants (sans jamais exposer de secret)."""
        errors: list[str] = []
        if self.provider not in PROVIDERS:
            errors.append(
                f"PAYMENTS_PROVIDER invalide ({self.provider}) : utiliser "
                + " ou ".join(PROVIDERS)
            )
        if not self.service_token:
            errors.append("PAYMENTS_SERVICE_TOKEN manquant")
        if self.sandbox_payout_outcome not in PAYOUT_OUTCOMES:
            errors.append(
                "SANDBOX_PAYOUT_OUTCOME invalide : pending, success ou failed"
            )
        if self.provider == "orange_money":
            errors.extend(self.orange_missing_config())
        if self.provider == "comptwapay":
            errors.extend(self.comptwapay_missing_config())
            if self.comptwapay_frais not in ("marchand", "client"):
                errors.append("COMPTWAPAY_FRAIS invalide : marchand ou client")
        return errors

    def orange_missing_config(self) -> list[str]:
        missing: list[str] = []
        if not self.orange_client_id:
            missing.append("ORANGE_CLIENT_ID")
        if not self.orange_client_secret:
            missing.append("ORANGE_CLIENT_SECRET")
        if not self.orange_merchant_key:
            missing.append("ORANGE_MERCHANT_KEY")
        if not self.orange_webhook_secret:
            missing.append("ORANGE_WEBHOOK_SECRET")
        if not self.orange_collection_url:
            missing.append("ORANGE_COLLECTION_URL")
        if not self.orange_notif_url:
            missing.append("ORANGE_NOTIF_URL")
        return missing

    @property
    def is_test_key(self) -> bool:
        """Vrai si la clé ComptwaPay est une clé de test (jamais exposée)."""
        return self.comptwapay_api_key.startswith("cpt_test_")

    def comptwapay_missing_config(self) -> list[str]:
        missing: list[str] = []
        if not self.comptwapay_api_key:
            missing.append("COMPTWAPAY_API_KEY")
        if not self.comptwapay_webhook_secret:
            missing.append("COMPTWAPAY_WEBHOOK_SECRET")
        if (
            self.comptwapay_api_key
            and self.is_test_key
            and not self.allow_comptwapay_test
        ):
            missing.append("COMPTWAPAY_ALLOW_TEST")
        return missing

    def provider_missing(self) -> list[str]:
        if self.provider == "orange_money":
            return self.orange_missing_config()
        if self.provider == "comptwapay":
            return self.comptwapay_missing_config()
        if self.provider == "sandbox" and not self.allow_sandbox:
            return ["PAYMENTS_ALLOW_SANDBOX"]
        return []

    @property
    def provider_ready(self) -> bool:
        return self.provider in PROVIDERS and not self.provider_missing()

    @property
    def ready(self) -> bool:
        return not self.validation_errors()

    def require_ready(self) -> None:
        errors = self.validation_errors()
        if errors:
            raise ConfigError("Configuration invalide : " + "; ".join(errors))

    def public_summary(self) -> dict[str, Any]:
        """Résumé sûr pour /status et l'écran Gestion (aucun secret)."""
        if self.provider == "sandbox":
            mode = "sandbox"
        elif self.provider == "comptwapay" and self.is_test_key:
            mode = "test"
        else:
            mode = "live"
        return {
            "provider": self.provider,
            "mode": mode,
            "providerConfigured": self.provider_ready,
            "providerMissing": self.provider_missing(),
            "payoutConfigured": (
                (self.provider == "sandbox" and self.allow_sandbox)
                or (self.provider == "orange_money" and bool(self.orange_payout_url))
            ),
            "currency": (
                "GNF"
                if self.provider in ("sandbox", "comptwapay")
                else self.orange_currency
            ),
            "collectionTtlSeconds": self.collection_ttl_seconds,
        }
