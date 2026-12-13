#!/usr/bin/env bash
# Runs the command of the guide's step "Vyměň klíč poskytovatele" (docs/nasazeni.html) in a clean Ubuntu 24.04,
# the server's userland, once for each answer a person can give, against a sample .env and a docker that only
# records its arguments. A good key replaces only its own line and recreates litellm; an empty key, a key of the
# other provider or an unknown key name leaves .env as it was and docker untouched. The person pastes the command
# into their SSH session, so it must never exit that shell. Free; needs docker, not the stack.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/guide-lib.sh"

readonly STEP_TITLE="Vyměň klíč poskytovatele"
readonly SERVER_IMAGE="ubuntu:24.04"
# Printed by the session after the command: missing means the command closed the person's shell.
readonly STILL_THERE="check-key-swap: the shell is still there"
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

# One case: its own server home with the sample .env, the person's answers on stdin.
prepare_case() {
  local name=$1 answers=$2
  mkdir -p "$WORK/$name/home/gaudi-ai-chat"
  sample_env > "$WORK/$name/home/gaudi-ai-chat/.env"
  cp "$WORK/$name/home/gaudi-ai-chat/.env" "$WORK/$name/env.before"
  printf '%s' "$answers" > "$WORK/$name/answers"
}

# Runs the step once per case in one container, as the host user so the work dir stays removable.
run_cases() {
  local step=$1
  mkdir -p "$WORK/bin"
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$DOCKER_LOG"\n' > "$WORK/bin/docker"
  chmod +x "$WORK/bin/docker"
  printf '%s\n' "$step" > "$WORK/step.sh"
  docker run --rm --user "$(id -u):$(id -g)" -v "$WORK:/work" -e STILL_THERE="$STILL_THERE" "$SERVER_IMAGE" bash -c '
for dir in /work/*/home; do
  case_dir=${dir%/home}
  HOME=$dir PATH=/work/bin:$PATH DOCKER_LOG=$case_dir/docker.log \
    bash -c "$(cat /work/step.sh)
echo \"\$STILL_THERE\"" < "$case_dir/answers" > "$case_dir/output" 2>&1 || true
done' || fail "the step \"$STEP_TITLE\" could not be run in $SERVER_IMAGE"
}

env_after() { cat "$WORK/$1/home/gaudi-ai-chat/.env"; }

expect_shell_still_there() {
  grep -qxF "$STILL_THERE" "$WORK/$1/output" \
    || fail "$1: the command exits the person's shell (nothing ran after it): $(tail -3 "$WORK/$1/output" | xargs -0)"
}

# expect_key_swapped <case> <key name> <new key>
expect_key_swapped() {
  local name=$1 key=$2 value=$3
  expect_shell_still_there "$name"
  [ "$(grep -c "^$key=" <<<"$(env_after "$name")")" = 1 ] && grep -qxF "$key=$value" <<<"$(env_after "$name")" \
    || fail "$name: .env does not hold exactly one line $key=<the new key>: $(grep "^$key=" <<<"$(env_after "$name")" | sed 's/=.*/=…/' | xargs)"
  [ "$(grep -v "^$key=" "$WORK/$name/env.before")" = "$(grep -v "^$key=" <<<"$(env_after "$name")")" ] \
    || fail "$name: lines of .env other than $key changed"
  grep -qE '^compose up( -[-a-z]+)* -d( -[-a-z]+)* litellm$' "$WORK/$name/docker.log" 2>/dev/null \
    || fail "$name: litellm is not recreated with docker compose up -d litellm (docker got: $(cat "$WORK/$name/docker.log" 2>/dev/null | xargs))"
  ! grep -qF "$value" "$WORK/$name/output" || fail "$name: the command shows the new key"
  pass "$name: only $key changes in .env, litellm is recreated, the key is not shown"
}

# expect_nothing_changed <case> <why it must be refused>
expect_nothing_changed() {
  local name=$1 why=$2
  expect_shell_still_there "$name"
  cmp -s "$WORK/$name/env.before" "$WORK/$name/home/gaudi-ai-chat/.env" || fail "$name ($why): .env changed"
  [ ! -s "$WORK/$name/docker.log" ] || fail "$name ($why): docker was called: $(xargs < "$WORK/$name/docker.log")"
  pass "$name: refused ($why), .env and litellm untouched, the shell stays open"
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
  run_cases "$step"
  # Each case in a subshell, so one failure does not hide the others.
  local failed=0
  ( expect_key_swapped anthropic-key ANTHROPIC_API_KEY "$NEW_ANTHROPIC" ) || failed=1
  ( expect_key_swapped gemini-key GEMINI_API_KEY "$NEW_GEMINI" ) || failed=1
  ( expect_nothing_changed empty-key "empty key" ) || failed=1
  ( expect_nothing_changed gemini-name-anthropic-key "GEMINI_API_KEY must start with AIza" ) || failed=1
  ( expect_nothing_changed anthropic-name-gemini-key "ANTHROPIC_API_KEY must start with sk-ant-api" ) || failed=1
  ( expect_nothing_changed unknown-name "no such key" ) || failed=1
  [ "$failed" = 0 ] || fail "the step \"$STEP_TITLE\" does not swap a key safely"
}

main "$@"
