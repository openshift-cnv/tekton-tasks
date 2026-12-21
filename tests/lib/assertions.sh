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

assert_kubectl_calls_no_bare_rto() {
  local desc="$1" jsonl_path="$2" expected_count="${3:-}"
  if [[ ! -f "${jsonl_path}" ]]; then
    fail "${desc} (missing ${jsonl_path})"
    return
  fi
  local check_out=""
  if check_out=$(python3 - "${jsonl_path}" "${expected_count}" <<'PYEOF'
import json, sys

rows = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8") if l.strip()]
exp_str = sys.argv[2]
errs = []
if exp_str:
    exp_n = int(exp_str)
    if len(rows) != exp_n:
        errs.append(f"expected {exp_n} kubectl calls, got {len(rows)}")
elif not rows:
    errs.append("expected >=1 kubectl calls, got 0")

for idx, r in enumerate(rows):
    args = r.get("args") or []
    pre_dd = args[:args.index("--")] if "--" in args else args
    rto_vals = []
    has_srv = False
    i = 0
    while i < len(pre_dd):
        a = pre_dd[i]
        if a == "--request-timeout":
            val = pre_dd[i + 1] if i + 1 < len(pre_dd) else ""
            rto_vals.append(val)
            i += 2
            continue
        if a.startswith("--request-timeout="):
            rto_vals.append(a.split("=", 1)[1])
            i += 1
            continue
        if a == "--server":
            if i + 1 < len(pre_dd) and pre_dd[i + 1].strip():
                has_srv = True
            i += 2
            continue
        if a.startswith("--server="):
            if a.split("=", 1)[1].strip():
                has_srv = True
            i += 1
            continue
        i += 1
    bad_vals = [v for v in rto_vals if v != "0" and not has_srv]
    if bad_vals:
        errs.append(f"call[{idx}] {r.get('pos')} passed bare --request-timeout={bad_vals!r}: {args}")

if errs:
    print("; ".join(errs))
    sys.exit(1)
print(f"{len(rows)} call(s) omit bare non-zero --request-timeout")
PYEOF
  ); then
    pass "${desc} (${check_out})"
  else
    fail "${desc}: ${check_out}"
  fi
}
