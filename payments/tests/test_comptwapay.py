"""Tests du connecteur ComptwaPay (API v1 simulée via MockTransport).

Aucun appel réseau réel, aucune clé réelle : la clé de test ci-dessous est
factice et ne sert qu'à vérifier l'en-tête Authorization et le mode « test ».
"""

from __future__ import annotations

import asyncio
import hashlib
import hmac
import json
import os
import time
import unittest
from unittest import mock

import httpx
from fastapi.testclient import TestClient

from app.config import PaymentConfig
from app.main import create_app
from app.providers import build_provider
from app.providers.base import (
    CollectionRequest,
    PayoutRequest,
    ProviderError,
    ProviderNotConfigured,
    WebhookEvent,
    normalize_status,
)
from app.providers.comptwapay import (
    COMPTWAPAY_MAX_XOF,
    COMPTWAPAY_MIN_XOF,
    ComptwaPayProvider,
    gnf_to_xof,
    xof_to_gnf,
)
from app.service import PaymentService
from app.storage import PaymentStorage
from tests.helpers import Clock, FakeBackend, make_config

AUTH = {"Authorization": "Bearer secret-test"}
BASE_URL = "https://comptwapay.com/api/v1"
RATES_URL = "https://comptwapay.com/api/moyens"
FAKE_TEST_KEY = "cpt_test_factice_non_reelle"
FAKE_LIVE_KEY = "cpt_live_factice_non_reelle"
WEBHOOK_SECRET = "comptwa-webhook-secret-test"
WALL = 1_800_000_000.0
RATE = 18.2


def run(coro):
    return asyncio.run(coro)


def comptwa_config(**overrides) -> PaymentConfig:
    values = {
        "provider": "comptwapay",
        "comptwapay_api_key": FAKE_TEST_KEY,
        "comptwapay_webhook_secret": WEBHOOK_SECRET,
        "allow_comptwapay_test": True,
    }
    values.update(overrides)
    return make_config(**values)


def collection_request(**overrides) -> CollectionRequest:
    values = {
        "reference": "WL-DEP-TEST000001",
        "amount_gnf": 50_000,
        "currency": "GNF",
        "phone_number": "+224620123456",
        "user_id": "user_1",
        "transaction_id": "tx_1",
        "metadata": {"operator": "mtn_momo"},
    }
    values.update(overrides)
    return CollectionRequest(**values)


def sign_comptwa(raw_body: bytes, stamp: str, secret: str = WEBHOOK_SECRET) -> str:
    digest = hmac.new(
        secret.encode("utf-8"),
        stamp.encode("utf-8") + b"." + raw_body,
        hashlib.sha256,
    ).hexdigest()
    return f"sha256={digest}"


def comptwa_headers(
    raw_body: bytes,
    *,
    stamp: int | None = None,
    envoi: str | None = "envoi-1",
    secret: str = WEBHOOK_SECRET,
    evenement: str = "vente.payee",
    wall: float | None = WALL,
) -> dict[str, str]:
    if stamp is None:
        stamp = int(wall if wall is not None else time.time())
    headers = {
        "content-type": "application/json",
        "x-comptwa-evenement": evenement,
        "x-comptwa-horodatage": str(stamp),
        "x-comptwa-signature": sign_comptwa(raw_body, str(stamp), secret),
    }
    if envoi is not None:
        headers["x-comptwa-envoi"] = envoi
    return headers


class ComptwaServer:
    """Transport httpx scriptable qui imite l'API v1 ComptwaPay."""

    def __init__(self) -> None:
        self.requests: list[httpx.Request] = []
        self.rate = RATE
        self.rates_status = 200
        self.create_status = 201
        self.create_error: dict = {"erreur": "requête refusée"}
        self.create_body_override: dict | None = None
        self.payments: dict[str, dict] = {}
        self.routes: dict[tuple[str, str], tuple[int, dict]] = {}
        self._counter = 0

    def _next_payment_id(self) -> str:
        self._counter += 1
        return f"pay_FACTICE{self._counter:012d}"

    def handler(self, request: httpx.Request) -> httpx.Response:
        self.requests.append(request)
        url = str(request.url).split("?")[0]
        method = request.method
        if (method, url) in self.routes:
            status, body = self.routes[(method, url)]
            return httpx.Response(status, json=body)
        if method == "GET" and url == RATES_URL:
            if self.rates_status != 200:
                return httpx.Response(self.rates_status, json={"error": "indisponible"})
            return httpx.Response(
                200,
                json={
                    "paiement": {"gn": ["mtn", "soutra", "orange"]},
                    "change": {"gn": {"code": "GNF", "taux": self.rate}},
                    "frais": {"gn": {"mtn": 0.05, "soutra": 0.05, "orange": 0.05}},
                },
            )
        if method == "POST" and url == BASE_URL + "/paiements":
            if self.create_status not in (200, 201):
                return httpx.Response(self.create_status, json=self.create_error)
            if self.create_body_override is not None:
                return httpx.Response(self.create_status, json=self.create_body_override)
            body = json.loads(request.content.decode("utf-8"))
            pid = self._next_payment_id()
            payment = {
                "id": pid,
                "objet": "paiement",
                "statut": "en_attente",
                "test": True,
                "montant": body["montant"],
                "devise": "XOF",
                "description": body.get("description"),
                "reference": body.get("reference"),
                "frais_payes_par": body.get("frais", "marchand"),
                "lien": f"https://checkout.comptwapay.com/p/{pid}",
                "retour": body.get("retour"),
                "client": body.get("client"),
                "metadonnees": body.get("metadonnees") or {},
                "cree_le": "2026-12-25T10:00:00+00:00",
                "expire_le": "2026-12-26T10:00:00+00:00",
                "paye_le": None,
                "vente_id": None,
            }
            self.payments[pid] = payment
            return httpx.Response(201, json={"donnees": payment})
        if method == "GET" and url.startswith(BASE_URL + "/paiements/"):
            pid = url.rsplit("/", 1)[-1]
            payment = self.payments.get(pid)
            if payment is None:
                return httpx.Response(404, json={"erreur": "paiement introuvable"})
            return httpx.Response(200, json={"paiement": dict(payment)})
        return httpx.Response(404, json={"erreur": "not found"})

    def transport(self) -> httpx.MockTransport:
        return httpx.MockTransport(self.handler)

    def requests_to(self, method: str, url: str) -> list[httpx.Request]:
        return [
            request
            for request in self.requests
            if request.method == method and str(request.url).split("?")[0] == url
        ]

    def rates_requests(self) -> list[httpx.Request]:
        return self.requests_to("GET", RATES_URL)

    def create_requests(self) -> list[httpx.Request]:
        return self.requests_to("POST", BASE_URL + "/paiements")


# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------


class ComptwaConfigTests(unittest.TestCase):
    def test_missing_config_lists_variables_without_secret(self):
        config = make_config(provider="comptwapay")
        errors = config.validation_errors()
        joined = " ".join(errors)
        self.assertIn("COMPTWAPAY_API_KEY", joined)
        self.assertIn("COMPTWAPAY_WEBHOOK_SECRET", joined)
        self.assertFalse(config.ready)
        self.assertFalse(config.provider_ready)
        self.assertIn("COMPTWAPAY_API_KEY", config.provider_missing())
        self.assertIn("COMPTWAPAY_WEBHOOK_SECRET", config.provider_missing())
        summary = config.public_summary()
        self.assertEqual(summary["provider"], "comptwapay")
        self.assertEqual(summary["mode"], "live")
        self.assertFalse(summary["providerConfigured"])
        self.assertFalse(summary["payoutConfigured"])
        self.assertEqual(summary["currency"], "GNF")
        self.assertNotIn("secret-test", json.dumps(summary))

    def test_test_key_requires_explicit_opt_in_and_reports_test_mode(self):
        config = comptwa_config(allow_comptwapay_test=False)
        self.assertIn("COMPTWAPAY_ALLOW_TEST", config.provider_missing())
        self.assertFalse(config.ready)
        errors = " ".join(config.validation_errors())
        self.assertIn("COMPTWAPAY_ALLOW_TEST", errors)
        summary = config.public_summary()
        self.assertEqual(summary["mode"], "test")
        self.assertFalse(summary["providerConfigured"])
        self.assertFalse(summary["payoutConfigured"])
        text = json.dumps(summary)
        self.assertNotIn(FAKE_TEST_KEY, text)
        self.assertNotIn(WEBHOOK_SECRET, text)

        allowed = comptwa_config(allow_comptwapay_test=True)
        self.assertTrue(allowed.ready)
        self.assertTrue(allowed.public_summary()["providerConfigured"])
        self.assertEqual(allowed.public_summary()["mode"], "test")
        self.assertFalse(allowed.public_summary()["payoutConfigured"])

    def test_live_key_does_not_need_test_opt_in(self):
        config = comptwa_config(
            comptwapay_api_key=FAKE_LIVE_KEY, allow_comptwapay_test=False
        )
        self.assertTrue(config.ready)
        self.assertFalse(config.is_test_key)
        summary = config.public_summary()
        self.assertEqual(summary["mode"], "live")
        self.assertTrue(summary["providerConfigured"])
        self.assertNotIn(FAKE_LIVE_KEY, json.dumps(summary))

    def test_invalid_frais_is_reported(self):
        config = comptwa_config(comptwapay_frais="gratuit")
        self.assertFalse(config.ready)
        self.assertIn("COMPTWAPAY_FRAIS", " ".join(config.validation_errors()))

    def test_from_env_reads_comptwapay_variables(self):
        env = {
            "PAYMENTS_PROVIDER": "comptwapay",
            "PAYMENTS_SERVICE_TOKEN": "jeton-service-test",
            "PAYMENTS_PUBLIC_URL": "https://payments.test",
            "COMPTWAPAY_API_KEY": FAKE_LIVE_KEY,
            "COMPTWAPAY_WEBHOOK_SECRET": "secret-webhook-test",
            "COMPTWAPAY_FRAIS": "client",
            "COMPTWAPAY_FIXED_RATE_GNF_PER_XOF": "18.5",
            "COMPTWAPAY_TIMEOUT_SECONDS": "12",
        }
        with mock.patch.dict(os.environ, env, clear=False):
            os.environ.pop("COMPTWAPAY_ALLOW_TEST", None)
            config = PaymentConfig.from_env()
        self.assertEqual(config.provider, "comptwapay")
        self.assertEqual(config.comptwapay_api_key, FAKE_LIVE_KEY)
        self.assertEqual(config.comptwapay_webhook_secret, "secret-webhook-test")
        self.assertEqual(config.comptwapay_frais, "client")
        self.assertAlmostEqual(config.comptwapay_fixed_rate_gnf_per_xof, 18.5)
        self.assertAlmostEqual(config.comptwapay_timeout_seconds, 12.0)
        self.assertFalse(config.allow_comptwapay_test)
        self.assertEqual(config.comptwapay_base_url, BASE_URL)
        self.assertEqual(config.comptwapay_rates_url, RATES_URL)
        self.assertEqual(config.comptwapay_notif_url, "https://payments.test/webhooks/comptwapay")

    def test_build_provider_returns_comptwapay_provider(self):
        provider = build_provider(comptwa_config())
        self.assertIsInstance(provider, ComptwaPayProvider)
        self.assertEqual(provider.name, "comptwapay")
        self.assertTrue(provider.is_configured)
        self.assertEqual(provider.missing_config, [])


# ---------------------------------------------------------------------------
# Conversion GNF ↔ XOF et statuts
# ---------------------------------------------------------------------------


class ComptwaConversionTests(unittest.TestCase):
    def test_rounding_never_credits_more_than_paid(self):
        self.assertEqual(gnf_to_xof(50_000, RATE), 2_748)
        self.assertEqual(xof_to_gnf(2_748, RATE), 50_014)
        self.assertEqual(gnf_to_xof(1_820, RATE), 100)
        self.assertEqual(xof_to_gnf(100, RATE), 1_820)
        self.assertEqual(gnf_to_xof(1_819, RATE), 100)
        self.assertEqual(xof_to_gnf(100, RATE), 1_820)
        self.assertEqual(gnf_to_xof(1_000, RATE), 55)
        self.assertEqual(xof_to_gnf(55, RATE), 1_001)
        self.assertEqual(gnf_to_xof(10_000, 20.0), 500)
        self.assertEqual(xof_to_gnf(500, 20.0), 10_000)
        for amount in range(1, 5_001):
            xof = gnf_to_xof(amount, RATE)
            self.assertGreaterEqual(xof_to_gnf(xof, RATE), amount)
        with self.assertRaises(ValueError):
            gnf_to_xof(1_000, 0)
        with self.assertRaises(ValueError):
            xof_to_gnf(100, -1)

    def test_french_statuses_are_normalized(self):
        self.assertEqual(normalize_status("en_attente"), "pending")
        self.assertEqual(normalize_status("reussi"), "succeeded")
        self.assertEqual(normalize_status("REUSSI"), "succeeded")
        self.assertEqual(normalize_status("expire"), "expired")
        self.assertEqual(normalize_status("expirée"), "expired")
        self.assertEqual(normalize_status("echouee"), "failed")
        self.assertEqual(normalize_status("echoue"), "failed")
        self.assertEqual(normalize_status("échoué"), "failed")
        self.assertEqual(normalize_status("annulee"), "failed")
        # Les statuts historiques Orange restent reconnus.
        self.assertEqual(normalize_status("SUCCESS"), "succeeded")
        self.assertEqual(normalize_status("INITIATED"), "pending")
        self.assertEqual(normalize_status("EXPIRED"), "expired")
        self.assertEqual(normalize_status("FAILED"), "failed")


# ---------------------------------------------------------------------------
# Passerelle (MockTransport)
# ---------------------------------------------------------------------------


class ComptwaProviderTests(unittest.TestCase):
    def setUp(self) -> None:
        self.server = ComptwaServer()
        self.wall = WALL
        self.config = comptwa_config()
        self.provider = self.make_provider(self.config)

    def make_provider(self, config: PaymentConfig) -> ComptwaPayProvider:
        return ComptwaPayProvider(
            config,
            transport=self.server.transport(),
            wall_clock=lambda: self.wall,
            monotonic_clock=lambda: 100.0,
        )

    # --- Encaissement ------------------------------------------------------

    def test_collection_converts_gnf_to_xof_and_calls_api(self):
        result = run(self.provider.request_collection(collection_request()))
        self.assertEqual(result.status, "pending")
        self.assertTrue(result.provider_ref.startswith("pay_FACTICE"))
        self.assertEqual(
            result.payment_url,
            f"https://checkout.comptwapay.com/p/{result.provider_ref}",
        )
        self.assertIsNone(result.provider_token)
        self.assertTrue(any("2 748 F CFA" in line for line in result.instructions))
        self.assertTrue(any("50 014 GNF" in line for line in result.instructions))
        details = result.metadata["comptwapay"]
        self.assertEqual(details["paymentId"], result.provider_ref)
        self.assertEqual(details["amountXof"], 2_748)
        self.assertEqual(details["payableGNF"], 50_014)
        self.assertAlmostEqual(details["gnfPerXof"], RATE)
        self.assertEqual(details["fraisPayesPar"], "marchand")
        self.assertTrue(details["test"])
        self.assertNotIn(FAKE_TEST_KEY, json.dumps(result.metadata))
        self.assertNotIn(FAKE_TEST_KEY, json.dumps(result.instructions))

        rates = self.server.rates_requests()
        self.assertEqual(len(rates), 1)
        self.assertNotIn("authorization", {k.lower() for k in rates[0].headers})

        creates = self.server.create_requests()
        self.assertEqual(len(creates), 1)
        request = creates[0]
        self.assertEqual(request.headers["authorization"], f"Bearer {FAKE_TEST_KEY}")
        self.assertEqual(request.headers["idempotency-key"], "WL-DEP-TEST000001")
        self.assertIn("application/json", request.headers["content-type"])
        body = json.loads(request.content.decode("utf-8"))
        self.assertEqual(body["montant"], 2_748)
        self.assertEqual(body["reference"], "WL-DEP-TEST000001")
        self.assertEqual(body["description"], "Dépôt WinnerLife (50 000 GNF)")
        self.assertEqual(body["frais"], "marchand")
        self.assertEqual(body["retour"], "https://payments.test/payment/return")
        self.assertEqual(
            body["metadonnees"],
            {
                "reference": "WL-DEP-TEST000001",
                "transactionId": "tx_1",
                "userId": "user_1",
                "amountGNF": 50_000,
                "operator": "mtn_momo",
            },
        )
        self.assertNotIn(FAKE_TEST_KEY, request.content.decode("utf-8"))

    def test_fixed_rate_override_skips_rates_endpoint(self):
        config = comptwa_config(comptwapay_fixed_rate_gnf_per_xof=20.0)
        provider = self.make_provider(config)
        result = run(
            provider.request_collection(collection_request(amount_gnf=10_000))
        )
        self.assertEqual(result.metadata["comptwapay"]["amountXof"], 500)
        self.assertEqual(result.metadata["comptwapay"]["payableGNF"], 10_000)
        self.assertEqual(self.server.rates_requests(), [])
        body = json.loads(self.server.create_requests()[0].content.decode("utf-8"))
        self.assertEqual(body["montant"], 500)

    def test_rate_is_cached_between_collections(self):
        first = run(self.provider.request_collection(collection_request()))
        second = run(
            self.provider.request_collection(
                collection_request(
                    reference="WL-DEP-TEST000002", transaction_id="tx_2"
                )
            )
        )
        self.assertNotEqual(first.provider_ref, second.provider_ref)
        self.assertEqual(len(self.server.rates_requests()), 1)
        self.assertEqual(len(self.server.create_requests()), 2)

    def test_frais_client_is_forwarded_and_explained(self):
        provider = self.make_provider(comptwa_config(comptwapay_frais="client"))
        result = run(provider.request_collection(collection_request()))
        body = json.loads(self.server.create_requests()[0].content.decode("utf-8"))
        self.assertEqual(body["frais"], "client")
        self.assertEqual(result.metadata["comptwapay"]["fraisPayesPar"], "client")
        self.assertTrue(
            any("charge du client" in line for line in result.instructions)
        )

    def test_http_return_url_is_omitted(self):
        config = comptwa_config(
            public_url="http://127.0.0.1:8020",
            comptwapay_return_url="",
        )
        provider = self.make_provider(config)
        run(provider.request_collection(collection_request()))
        body = json.loads(self.server.create_requests()[0].content.decode("utf-8"))
        self.assertNotIn("retour", body)

    def test_amount_outside_comptwapay_limits_is_rejected_without_creation(self):
        with self.assertRaises(ProviderError) as caught:
            run(
                self.provider.request_collection(
                    collection_request(amount_gnf=500)
                )
            )
        self.assertEqual(caught.exception.code, "amount_out_of_range")
        self.assertFalse(caught.exception.retryable)
        self.assertEqual(self.server.create_requests(), [])

        over = int(COMPTWAPAY_MAX_XOF * RATE) + 1_000
        with self.assertRaises(ProviderError) as caught:
            run(
                self.provider.request_collection(
                    collection_request(amount_gnf=over)
                )
            )
        self.assertEqual(caught.exception.code, "amount_out_of_range")
        self.assertEqual(self.server.create_requests(), [])

        # 1 820 GNF = exactement 100 F CFA : borne basse acceptée.
        min_request = collection_request(amount_gnf=1_820)
        result = run(self.provider.request_collection(min_request))
        self.assertEqual(result.metadata["comptwapay"]["amountXof"], COMPTWAPAY_MIN_XOF)

    def test_rate_endpoint_failure_raises_retryable_error(self):
        self.server.rates_status = 502
        with self.assertRaises(ProviderError) as caught:
            run(self.provider.request_collection(collection_request()))
        self.assertEqual(caught.exception.code, "provider_rate_unavailable")
        self.assertTrue(caught.exception.retryable)
        self.assertEqual(self.server.create_requests(), [])

        self.server.rates_status = 200
        self.server.rate = 0
        with self.assertRaises(ProviderError) as caught:
            run(self.provider.request_collection(collection_request()))
        self.assertEqual(caught.exception.code, "provider_rate_unavailable")

    def test_missing_config_raises_provider_not_configured_without_network(self):
        provider = ComptwaPayProvider(
            make_config(provider="comptwapay"),
            transport=self.server.transport(),
        )
        with self.assertRaises(ProviderNotConfigured) as caught:
            run(provider.request_collection(collection_request()))
        self.assertIn("COMPTWAPAY_API_KEY", caught.exception.message)
        self.assertIn("COMPTWAPAY_WEBHOOK_SECRET", caught.exception.message)
        self.assertEqual(self.server.requests, [])

        # Clé de test sans opt-in explicite : refusée.
        refused = self.make_provider(
            comptwa_config(allow_comptwapay_test=False)
        )
        with self.assertRaises(ProviderNotConfigured) as caught:
            run(refused.request_collection(collection_request()))
        self.assertIn("COMPTWAPAY_ALLOW_TEST", caught.exception.message)
        self.assertEqual(self.server.requests, [])

    def test_create_http_errors_are_normalized(self):
        self.server.create_status = 400
        self.server.create_error = {"erreur": "montant invalide"}
        with self.assertRaises(ProviderError) as caught:
            run(self.provider.request_collection(collection_request()))
        self.assertEqual(caught.exception.code, "provider_rejected")
        self.assertFalse(caught.exception.retryable)
        self.assertIn("montant invalide", caught.exception.message)
        self.assertNotIn(FAKE_TEST_KEY, caught.exception.message)

        self.server.create_status = 503
        with self.assertRaises(ProviderError) as caught:
            run(self.provider.request_collection(collection_request()))
        self.assertEqual(caught.exception.code, "provider_unavailable")
        self.assertTrue(caught.exception.retryable)

        self.server.create_status = 429
        with self.assertRaises(ProviderError) as caught:
            run(self.provider.request_collection(collection_request()))
        self.assertEqual(caught.exception.code, "provider_rate_limited")
        self.assertTrue(caught.exception.retryable)

    def test_create_invalid_response_is_rejected(self):
        self.server.create_body_override = {
            "donnees": {"id": "pay_sans_lien", "statut": "en_attente"}
        }
        with self.assertRaises(ProviderError) as caught:
            run(self.provider.request_collection(collection_request()))
        self.assertEqual(caught.exception.code, "provider_invalid_response")
        self.assertFalse(caught.exception.retryable)

        self.server.create_body_override = {
            "donnees": {
                "id": "pay_lien_http",
                "statut": "en_attente",
                "lien": "http://checkout.comptwapay.com/p/pay_lien_http",
            }
        }
        with self.assertRaises(ProviderError) as caught:
            run(self.provider.request_collection(collection_request()))
        self.assertEqual(caught.exception.code, "provider_invalid_response")

        self.server.create_body_override = {
            "donnees": {
                "statut": "en_attente",
                "lien": "https://checkout.comptwapay.com/p/pay_sans_id",
            }
        }
        with self.assertRaises(ProviderError) as caught:
            run(self.provider.request_collection(collection_request()))
        self.assertEqual(caught.exception.code, "provider_invalid_response")

    def test_network_timeout_and_unreachable_are_retryable(self):
        def timeout_handler(request: httpx.Request) -> httpx.Response:
            raise httpx.ReadTimeout("délai dépassé", request=request)

        config = comptwa_config(comptwapay_fixed_rate_gnf_per_xof=RATE)
        provider = ComptwaPayProvider(
            config, transport=httpx.MockTransport(timeout_handler)
        )
        with self.assertRaises(ProviderError) as caught:
            run(provider.request_collection(collection_request()))
        self.assertEqual(caught.exception.code, "provider_timeout")
        self.assertTrue(caught.exception.retryable)

        def connect_handler(request: httpx.Request) -> httpx.Response:
            raise httpx.ConnectError("injoignable", request=request)

        provider = ComptwaPayProvider(
            config, transport=httpx.MockTransport(connect_handler)
        )
        with self.assertRaises(ProviderError) as caught:
            run(provider.request_collection(collection_request()))
        self.assertEqual(caught.exception.code, "provider_unreachable")
        self.assertTrue(caught.exception.retryable)

    # --- Retraits et statut -------------------------------------------------

    def test_request_payout_is_not_configured(self):
        request = PayoutRequest(
            reference="WL-WDR-TEST000001",
            amount_gnf=20_000,
            currency="GNF",
            phone_number="+224620123456",
            user_id="user_1",
            transaction_id="tx_w1",
        )
        with self.assertRaises(ProviderNotConfigured) as caught:
            run(self.provider.request_payout(request))
        self.assertEqual(caught.exception.code, "payout_not_configured")
        self.assertIn("Guinée", caught.exception.message)
        self.assertEqual(self.server.requests, [])

    def test_get_status_maps_comptwapay_statuses(self):
        created = run(self.provider.request_collection(collection_request()))
        pid = created.provider_ref
        intent = {"provider_ref": pid, "metadata": created.metadata}
        expected = {
            "en_attente": "pending",
            "reussi": "succeeded",
            "expire": "expired",
            "echouee": "failed",
            "mystere": "unknown",
        }
        for raw, normalized in expected.items():
            self.server.payments[pid]["statut"] = raw
            status = run(self.provider.get_status(intent))
            self.assertEqual(status.status, normalized, raw)
            self.assertEqual(status.raw_status, raw)
            self.assertEqual(status.provider_ref, pid)
            self.assertEqual(status.amount_gnf, 2_748)
            self.assertEqual(status.currency, "XOF")
        request = self.server.requests_to("GET", f"{BASE_URL}/paiements/{pid}")[-1]
        self.assertEqual(request.headers["authorization"], f"Bearer {FAKE_TEST_KEY}")
        self.assertNotIn(FAKE_TEST_KEY, json.dumps(status.metadata))

    def test_get_status_accepts_donnees_wrapper_and_rejects_missing_ref(self):
        created = run(self.provider.request_collection(collection_request()))
        pid = created.provider_ref
        self.server.payments[pid]["statut"] = "reussi"
        self.server.routes[("GET", f"{BASE_URL}/paiements/{pid}")] = (
            200,
            {"donnees": dict(self.server.payments[pid])},
        )
        status = run(self.provider.get_status({"provider_ref": pid}))
        self.assertEqual(status.status, "succeeded")
        self.assertEqual(status.amount_gnf, 2_748)
        self.assertEqual(status.currency, "XOF")

        with self.assertRaises(ProviderError) as caught:
            run(self.provider.get_status({"metadata": {}}))
        self.assertEqual(caught.exception.code, "provider_ref_missing")

        self.server.routes[("GET", f"{BASE_URL}/paiements/{pid}")] = (
            503,
            {"erreur": "indisponible"},
        )
        with self.assertRaises(ProviderError) as caught:
            run(self.provider.get_status({"provider_ref": pid}))
        self.assertEqual(caught.exception.code, "provider_unavailable")
        self.assertTrue(caught.exception.retryable)

    def test_get_float_is_not_exposed(self):
        self.assertIsNone(run(self.provider.get_float()))

    # --- Webhooks -----------------------------------------------------------

    def test_webhook_signature_and_timestamp_verification(self):
        body = b'{"evenement":"vente.payee","paiement":{"reference":"WL-DEP-1"}}'
        stamp = int(WALL)
        headers = comptwa_headers(body, stamp=stamp, wall=WALL)
        self.assertTrue(self.provider.verify_webhook(body, headers))
        # En-têtes insensibles à la casse.
        upper = {
            "X-Comptwa-Signature": headers["x-comptwa-signature"],
            "X-Comptwa-Horodatage": headers["x-comptwa-horodatage"],
        }
        self.assertTrue(self.provider.verify_webhook(body, upper))
        self.assertFalse(
            self.provider.verify_webhook(
                body, comptwa_headers(body, stamp=stamp, secret="mauvais-secret")
            )
        )
        self.assertFalse(
            self.provider.verify_webhook(body + b" ", headers)
        )
        self.assertFalse(self.provider.verify_webhook(body, {}))
        self.assertFalse(
            self.provider.verify_webhook(
                body, comptwa_headers(body, stamp=stamp - 301)
            )
        )
        self.assertFalse(
            self.provider.verify_webhook(
                body, comptwa_headers(body, stamp=stamp + 301)
            )
        )
        self.assertTrue(
            self.provider.verify_webhook(
                body, comptwa_headers(body, stamp=stamp + 300)
            )
        )
        self.assertFalse(
            self.provider.verify_webhook(
                body,
                {
                    "x-comptwa-horodatage": "abc",
                    "x-comptwa-signature": headers["x-comptwa-signature"],
                },
            )
        )
        unconfigured = self.make_provider(comptwa_config(comptwapay_webhook_secret=""))
        self.assertFalse(unconfigured.verify_webhook(body, headers))

    def test_parse_webhook_api_payment_shape(self):
        payload = {
            "evenement": "vente.payee",
            "envoye_le": "2026-12-25T10:00:05.000Z",
            "boutique": {"id": "b1", "nom": "Winnerlife"},
            "paiement": {
                "id": "pay_FACTICE000000000001",
                "reference": "WL-DEP-ABC",
                "montant": 2_748,
                "devise": "XOF",
                "statut": "reussi",
                "metadonnees": {"reference": "WL-DEP-ABC"},
            },
        }
        event = self.provider.parse_webhook_with_headers(
            payload,
            b"{}",
            {"X-Comptwa-Envoi": "envoi-42", "X-Comptwa-Evenement": "vente.payee"},
        )
        self.assertEqual(event.reference, "WL-DEP-ABC")
        self.assertEqual(event.status, "succeeded")
        self.assertEqual(event.provider_ref, "pay_FACTICE000000000001")
        self.assertEqual(event.amount_gnf, 2_748)
        self.assertEqual(event.currency, "XOF")
        self.assertEqual(event.raw_status, "reussi")
        self.assertEqual(event.event_key, "envoi:envoi-42")

    def test_parse_webhook_vente_sample_shape_and_metadata_reference(self):
        payload = {
            "evenement": "vente.payee",
            "envoye_le": "2026-12-11T09:30:00.000Z",
            "boutique": {"id": "b1", "nom": "Digital Store"},
            "vente": {
                "id": "V-8F2KQ3",
                "produit": "Le guide",
                "montant": 2_748,
                "devise": "XOF",
                "moyen": "mtn",
                "payee_le": "2026-12-11T09:29:58.000Z",
                "commission_atelier": 274,
                "net_vendeur": 2_474,
            },
        }
        event = self.provider.parse_webhook(payload)
        self.assertIsNone(event.reference)
        self.assertIsNone(event.provider_ref)
        self.assertEqual(event.status, "succeeded")
        self.assertEqual(event.amount_gnf, 2_748)
        self.assertEqual(event.currency, "XOF")
        self.assertTrue(event.event_key.startswith("sha256:"))

        payload["vente"]["metadonnees"] = {"reference": "WL-DEP-VENTE"}
        event = self.provider.parse_webhook(payload)
        self.assertEqual(event.reference, "WL-DEP-VENTE")

        payload["vente"]["reference"] = "WL-DEP-DIRECTE"
        payload["vente"]["paiement_id"] = "pay_FACTICE000000000009"
        event = self.provider.parse_webhook(payload)
        self.assertEqual(event.reference, "WL-DEP-DIRECTE")
        self.assertEqual(event.provider_ref, "pay_FACTICE000000000009")

    def test_parse_webhook_failed_test_and_unknown_events(self):
        failed = self.provider.parse_webhook(
            {
                "evenement": "vente.echouee",
                "paiement": {
                    "id": "pay_FACTICE000000000002",
                    "reference": "WL-DEP-ECHEC",
                    "montant": 2_748,
                    "devise": "XOF",
                    "statut": "echouee",
                    "motif": "Solde insuffisant",
                },
            }
        )
        self.assertEqual(failed.status, "failed")
        self.assertEqual(failed.reference, "WL-DEP-ECHEC")
        self.assertEqual(failed.message, "Solde insuffisant")

        test_event = self.provider.parse_webhook_with_headers(
            {"evenement": "test"},
            b"{}",
            {"X-Comptwa-Envoi": "envoi-test"},
        )
        self.assertIsNone(test_event.reference)
        self.assertEqual(test_event.status, "unknown")
        self.assertEqual(test_event.raw_status, "test")
        self.assertEqual(test_event.event_key, "envoi:envoi-test")

        abonnement = self.provider.parse_webhook({"evenement": "abonnement.actif"})
        self.assertEqual(abonnement.status, "unknown")
        self.assertIsNone(abonnement.reference)

        # Événement contradictoire (vente.payee avec statut échoué) : jamais
        # interprété comme un succès.
        conflict = self.provider.parse_webhook(
            {
                "evenement": "vente.payee",
                "paiement": {
                    "reference": "WL-DEP-CONFLIT",
                    "montant": 2_748,
                    "devise": "XOF",
                    "statut": "echouee",
                },
            }
        )
        self.assertEqual(conflict.status, "unknown")

        # Sans montant : montant None et devise XOF (le service refusera de
        # créditer tant que le montant n'est pas vérifié).
        no_amount = self.provider.parse_webhook(
            {"evenement": "vente.payee", "paiement": {"reference": "WL-DEP-SANSMONTANT"}}
        )
        self.assertIsNone(no_amount.amount_gnf)
        self.assertEqual(no_amount.currency, "XOF")

    def test_event_key_is_deterministic_without_envoi_header(self):
        payload = {
            "evenement": "vente.payee",
            "paiement": {"id": "pay_1", "reference": "WL-DEP-1", "montant": 2_748},
        }
        first = self.provider.parse_webhook(payload, b'{"a":1}')
        second = self.provider.parse_webhook(payload, b'{"a":1}')
        other = self.provider.parse_webhook(payload, b'{"a":2}')
        self.assertEqual(first.event_key, second.event_key)
        self.assertNotEqual(first.event_key, other.event_key)

    def test_align_event_amount_checks_xof_then_returns_gnf_frame(self):
        intent = {
            "amount_gnf": 50_000,
            "currency": "GNF",
            "metadata": {"comptwapay": {"amountXof": 2_748}},
        }
        matching = WebhookEvent(
            reference="WL-DEP-1",
            status="succeeded",
            amount_gnf=2_748,
            currency="XOF",
            event_key="k1",
        )
        aligned = self.provider.align_event_amount(intent, matching)
        self.assertEqual(aligned.amount_gnf, 50_000)
        self.assertEqual(aligned.currency, "GNF")
        self.assertEqual(aligned.status, "succeeded")

        mismatch = WebhookEvent(
            reference="WL-DEP-1",
            status="succeeded",
            amount_gnf=2_749,
            currency="XOF",
            event_key="k2",
        )
        untouched = self.provider.align_event_amount(intent, mismatch)
        self.assertEqual(untouched.amount_gnf, 2_749)
        self.assertEqual(untouched.currency, "XOF")

        missing = WebhookEvent(
            reference="WL-DEP-1",
            status="succeeded",
            amount_gnf=2_748,
            currency="XOF",
            event_key="k3",
        )
        no_meta = self.provider.align_event_amount(
            {"amount_gnf": 50_000, "currency": "GNF", "metadata": {}}, missing
        )
        self.assertEqual(no_meta.currency, "XOF")
        self.assertEqual(no_meta.amount_gnf, 2_748)

        already_gnf = WebhookEvent(
            reference="WL-DEP-1",
            status="succeeded",
            amount_gnf=50_000,
            currency="GNF",
            event_key="k4",
        )
        self.assertIs(self.provider.align_event_amount(intent, already_gnf), already_gnf)


# ---------------------------------------------------------------------------
# Service complet (création, webhook, rapprochement, retraits)
# ---------------------------------------------------------------------------


class ComptwaServiceTests(unittest.TestCase):
    def setUp(self) -> None:
        self.clock = Clock()
        self.server = ComptwaServer()
        self.config = comptwa_config()
        self.storage = PaymentStorage(":memory:")
        self.backend = FakeBackend()
        self.provider = ComptwaPayProvider(
            self.config,
            transport=self.server.transport(),
            wall_clock=lambda: WALL,
            monotonic_clock=lambda: 100.0,
        )
        self.service = PaymentService(
            storage=self.storage,
            provider=self.provider,
            backend=self.backend,
            config=self.config,
            clock=self.clock,
        )
        self.app = create_app(
            config=self.config,
            storage=self.storage,
            provider=self.provider,
            backend=self.backend,
            service=self.service,
            start_loop=False,
        )
        self.client = TestClient(self.app, raise_server_exceptions=False)

    def tearDown(self) -> None:
        self.storage.close()

    # --- Aides -------------------------------------------------------------

    def deposit(
        self,
        tx_id: str = "tx_cp_dep",
        amount: int = 50_000,
        *,
        operator: str | None = "MTN Mobile Money",
        **extra,
    ):
        tx = self.backend.transactions.get(tx_id)
        if tx is None:
            self.backend.add_transaction(tx_id, kind="deposit", amount_gnf=amount)
        payload = {
            "transactionId": tx_id,
            "userId": "user_1",
            "amountGNF": amount,
            "phoneNumber": "620123456",
        }
        if operator is not None:
            payload["operator"] = operator
        payload.update(extra)
        return self.client.post("/deposits", headers=AUTH, json=payload)

    def deposit_intent(self, tx_id: str = "tx_cp_dep", **kwargs) -> dict:
        response = self.deposit(tx_id, **kwargs)
        self.assertEqual(response.status_code, 200, response.text)
        return response.json()["intent"]

    def post_webhook(
        self,
        payload: dict,
        *,
        envoi: str | None = "envoi-001",
        stamp: int | None = None,
        secret: str = WEBHOOK_SECRET,
        path: str = "/webhooks/comptwapay",
        wall: float = WALL,
    ):
        body = json.dumps(payload, separators=(",", ":")).encode("utf-8")
        evenement = str(payload.get("evenement") or "")
        headers = comptwa_headers(
            body,
            stamp=stamp,
            envoi=envoi,
            secret=secret,
            evenement=evenement,
            wall=wall,
        )
        return self.client.post(path, content=body, headers=headers)

    def payment_payload(self, intent: dict, **overrides) -> dict:
        paiement = {
            "id": intent["providerRef"],
            "reference": intent["reference"],
            "montant": intent["metadata"]["comptwapay"]["amountXof"],
            "devise": "XOF",
            "statut": "reussi",
            "test": True,
            "metadonnees": {
                "reference": intent["reference"],
                "transactionId": intent["transactionId"],
            },
        }
        paiement.update(overrides)
        return {
            "evenement": "vente.payee",
            "envoye_le": "2026-12-22T10:00:05.000Z",
            "boutique": {"id": "b1", "nom": "Winnerlife"},
            "paiement": paiement,
        }

    def detail(self, intent_id: str) -> dict:
        response = self.client.get(f"/intents/{intent_id}", headers=AUTH)
        self.assertEqual(response.status_code, 200, response.text)
        return response.json()["intent"]

    # --- Dépôts et webhooks -------------------------------------------------

    def test_deposit_flow_webhook_credit_once_and_dedup(self):
        response = self.deposit("tx_cp_flow")
        self.assertEqual(response.status_code, 200, response.text)
        payload = response.json()
        self.assertFalse(payload["duplicated"])
        intent = payload["intent"]
        self.assertEqual(intent["provider"], "comptwapay")
        self.assertEqual(intent["status"], "pending")
        self.assertEqual(intent["amountGNF"], 50_000)
        self.assertEqual(intent["currency"], "GNF")
        self.assertEqual(intent["operator"], "mtn_momo")
        self.assertTrue(intent["providerRef"].startswith("pay_FACTICE"))
        self.assertEqual(
            intent["paymentUrl"],
            f"https://checkout.comptwapay.com/p/{intent['providerRef']}",
        )
        self.assertTrue(any("2 748 F CFA" in line for line in intent["instructions"]))
        self.assertNotIn(FAKE_TEST_KEY, response.text)
        self.assertNotIn(WEBHOOK_SECRET, response.text)

        details = intent["metadata"]["comptwapay"]
        self.assertEqual(details["amountXof"], 2_748)
        self.assertEqual(details["payableGNF"], 50_014)
        create_body = json.loads(
            self.server.create_requests()[0].content.decode("utf-8")
        )
        self.assertEqual(create_body["montant"], 2_748)
        self.assertEqual(create_body["frais"], "marchand")

        # Rejeu de la création : même intention, aucune nouvelle création.
        duplicate = self.deposit("tx_cp_flow")
        self.assertTrue(duplicate.json()["duplicated"])
        self.assertEqual(duplicate.json()["intent"]["id"], intent["id"])
        self.assertEqual(len(self.server.create_requests()), 1)

        # Webhook signé vente.payee : montant XOF vérifié puis crédit GNF.
        event = self.payment_payload(intent)
        webhook = self.post_webhook(event, envoi="envoi-100")
        self.assertEqual(webhook.status_code, 200, webhook.text)
        self.assertEqual(webhook.json()["result"], "succeeded")
        self.assertEqual(self.backend.transactions["tx_cp_flow"]["status"], "completed")
        self.assertEqual(len(self.backend.confirm_calls), 1)
        self.assertEqual(self.backend.confirm_calls[0]["amountGNF"], 50_000)
        detail = self.detail(intent["id"])
        self.assertEqual(detail["status"], "succeeded")
        self.assertEqual(detail["callbackStatus"], "delivered")
        self.assertEqual(detail["amountGNF"], 50_000)
        self.assertEqual(detail["currency"], "GNF")

        # Même X-Comptwa-Envoi : doublon ignoré, aucun second crédit.
        replay = self.post_webhook(event, envoi="envoi-100")
        self.assertEqual(replay.status_code, 200, replay.text)
        self.assertTrue(replay.json()["duplicate"])
        self.assertEqual(len(self.backend.confirm_calls), 1)

        # Même événement renvoyé avec un autre numéro d'envoi : déjà crédité.
        replay2 = self.post_webhook(event, envoi="envoi-101")
        self.assertEqual(replay2.status_code, 200, replay2.text)
        self.assertFalse(replay2.json()["duplicate"])
        self.assertEqual(replay2.json()["result"], "ignored_already_succeeded")
        self.assertEqual(len(self.backend.confirm_calls), 1)

    def test_deposit_without_operator_defaults_to_comptwapay(self):
        intent = self.deposit_intent("tx_cp_noop", operator=None)
        self.assertEqual(intent["operator"], "comptwapay")
        self.assertEqual(intent["currency"], "GNF")
        self.assertEqual(intent["status"], "pending")

    def test_vente_style_webhook_and_metadata_reference_credit_deposit(self):
        intent = self.deposit_intent("tx_cp_vente")
        pid = intent["providerRef"]
        # Forme « vente » de la documentation, étendue avec reference et
        # paiement_id (le webhook n'a pas de wrapper `paiement`).
        payload = {
            "evenement": "vente.payee",
            "envoye_le": "2026-12-22T10:00:05.000Z",
            "boutique": {"id": "b1", "nom": "Winnerlife"},
            "vente": {
                "id": "V-8F2KQ3",
                "montant": 2_748,
                "devise": "XOF",
                "statut": "reussi",
                "paiement_id": pid,
                "reference": intent["reference"],
                "metadonnees": {"reference": intent["reference"]},
            },
        }
        response = self.post_webhook(payload, envoi="envoi-vente-1")
        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(response.json()["result"], "succeeded")
        detail = self.detail(intent["id"])
        self.assertEqual(detail["status"], "succeeded")
        self.assertEqual(detail["providerRef"], pid)
        self.assertEqual(self.backend.transactions["tx_cp_vente"]["status"], "completed")

        # Référence uniquement dans metadonnees (pas de champ reference).
        intent2 = self.deposit_intent("tx_cp_meta")
        payload2 = {
            "evenement": "vente.payee",
            "vente": {
                "id": "V-AUTRE",
                "montant": 2_748,
                "devise": "XOF",
                "paiement_id": intent2["providerRef"],
                "metadonnees": {"reference": intent2["reference"]},
            },
        }
        response2 = self.post_webhook(payload2, envoi="envoi-vente-2")
        self.assertEqual(response2.status_code, 200, response2.text)
        self.assertEqual(response2.json()["result"], "succeeded")
        self.assertEqual(self.backend.transactions["tx_cp_meta"]["status"], "completed")

    def test_webhook_amount_mismatch_goes_manual_review_without_credit(self):
        intent = self.deposit_intent("tx_cp_mismatch")
        event = self.payment_payload(intent, montant=2_500)
        response = self.post_webhook(event, envoi="envoi-mm")
        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(response.json()["result"], "manual_review_amount_mismatch")
        detail = self.detail(intent["id"])
        self.assertEqual(detail["status"], "manual_review")
        self.assertEqual(detail["failureCode"], "amount_mismatch")
        self.assertEqual(self.backend.transactions["tx_cp_mismatch"]["status"], "pending")
        self.assertEqual(self.backend.confirm_calls, [])

    def test_webhook_wrong_currency_or_missing_amount_is_not_credited(self):
        intent = self.deposit_intent("tx_cp_sans_montant")
        event = self.payment_payload(intent)
        del event["paiement"]["montant"]
        response = self.post_webhook(event, envoi="envoi-nomontant")
        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(response.json()["result"], "manual_review_amount_mismatch")
        self.assertEqual(self.detail(intent["id"])["status"], "manual_review")
        self.assertEqual(self.backend.transactions["tx_cp_sans_montant"]["status"], "pending")
        self.assertEqual(self.backend.confirm_calls, [])

        intent2 = self.deposit_intent("tx_cp_devise")
        event2 = self.payment_payload(intent2, devise="GNF")
        response2 = self.post_webhook(event2, envoi="envoi-devise")
        self.assertEqual(response2.status_code, 200, response2.text)
        self.assertEqual(response2.json()["result"], "manual_review_amount_mismatch")
        self.assertEqual(self.detail(intent2["id"])["status"], "manual_review")
        self.assertEqual(self.backend.confirm_calls, [])

    def test_webhook_invalid_signature_and_stale_timestamp_rejected(self):
        intent = self.deposit_intent("tx_cp_sig")
        event = self.payment_payload(intent)

        wrong_secret = self.post_webhook(
            event, envoi="envoi-sig-1", secret="mauvais-secret"
        )
        self.assertEqual(wrong_secret.status_code, 401)
        self.assertEqual(wrong_secret.json()["code"], "invalid_signature")

        stale = self.post_webhook(
            event, envoi="envoi-sig-2", stamp=int(WALL) - 301
        )
        self.assertEqual(stale.status_code, 401)
        self.assertEqual(stale.json()["code"], "invalid_signature")

        body = json.dumps(event, separators=(",", ":")).encode("utf-8")
        unsigned = self.client.post(
            "/webhooks/comptwapay",
            content=body,
            headers={"content-type": "application/json"},
        )
        self.assertEqual(unsigned.status_code, 401)

        self.assertEqual(self.backend.confirm_calls, [])
        self.assertEqual(self.detail(intent["id"])["status"], "pending")

        # Un webhook valide suit et crédite une seule fois.
        valid = self.post_webhook(event, envoi="envoi-sig-3")
        self.assertEqual(valid.status_code, 200, valid.text)
        self.assertEqual(valid.json()["result"], "succeeded")
        self.assertEqual(len(self.backend.confirm_calls), 1)
        status = self.client.get("/status", headers=AUTH).json()
        # Les trois rejets portent le même corps : enregistrés sous la même
        # empreinte (dédupliqués) avec signature invalide.
        self.assertEqual(status["counts"]["webhooks"]["invalid"], 1)

    def test_vente_echouee_marks_deposit_failed_without_credit(self):
        intent = self.deposit_intent("tx_cp_echec")
        payload = {
            "evenement": "vente.echouee",
            "paiement": {
                "id": intent["providerRef"],
                "reference": intent["reference"],
                "montant": 2_748,
                "devise": "XOF",
                "statut": "echouee",
                "motif": "Solde insuffisant",
            },
        }
        response = self.post_webhook(payload, envoi="envoi-ech")
        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(response.json()["result"], "deposit_failed")
        detail = self.detail(intent["id"])
        self.assertEqual(detail["status"], "failed")
        self.assertEqual(detail["failureCode"], "provider_failed")
        self.assertEqual(detail["failureMessage"], "Solde insuffisant")
        self.assertEqual(detail["callbackStatus"], "none")
        self.assertEqual(self.backend.transactions["tx_cp_echec"]["status"], "pending")
        self.assertEqual(
            [tx for tx in self.backend.transactions.values() if tx["status"] == "completed"],
            [],
        )
        self.assertEqual(self.backend.confirm_calls, [])

    def test_test_event_is_accepted_and_deduplicated(self):
        payload = {"evenement": "test", "envoye_le": "2026-12-22T10:00:00.000Z"}
        first = self.post_webhook(payload, envoi="envoi-test-1")
        self.assertEqual(first.status_code, 200, first.text)
        self.assertEqual(first.json()["result"], "unknown_intent")
        replay = self.post_webhook(payload, envoi="envoi-test-1")
        self.assertEqual(replay.status_code, 200, replay.text)
        self.assertTrue(replay.json()["duplicate"])
        self.assertEqual(self.backend.confirm_calls, [])

    def test_webhook_unknown_or_missing_reference_is_safe(self):
        unknown = self.post_webhook(
            {
                "evenement": "vente.payee",
                "paiement": {
                    "id": "pay_inconnu",
                    "reference": "WL-DEP-INCONNU",
                    "montant": 2_748,
                    "devise": "XOF",
                    "statut": "reussi",
                },
            },
            envoi="envoi-inconnu",
        )
        self.assertEqual(unknown.status_code, 200, unknown.text)
        self.assertEqual(unknown.json()["result"], "unknown_intent")

        missing = self.post_webhook(
            {
                "evenement": "vente.payee",
                "paiement": {
                    "id": "pay_sans_ref",
                    "montant": 2_748,
                    "devise": "XOF",
                },
            },
            envoi="envoi-sans-ref",
        )
        self.assertEqual(missing.status_code, 200, missing.text)
        self.assertEqual(missing.json()["result"], "unknown_intent")
        self.assertEqual(self.backend.confirm_calls, [])

    def test_webhook_aliases_comptwa_pay_and_comptwa_accepted(self):
        intent = self.deposit_intent("tx_cp_alias")
        event = self.payment_payload(intent)
        response = self.post_webhook(
            event, envoi="envoi-alias-1", path="/webhooks/comptwa-pay"
        )
        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(response.json()["result"], "succeeded")
        self.assertEqual(self.backend.transactions["tx_cp_alias"]["status"], "completed")
        # Rejeu par l'autre alias : même événement dédupliqué.
        replay = self.post_webhook(
            event, envoi="envoi-alias-1", path="/webhooks/comptwa"
        )
        self.assertEqual(replay.status_code, 200, replay.text)
        self.assertTrue(replay.json()["duplicate"])
        self.assertEqual(len(self.backend.confirm_calls), 1)

    def test_webhook_unexpected_provider_404_unchanged(self):
        response = self.client.post(
            "/webhooks/inconnu", content=b"{}", headers={"content-type": "application/json"}
        )
        self.assertEqual(response.status_code, 404)

    # --- Rapprochement ------------------------------------------------------

    def test_reconcile_uses_status_endpoint_and_credits_once(self):
        intent = self.deposit_intent("tx_cp_reconcile")
        pid = intent["providerRef"]
        self.server.payments[pid]["statut"] = "reussi"
        response = self.client.post(f"/intents/{intent['id']}/reconcile", headers=AUTH)
        self.assertEqual(response.status_code, 200, response.text)
        detail = response.json()["intent"]
        self.assertEqual(detail["status"], "succeeded")
        self.assertEqual(detail["callbackStatus"], "delivered")
        self.assertEqual(self.backend.transactions["tx_cp_reconcile"]["status"], "completed")
        self.assertEqual(len(self.backend.confirm_calls), 1)
        self.assertEqual(self.backend.confirm_calls[0]["amountGNF"], 50_000)
        status_requests = self.server.requests_to("GET", f"{BASE_URL}/paiements/{pid}")
        self.assertTrue(status_requests)
        self.assertEqual(
            status_requests[-1].headers["authorization"], f"Bearer {FAKE_TEST_KEY}"
        )

        # Une fois final, le rapprochement ne rappelle plus le backend.
        again = self.client.post(f"/intents/{intent['id']}/reconcile", headers=AUTH)
        self.assertEqual(again.status_code, 200, again.text)
        self.assertEqual(again.json()["intent"]["status"], "succeeded")
        self.assertEqual(len(self.backend.confirm_calls), 1)

        # Variante d'enveloppe `donnees` pour GET /paiements/{id}.
        intent2 = self.deposit_intent("tx_cp_reconcile2")
        pid2 = intent2["providerRef"]
        self.server.payments[pid2]["statut"] = "reussi"
        self.server.routes[("GET", f"{BASE_URL}/paiements/{pid2}")] = (
            200,
            {"donnees": dict(self.server.payments[pid2])},
        )
        response2 = self.client.post(f"/intents/{intent2['id']}/reconcile", headers=AUTH)
        self.assertEqual(response2.status_code, 200, response2.text)
        self.assertEqual(response2.json()["intent"]["status"], "succeeded")
        self.assertEqual(self.backend.transactions["tx_cp_reconcile2"]["status"], "completed")

    def test_reconcile_expired_and_failed_statuses_without_credit(self):
        expired = self.deposit_intent("tx_cp_expire")
        self.server.payments[expired["providerRef"]]["statut"] = "expire"
        response = self.client.post(f"/intents/{expired['id']}/reconcile", headers=AUTH)
        self.assertEqual(response.status_code, 200, response.text)
        detail = response.json()["intent"]
        self.assertEqual(detail["status"], "expired")
        self.assertEqual(detail["failureCode"], "provider_expired")
        self.assertEqual(detail["callbackStatus"], "none")
        self.assertEqual(self.backend.transactions["tx_cp_expire"]["status"], "pending")
        self.assertEqual(self.backend.confirm_calls, [])

        failed = self.deposit_intent("tx_cp_failed_status")
        self.server.payments[failed["providerRef"]]["statut"] = "echouee"
        response2 = self.client.post(f"/intents/{failed['id']}/reconcile", headers=AUTH)
        self.assertEqual(response2.status_code, 200, response2.text)
        detail2 = response2.json()["intent"]
        self.assertEqual(detail2["status"], "failed")
        self.assertEqual(detail2["failureCode"], "provider_failed")
        self.assertEqual(self.backend.transactions["tx_cp_failed_status"]["status"], "pending")
        self.assertEqual(self.backend.confirm_calls, [])

    def test_reconcile_unknown_status_goes_manual_review(self):
        intent = self.deposit_intent("tx_cp_unknown")
        self.server.payments[intent["providerRef"]]["statut"] = "mystere"
        response = self.client.post(f"/intents/{intent['id']}/reconcile", headers=AUTH)
        self.assertEqual(response.status_code, 200, response.text)
        detail = response.json()["intent"]
        self.assertEqual(detail["status"], "manual_review")
        self.assertEqual(detail["failureCode"], "unknown_status")
        self.assertEqual(self.backend.confirm_calls, [])

    def test_reconcile_amount_mismatch_goes_manual_review(self):
        intent = self.deposit_intent("tx_cp_reconcile_mm")
        self.server.payments[intent["providerRef"]]["statut"] = "reussi"
        self.server.payments[intent["providerRef"]]["montant"] = 1_000
        response = self.client.post(f"/intents/{intent['id']}/reconcile", headers=AUTH)
        self.assertEqual(response.status_code, 200, response.text)
        detail = response.json()["intent"]
        self.assertEqual(detail["status"], "manual_review")
        self.assertEqual(detail["failureCode"], "amount_mismatch")
        self.assertEqual(self.backend.confirm_calls, [])
        self.assertEqual(self.backend.transactions["tx_cp_reconcile_mm"]["status"], "pending")

    def test_late_webhook_success_after_expiry_is_recovered(self):
        intent = self.deposit_intent("tx_cp_late")
        # Le lien ComptwaPay reste valable 24 h ; l'intention locale expire
        # après PAYMENTS_COLLECTION_TTL_SECONDS (1800 s par défaut).
        self.clock.advance(minutes=31)
        expired = self.client.post(f"/intents/{intent['id']}/reconcile", headers=AUTH)
        self.assertEqual(expired.status_code, 200, expired.text)
        self.assertEqual(expired.json()["intent"]["status"], "expired")

        response = self.post_webhook(
            self.payment_payload(intent), envoi="envoi-late-1"
        )
        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(response.json()["result"], "late_success_recovered")
        detail = self.detail(intent["id"])
        self.assertEqual(detail["status"], "succeeded")
        self.assertEqual(detail["callbackStatus"], "delivered")
        self.assertEqual(self.backend.transactions["tx_cp_late"]["status"], "completed")
        self.assertEqual(len(self.backend.confirm_calls), 1)
        event_names = [event["event"] for event in detail["events"]]
        self.assertIn("late_success_recovered", event_names)

    # --- Retraits, erreurs et configuration ---------------------------------

    def test_withdrawal_returns_payout_not_configured_and_stays_manual(self):
        self.backend.add_transaction("tx_cp_w", kind="withdrawal", amount_gnf=20_000)
        response = self.client.post(
            "/withdrawals",
            headers=AUTH,
            json={
                "transactionId": "tx_cp_w",
                "userId": "user_1",
                "amountGNF": 20_000,
                "phoneNumber": "620123456",
            },
        )
        self.assertEqual(response.status_code, 503, response.text)
        payload = response.json()
        self.assertEqual(payload["code"], "payout_not_configured")
        self.assertIn("Guinée", payload["error"])
        self.assertIn("manuel", payload["error"])
        self.assertEqual(self.server.requests, [])
        self.assertEqual(self.backend.transactions["tx_cp_w"]["status"], "pending")
        self.assertEqual(self.backend.cancel_calls, [])
        listing = self.client.get("/intents", headers=AUTH).json()
        self.assertEqual(listing["total"], 0)

        status = self.client.get("/status", headers=AUTH).json()
        self.assertTrue(status["ready"])
        self.assertTrue(status["providerConfigured"])
        self.assertFalse(status["payoutConfigured"])
        self.assertEqual(status["provider"], "comptwapay")
        self.assertEqual(status["mode"], "test")
        self.assertEqual(status["currency"], "GNF")
        self.assertIsNone(status["float"])
        text = json.dumps(status)
        self.assertNotIn(FAKE_TEST_KEY, text)
        self.assertNotIn(WEBHOOK_SECRET, text)

        health = self.client.get("/health").json()
        self.assertEqual(health["provider"], "comptwapay")
        self.assertEqual(health["mode"], "test")
        self.assertNotIn(FAKE_TEST_KEY, json.dumps(health))

    def test_deposit_provider_rejection_marks_failed_without_credit(self):
        self.server.create_status = 400
        self.server.create_error = {"erreur": "montant invalide"}
        response = self.deposit("tx_cp_rejet")
        self.assertEqual(response.status_code, 200, response.text)
        intent = response.json()["intent"]
        self.assertEqual(intent["status"], "failed")
        self.assertEqual(intent["failureCode"], "provider_rejected")
        self.assertIn("montant invalide", intent["failureMessage"])
        self.assertEqual(intent["callbackStatus"], "none")
        self.assertEqual(self.backend.transactions["tx_cp_rejet"]["status"], "pending")
        self.assertEqual(self.backend.confirm_calls, [])
        self.assertNotIn(FAKE_TEST_KEY, response.text)

    def test_deposit_below_comptwapay_minimum_fails_without_creation_call(self):
        response = self.deposit("tx_cp_petit", amount=500)
        self.assertEqual(response.status_code, 200, response.text)
        intent = response.json()["intent"]
        self.assertEqual(intent["status"], "failed")
        self.assertEqual(intent["failureCode"], "amount_out_of_range")
        self.assertEqual(self.server.create_requests(), [])
        self.assertEqual(self.backend.transactions["tx_cp_petit"]["status"], "pending")
        self.assertEqual(self.backend.confirm_calls, [])

    def test_deposit_rate_unavailable_fails_without_credit(self):
        self.server.rates_status = 503
        response = self.deposit("tx_cp_taux")
        self.assertEqual(response.status_code, 200, response.text)
        intent = response.json()["intent"]
        self.assertEqual(intent["status"], "failed")
        self.assertEqual(intent["failureCode"], "provider_rate_unavailable")
        self.assertEqual(self.server.create_requests(), [])
        self.assertEqual(self.backend.confirm_calls, [])

    def test_unconfigured_service_refuses_operations_with_503(self):
        def make_client(config: PaymentConfig):
            storage = PaymentStorage(":memory:")
            backend = FakeBackend()
            provider = ComptwaPayProvider(
                config,
                transport=self.server.transport(),
                wall_clock=lambda: WALL,
            )
            service = PaymentService(
                storage=storage,
                provider=provider,
                backend=backend,
                config=config,
                clock=Clock(),
            )
            app = create_app(
                config=config,
                storage=storage,
                provider=provider,
                backend=backend,
                service=service,
                start_loop=False,
            )
            return TestClient(app, raise_server_exceptions=False), storage, backend

        # Clé de test sans opt-in : mode « test » mais non configuré.
        config = comptwa_config(allow_comptwapay_test=False)
        client, storage, backend = make_client(config)
        try:
            status = client.get("/status", headers=AUTH).json()
            self.assertFalse(status["ready"])
            self.assertFalse(status["providerConfigured"])
            self.assertIn("COMPTWAPAY_ALLOW_TEST", status["providerMissing"])
            self.assertEqual(status["mode"], "test")
            self.assertNotIn(FAKE_TEST_KEY, json.dumps(status))
            self.assertEqual(client.get("/health").json()["mode"], "test")
            backend.add_transaction("tx_cp_no", amount_gnf=50_000)
            response = client.post(
                "/deposits",
                headers=AUTH,
                json={
                    "transactionId": "tx_cp_no",
                    "userId": "user_1",
                    "amountGNF": 50_000,
                    "phoneNumber": "620123456",
                },
            )
            self.assertEqual(response.status_code, 503, response.text)
            body = response.json()
            self.assertEqual(body["code"], "provider_not_configured")
            self.assertIn("COMPTWAPAY_ALLOW_TEST", body["missing"])
            self.assertEqual(self.server.requests, [])
            self.assertEqual(backend.confirm_calls, [])
        finally:
            storage.close()

        # Aucune clé / aucun secret : variables manquantes listées.
        empty = make_config(provider="comptwapay")
        client2, storage2, _ = make_client(empty)
        try:
            status2 = client2.get("/status", headers=AUTH).json()
            self.assertFalse(status2["ready"])
            self.assertFalse(status2["providerConfigured"])
            self.assertIn("COMPTWAPAY_API_KEY", status2["providerMissing"])
            self.assertIn("COMPTWAPAY_WEBHOOK_SECRET", status2["providerMissing"])
            self.assertEqual(status2["mode"], "live")
        finally:
            storage2.close()


if __name__ == "__main__":
    unittest.main()
