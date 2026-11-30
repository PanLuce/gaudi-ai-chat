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
}

# Marks the reboot as wanted since <days> ago, the way apt leaves /var/run/reboot-required.
reboot_wanted_since() {
  python3 -c 'import os, sys, time; open(sys.argv[1], "w").close(); t = time.time() - float(sys.argv[2]); os.utime(sys.argv[1], (t, t))' \
    "$REBOOT_FILE" "$(( $1 * DAY + 3600 ))"
}

# A healthy night: the backup works, the disk has room, a reboot waits only since yesterday (REBOOT_WANTED_DAYS).
# Arguments are env assignments that change it, then optionally "--" and the arguments of nightly.sh.
report_of_a_night() {
  local assignments=() arguments=()
  while [ $# -gt 0 ] && [ "$1" != "--" ]; do assignments+=("$1"); shift; done
  [ $# -eq 0 ] || { shift; arguments=("$@"); }
  : > "$REPORTS"
  reboot_wanted_since "${REBOOT_WANTED_DAYS:-1}"
  env GAUDI_ENV_FILE="$PING_ENV" NIGHTLY_BACKUP_COMMAND=true NIGHTLY_REBOOT_FILE="$REBOOT_FILE" NIGHTLY_MIN_FREE_GB=0 \
    "${assignments[@]+"${assignments[@]}"}" "$NIGHTLY" "${arguments[@]+"${arguments[@]}"}" > "$WORK/output" 2>&1 || true
  cat "$REPORTS"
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
  expect_report "healthy night" "$(report_of_a_night)" "$PING_PATH" "Záloha hotová"
}

check_failed_backup() {
  expect_report "backup failed" "$(report_of_a_night NIGHTLY_BACKUP_COMMAND=false)" "$PING_PATH/fail" "záloha selhala"
}

check_low_disk() {
  expect_report "disk almost full" "$(report_of_a_night NIGHTLY_MIN_FREE_GB=999999)" "$PING_PATH/fail" "Na disku zbývá"
}

check_reboot_waiting_too_long() {
  expect_report "reboot waiting 8 days" "$(REBOOT_WANTED_DAYS=8 report_of_a_night)" "$PING_PATH/fail" "čeká na restart"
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
  check_low_disk
  check_reboot_waiting_too_long
  check_alert_test
  check_monitoring_off
}

main "$@"
