#!/usr/bin/env bash
# Runs scripts/nightly.sh the way cron does, once for every case it reports, and checks the report it sends to
# Healthchecks.io: a success, or /fail with the reason a person reads in the alert e-mail. The reports go to a
# listener on 127.0.0.1 that records them, so the check is free, offline and needs no stack.
set -euo pipefail
. "$(dirname "$0")/lib.sh"

readonly NIGHTLY="$REPO_ROOT/scripts/nightly.sh"
readonly PING_PATH="/ping/check-nightly"
readonly DAY=86400

# Answers every POST with 200 and appends "<path><TAB><body on one line>" to the file in argv[1].
readonly LISTENER='
import http.server, sys
class Listener(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0))).decode()
        with open(sys.argv[1], "a") as reports:
            reports.write(self.path + "\t" + " ".join(body.split()) + "\n")
        self.send_response(200)
        self.end_headers()
    def log_message(self, *args):
        pass
server = http.server.HTTPServer(("127.0.0.1", 0), Listener)
print(server.server_address[1], flush=True)
server.serve_forever()'

WORK=""
REPORTS=""
PING_ENV=""
OFF_ENV=""
REBOOT_FILE=""
COPY_RECORDER="" # stands in for offsite.sh and leaves $WORK/copied behind when the night ran it

start_listener() {
  python3 -c "$LISTENER" "$REPORTS" > "$WORK/port" &
  on_exit_cleanup kill "$!"
  retry_until 50 0.1 test -s "$WORK/port" || fail "the report listener did not start"
}

prepare_work_dir() {
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/check-nightly.XXXXXX")
  on_exit_cleanup rm -rf "$(printf %q "$WORK")"
  REPORTS="$WORK/reports"
  REBOOT_FILE="$WORK/reboot-required"
  : > "$REPORTS"
  start_listener
  PING_ENV="$WORK/ping.env"
  OFF_ENV="$WORK/off.env"
  printf 'NIGHTLY_PING_URL=http://127.0.0.1:%s%s\n' "$(cat "$WORK/port")" "$PING_PATH" > "$PING_ENV"
  printf 'NIGHTLY_PING_URL=\n' > "$OFF_ENV"
  COPY_RECORDER="$WORK/record-copy"
  printf '#!/bin/sh\ntouch %q\n' "$WORK/copied" > "$COPY_RECORDER"
  chmod +x "$COPY_RECORDER"
}

# Creates the file with its last change <days> ago (plus an hour, so a whole day has passed).
file_changed_days_ago() {
  python3 -c 'import os, sys, time; open(sys.argv[1], "a").close(); t = time.time() - float(sys.argv[2]); os.utime(sys.argv[1], (t, t))' \
    "$1" "$(( $2 * DAY + 3600 ))"
}

# The server before a night: apt rewrote /var/run/reboot-required <REBOOT_WANTED_DAYS> ago (empty: no reboot
# wanted), and nightly.sh first saw it <REBOOT_SEEN_DAYS> ago (empty: never). apt rewrites the file with every
# update that wants a restart, so only nightly.sh's own memory says how long the restart has waited.
set_up_the_server() {
  rm -rf "$REBOOT_FILE" "$WORK/state" "$WORK/copied"
  mkdir -p "$WORK/state"
  [ -z "${REBOOT_WANTED_DAYS-1}" ] || file_changed_days_ago "$REBOOT_FILE" "${REBOOT_WANTED_DAYS:-1}"
  [ -z "${REBOOT_SEEN_DAYS:-}" ] || file_changed_days_ago "$WORK/state/reboot-pending-since" "$REBOOT_SEEN_DAYS"
}

# A healthy night: the backup works, the copy reaches Google Drive, the disk has room, a reboot waits only since yesterday (set_up_the_server).
# Arguments are env assignments that change it, then optionally "--" and the arguments of nightly.sh.
report_of_a_night() {
  local assignments=() arguments=()
  while [ $# -gt 0 ] && [ "$1" != "--" ]; do assignments+=("$1"); shift; done
  [ $# -eq 0 ] || { shift; arguments=("$@"); }
  : > "$REPORTS"
  set_up_the_server
  night_on_the_server "${assignments[@]+"${assignments[@]}"}" -- "${arguments[@]+"${arguments[@]}"}"
  cat "$REPORTS"
}

# night_on_the_server <env assignments> -- <arguments of nightly.sh>: one run on the server as it is now.
night_on_the_server() {
  local assignments=() arguments=()
  while [ $# -gt 0 ] && [ "$1" != "--" ]; do assignments+=("$1"); shift; done
  [ $# -eq 0 ] || { shift; arguments=("$@"); }
  env GAUDI_ENV_FILE="$PING_ENV" NIGHTLY_BACKUP_COMMAND=true NIGHTLY_OFFSITE_COMMAND=true NIGHTLY_REBOOT_FILE="$REBOOT_FILE" NIGHTLY_MIN_FREE_GB=0 \
    NIGHTLY_STATE_DIR="$WORK/state" "${assignments[@]+"${assignments[@]}"}" "$NIGHTLY" "${arguments[@]+"${arguments[@]}"}" \
    > "$WORK/output" 2>&1 || true
}

# expect_report <case> <report> <path> <words in the body>
expect_report() {
  local case=$1 report=$2 path=$3 words=$4
  [ "$(wc -l <<<"$report" | tr -d ' ')" = 1 ] && [ -n "$report" ] \
    || fail "$case: wanted one report, got: ${report:-none} (nightly.sh said: $(tail -3 "$WORK/output" | xargs))"
  [ "${report%%$'\t'*}" = "$path" ] || fail "$case: report went to ${report%%$'\t'*}, wanted $path"
  grep -qF "$words" <<<"${report#*$'\t'}" || fail "$case: the report does not say \"$words\": ${report#*$'\t'}"
  pass "$case → $path: ${report#*$'\t'}"
}

check_healthy_night() {
  local report
  report=$(report_of_a_night NIGHTLY_OFFSITE_COMMAND="$COPY_RECORDER")
  [ -e "$WORK/copied" ] || fail "healthy night: nightly.sh did not copy the backup to Google Drive"
  expect_report "healthy night, backup copied to Google Drive" "$report" "$PING_PATH" "Záloha hotová a na Google Drive"
}

# No new backup, so nothing new to copy: the report names only the backup, the one thing that broke.
check_failed_backup() {
  local report
  report=$(report_of_a_night NIGHTLY_BACKUP_COMMAND=false NIGHTLY_OFFSITE_COMMAND="$COPY_RECORDER")
  [ ! -e "$WORK/copied" ] || fail "backup failed: nightly.sh still copied to Google Drive"
  expect_report "backup failed, no copy to Google Drive" "$report" "$PING_PATH/fail" "záloha selhala"
}

check_failed_drive_copy() {
  expect_report "copy to Google Drive failed" "$(report_of_a_night NIGHTLY_OFFSITE_COMMAND=false)" "$PING_PATH/fail" \
    "Kopie zálohy na Google Drive selhala"
}

check_low_disk() {
  expect_report "disk almost full" "$(report_of_a_night NIGHTLY_MIN_FREE_GB=999999)" "$PING_PATH/fail" "Na disku zbývá"
}

check_reboot_waiting_too_long() {
  expect_report "reboot waiting 8 days, apt rewrote the file yesterday" \
    "$(REBOOT_WANTED_DAYS=1 REBOOT_SEEN_DAYS=8 report_of_a_night)" "$PING_PATH/fail" "čeká na restart"
}

# After the restart the wait starts again: an update the night after does not count the old days.
check_reboot_done_then_new_update() {
  REBOOT_WANTED_DAYS= REBOOT_SEEN_DAYS=8 report_of_a_night > /dev/null
  file_changed_days_ago "$REBOOT_FILE" 0
  : > "$REPORTS"
  night_on_the_server
  expect_report "reboot done, a new update wants one the next night" "$(cat "$REPORTS")" "$PING_PATH" "Záloha hotová"
}

check_alert_test() {
  expect_report "alert-test" "$(report_of_a_night -- alert-test)" "$PING_PATH/fail" "Zkouška upozornění"
}

check_monitoring_off() {
  local report
  report=$(report_of_a_night GAUDI_ENV_FILE="$OFF_ENV")
  [ -z "$report" ] || fail "empty NIGHTLY_PING_URL still reported: $report"
  grep -q "monitoring off" "$WORK/output" || fail "empty NIGHTLY_PING_URL: nightly.sh did not say monitoring is off: $(xargs < "$WORK/output")"
  pass "empty NIGHTLY_PING_URL → no report, \"monitoring off\""
}

main() {
  [ $# -eq 0 ] || fail "usage: scripts/check-nightly.sh"
  require_tools python3 curl
  prepare_work_dir
  check_healthy_night
  check_failed_backup
  check_failed_drive_copy
  check_low_disk
  check_reboot_waiting_too_long
  check_reboot_done_then_new_update
  check_alert_test
  check_monitoring_off
}

main "$@"
