#!/usr/bin/env bash
# Runs the command of the guide's step "Vyměň klíč poskytovatele" (docs/nasazeni.html) in a clean Ubuntu 24.04,
# the server's userland, once for each answer a person can give, against a sample .env and a docker that only
# records its arguments. A good key replaces only its own line and recreates litellm; an empty key, a key of the
# other provider or an unknown key name leaves .env as it was and docker untouched. When litellm does not come up
# with the new key, the command does not report success and warns that the old key must stay. The person pastes
# the command into their SSH session, so it must never exit that shell. Free; needs docker, not the stack.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/guide-lib.sh"

readonly STEP_TITLE="Vyměň klíč poskytovatele"
readonly SERVER_IMAGE="ubuntu:24.04"
# Printed by the session after the command: missing means the command closed the person's shell.
readonly STILL_THERE="check-key-swap: the shell is still there"
# Printed by the session right after the command: the exit status of the pasted block ($?).
readonly STATUS_LINE="check-key-swap: status"
# Printed by the docker stub, so the output shows when docker ran.
readonly DOCKER_RAN="check-key-swap: docker ran"
readonly NEW_ANTHROPIC="sk-ant-api03-check-key-swap-new"
readonly NEW_GEMINI="AIzaCheckKeySwapNew"

WORK=""

# Made-up values only, tagged check-key-swap.
sample_env() {
  printf '%s\n' \
    "# check-key-swap sample" \
    "LITELLM_MASTER_KEY=sk-check-key-swap-master" \
    "ANTHROPIC_API_KEY=sk-ant-api03-check-key-swap-old" \
    "GEMINI_API_KEY=AIzaCheckKeySwapOld" \
    "WEBUI_URL=https://ai.skolagaudi.cz"
}

# One case: its own server home with the sample .env, the person's answers on stdin; a third argument
# "docker-fails" makes docker exit non-zero there, like a compose that cannot start litellm.
prepare_case() {
  local name=$1 answers=$2
  mkdir -p "$WORK/$name/home/gaudi-ai-chat"
  [ "${3:-}" != docker-fails ] || : > "$WORK/$name/docker-fails"
  sample_env > "$WORK/$name/home/gaudi-ai-chat/.env"
  cp "$WORK/$name/home/gaudi-ai-chat/.env" "$WORK/$name/env.before"
  printf '%s' "$answers" > "$WORK/$name/answers"
}

# Runs the step once per case in one container, as the host user so the work dir stays removable.
run_cases() {
  local step=$1
  mkdir -p "$WORK/bin"
  cat > "$WORK/bin/docker" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$DOCKER_LOG"
echo "$DOCKER_RAN" >&2
[ -z "$DOCKER_FAILS" ] || { echo "Error response from daemon: check-key-swap: litellm did not start" >&2; exit 1; }
STUB
  chmod +x "$WORK/bin/docker"
  printf '%s\n' "$step" > "$WORK/step.sh"
  docker run --rm --user "$(id -u):$(id -g)" -v "$WORK:/work" \
    -e STILL_THERE="$STILL_THERE" -e STATUS_LINE="$STATUS_LINE" -e DOCKER_RAN="$DOCKER_RAN" \
    "$SERVER_IMAGE" bash -c '
for dir in /work/*/home; do
  case_dir=${dir%/home}
  fails=""; [ ! -e "$case_dir/docker-fails" ] || fails=1
  HOME=$dir PATH=/work/bin:$PATH DOCKER_LOG=$case_dir/docker.log DOCKER_FAILS=$fails \
    bash -c "$(cat /work/step.sh)
echo \"\$STATUS_LINE \$?\"
echo \"\$STILL_THERE\"" < "$case_dir/answers" > "$case_dir/output" 2>&1
done
# Each case left its outcome in its own files (status line, shell marker); the container itself succeeded.
exit 0' || fail "the step \"$STEP_TITLE\" could not be run in $SERVER_IMAGE"
}

env_after() { cat "$WORK/$1/home/gaudi-ai-chat/.env"; }

# The exit status of the pasted block, as the session saw it right after it.
block_status() { sed -n "s/^$STATUS_LINE //p" "$WORK/$1/output"; }

# What the person reads, without the lines this check adds around the command.
said() { grep -vxF -e "$STILL_THERE" -e "$DOCKER_RAN" "$WORK/$1/output" | grep -v "^$STATUS_LINE " || true; }

# The last line the command prints when the key went in: what tells the person it worked.
success_line() { said "$1" | sed '/^[[:space:]]*$/d' | tail -1; }

expect_shell_still_there() {
  grep -qxF "$STILL_THERE" "$WORK/$1/output" \
    || fail "$1: the command exits the person's shell (nothing ran after it): $(tail -3 "$WORK/$1/output" | xargs -0)"
}

# expect_key_swapped <case> <key name> <new key>
expect_key_swapped() {
  local name=$1 key=$2 value=$3 up problems=()
  expect_shell_still_there "$name"
  [ "$(grep -c "^$key=" <<<"$(env_after "$name")")" = 1 ] && grep -qxF "$key=$value" <<<"$(env_after "$name")" \
    || problems+=(".env does not hold exactly one line $key=<the new key>: $(grep "^$key=" <<<"$(env_after "$name")" | sed 's/=.*/=…/' | xargs)")
  [ "$(grep -v "^$key=" "$WORK/$name/env.before")" = "$(grep -v "^$key=" <<<"$(env_after "$name")")" ] \
    || problems+=("lines of .env other than $key changed")
  # --wait: compose returns only once litellm's healthcheck passes, so "success" means the Gateway answers.
  up=$(grep -E '^compose up( -[-a-z]+)* litellm$' "$WORK/$name/docker.log" 2>/dev/null || true)
  grep -qE '(^| )-d( |$)' <<<"$up" && grep -qE '(^| )--wait( |$)' <<<"$up" \
    || problems+=("litellm is not recreated with docker compose up -d --wait litellm (docker got: $(cat "$WORK/$name/docker.log" 2>/dev/null | xargs))")
  ! grep -qF "$value" "$WORK/$name/output" || problems+=("the command shows the new key")
  [ "$(block_status "$name")" = 0 ] || problems+=("the command ends with status $(block_status "$name"), not 0")
  # Success is reported only once docker has run: its line comes after docker's.
  [ -n "$(success_line "$name")" ] && sed -n "/^$DOCKER_RAN\$/,\$p" "$WORK/$name/output" | grep -qxF -- "$(success_line "$name")" \
    || problems+=("the command reports success before litellm is recreated (or reports nothing)")
  # Only the Gateway's health is proven here; whether the provider accepts the key shows the browser check.
  ! grep -qi 's novým klíčem' <<<"$(success_line "$name")" \
    || problems+=("the success line claims what the command cannot know: \"$(success_line "$name")\"")
  local problem
  for problem in "${problems[@]+"${problems[@]}"}"; do echo "✗ $name: $problem" >&2; done
  [ ${#problems[@]} = 0 ] || exit 1
  pass "$name: only $key changes in .env, litellm is recreated and healthy, then success; the key is not shown"
}

# expect_nothing_changed <case> <why it must be refused>
expect_nothing_changed() {
  local name=$1 why=$2
  expect_shell_still_there "$name"
  cmp -s "$WORK/$name/env.before" "$WORK/$name/home/gaudi-ai-chat/.env" || fail "$name ($why): .env changed"
  [ ! -s "$WORK/$name/docker.log" ] || fail "$name ($why): docker was called: $(xargs < "$WORK/$name/docker.log")"
  pass "$name: refused ($why), .env and litellm untouched, the shell stays open"
}

# expect_gateway_failure_reported <case> <the valid case whose success line must not appear>
expect_gateway_failure_reported() {
  local name=$1 valid=$2 problems=()
  expect_shell_still_there "$name"
  grep -q 'compose up' "$WORK/$name/docker.log" 2>/dev/null || fail "$name: docker compose up was not even tried"
  [ "$(block_status "$name")" != 0 ] || problems+=("the command ends with status 0")
  ! said "$name" | grep -qxF -- "$(success_line "$valid")" || problems+=("it prints the success line \"$(success_line "$valid")\"")
  said "$name" | grep -qi 'starý klíč' || problems+=("nothing tells the person to keep the old key (no \"starý klíč\")")
  [ ${#problems[@]} = 0 ] || fail "$name: litellm did not start, yet $(IFS=';'; echo "${problems[*]}" | sed 's/;/; /g') (said: $(said "$name" | tr '\n' ' '))"
  pass "$name: litellm did not start: no success, status $(block_status "$name"), the person is told to keep the old key"
}

main() {
  [ $# -eq 0 ] || fail "usage: scripts/check-key-swap.sh"
  require_tools docker node
  local step
  step=$(guide_step_command "$STEP_TITLE")
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/check-key-swap.XXXXXX")
  on_exit_cleanup rm -rf "$(printf %q "$WORK")"
  prepare_case anthropic-key $'ANTHROPIC_API_KEY\n'"$NEW_ANTHROPIC"$'\n'
  prepare_case gemini-key $'GEMINI_API_KEY\n'"$NEW_GEMINI"$'\n'
  prepare_case empty-key $'ANTHROPIC_API_KEY\n\n'
  prepare_case gemini-name-anthropic-key $'GEMINI_API_KEY\n'"$NEW_ANTHROPIC"$'\n'
  prepare_case anthropic-name-gemini-key $'ANTHROPIC_API_KEY\n'"$NEW_GEMINI"$'\n'
  prepare_case unknown-name $'OPENAI_API_KEY\n'"$NEW_ANTHROPIC"$'\n'
  prepare_case gateway-does-not-start $'ANTHROPIC_API_KEY\n'"$NEW_ANTHROPIC"$'\n' docker-fails
  run_cases "$step"
  # Each case in a subshell, so one failure does not hide the others.
  local failed=0
  ( expect_key_swapped anthropic-key ANTHROPIC_API_KEY "$NEW_ANTHROPIC" ) || failed=1
  ( expect_key_swapped gemini-key GEMINI_API_KEY "$NEW_GEMINI" ) || failed=1
  ( expect_nothing_changed empty-key "empty key" ) || failed=1
  ( expect_nothing_changed gemini-name-anthropic-key "GEMINI_API_KEY must start with AIza" ) || failed=1
  ( expect_nothing_changed anthropic-name-gemini-key "ANTHROPIC_API_KEY must start with sk-ant-api" ) || failed=1
  ( expect_nothing_changed unknown-name "no such key" ) || failed=1
  ( expect_gateway_failure_reported gateway-does-not-start anthropic-key ) || failed=1
  [ "$failed" = 0 ] || fail "the step \"$STEP_TITLE\" does not swap a key safely"
}

main "$@"
