#!/usr/bin/env bash
# Smoke checks against the running stack, through the ports people actually use.
# Usage: scripts/smoke.sh   (free: nothing reaches a provider; a real answer is tried by hand, see the guide)
# Exit code is non-zero on the first failing check.
set -euo pipefail
. "$(dirname "$0")/test-lib.sh"
readonly TERMINAL_ID="open-terminal"
readonly TERMINAL_COMMAND='{"command":"echo smoke-terminal-ok"}'

readonly ONE_SHOT_SERVICES="db-init"

# Checks every long-running service the compose file defines, so a stopped one fails too.
check_all_services_healthy() {
  local service health unhealthy=""
  for service in $(compose config --services); do
    case " $ONE_SHOT_SERVICES " in *" $service "*) continue ;; esac
    health=$(compose ps --format '{{.Health}}' "$service" 2>/dev/null)
    [ "$health" = "healthy" ] || unhealthy="$unhealthy $service(${health:-not running})"
  done
  [ -z "$unhealthy" ] || fail "services not healthy:$unhealthy"
  pass "all services healthy"
}

# Caddy is the only way in: it adds the security headers, so their presence proves the route.
check_openwebui_is_served_through_caddy() {
  local headers
  headers=$(curl -sS -o /dev/null -D - --max-time 10 "$OPENWEBUI_URL/health" 2>/dev/null || true)
  grep -q '^HTTP/[0-9.]* 200' <<<"$headers" || fail "Open WebUI is not reachable at $OPENWEBUI_URL"
  grep -qi '^x-content-type-options: nosniff' <<<"$headers" || fail "$OPENWEBUI_URL is not served through Caddy (no security headers)"
  pass "Open WebUI is served through Caddy at $OPENWEBUI_URL"
}

# Chat answers stream over a WebSocket; the proxy must pass the upgrade through.
check_websocket_passes_through_caddy() {
  local status
  status=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 \
    -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' \
    -H "Sec-WebSocket-Key: $(openssl rand -base64 16)" \
    "$OPENWEBUI_URL/ws/socket.io/?EIO=4&transport=websocket" 2>/dev/null || true)
  [ "$status" = "101" ] || fail "WebSocket upgrade through $OPENWEBUI_URL returned $status, expected 101"
  pass "chat streaming (WebSocket) passes through Caddy"
}

# Who else may use the terminal is the admin's configuration; the admin must always have it.
check_admin_runs_commands_in_the_terminal() {
  local terminals output
  terminals=$(openwebui_admin GET /api/v1/machines/ | jq -r '.[].id' | xargs)
  grep -qw -- "$TERMINAL_ID" <<<"$terminals" || fail "admin does not see the terminal $TERMINAL_ID (sees: [$terminals])"
  output=$(openwebui_admin POST "/api/v1/machines/$TERMINAL_ID/execute?wait=10" "$TERMINAL_COMMAND" 2>&1 || true)
  grep -q "smoke-terminal-ok" <<<"$output" || fail "admin cannot run a command in the terminal: $(head -c 300 <<<"$output")"
  pass "an admin runs commands in the terminal through Open WebUI"
}

# One staff account for two facts. Which models staff see is the admin's configuration; only the default
# one must be there, otherwise nobody can chat (checked as a regular user, since admins see every model).
# Then the same person goes over budget. Free: the budget check runs before any provider call, and a
# blocked request also proves that Open WebUI forwards the user's e-mail, since LiteLLM finds the budget by it.
check_staff_member() {
  local email default offered
  default=$(openwebui_admin GET /api/v1/configs/models | jq -r '.DEFAULT_MODELS // empty' | cut -d, -f1)
  [ -n "$default" ] || fail "Open WebUI has no default model"
  email=$(unique_smoke_email)
  create_temporary_staff_user "$email"
  offered=$(api_request "$TEMP_USER_TOKEN" GET "$OPENWEBUI_URL/api/models" | jq -r '.data[].id' | xargs)
  grep -qw -- "$default" <<<"$offered" || fail "a staff member cannot use the default model $default (sees: $offered)"
  pass "a staff member can use the default model $default"
  create_temporary_customer "$email" 6
  assert_blocked_by_budget /api/chat/completions "$SMALL_CHAT" "$email"
  pass "a user over budget is blocked in Open WebUI with a Czech message"
}

assert_blocked_by_budget() {
  local path=$1 request=$2 email=$3 response
  response=$(api_request "$TEMP_USER_TOKEN" POST "$OPENWEBUI_URL$path" "$request" 2>/dev/null || true)
  assert_personal_budget_message "$response" "$email"
}

# Only school accounts sign in with Google, straight in as staff (no approval); the admin gets into
# the same account by e-mail. The password form is hidden exactly when bootstrap says it should be.
check_sign_in_with_school_google() {
  local oauth role public
  oauth=$(openwebui_admin GET /api/v1/auths/admin/config/oauth)
  jq -e --arg d "$SCHOOL_EMAIL_DOMAIN" '.ENABLE_OAUTH_SIGNUP and .OAUTH_MERGE_ACCOUNTS_BY_EMAIL and .OAUTH_ALLOWED_DOMAINS == $d' \
    <<<"$oauth" >/dev/null || fail "Google sign-in is not limited to @$SCHOOL_EMAIL_DOMAIN: $(jq -c '{ENABLE_OAUTH_SIGNUP, OAUTH_MERGE_ACCOUNTS_BY_EMAIL, OAUTH_ALLOWED_DOMAINS}' <<<"$oauth")"
  role=$(openwebui_admin GET /api/v1/auths/admin/config | jq -r .DEFAULT_USER_ROLE)
  [ "$role" = user ] || fail "new people from Google get role $role, expected user"
  pass "Google sign-in lets in only @$SCHOOL_EMAIL_DOMAIN, straight in as staff"
  public=$(curl -sS --max-time 10 "$OPENWEBUI_URL/api/config")
  if [ "$(login_form_visible)" = false ]; then
    jq -e '.oauth.providers.google and (.features.enable_login_form | not)' <<<"$public" >/dev/null \
      || fail "the sign-in page should show only Google: $(jq -c '{oauth, login_form: .features.enable_login_form}' <<<"$public")"
    pass "the sign-in page offers only Google"
  else
    jq -e '.features.enable_login_form' <<<"$public" >/dev/null || fail "the password form is hidden although Google sign-in is not set up"
    pass "the sign-in page keeps the password form (Google sign-in not set up in .env)"
  fi
}

run_free_checks() {
  check_all_services_healthy
  check_openwebui_is_served_through_caddy
  check_websocket_passes_through_caddy
  check_admin_runs_commands_in_the_terminal
  check_staff_member
  check_sign_in_with_school_google
}

main() {
  [ $# -eq 0 ] || fail "usage: scripts/smoke.sh (no options; a real answer and image are tried by hand, docs/nasazeni.html)"
  require_tools docker curl jq openssl
  load_env
  run_free_checks
}

main "$@"
