#!/usr/bin/env bash
# Runs the commands of the guide's step "Zabezpeč SSH" (docs/nasazeni.html) in a clean Ubuntu 24.04, the
# server's image, and checks what sshd and sudo then really do: root cannot sign in over SSH, nobody signs in
# with a password, and gaudi has sudo for the monthly update. Ubuntu's cloud image may bring its own
# PasswordAuthentication yes (50-cloud-init.conf), so the container gets one too. No systemd or firewall in a
# container: systemctl and fail2ban-client do nothing there, the step on the server shows those. Free.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/guide-lib.sh"

readonly STEP_TITLE="Zabezpeč SSH"
readonly SERVER_IMAGE="ubuntu:24.04"

guide_step_command() {
  WANTED_STEP="$1" run_guide_check "docs/nasazeni.html: no step \"$1\" with commands" <<'JS'
const step = guide.STEPS.find((s) => s.title === process.env.WANTED_STEP);
if (!step || !step.command) process.exit(1);
console.log(step.command);
JS
}

# What the server has before the step: the user gaudi from the step before it, sshd with host keys and the
# competing cloud-init setting.
readonly SERVER_BEFORE_THE_STEP='set -e
apt-get update -qq && apt-get install -y -qq openssh-server sudo >/dev/null
adduser --disabled-password --gecos "" gaudi >/dev/null
mkdir -p /run/sshd && ssh-keygen -A >/dev/null
printf "PasswordAuthentication yes\n" > /etc/ssh/sshd_config.d/50-cloud-init.conf
for tool in systemctl fail2ban-client; do printf "#!/bin/sh\nexit 0\n" > /usr/local/bin/$tool; chmod +x /usr/local/bin/$tool; done'

readonly SERVER_AFTER_THE_STEP='sshd -T | grep -E "^(permitrootlogin|passwordauthentication|kbdinteractiveauthentication) "
sudo -u gaudi sudo -n true && echo "gaudi sudo yes"'

run_step_on_a_clean_server() {
  local step=$1
  docker run --rm -e DEBIAN_FRONTEND=noninteractive "$SERVER_IMAGE" bash -c \
    "$SERVER_BEFORE_THE_STEP
$step
echo '--- after the step'
$SERVER_AFTER_THE_STEP" 2>&1
}

assert_after_the_step() {
  local after=$1 line
  for line in "permitrootlogin no" "passwordauthentication no" "kbdinteractiveauthentication no" "gaudi sudo yes"; do
    grep -qx "$line" <<<"$after" || fail "after the step \"$STEP_TITLE\" the server does not have: $line (got: $(xargs <<<"$after"))"
  done
}

main() {
  [ $# -eq 0 ] || fail "usage: scripts/check-ssh-hardening.sh"
  require_tools docker node
  local step output
  step=$(guide_step_command "$STEP_TITLE")
  output=$(run_step_on_a_clean_server "$step") || fail "the step \"$STEP_TITLE\" failed on a clean $SERVER_IMAGE: $(tail -5 <<<"$output")"
  assert_after_the_step "$(sed -n '/^--- after the step$/,$p' <<<"$output" | tail -n +2)"
  pass "the step \"$STEP_TITLE\" stops root and passwords over SSH on a clean $SERVER_IMAGE, even with cloud-init's yes"
  pass "gaudi has sudo for the monthly update"
}

main "$@"
