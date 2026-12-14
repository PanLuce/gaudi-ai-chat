#!/usr/bin/env bash
# Checks the explanatory pages in docs/: every link answers, they use one vocabulary,
# every script they mention exists, and nothing in them looks like a secret.
# Local links (localhost) need the running stack; --offline skips every link (CI, no stack). Free.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/guide-lib.sh"

readonly PAGES="prehled.html nasazeni.html"
# One word for each part, the same on every page and in the README.
readonly VOCABULARY="Vchod Chat Brána Databáze Terminál Poskytovatelé"
# Exists only after deployment.
readonly NOT_YET_DEPLOYED="ai.skolagaudi.cz"
# Public (MIT): the server clones it anonymously over HTTPS; a school's fork works the same way.
readonly CODE_REPO="github.com/PanLuce/gaudi-ai-chat"
# The name before the rename: the repo, the compose project and the server folder all dropped it.
readonly OLD_NAME="openwebui-local"

check_page_exists() {
  [ -s "$REPO_ROOT/docs/$1" ] || fail "docs/$1 is missing"
}

check_vocabulary() {
  local word
  for word in $VOCABULARY; do
    grep -q "$word" "$REPO_ROOT/docs/$1" || fail "docs/$1 does not use the name '$word'"
  done
}

# 2xx/3xx answers; 401/403/429 means the site blocks robots, which is only a warning.
check_link() {
  local url=$1 page=$2 status
  case "$url" in
    *"$NOT_YET_DEPLOYED"*) info "$page: $url exists after deployment, skipped"; return ;;
    */oauth/google/login/callback) info "$page: $url is where Google sends people back, not a page, skipped"; return ;;
  esac
  status=$(curl -s -o /dev/null -L --max-time 20 -A "Mozilla/5.0 (check-docs)" -w '%{http_code}' "$url" || true)
  case "$status" in
    2??|3??) ;;
    401|403|429) info "$page: $url answers $status (blocks robots), check it by hand" ;;
    *) fail "$page: $url answers ${status:-nothing}" ;;
  esac
}

# A renamed repo still redirects, so a stale name would pass the link check unnoticed.
check_repo_name() {
  local stale
  stale=$(grep -oE 'PanLuce/[A-Za-z0-9._-]+' "$REPO_ROOT/docs/$1" | sed 's/\.git$//' | sort -u | grep -vx "${CODE_REPO#github.com/}" || true)
  [ -z "$stale" ] || fail "docs/$1 names the repo as $stale, not ${CODE_REPO#github.com/}"
  ! grep -q "$OLD_NAME" "$REPO_ROOT/docs/$1" || fail "docs/$1 still uses the old name $OLD_NAME"
}

check_links() {
  local url
  for url in $(grep -oE 'https?://[^"'"'"' <>)`}]+' "$REPO_ROOT/docs/$1" | sed 's/[.,;:]$//' | sort -u); do
    check_link "$url" "$1"
  done
}

check_mentioned_scripts_exist() {
  local script
  for script in $(grep -oE 'scripts/[a-z-]+\.sh' "$REPO_ROOT/docs/$1" | sort -u); do
    [ -f "$REPO_ROOT/$script" ] || fail "docs/$1 mentions $script, which does not exist"
  done
}

check_no_secrets() {
  ! grep -nE 'sk-[A-Za-z0-9_-]{16,}|GOCSPX-[A-Za-z0-9_-]+|[0-9a-f]{32,}' "$REPO_ROOT/docs/$1" >/dev/null \
    || fail "docs/$1 contains something that looks like a secret"
}

# Runs the guide's own data script in node and checks the prompt of every step that is ready.
check_guide_prompts() {
  run_guide_check "docs/nasazeni.html: a step has no complete prompt" <<'JS'
let failed = false;
// A command is copied as it is, so it must not hold anything the reader has to replace inside it.
guide.STEPS.forEach((step, index) => {
  if (step.command && /203\.0\.113\.|<[^>]*>/.test(step.command)) {
    failed = true; console.error(`✗ step ${index + 1} (${step.title}): the command holds a placeholder to replace`);
  }
});
// Every line of a command is complete: a quote left open (e.g. a "\\n" the page turned into a real line break)
// splits one shell command over two lines of the copied text.
guide.STEPS.forEach((step, index) => {
  (step.command || "").split("\n").forEach((line) => {
    if ((line.match(/'/g) || []).length % 2) {
      failed = true; console.error(`✗ step ${index + 1} (${step.title}): a quote is left open in: ${line.slice(0, 60)}`);
    }
  });
});
// Secrets never reach a screen or a transcript: no command prints a new one, and every step that
// handles .env contents is done by the person, with a prompt that tells Claude not to run it.
guide.STEPS.forEach((step, index) => {
  if (!step.command) return;
  if (/^\s*(echo [^|>]*openssl rand|openssl rand)/m.test(step.command)) {
    failed = true; console.error(`✗ step ${index + 1} (${step.title}): the command prints a generated secret`);
  }
  if (/nano \.env|(cat|grep|scp) [^\n]*\.env/.test(step.command)
      && !(step.manual && guide.promptFor(step, index).includes("Nespouštěj"))) {
    failed = true; console.error(`✗ step ${index + 1} (${step.title}): handles .env but is not a manual step`);
  }
});
guide.STEPS.forEach((step, index) => {
  const prompt = guide.promptFor(step, index);
  const required = [step.title, step.see, "gaudi-ai", "Nikdy nevypisuj"].concat(step.command ? [step.command] : []);
  required.filter((part) => !prompt.includes(part))
    .forEach((part) => { failed = true; console.error(`✗ step ${index + 1} (${step.title}): prompt lacks "${part.slice(0, 40)}"`); });
});
process.exit(failed ? 1 : 0);
JS
  pass "docs/nasazeni.html: every ready step exports a complete prompt"
}

check_guide_phases() {
  run_guide_check "docs/nasazeni.html: a phase button does not say which steps it holds" <<'JS'
if (!guide.phaseLabel) { console.error("✗ no phaseLabel(phase) in guide-data"); process.exit(1); }
// A phase button jumps to the phase's first step, so its label must show the step numbers it covers.
let failed = false, expectedFirst = 1;
const phases = [...new Set(guide.STEPS.map((step) => step.phase))];
phases.forEach((phase) => {
  const numbers = guide.STEPS.map((step, index) => step.phase === phase ? index + 1 : null).filter(Boolean);
  const first = numbers[0], last = numbers[numbers.length - 1];
  if (first !== expectedFirst || last - first + 1 !== numbers.length) {
    failed = true; console.error(`✗ phase ${phase}: steps ${numbers.join(", ")} are not one block after step ${expectedFirst - 1}`);
  }
  const wanted = first === last ? `${phase} · ${first}` : `${phase} · ${first}–${last}`;
  if (guide.phaseLabel(phase) !== wanted) {
    failed = true; console.error(`✗ phase ${phase}: label "${guide.phaseLabel(phase)}", wanted "${wanted}"`);
  }
  expectedFirst = last + 1;
});
process.exit(failed ? 1 : 0);
JS
  pass "docs/nasazeni.html: every phase button names its steps"
}

check_guide_phase_steps() {
  run_guide_check "docs/nasazeni.html: a phase does not list all its steps" <<'JS'
if (!guide.phaseSteps) { console.error("✗ no phaseSteps(phase) in guide-data"); process.exit(1); }
// The row under the phase buttons must offer every step of the current phase, by number and a short name.
let failed = false;
guide.STEPS.forEach((step, index) => {
  if (!step.short || step.short.length > 24) {
    failed = true; console.error(`✗ step ${index + 1} (${step.title}): short name missing or longer than 24 characters`);
  }
});
[...new Set(guide.STEPS.map((step) => step.phase))].forEach((phase) => {
  const wanted = guide.STEPS.map((step, index) => step.phase === phase ? `${index}|${index + 1} ${step.short}` : null).filter(Boolean).join(",");
  const got = guide.phaseSteps(phase).map((item) => `${item.index}|${item.label}`).join(",");
  if (got !== wanted) { failed = true; console.error(`✗ phase ${phase}: row "${got}", wanted "${wanted}"`); }
});
process.exit(failed ? 1 : 0);
JS
  pass "docs/nasazeni.html: every phase lists all its steps"
}

# The code is public: the server clones it over HTTPS without a key, from the address the admin gives
# (Enter = this repo), so a school's fork deploys the same way.
check_guide_clones_public_repo() {
  CODE_REPO_URL="https://$CODE_REPO.git" run_guide_check "docs/nasazeni.html: the guide does not clone the public repo" <<'JS'
let failed = false;
const report = (message) => { failed = true; console.error(`✗ ${message}`); };
const clone = guide.STEPS.find((step) => step.title === "Stáhni kód na server");
const url = process.env.CODE_REPO_URL;
if (!clone) report("no step Stáhni kód na server");
else {
  if (!/read -r -p [^\n]*REPO_URL/.test(clone.command || "")) report("the clone step does not ask for the repo address (read -r -p … REPO_URL)");
  if (!(clone.command || "").includes(`git clone "\${REPO_URL:-${url}}"`)) report(`the clone step does not default to ${url}`);
}
guide.STEPS.forEach((step, index) => {
  if (/git@github\.com:|Deploy keys/.test(JSON.stringify(step))) report(`step ${index + 1} (${step.title}): still needs a key to read the code`);
});
process.exit(failed ? 1 : 0);
JS
  pass "docs/nasazeni.html: the server clones the public repo, or a fork, without a key"
}

# Ubuntu's security fixes install themselves every night at 03:00 UTC, after the 02:30 backup. A reboot and
# Docker stay with the admin's monthly update (#27: no automatic reboot, no Docker origin), so that step
# shows whether the server waits for a reboot.
check_guide_security_updates() {
  run_guide_check "docs/nasazeni.html: the server does not install security fixes by itself" <<'JS'
let failed = false;
const report = (message) => { failed = true; console.error(`✗ ${message}`); };
const at = (title) => guide.STEPS.findIndex((step) => step.title === title);
const step = guide.STEPS[at("Zapni bezpečnostní aktualizace")];
if (!step) report("no step Zapni bezpečnostní aktualizace");
else {
  if (at("Zapni bezpečnostní aktualizace") !== at("Nainstaluj Docker") + 1) report("the step does not follow Nainstaluj Docker");
  if (!/gaudi-ai-root/.test(step.where)) report("the step does not run as root (ssh gaudi-ai-root)");
  const command = step.command || "";
  if (!/apt-get install -y unattended-upgrades/.test(command)) report("the step does not install unattended-upgrades");
  if (!/20auto-upgrades/.test(command)) report("the step does not switch on the daily run (20auto-upgrades)");
  if (!/OnCalendar=\*-\*-\* 03:00/.test(command)) report("the step does not move the run to 03:00 UTC, after the backup");
  if (/Automatic-Reboot "true"|download\.docker\.com|Docker/.test(command)) report("the step reboots by itself or updates Docker, which stay manual");
}
const update = guide.STEPS[at("Aktualizace")];
// Ubuntu always creates /var/run/reboot-required; the .pkgs list beside it is optional, so only the flag decides.
if (!update || !/\[ -f \/var\/run\/reboot-required \]/.test(update.command || "")) report("the step Aktualizace does not test /var/run/reboot-required for a pending reboot");
process.exit(failed ? 1 : 0);
JS
  pass "docs/nasazeni.html: security fixes install every night; reboot and Docker stay in the monthly update"
}

# Root may sign in over SSH only until the step "Zabezpeč SSH"; what sshd and sudo then do,
# scripts/check-ssh-hardening.sh shows by running the step. Here: where the step sits, a way back in when
# locked out, and no later step that still needs root over SSH.
check_guide_hardens_ssh() {
  run_guide_check "docs/nasazeni.html: root can still sign in over SSH" <<'JS'
let failed = false;
const report = (message) => { failed = true; console.error(`✗ ${message}`); };
const at = (title) => guide.STEPS.findIndex((step) => step.title === title);
const index = at("Zabezpeč SSH");
if (index < 0) report("no step Zabezpeč SSH");
else {
  const step = guide.STEPS[index];
  const text = JSON.stringify(step);
  if (index !== at("Založ uživatele gaudi") + 1) report("the step Zabezpeč SSH does not follow Založ uživatele gaudi");
  if (!/apt-get install -y fail2ban/.test(step.command || "")) report("the step does not install fail2ban");
  if (!/Hetzner Cloud Console.*Rescue/.test(text)) report("the step has no way back in when locked out (Hetzner Cloud Console → Rescue)");
  for (const later of guide.STEPS.slice(index + 1)) {
    if (/gaudi-ai-root/.test(JSON.stringify(later))) report(`the step ${later.title} still signs in as root (gaudi-ai-root)`);
  }
}
process.exit(failed ? 1 : 0);
JS
  pass "docs/nasazeni.html: root signs in over SSH only until Zabezpeč SSH; the Hetzner Cloud Console gets the admin back in"
}

# Two services e-mail the people: Healthchecks.io when the nightly report says /fail or does not arrive,
# UptimeRobot when /health does not answer. The step proves the e-mail arrives with nightly.sh alert-test.
check_guide_turns_on_monitoring() {
  run_guide_check "docs/nasazeni.html: nobody hears when the server needs a person" <<'JS'
let failed = false;
const report = (message) => { failed = true; console.error(`✗ ${message}`); };
const at = (title) => guide.STEPS.findIndex((step) => step.title === title);
const index = at("Zapni hlídání");
if (index < 0) report("no step Zapni hlídání");
else {
  const step = guide.STEPS[index];
  const text = JSON.stringify(step);
  const command = step.command || "";
  if (index !== at("Zapni noční zálohu") + 1) report("the step Zapni hlídání does not follow Zapni noční zálohu");
  if (!/read -rs [^\n]*\n[^]*NIGHTLY_PING_URL/.test(command)) report("the step does not read the ping URL into .env without showing it (read -rs, then NIGHTLY_PING_URL)");
  if (!/scripts\/nightly\.sh alert-test/.test(command)) report("the step sends no test alert (scripts/nightly.sh alert-test)");
  if (!/healthchecks\.io/i.test(text)) report("the step does not set up Healthchecks.io");
  if (!/uptimerobot/i.test(text) || !/ai\.skolagaudi\.cz\/health/.test(text)) report("the step does not watch https://ai.skolagaudi.cz/health with UptimeRobot");
}
process.exit(failed ? 1 : 0);
JS
  pass "docs/nasazeni.html: Healthchecks.io hears the nightly report, UptimeRobot watches /health, a test alert proves the e-mail"
}

check_guide_prunes_images_after_smoke() {
  run_guide_check "docs/nasazeni.html: old images pile up on the server after updates" <<'JS'
let failed = false;
const report = (message) => { failed = true; console.error(`✗ ${message}`); };
const update = guide.STEPS.find((step) => step.title === "Aktualizace");
const command = (update && update.command) || "";
// Only after a passing smoke: a failed update keeps the old images to go back to.
if (!/scripts\/smoke\.sh && docker image prune -a -f/.test(command)) report("the step Aktualizace does not remove old images right after a passing smoke");
if (!/^df -h \/$/m.test(command)) report("the step Aktualizace does not show the free disk space (df -h /)");
const elsewhere = guide.STEPS.filter((step) => step !== update && /prune/.test(step.command || ""));
if (elsewhere.length) report(`images are pruned outside Aktualizace, without a smoke first: ${elsewhere.map((step) => step.title).join(", ")}`);
process.exit(failed ? 1 : 0);
JS
  pass "docs/nasazeni.html: the update removes old images only after a passing smoke, then shows free space"
}

check_guide_makes_no_admin_key_by_hand() {
  run_guide_check "docs/nasazeni.html: the guide still has the admin copy Chat's API key by hand" <<'JS'
// bootstrap.sh makes the key itself (#30), so no step may send the admin to create or paste it.
const manual = guide.STEPS.filter((step) => /API klíče|OPENWEBUI_ADMIN_API_KEY=/.test(`${step.where} ${step.command || ""} ${step.see}`));
if (manual.length) { console.error(`✗ steps that still handle the admin API key by hand: ${manual.map((s) => s.title).join(", ")}`); process.exit(1); }
JS
  grep -q 'API klíče' "$REPO_ROOT/README.md" && fail "README.md still has the admin create Chat's API key by hand"
  pass "docs/nasazeni.html and README.md: bootstrap makes Chat's admin API key, nobody copies it"
}

# Not a page, but the README's update section rests on it: Dependabot watches the images in
# docker-compose.yml once a week, in one PR, and never offers a new Postgres major version (that needs a
# dump and restore). Kept here until there is a second config check worth a script of its own.
check_dependabot_watches_images() {
  local config="$REPO_ROOT/.github/dependabot.yml"
  [ -f "$config" ] || fail ".github/dependabot.yml is missing"
  grep -q 'package-ecosystem: "docker-compose"' "$config" || fail "dependabot.yml does not watch docker-compose"
  grep -q 'directory: "/"' "$config" || fail "dependabot.yml does not look at the repo root, where docker-compose.yml is"
  grep -q 'interval: "weekly"' "$config" || fail "dependabot.yml does not run weekly"
  grep -q 'patterns: \["\*"\]' "$config" || fail "dependabot.yml does not group all images into one PR"
  grep -q 'package-ecosystem: "github-actions"' "$config" || fail "dependabot.yml does not watch the actions CI uses"
  grep -A1 'dependency-name: "postgres"' "$config" | grep -q 'version-update:semver-major' \
    || fail "dependabot.yml would offer a new Postgres major version"
  pass ".github/dependabot.yml: one weekly PR for the images (no new Postgres major version), one for the CI actions"
}

check_license() {
  grep -q '^MIT License' "$REPO_ROOT/LICENSE" 2>/dev/null || fail "LICENSE is missing or is not the MIT License"
  pass "LICENSE: MIT"
}

# The overview's data (<script id="overview-data"> of docs/prehled.html), run in a sandbox like the guide's.
readonly OVERVIEW_LOADER='const fs = require("fs"), vm = require("vm");
const html = fs.readFileSync(process.argv[2], "utf8");
const data = html.match(/<script id="overview-data">([\s\S]*?)<\/script>/);
if (!data) { console.error("✗ no <script id=\"overview-data\"> with the parts"); process.exit(1); }
const overview = {};
vm.runInNewContext(data[1] + `
this.PARTS = typeof PARTS === "undefined" ? null : PARTS;
this.TRIP = typeof TRIP === "undefined" ? null : TRIP;
this.ICONS = typeof ICONS === "undefined" ? {} : ICONS;`, overview);
if (!overview.PARTS || !overview.TRIP) { console.error("✗ overview-data defines no PARTS or no TRIP"); process.exit(1); }'

# Reads the check's JS from stdin and runs it after the overview loader; fails with $1 when it exits non-zero.
run_overview_check() {
  { printf '%s\n' "$OVERVIEW_LOADER"; cat; } | node - "$REPO_ROOT/docs/prehled.html" || fail "$1"
}

check_overview_trip() {
  run_overview_check "docs/prehled.html: the query trip does not follow the picture" <<'JS'
let failed = false;
const report = (message) => { failed = true; console.error(`✗ ${message}`); };
const ids = new Set(overview.PARTS.map((part) => part.id));
// The question starts with the person before the picture, then travels along the path.
const pathOrder = overview.PARTS.filter((part) => part.place === "start" || part.place === "path").map((part) => part.id);
let lastPathIndex = -1;
overview.TRIP.forEach((step, index) => {
  const label = `trip step ${index + 1}`;
  step.parts.filter((id) => !ids.has(id)).forEach((id) => report(`${label}: no part "${id}"`));
  // The caption sits under the picture on one line on a desktop.
  if (step.text.length > 80) report(`${label}: text has ${step.text.length} characters, at most 80`);
  // One concrete trip: every step follows the same person and their question.
  if (!/Frant/.test(step.text)) report(`${label}: does not follow Franta's question ("${step.text}")`);
  // The question travels along the picture; a step lights up the next part on the path (backstage parts may join).
  const onPath = step.parts.map((id) => pathOrder.indexOf(id)).filter((position) => position >= 0);
  const furthest = Math.max(...onPath);
  if (onPath.length === 0) report(`${label}: lights up no part on the path`);
  else if (furthest !== lastPathIndex + 1) report(`${label}: jumps to "${pathOrder[furthest]}", next on the path is "${pathOrder[lastPathIndex + 1]}"`);
  lastPathIndex = Math.max(lastPathIndex, furthest);
});
if (lastPathIndex !== pathOrder.length - 1) report("the trip does not reach the last part on the path");
// A concrete example quotes both ends: Franta's question in the first step, the answer in the last.
[0, overview.TRIP.length - 1].filter((index) => !/„[^“]+“/.test(overview.TRIP[index].text))
  .forEach((index) => report(`trip step ${index + 1}: quotes no concrete question or answer („…“)`));
// Every part shows a picture of where it happens, on the map and in the trip bar.
overview.PARTS.filter((part) => !/<svg[\s\S]*<\/svg>/.test(overview.ICONS[part.id] || ""))
  .forEach((part) => report(`part "${part.id}" has no icon in ICONS`));
process.exit(failed ? 1 : 0);
JS
  pass "docs/prehled.html: the query trip follows Franta's question across the picture, one line and one icon per step"
}

check_overview_counts_parts() {
  run_overview_check "docs/prehled.html: the person who asks is counted as a part of the system" <<'JS'
let failed = false;
const report = (message) => { failed = true; console.error(`✗ ${message}`); };
// The person who asks stands before the picture, so a newcomer does not take them for a part (or for the Chat window).
const start = overview.PARTS.filter((part) => part.place === "start");
if (start.length !== 1 || start[0].kind !== "person") report(`expected one person at place "start", found ${start.length}`);
const systemParts = overview.PARTS.filter((part) => part.place !== "start").length;
const NUMBERS = { Čtyři: 4, Pět: 5, Šest: 6, Sedm: 7 };
const lead = fs.readFileSync(process.argv[2], "utf8").match(/<p class="lead">(\S+) částí/);
if (!lead || NUMBERS[lead[1]] !== systemParts) report(`the lead says "${lead && lead[1]}" parts, the system has ${systemParts}`);
process.exit(failed ? 1 : 0);
JS
  pass "docs/prehled.html: the person who asks stands before the picture; the lead counts only the system's parts"
}

# The copy on Google Drive is off until it is verified against the real Drive (#8, ADR 0003): the nightly
# backup stays on the server, and the guide says so, with the commands for a trial restore.
check_guide_backup_stays_on_server() {
  run_guide_check "docs/nasazeni.html: the backup does not stay on the server" <<'JS'
let failed = false;
const report = (message) => { failed = true; console.error(`✗ ${message}`); };
const nightly = guide.STEPS.find((step) => step.title === "Zapni noční zálohu");
if (!nightly || !/^line='[^']*scripts\/nightly\.sh[^']*'/m.test(nightly.command || "")) report("no nightly crontab line with scripts/nightly.sh");
guide.STEPS.forEach((step, index) => {
  if (/scripts\/offsite\.sh/.test(step.command || "")) report(`step ${index + 1} (${step.title}): runs scripts/offsite.sh, which is off (#8)`);
});
const text = nightly ? [nightly.why, nightly.where, nightly.see].join(" ") : "";
if (!/obnova[^.]*nevyzkoušen/i.test(text) || !/scripts\/restore\.sh/.test(text)) {
  report("the nightly backup step does not warn that restore is untried, with the scripts/restore.sh commands");
}
process.exit(failed ? 1 : 0);
JS
  pass "docs/nasazeni.html: the backup stays on the server; the guide warns that restore is untried"
}

# Nobody signs up in Chat: the admin comes from .env and staff sign in with Google (an account appears then).
check_guide_matches_the_stack() {
  run_guide_check "docs/nasazeni.html: a step does not match how the stack works" <<'JS'
let failed = false;
const at = (title) => guide.STEPS.findIndex((step) => step.title === title);
const text = (step) => [step.why, step.where, step.see].join(" ");
guide.STEPS.forEach((step, index) => {
  if (/zaregistr/i.test(text(step))) {
    failed = true; console.error(`✗ step ${index + 1} (${step.title}): sends people to sign up, but Chat has no sign-up`);
  }
});
// The copy in the password manager is made once .env is complete, after the nightly backup; no Drive key (#8).
const saved = guide.STEPS[at("Ulož .env do správce hesel")];
if (!saved || at("Ulož .env do správce hesel") < at("Zapni noční zálohu") || /drive-backup\.json/.test(JSON.stringify(saved))) {
  failed = true; console.error("✗ the .env copy in the password manager is made before the nightly backup, or still asks for the Drive key");
}
// Each provider has its own spending cap, set by the admin, behind the budgets in the Gateway.
if (!guide.STEPS.some((step) => /Monthly spend cap/.test(text(step)))) {
  failed = true; console.error("✗ no step sets the Gemini spend cap in Google AI Studio");
}
process.exit(failed ? 1 : 0);
JS
  pass "docs/nasazeni.html: the guide sends nobody to sign up, matches the .env copy and the provider caps"
}

# Whoever deploys creates the Google client (the school's Workspace, Internal) and puts it in .env unseen;
# then staff sign in with Google instead of getting accounts by hand.
check_guide_sets_up_google_sign_in() {
  run_guide_check "docs/nasazeni.html: staff cannot sign in with their school Google account" <<'JS'
let failed = false;
const report = (message) => { failed = true; console.error(`✗ ${message}`); };
const at = (title) => guide.STEPS.findIndex((step) => step.title === title);
const step = guide.STEPS[at("Založ přihlášení přes Google")];
if (!step) report("no step Založ přihlášení přes Google");
else {
  const text = JSON.stringify(step);
  if (step.phase !== "Příprava") report("the Google client is not made in Příprava, before .env is filled in");
  if (!/Internal/.test(text)) report("the Google client is not Internal (only school accounts)");
  ["http://localhost", "https://ai.skolagaudi.cz"].forEach((base) => {
    if (!text.includes(`${base}/oauth/google/login/callback`)) report(`no redirect URI ${base}/oauth/google/login/callback`);
  });
}
const env = (guide.STEPS[at("Vyplň .env")] || {}).command || "";
if (!/read -rs [^\n]*\n[^]*GOOGLE_CLIENT_SECRET/.test(env) || !/GOOGLE_CLIENT_ID/.test(env)) {
  report("Vyplň .env does not put GOOGLE_CLIENT_ID and the secret (read -rs) into .env");
}
const handover = guide.STEPS[at("Předej chat lidem")];
if (!handover || !/Google/.test(handover.where) || /Přidat uživatele/.test(handover.where)) {
  report("Předej chat lidem still makes accounts by hand instead of the Google sign-in");
}
process.exit(failed ? 1 : 0);
JS
  pass "docs/nasazeni.html: the Google client is made and put in .env; staff sign in with Google"
}

# Both provider keys come from the school's own accounts (Google Cloud project skolagaudi-ai on the school's billing
# account, the school's Anthropic organization with workspace openwebui), before the caps are set on them; a key
# is swapped on the running server by the person alone, and the Gateway is recreated so it reads the new key.
check_guide_takes_school_provider_keys() {
  run_guide_check "docs/nasazeni.html: the provider keys do not come from the school's accounts" <<'JS'
let failed = false;
const report = (message) => { failed = true; console.error(`✗ ${message}`); };
const at = (title) => guide.STEPS.findIndex((step) => step.title === title);
const text = (step) => [step.why, step.where, step.see, step.command || ""].join(" ");
const GEMINI = "Založ klíč Gemini ve školním projektu", ANTHROPIC = "Klíč Anthropic ze školní organizace";
const CAPS = "Nastav stropy u poskytovatelů", SWAP = "Vyměň klíč poskytovatele";

const gemini = guide.STEPS[at(GEMINI)];
if (!gemini) report(`no step ${GEMINI}`);
else {
  if (gemini.phase !== "Příprava") report(`${GEMINI} is not in Příprava`);
  if (at(GEMINI) < at("Založ přihlášení přes Google")) report(`${GEMINI} does not come after Založ přihlášení přes Google`);
  if (!/billing/i.test(text(gemini)) || !/skolagaudi-ai/.test(text(gemini))) report(`${GEMINI} does not attach the school's billing account to the project skolagaudi-ai`);
  if (!/Google AI Studio/.test(text(gemini))) report(`${GEMINI} does not create the key in Google AI Studio`);
  if (!/\bFree\b/.test(gemini.see || "") || !/Paid|Tier 1|placen/i.test(gemini.see || "")) report(`${GEMINI}: "see" does not require the paid tier instead of Free`);
}

const anthropic = guide.STEPS[at(ANTHROPIC)];
if (!anthropic) report(`no step ${ANTHROPIC}`);
else {
  const all = text(anthropic);
  if (anthropic.phase !== "Příprava") report(`${ANTHROPIC} is not in Příprava`);
  if (!/console\.anthropic\.com/.test(all) || !/organi[zs]a/i.test(all)) report(`${ANTHROPIC} does not use the school's organization in console.anthropic.com`);
  if (!/openwebui/.test(all) || !/API keys?|Create Key/i.test(all)) report(`${ANTHROPIC} does not create the key in the workspace openwebui`);
  if (!/kredit|credit/i.test(all)) report(`${ANTHROPIC} does not top up the credit by hand`);
  if (!/auto[- ]?reload[^.]*(off|vypn)|(off|vypn)[^.]*auto[- ]?reload/i.test(all)) report(`${ANTHROPIC} does not leave auto-reload off`);
}

const caps = at(CAPS);
if (caps < 0) report(`no step ${CAPS}`);
else if (caps < at(GEMINI) || caps < at(ANTHROPIC)) report(`${CAPS} comes before a key exists to cap`);

const env = guide.STEPS[at("Vyplň .env")];
const near = (all, a, b) => new RegExp(`${a}[^\\n]{0,200}${b}|${b}[^\\n]{0,200}${a}`).test(all);
if (!env) report("no step Vyplň .env");
else {
  if (!near(text(env), "GEMINI_API_KEY", "skolagaudi-ai")) report("Vyplň .env does not say GEMINI_API_KEY comes from the project skolagaudi-ai");
  if (!near(text(env), "ANTHROPIC_API_KEY", "openwebui")) report("Vyplň .env does not say ANTHROPIC_API_KEY comes from the school's workspace openwebui");
}

const swap = guide.STEPS[at(SWAP)];
if (!swap) report(`no step ${SWAP}`);
else {
  if (swap.phase !== "Údržba") report(`${SWAP} is not in Údržba`);
  if (swap.manual !== true) report(`${SWAP} handles a secret but is not manual (the person runs it alone)`);
  // What the command does to .env and litellm, scripts/check-key-swap.sh shows by running it.
  // The copy of .env in the password manager is the only backup of the keys (Ulož .env do správce hesel), so the
  // new key goes there before the old one is revoked: a lost .env then never holds a dead key.
  // In the order the page shows them: where, then see. The command proves only that the Gateway is healthy;
  // that the provider accepts the new key shows the browser check, so the old key is revoked only after it.
  const said = [swap.where, swap.see].join(" ");
  const saved = said.search(/správc\w* hesel/i), revoked = said.search(/zruš|revok|smaž|odvolej|deaktivuj/i);
  const tried = said.search(/Claude Haiku/);
  if (saved < 0 || !/správc\w* hesel[^\n]{0,120}\.env|\.env[^\n]{0,120}správc\w* hesel/i.test(said)) report(`${SWAP} does not save the new key in the .env entry of the password manager`);
  else if (revoked < 0 || revoked < saved) report(`${SWAP} revokes the old key before the new one is saved in the password manager`);
  if (tried >= 0 && revoked >= 0 && revoked < tried) report(`${SWAP} revokes the old key before the browser check (Claude Haiku answers, the image button draws) shows the provider takes the new one`);
  if (!/Claude Haiku/.test(swap.see || "") || !/obráz/i.test(swap.see || "") || !/tlačítk/i.test(swap.see || "")) report(`${SWAP}: "see" does not check one Claude Haiku message and one image from the image button`);
}
process.exit(failed ? 1 : 0);
JS
  pass "docs/nasazeni.html: both provider keys come from the school's accounts before the caps; a key is swapped by hand and litellm recreated"
}

# On a new server the old .env holds keys that exist only in the old databases, so bootstrap can run only
# after the restore has brought them back.
check_readme_restore_order() {
  local recipe restore_line bootstrap_line
  recipe=$(awk '/^### Obnova z Google Drive/{on=1} on && /^```sh/{code=1; next} code && /^```/{exit} code' "$REPO_ROOT/README.md")
  [ -n "$recipe" ] || fail "README.md has no ### Obnova z Google Drive with a sh block"
  restore_line=$(grep -n 'scripts/restore.sh' <<<"$recipe" | head -1 | cut -d: -f1)
  bootstrap_line=$(grep -n 'scripts/bootstrap.sh' <<<"$recipe" | head -1 | cut -d: -f1)
  [ -n "$restore_line" ] && [ -n "$bootstrap_line" ] && [ "$bootstrap_line" -gt "$restore_line" ] \
    || fail "README.md: the restore from Google Drive must run scripts/bootstrap.sh after scripts/restore.sh"
  pass "README.md: the restore from Google Drive runs bootstrap only after the databases are back"
}

# No check spends provider credit: a real answer and a real image are tried by hand in the guide.
check_no_paid_checks() {
  ! grep -n -- '--paid' "$REPO_ROOT/README.md" "$REPO_ROOT/docs/nasazeni.html" "$REPO_ROOT/scripts/smoke.sh" \
    || fail "a document or smoke.sh still offers paid checks (--paid)"
  pass "no check spends provider credit"
}

main() {
  local page offline=false
  case "${1:-}" in
    --offline) offline=true ;;
    "") ;;
    *) fail "usage: scripts/check-docs.sh [--offline]" ;;
  esac
  require_tools curl grep node
  for page in $PAGES; do
    check_page_exists "$page"
    check_vocabulary "$page"
    check_mentioned_scripts_exist "$page"
    check_no_secrets "$page"
    check_repo_name "$page"
    if $offline; then info "docs/$page: links not checked (--offline)"; else check_links "$page"; fi
    pass "docs/$page: one vocabulary, no secrets$($offline || echo ", links answer")"
  done
  check_guide_prompts
  check_guide_phases
  check_guide_phase_steps
  check_overview_trip
  check_overview_counts_parts
  check_guide_clones_public_repo
  check_license
  check_guide_security_updates
  check_guide_hardens_ssh
  check_guide_prunes_images_after_smoke
  check_guide_makes_no_admin_key_by_hand
  check_dependabot_watches_images
  check_guide_backup_stays_on_server
  check_guide_turns_on_monitoring
  check_guide_matches_the_stack
  check_guide_sets_up_google_sign_in
  check_guide_takes_school_provider_keys
  check_readme_restore_order
  check_no_paid_checks
}

main "$@"
