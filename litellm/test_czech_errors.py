"""What a person sees when LiteLLM rejects a request, tested at the hook LiteLLM calls for it.

Runs inside the LiteLLM image from docker-compose.yml (scripts/check-czech-errors.sh), so a new LiteLLM
version that changes its exception classes fails here before it reaches the server. Standard library
only: the image has no pytest. No network (the fake provider listens on 127.0.0.1), no database, free.
"""

import asyncio
import json
import re
import threading
import unittest
from datetime import datetime
from http.server import BaseHTTPRequestHandler, HTTPServer

import httpx
import litellm
from fastapi import HTTPException

from czech_errors import czech_errors, czech_message

EMAIL = "ucitel@skolagaudi.cz"
FORBIDDEN = httpx.Response(403, request=httpx.Request("POST", "https://provider"))


def rejected(exc: Exception) -> HTTPException:
    """The answer Open WebUI gets for a request LiteLLM rejected with exc."""
    return asyncio.run(czech_errors.async_post_call_failure_hook({}, exc, None))


def code_of(detail: str) -> str | None:
    """"… (kód: rozpocet)" -> "rozpocet"; the code is how the admin finds the error in the LiteLLM log."""
    found = re.search(r"\(kód: ([a-z-]+)\)$", detail)
    return found.group(1) if found else None


def personal_budget(max_budget: float) -> litellm.BudgetExceededError:
    return litellm.BudgetExceededError(
        current_cost=max_budget + 0.2, max_budget=max_budget, entity_type="end_user", entity_id=EMAIL
    )


class ProviderErrors(unittest.TestCase):
    CASES = [
        ("pretizeno", litellm.ServiceUnavailableError("unavailable", "anthropic", "claude")),
        ("pretizeno", litellm.InternalServerError("AnthropicException - Overloaded", "anthropic", "claude")),
        ("cas", litellm.Timeout("timed out", "claude", "anthropic")),
        ("dlouha-konverzace", litellm.ContextWindowExceededError("prompt is too long", "claude", "anthropic")),
        ("odmitnuto", litellm.ContentPolicyViolationError("blocked", "claude", "anthropic")),
        ("nastaveni", litellm.AuthenticationError("invalid x-api-key", "anthropic", "claude")),
        ("nastaveni", litellm.PermissionDeniedError("no access", "anthropic", "claude", FORBIDDEN)),
        ("nastaveni", litellm.NotFoundError("model not found", "claude", "anthropic")),
        ("jina", litellm.BadRequestError("max_tokens is too large", "claude", "anthropic")),
        ("jina", litellm.APIConnectionError("connection reset", "anthropic", "claude")),
        ("jina", ValueError("anything else")),
    ]

    def test_every_kind_of_provider_error_gets_a_czech_message_with_its_code(self):
        for code, exc in self.CASES:
            with self.subTest(error=type(exc).__name__, code=code):
                self.assertEqual(code_of(rejected(exc).detail), code)


CREDIT_MESSAGE = "AI chat má vyčerpaný kredit u poskytovatele. Dej vědět správci. (kód: kredit)"
LIMIT_MESSAGE = "Poskytovatel AI teď požadavky odmítá kvůli limitu. Když to přetrvá, dej vědět správci. (kód: limit)"


class FakeProvider:
    """A provider on 127.0.0.1 that answers every request with the status, headers and body set last.

    LiteLLM itself calls it and turns the answer into its exception, so the tests see exactly what the
    server sees: e.g. Anthropic's retry-after ends up in litellm_response_headers, not on the response.
    """

    def __init__(self):
        provider = self
        self.answer = (500, {}, {})

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                self.rfile.read(int(self.headers.get("Content-Length", 0)))
                status, headers, body = provider.answer
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                for name, value in headers.items():
                    self.send_header(name, value)
                self.end_headers()
                self.wfile.write(json.dumps(body).encode())

            def log_message(self, *args):
                pass

        self.server = HTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.server.server_address[1]}"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def close(self):
        self.server.shutdown()
        self.server.server_close()

    def refusal(self, call: str, status: int, body: dict, headers: dict | None = None) -> Exception:
        """The exception LiteLLM raises when this provider answers a chat or image request like this."""
        self.answer = (status, headers or {}, body)
        try:
            if call == "anthropic":
                litellm.completion(model="anthropic/claude-haiku-4-5", api_base=self.url, api_key="sk-ant-api03-test",
                                   messages=[{"role": "user", "content": "ahoj"}], max_retries=0, num_retries=0, timeout=10)
            elif call == "gemini-chat":
                litellm.completion(model="gemini/gemini-2.5-flash", api_base=self.url, api_key="AIzaTest",
                                   messages=[{"role": "user", "content": "ahoj"}], num_retries=0, timeout=10)
            else:
                litellm.image_generation(model="gemini/gemini-3.1-flash-image", prompt="jablko", api_base=self.url,
                                         api_key="AIzaTest", num_retries=0, timeout=10)
        except Exception as exc:  # noqa: BLE001  # the exception is what the test is about
            return exc
        raise AssertionError(f"LiteLLM raised nothing for a {status} answer")


def anthropic_error(message: str, kind: str = "invalid_request_error", details: dict | None = None) -> dict:
    error = {"type": kind, "message": message}
    if details:
        error["details"] = details
    return {"type": "error", "error": error, "request_id": "req_test"}


def gemini_error(code: int, message: str, status: str, details: list | None = None) -> dict:
    return {"error": {"code": code, "message": message, "status": status, "details": details or []}}


def gemini_quota(quota_id: str, retry_delay: str) -> list:
    return [
        {"@type": "type.googleapis.com/google.rpc.QuotaFailure", "violations": [
            {"quotaMetric": "generativelanguage.googleapis.com/generate_content_free_tier_requests", "quotaId": quota_id}]},
        {"@type": "type.googleapis.com/google.rpc.RetryInfo", "retryDelay": retry_delay},
    ]


REGAIN = "You will regain access on 2027-01-01 at 00:00 UTC."
GEMINI_QUOTA = (
    "You exceeded your current quota, please check your plan and billing details. For more information on this "
    "error, head to: https://ai.google.dev/gemini-api/docs/rate-limits. To monitor your current usage, head to: "
    "https://ai.dev/rate-limit. \n* Quota exceeded for metric: "
    "generativelanguage.googleapis.com/generate_content_free_tier_requests, limit: {limit}, model: {model}\n"
    "Please retry in {retry}."
)
GEMINI_SPEND_CAP = (
    "Your project has exceeded its monthly spending cap. Please go to AI Studio at https://ai.studio/spend to manage "
    "your project spend cap. Learn more at https://ai.google.dev/gemini-api/docs/billing#project-spend-caps."
)

# The providers' own answers when they refuse for money: (call, status, body, headers).
MONEY = {
    "Anthropic: credit balance too low": ("anthropic", 400, anthropic_error(
        "Your credit balance is too low to access the Anthropic API. Please go to Plans & Billing to upgrade or "
        "purchase credits."), None),
    "Anthropic: workspace spend limit": ("anthropic", 400, anthropic_error(
        f"You have reached your specified workspace API usage limits. {REGAIN}"), None),
    "Anthropic: organization spend limit": ("anthropic", 400, anthropic_error(
        f"You have reached your specified API usage limits. {REGAIN}"), None),
    # A 429 with a retry-after, like a rate limit, but the wait is until next month.
    "Anthropic: tier's monthly threshold": ("anthropic", 429, anthropic_error(
        "You have reached your API usage limits: your organization has crossed its monthly API usage threshold, set "
        f"based on your organization's API tier. {REGAIN}", "rate_limit_error",
        {"error_code": "enforced_spend_limit_reached"}), {"retry-after": "1555200"}),
    "Anthropic: billing error 402": ("anthropic", 402, anthropic_error("Billing error", "billing_error"), None),
    "Gemini: prepayment credits depleted 402": ("gemini-image", 402, gemini_error(
        402, "Your prepayment credits are depleted.", "PAYMENT_REQUIRED"), None),
    "Gemini: monthly spend cap": ("gemini-image", 429, gemini_error(429, GEMINI_SPEND_CAP, "RESOURCE_EXHAUSTED"), None),
    # Says "retry", but limit 0: the project is on the free tier, which has no image model, until billing is on.
    "Gemini: free tier without the model (limit 0)": ("gemini-image", 429, gemini_error(
        429, GEMINI_QUOTA.format(limit=0, model="gemini-3.1-flash-image", retry="10.2s"), "RESOURCE_EXHAUSTED",
        gemini_quota("GenerateRequestsPerDayPerProjectPerModel-FreeTier", "10s")), None),
}

# The providers' own answers when a moment later the same request goes through.
TEMPORARY = {
    "Anthropic: overloaded 529": ("anthropic", 529, anthropic_error("Overloaded", "overloaded_error"), None),
    "Anthropic: unavailable 503": ("anthropic", 503, anthropic_error("Service unavailable", "api_error"), None),
    "Anthropic: rate limit with retry-after": ("anthropic", 429, anthropic_error(
        "This request would exceed the rate limit for your organization of 50 input tokens per minute. For "
        "details, refer to: https://docs.claude.com/en/api/rate-limits.", "rate_limit_error"), {"retry-after": "20"}),
    "Gemini: requests per minute": ("gemini-chat", 429, gemini_error(
        429, GEMINI_QUOTA.format(limit=15, model="gemini-2.5-flash", retry="20s"), "RESOURCE_EXHAUSTED",
        gemini_quota("GenerateRequestsPerMinutePerProjectPerModel-FreeTier", "20s")), None),
}


class ProviderRefusals(unittest.TestCase):
    """"Přetížený" only when trying again soon helps; when the provider wants money, the admin must act;
    any other limit gets a neutral message that sends people to the admin only when it lasts."""

    @classmethod
    def setUpClass(cls):
        litellm.suppress_debug_info = True
        cls.provider = FakeProvider()

    @classmethod
    def tearDownClass(cls):
        cls.provider.close()

    def test_a_provider_refusing_for_money_shows_the_credit_message(self):
        for name, (call, status, body, headers) in MONEY.items():
            with self.subTest(name):
                exc = self.provider.refusal(call, status, body, headers)
                self.assertEqual(rejected(exc).detail, CREDIT_MESSAGE)

    def test_an_overloaded_or_briefly_rate_limited_provider_shows_overloaded(self):
        for name, (call, status, body, headers) in TEMPORARY.items():
            with self.subTest(name):
                exc = self.provider.refusal(call, status, body, headers)
                self.assertEqual(code_of(rejected(exc).detail), "pretizeno")

    def test_a_429_that_shows_neither_money_nor_a_short_limit_shows_the_neutral_limit_message(self):
        exc = litellm.RateLimitError("rate limited", "anthropic", "claude")
        self.assertEqual(rejected(exc).detail, LIMIT_MESSAGE)

    def test_a_daily_quota_shows_the_neutral_limit_message_although_it_says_retry_in_seconds(self):
        # Gemini's per-day quota: limit above 0 (so not the free tier without the model), no spending cap, and a
        # "retry in" of seconds that does not help until the day ends.
        body = gemini_error(
            429, GEMINI_QUOTA.format(limit=250, model="gemini-2.5-flash", retry="48.9s"), "RESOURCE_EXHAUSTED",
            gemini_quota("GenerateRequestsPerDayPerProjectPerModel-FreeTier", "48s"))
        exc = self.provider.refusal("gemini-chat", 429, body)
        self.assertEqual(rejected(exc).detail, LIMIT_MESSAGE)


class Budgets(unittest.TestCase):
    def test_a_person_over_budget_learns_how_much_they_used_without_their_email(self):
        detail = rejected(personal_budget(5)).detail
        self.assertIn("Tvůj rozpočet na AI chat je vyčerpaný", detail)
        self.assertIn("využitý celých 5 $", detail)
        self.assertEqual(code_of(detail), "rozpocet")
        self.assertNotIn(EMAIL, detail)

    def test_a_budget_with_cents_is_written_with_a_czech_decimal_comma(self):
        _, text = czech_message(personal_budget(7.5))
        self.assertIn("využitý celých 7,50 $", text)

    def test_the_message_says_on_which_day_the_budget_resets(self):
        _, text = czech_message(personal_budget(5), reset_at=datetime(2026, 12, 1))
        self.assertIn("Rozpočet se obnoví 1. 12. 2026.", text)

    def test_when_the_school_budget_runs_out_people_are_sent_to_the_admin(self):
        exc = litellm.BudgetExceededError(current_cost=101, max_budget=100, entity_type="key", entity_id="hash")
        detail = rejected(exc).detail
        self.assertIn("vyčerpaný rozpočet celé školy", detail)
        self.assertEqual(code_of(detail), "rozpocet-skoly")


if __name__ == "__main__":
    unittest.main()
