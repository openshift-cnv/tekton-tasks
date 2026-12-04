# tests/lib/assertions.sh
# Layer 2 ATDD assertion helpers and non-aborting scenario counters.

PASS_COUNT=0
FAIL_COUNT=0
CURRENT_SCENARIO=""

begin_scenario() {
  CURRENT_SCENARIO="$1"
  echo "# === ${CURRENT_SCENARIO} ==="
}

pass() {
  echo "ok - $1"
  PASS_COUNT=$((PASS_COUNT + 1))
}

fail() {
  echo "not ok - $1"
  FAIL_COUNT=$((FAIL_COUNT + 1))
}

assert_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "${actual}" == "${expected}" ]]; then
    pass "${desc}"
  else
    fail "${desc} (expected=${expected@Q}, got=${actual@Q})"
  fi
}

assert_ne() {
  local desc="$1" unexpected="$2" actual="$3"
  if [[ "${actual}" != "${unexpected}" ]]; then
    pass "${desc}"
  else
    fail "${desc} (unexpected=${unexpected@Q})"
  fi
}

assert_contains() {
  local desc="$1" needle="$2" haystack="$3"
  if [[ "${haystack}" == *"${needle}"* ]]; then
    pass "${desc}"
  else
    fail "${desc} (missing substring ${needle@Q})"
  fi
}

assert_not_contains() {
  local desc="$1" needle="$2" haystack="$3"
  if [[ "${haystack}" != *"${needle}"* ]]; then
    pass "${desc}"
  else
    fail "${desc} (unexpected substring ${needle@Q})"
  fi
}

assert_matches() {
  local desc="$1" regex="$2" actual="$3"
  if [[ "${actual}" =~ ${regex} ]]; then
    pass "${desc}"
  else
    fail "${desc} (regex=${regex@Q}, got=${actual@Q})"
  fi
}

read_result_file() {
  local name="$1"
  local path="${TEKTON_RESULTS_DIR}/${name}"
  if [[ -f "${path}" ]]; then
    cat "${path}"
  else
    printf '__MISSING__'
  fi
}

assert_result_eq() {
  local desc="$1" name="$2" expected="$3"
  local actual
  actual="$(read_result_file "${name}")"
  assert_eq "${desc} [result:${name}]" "${expected}" "${actual}"
}

assert_result_nonempty_under_200() {
  local desc="$1" name="$2"
  local actual len
  actual="$(read_result_file "${name}")"
  len="${#actual}"
  if [[ "${actual}" != "__MISSING__" && -n "${actual}" && "${len}" -lt 200 ]]; then
    pass "${desc} [result:${name} len=${len}]"
  else
    fail "${desc} [result:${name} expected non-empty <200 chars, got=${actual@Q} len=${len}]"
  fi
}

assert_ascii_tail_has_error() {
  local desc="$1" log_file="$2"
  local check_out=""
  if [[ ! -f "${log_file}" ]]; then
    fail "${desc} (missing log file)"
    return
  fi
  if check_out=$(python3 - "${log_file}" <<'PYEOF'
import sys

raw = open(sys.argv[1], "rb").read()
tail_1500 = raw[-1500:]
idx_warn = tail_1500.find(b"=== WARNINGS (count=")
idx_err = tail_1500.find(b"=== ERRORS (exit=")
if idx_err < 0:
    print("missing '=== ERRORS (exit=' in last 1500 bytes")
    sys.exit(1)
start = idx_warn if (idx_warn >= 0 and idx_warn < idx_err) else idx_err
ascii_block = tail_1500[start:]
if len(ascii_block) >= 600:
    print(f"ASCII tail block >= 600 bytes ({len(ascii_block)}B)")
    sys.exit(1)
bad = [b for b in ascii_block if b not in (9, 10) and not (32 <= b <= 126)]
if bad:
    print(f"non-ASCII or control bytes in tail block: {bad[:10]}")
    sys.exit(1)
print(f"len={len(ascii_block)}B")
PYEOF
  ); then
    pass "${desc} (${check_out})"
  else
    fail "${desc} (${check_out})"
  fi
}
