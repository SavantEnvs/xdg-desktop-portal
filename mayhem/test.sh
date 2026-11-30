#!/usr/bin/env bash
#
# mayhem/test.sh — RUN this repo's OWN functional test suite (already built by mayhem/build.sh).
# exit 0 = pass. EDIT per repo. PATCH-grade oracle: after an agent patches the source, the grader
# rebuilds (build.sh) then runs this. DELETE this file if the repo has no meaningful tests.
#
# IMPORTANT:
#  * Must assert BEHAVIOR/OUTPUT, not just exit status. The oracle has to check asserted values /
#    golden-output diffs / known-answer results — so a PATCH that "fixes" a bug by making the program
#    exit(0) (or any no-op) FAILS here. Running inputs and checking only "exit 0 / didn't crash" is
#    NOT a functional test (it's trivially reward-hackable) — use the project's real assertion suite.
#  * Do NOT build here — mayhem/build.sh already compiled the test suite (with the project's normal
#    flags). This script only RUNS the pre-built tests and reports counts. If the test runner is
#    missing, that's a build.sh bug — fail loudly rather than silently rebuilding.
#  * REQUIRED OUTPUT — a CTRF (https://ctrf.io) summary so Mayhem/the PATCH grader reads the counts:
#      - writes a CTRF JSON report to ${CTRF_REPORT:-$SRC/ctrf-report.json}, and
#      - prints a one-line `CTRF {...}` marker to stdout (same JSON, compact).
#    Only `results.summary` (with tests/passed/failed/pending/skipped/other) is required.
#    Use the emit_ctrf helper below; it computes tests = passed+failed+skipped and sets the exit
#    code (0 iff failed==0). Map your framework's output to passed/failed/skipped.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${MAYHEM_JOBS:=$(nproc)}"   # build parallelism; env-overridable, falls back to nproc (use -j"$MAYHEM_JOBS")
cd "$SRC"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
# Writes a CTRF report (file + stdout `CTRF {...}` marker) and returns non-zero iff failed>0.
emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

# Upstream's GLib unit tests, built by build.sh with normal flags (TAP output):
#   tests/test-permission-db  (3 tests; reads tests/dbs/no_tables through G_TEST_SRCDIR, as meson's env sets it)
#   tests/test-xdp-utils      (6 tests: cgroup parsing, unit-name -> app id, alternate doc path)
# A test binary that crashes or exits early leaves fewer results than planned; those count as failures.
passed=0; failed=0
run_tap() {  # <binary> <planned tests>
  local bin="$SRC/mayhem/out/$1" planned_min="$2" log rc p f planned missing
  if [ ! -x "$bin" ]; then
    echo "missing $bin — build.sh did not build it" >&2; failed=$(( failed + planned_min )); return
  fi
  log="$(mktemp)"
  G_TEST_SRCDIR="$SRC/tests" G_TEST_BUILDDIR="$SRC/tests" G_DEBUG=gc-friendly "$bin" --tap > "$log" 2>&1
  rc=$?
  cat "$log"
  p=$(grep -cE '^ok [0-9]+' "$log" || true)
  f=$(grep -cE '^not ok [0-9]+' "$log" || true)
  planned=$(sed -n 's/^1\.\.\([0-9]\+\).*/\1/p' "$log" | head -1)
  rm -f "$log"
  : "${planned:=$planned_min}"
  [ "$planned" -ge "$planned_min" ] || planned=$planned_min
  missing=$(( planned - p - f ))
  [ "$missing" -gt 0 ] && f=$(( f + missing ))
  [ "$rc" -ne 0 ] && [ "$f" -eq 0 ] && f=1
  passed=$(( passed + p )); failed=$(( failed + f ))
}
run_tap test-permission-db 3
run_tap test-xdp-utils 6
emit_ctrf "glib-test" "$passed" "$failed" 0
