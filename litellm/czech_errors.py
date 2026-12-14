"""Czech messages for the errors a staff member sees in Open WebUI.

LiteLLM calls the failure hook for every rejected request, including budget checks during
authentication. The hook replaces the English message, which can hold the person's e-mail and
LiteLLM internals, with a Czech sentence and a short code the admin can find in the LiteLLM log.
The original exception is still logged by LiteLLM unchanged.

A provider that refuses for money ("kredit": credit used up, spend limit or cap reached) must not look like
a provider that is merely busy ("pretizeno"): the first needs the admin, the second passes by itself.
A 429 that shows neither (a daily quota, say) gets the neutral "limit".
"""

import re
from datetime import datetime

from fastapi import HTTPException
import litellm
from litellm._logging import verbose_proxy_logger
from litellm.integrations.custom_logger import CustomLogger

PERSONAL_BUDGET = "rozpocet"
SCHOOL_BUDGET = "rozpocet-skoly"

# The school's budget sits on the key Open WebUI uses (scripts/bootstrap.sh).
SCHOOL_BUDGET_ENTITY = "key"

# Code -> text. The personal budget message is built in personal_budget_message(), it has a date.
MESSAGES = {
    SCHOOL_BUDGET: "AI chat má tento měsíc vyčerpaný rozpočet celé školy. Dej vědět správci.",
    "pretizeno": "Model je teď přetížený. Zkus to za chvíli znovu.",
    "kredit": "AI chat má vyčerpaný kredit u poskytovatele. Dej vědět správci.",
    "limit": "Poskytovatel AI teď požadavky odmítá kvůli limitu. Když to přetrvá, dej vědět správci.",
    "cas": "Odpověď trvala příliš dlouho. Zkus to znovu, případně kratší dotaz.",
    "dlouha-konverzace": "Konverzace je na model moc dlouhá. Začni nový chat.",
    "odmitnuto": "Poskytovatel tento dotaz odmítl zpracovat.",
    "nastaveni": "Chyba v nastavení AI chatu. Dej vědět správci.",
    "jina": "Něco se nepovedlo. Zkus to znovu, a když to nepomůže, dej vědět správci.",
}
OVERLOADED_STATUSES = {503, 529}
RATE_LIMIT_STATUS = 429
PAYMENT_REQUIRED_STATUS = 402
SETTINGS_STATUSES = {401, 403, 404}

# Texts (lower case) with which the providers say they refuse for money. Each with the provider's own wording.
MONEY_SIGNALS = (
    "credit balance is too low",  # Anthropic: prepaid credit is used up (a 400, not a 402)
    "specified workspace api usage limits",  # Anthropic: the spend limit of the workspace (a 400)
    "specified api usage limits",  # Anthropic: the spend limit of the organization (a 400)
    "enforced_spend_limit_reached",  # Anthropic: a 429 with a retry-after, but the wait is until next month
    "contract_spend_limit_reached",  # Anthropic: the same for a contract limit
    "billing_error",  # Anthropic: error type of a 402
    "spending cap",  # Gemini: the project's monthly spend cap
)
FREE_TIER_WITHOUT_QUOTA = re.compile(r"free_tier.*limit: 0\b|limit: 0\b.*free_tier", re.DOTALL)  # Gemini: no billing yet
# Gemini names its per-minute quotas "...PerMinute...": a minute later the request goes through.
PER_MINUTE_SIGNALS = ("perminute", "per minute")


def format_usd(amount: float) -> str:
    """5.0 -> "5 $", 7.5 -> "7,50 $" (Czech decimal comma)."""
    if float(amount).is_integer():
        return f"{int(amount)} $"
    return f"{amount:.2f}".replace(".", ",") + " $"


def format_day(moment: datetime) -> str:
    """Budgets reset at midnight UTC, so the UTC day is also the Prague day: "1. 12. 2026"."""
    return f"{moment.day}. {moment.month}. {moment.year}"


def personal_budget_message(max_budget: float, reset_at: datetime | None) -> str:
    reset = f"Rozpočet se obnoví {format_day(reset_at)}. " if reset_at else ""
    return (
        "Tvůj rozpočet na AI chat je vyčerpaný. "
        f"Za posledních 30 dní je využitý celých {format_usd(max_budget)}. "
        f"{reset}Pokud potřebuješ víc dřív, napiš správci."
    )


def is_personal_budget(exc: Exception) -> bool:
    return isinstance(exc, litellm.BudgetExceededError) and getattr(exc, "entity_type", None) == "end_user"


def czech_message(exc: Exception, reset_at: datetime | None = None) -> tuple[str, str]:
    """Returns (code, Czech text) for any error a person can see."""
    if is_personal_budget(exc):
        return PERSONAL_BUDGET, personal_budget_message(exc.max_budget, reset_at)
    if isinstance(exc, litellm.BudgetExceededError) and getattr(exc, "entity_type", None) == SCHOOL_BUDGET_ENTITY:
        return SCHOOL_BUDGET, MESSAGES[SCHOOL_BUDGET]
    code = error_code(exc)
    return code, MESSAGES[code]


def status_of(exc: Exception) -> int | None:
    for attribute in ("status_code", "code"):
        try:
            return int(getattr(exc, attribute, None))
        except (TypeError, ValueError):
            continue
    return None


def error_text(exc: Exception) -> str:
    return str(getattr(exc, "message", exc)).lower()


def response_headers(exc: Exception) -> dict[str, str]:
    """LiteLLM keeps the provider's headers in litellm_response_headers, not always on the response."""
    headers = getattr(exc, "litellm_response_headers", None) or getattr(getattr(exc, "response", None), "headers", None)
    return {str(name).lower(): value for name, value in (headers or {}).items()}


def is_out_of_credit(exc: Exception, status: int | None, text: str) -> bool:
    """The provider wants money, so trying again later does not help until the admin acts."""
    return (
        status == PAYMENT_REQUIRED_STATUS
        or isinstance(exc, litellm.PaymentRequiredError)
        or any(signal in text for signal in MONEY_SIGNALS)
        or bool(FREE_TIER_WITHOUT_QUOTA.search(text))
    )


def is_overloaded(exc: Exception, status: int | None, text: str) -> bool:
    return isinstance(exc, litellm.ServiceUnavailableError) or status in OVERLOADED_STATUSES or "overloaded" in text


def is_rate_limit(exc: Exception, status: int | None) -> bool:
    return isinstance(exc, litellm.RateLimitError) or status == RATE_LIMIT_STATUS


def is_temporary_rate_limit(exc: Exception, text: str) -> bool:
    """A 429 that says it passes: a retry-after header or a per-minute quota."""
    return "retry-after" in response_headers(exc) or any(signal in text for signal in PER_MINUTE_SIGNALS)


def error_code(exc: Exception) -> str:
    """Subclasses first: ContextWindowExceeded and ContentPolicyViolation are BadRequestErrors.

    Money before overloaded: some providers refuse for money with a 429 that looks like a rate limit.
    Any other 429 says neither, so it gets the neutral "limit".
    """
    text = error_text(exc)
    status = status_of(exc)
    if isinstance(exc, litellm.ContextWindowExceededError):
        return "dlouha-konverzace"
    if isinstance(exc, litellm.ContentPolicyViolationError):
        return "odmitnuto"
    if isinstance(exc, litellm.Timeout):
        return "cas"
    if is_out_of_credit(exc, status, text):
        return "kredit"
    if is_overloaded(exc, status, text):
        return "pretizeno"
    if is_rate_limit(exc, status):
        return "pretizeno" if is_temporary_rate_limit(exc, text) else "limit"
    if isinstance(exc, (litellm.AuthenticationError, litellm.PermissionDeniedError, litellm.NotFoundError)) \
            or status in SETTINGS_STATUSES or "invalid model name" in text:
        return "nastaveni"
    return "jina"


async def personal_budget_reset_at(end_user_id: str | None) -> datetime | None:
    """The reset date of the person's budget: their own budget, else the default staff budget.

    Reads LiteLLM's database through the proxy's own client. If that ever fails (e.g. after an
    upgrade), the message goes out without the date; scripts/smoke.sh fails on exactly that.
    """
    from litellm.proxy.proxy_server import prisma_client

    if prisma_client is None or not end_user_id:
        return None
    end_user = await prisma_client.db.litellm_endusertable.find_unique(where={"user_id": end_user_id})
    budget_id = (end_user.budget_id if end_user else None) or litellm.max_end_user_budget_id
    if not budget_id:
        return None
    budget = await prisma_client.db.litellm_budgettable.find_unique(where={"budget_id": budget_id})
    return budget.budget_reset_at if budget else None


def with_code(code: str, text: str) -> str:
    return f"{text} (kód: {code})"


class CzechErrors(CustomLogger):
    async def async_post_call_failure_hook(
        self, request_data, original_exception, user_api_key_dict, traceback_str=None
    ):
        reset_at = None
        if is_personal_budget(original_exception):
            try:
                reset_at = await personal_budget_reset_at(getattr(original_exception, "entity_id", None))
            except Exception:  # noqa: BLE001  # the message must go out even if the lookup breaks
                verbose_proxy_logger.exception("czech_errors: could not look up when the budget resets")
        code, text = czech_message(original_exception, reset_at)
        status = status_of(original_exception) or 500
        return HTTPException(status_code=status, detail=with_code(code, text))


czech_errors = CzechErrors()
