# The data of the deployment guide (docs/nasazeni.html) for the scripts that check it. Source it after lib.sh.
# Every guide check starts from the same data: the <script id="guide-data"> of docs/nasazeni.html,
# run in a sandbox. The check's JS gets `guide` with STEPS and the helpers the page defines (null if missing).
readonly GUIDE_LOADER='const fs = require("fs"), vm = require("vm");
const html = fs.readFileSync(process.argv[2], "utf8");
const data = html.match(/<script id="guide-data">([\s\S]*?)<\/script>/);
if (!data) { console.error("✗ no <script id=\"guide-data\"> with the steps"); process.exit(1); }
const guide = {};
vm.runInNewContext(data[1] + `
this.STEPS = typeof STEPS === "undefined" ? null : STEPS;
this.promptFor = typeof promptFor === "function" ? promptFor : null;
this.phaseLabel = typeof phaseLabel === "function" ? phaseLabel : null;
this.phaseSteps = typeof phaseSteps === "function" ? phaseSteps : null;`, guide);
if (!guide.STEPS) { console.error("✗ guide-data defines no STEPS"); process.exit(1); }'

# Reads the check's JS from stdin and runs it after the loader; fails with $1 when it exits non-zero.
run_guide_check() {
  { printf '%s\n' "$GUIDE_LOADER"; cat; } | node - "$REPO_ROOT/docs/nasazeni.html" || fail "$1"
}

# Prints the command of the guide's step with this title (for the checks that run a step).
guide_step_command() {
  WANTED_STEP="$1" run_guide_check "docs/nasazeni.html: no step \"$1\" with commands" <<'JS'
const step = guide.STEPS.find((s) => s.title === process.env.WANTED_STEP);
if (!step || !step.command) process.exit(1);
console.log(step.command);
JS
}
