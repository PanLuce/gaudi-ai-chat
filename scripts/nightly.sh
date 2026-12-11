#!/usr/bin/env bash
# The nightly cron job: backs up, copies the backup to Google Drive, checks what needs a person, and reports
# once to Healthchecks.io.
# The report is a success, or /fail with the reasons in Czech, which Healthchecks.io e-mails to the people
# on its check. When no report arrives (server down, cron stopped), it e-mails them too.
# Usage: scripts/nightly.sh             → backup, copy to Drive, checks, report (cron, 2:30 UTC, log in backups/backup.log)
#        scripts/nightly.sh alert-test  → a /fail report "Zkouška upozornění", to see that the e-mail arrives
# NIGHTLY_PING_URL in .env is the check's ping URL (docs/nasazeni.html, step Zapni hlídání); empty: monitoring off.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# The server's values. check-nightly.sh changes them to cover each case.
readonly BACKUP_COMMAND="${NIGHTLY_BACKUP_COMMAND:-$REPO_ROOT/scripts/backup.sh}"
readonly OFFSITE_COMMAND="${NIGHTLY_OFFSITE_COMMAND:-$REPO_ROOT/scripts/offsite.sh}"
readonly REBOOT_FILE="${NIGHTLY_REBOOT_FILE:-/var/run/reboot-required}"
readonly MIN_FREE_GB="${NIGHTLY_MIN_FREE_GB:-20}"
readonly STATE_DIR="${NIGHTLY_STATE_DIR:-$REPO_ROOT/backups}"
readonly REBOOT_WAIT_DAYS=7

REASONS="" # one line for each thing a person must do, in Czech

add_reason() { REASONS+="$1"$'\n'; }

free_gb() { df -Pk / | awk 'NR == 2 { print int($4 / 1048576) }'; }

# A failed backup or copy is a reason, not the end of the run: the other checks and the report still happen.
# Without a new backup there is nothing new to copy, so only the backup is reported.
back_up() {
  if ! "$BACKUP_COMMAND"; then
    add_reason "Noční záloha selhala, příčina je na serveru v ~/gaudi-ai-chat/backups/backup.log."
  elif ! "$OFFSITE_COMMAND" upload; then
    add_reason "Kopie zálohy na Google Drive selhala, příčina je na serveru v ~/gaudi-ai-chat/backups/backup.log."
  fi
}

check_free_disk() {
  local free
  free=$(free_gb)
  [ "$free" -ge "$MIN_FREE_GB" ] \
    || add_reason "Na disku zbývá $free GB, potřeba je aspoň $MIN_FREE_GB GB (průvodce nasazením, krok Aktualizace)."
}

# apt creates the file when an update needs a restart and rewrites it with every later one, so its age says
# nothing: the first night that sees it leaves a mark, and the restart (file gone) removes the mark.
check_pending_reboot() {
  local since="$STATE_DIR/reboot-pending-since"
  if [ ! -e "$REBOOT_FILE" ]; then
    rm -f "$since"
    return 0
  fi
  [ -e "$since" ] || touch "$since"
  [ -z "$(find "$since" -mtime +"$REBOOT_WAIT_DAYS")" ] \
    || add_reason "Server čeká na restart déle než $REBOOT_WAIT_DAYS dní: ssh gaudi-ai sudo reboot (průvodce nasazením, krok Aktualizace)."
}

monitoring_on() { [ -n "${NIGHTLY_PING_URL:-}" ]; }

# report <"" or /fail> <body>. Anyone with the URL can report "all fine", so like the other secrets it goes
# through a curl config on a file descriptor (lib.sh, api_request), never through argv or the output.
report() {
  curl -fsS -m 10 --retry 5 -o /dev/null --data-raw "$2" --config <(printf 'url = "%s"\n' "$NIGHTLY_PING_URL$1") \
    || fail "could not report to Healthchecks.io; it e-mails when no report arrives"
}

send_alert_test() {
  monitoring_on || fail "add NIGHTLY_PING_URL= to .env (docs/nasazeni.html, step Zapni hlídání)"
  report /fail "Zkouška upozornění ze serveru gaudi-ai. Když tohle čteš, upozornění chodí."
  pass "test alert sent; the e-mail arrives within a few minutes"
}

run_the_night() {
  back_up
  check_free_disk
  check_pending_reboot
  if ! monitoring_on; then
    info "monitoring off (NIGHTLY_PING_URL is empty in .env): nothing reported"
  elif [ -z "$REASONS" ]; then
    report "" "Záloha hotová a na Google Drive, na disku zbývá $(free_gb) GB."
  else
    report /fail "$REASONS"
  fi
  [ -z "$REASONS" ] || fail "a person must act: $(xargs <<<"$REASONS")"
  pass "nightly run complete"
}

main() {
  require_tools curl
  load_env
  case "$*" in
    "") run_the_night ;;
    alert-test) send_alert_test ;;
    *) fail "usage: scripts/nightly.sh [alert-test]" ;;
  esac
}

main "$@"
