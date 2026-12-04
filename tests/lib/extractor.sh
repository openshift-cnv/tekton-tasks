# tests/lib/extractor.sh
# Layer 4 runtime YAML script, wiring & function extractor for fbc/fbc-post-release.yaml.

extract_fbc_pipeline_artifacts() {
  local pipeline_yaml="$1" out_dir="$2"
  mkdir -p "${out_dir}"
  python3 - "${pipeline_yaml}" "${out_dir}" <<'PYEOF'
import json, os, sys, yaml

yaml_path, out_dir = sys.argv[1:3]
with open(yaml_path, "r", encoding="utf-8") as f:
    docs = [d for d in yaml.safe_load_all(f) if isinstance(d, dict)]
if not docs:
    sys.exit("No YAML documents found in " + yaml_path)
doc = docs[0]
spec = doc.get("spec") or {}

def write_step_script(prefix, step_obj):
    scr = (step_obj or {}).get("script") or ""
    with open(os.path.join(out_dir, f"{prefix}.sh"), "w", encoding="utf-8") as sf:
        sf.write(scr)

def extract_param_defs(param_list):
    out = []
    for p in param_list or []:
        if isinstance(p, dict) and p.get("name"):
            out.append({
                "name": p["name"],
                "has_default": "default" in p,
                "default": "" if p.get("default") is None else str(p.get("default")),
            })
    return out

def extract_task_wiring(task_obj):
    ts = (task_obj or {}).get("taskSpec") or {}
    call_params = {}
    for p in (task_obj or {}).get("params") or []:
        if isinstance(p, dict) and p.get("name"):
            call_params[p["name"]] = "" if p.get("value") is None else str(p.get("value"))
    volumes = [
        v.get("name")
        for v in (ts.get("volumes") or [])
        if isinstance(v, dict) and v.get("name") and "emptyDir" in v
    ]
    steps_map = {}
    for idx, st in enumerate(ts.get("steps") or []):
        if not isinstance(st, dict):
            continue
        sname = st.get("name") or f"step-{idx}"
        steps_map[sname] = {
            "env": list(st.get("env") or []),
            "volume_mounts": list(st.get("volumeMounts") or []),
        }
    return {
        "call_params": call_params,
        "spec_params": extract_param_defs(ts.get("params")),
        "volumes": volumes,
        "steps": steps_map,
    }

get_info_task = next((t for t in (spec.get("tasks") or []) if t.get("name") == "get-info"), {})
ts_steps = ((get_info_task.get("taskSpec") or {}).get("steps") or [])
step_gi = next((s for s in ts_steps if s.get("name") == "get-info"), {})
step_us = next((s for s in ts_steps if s.get("name") == "update-smartsheet"), {})

finally_tasks = spec.get("finally") or []
slack_task = next((t for t in finally_tasks if t.get("name") == "slack-webhook-notification"), {})
slack_steps = ((slack_task.get("taskSpec") or {}).get("steps") or [])
step_sl = slack_steps[0] if slack_steps else {}

write_step_script("step-get-info", step_gi)
write_step_script("step-update-smartsheet", step_us)
write_step_script("step-slack", step_sl)

wiring = {
    "pipeline_params": extract_param_defs(spec.get("params")),
    "tasks": {
        "get-info": extract_task_wiring(get_info_task),
        "slack-webhook-notification": extract_task_wiring(slack_task),
    },
}
with open(os.path.join(out_dir, "pipeline-wiring.json"), "w", encoding="utf-8") as wf:
    json.dump(wiring, wf, indent=2)
PYEOF
}

# Extracts all top-level bash function definitions (supporting both `fn() {` and
# `function fn() {` / `function fn {`) and optional ERR/EXIT trap lines from a script,
# skipping lines inside quoted heredocs (<<'LIB'..LIB, <<'EOF'..EOF).
extract_step_functions_and_traps() {
  local script_file="$1" funcs_out="$2" traps_out="$3"
  python3 - "${script_file}" "${funcs_out}" "${traps_out}" <<'PYEOF'
import re, sys

script_path, funcs_out, traps_out = sys.argv[1:4]
lines = open(script_path, "r", encoding="utf-8").read().splitlines(keepends=True)

func_start_re = re.compile(
    r'^(?P<indent>[ \t]*)(?:function[ \t]+(?P<fn1>[A-Za-z_][A-Za-z0-9_]*)(?:[ \t]*\(\))?|(?P<fn2>[A-Za-z_][A-Za-z0-9_]*)[ \t]*\(\))[ \t]*\{(?P<rest>.*)$'
)
trap_re = re.compile(r'^[ \t]*trap[ \t]+.+?[ \t]+(?:ERR|EXIT)\b.*$')
heredoc_re = re.compile(r'(?<!<)<<(?P<dash>-?)[ \t]*(?:[\'"](?P<qdelim>[A-Za-z_][A-Za-z0-9_]*)[\'"]|\\?(?P<udelim>[A-Z_][A-Z0-9_]+))\b')

def match_heredoc(raw_line):
    stripped = raw_line.rstrip("\r\n")
    if stripped.lstrip().startswith("#") or "((" in stripped:
        return None
    m = heredoc_re.search(stripped)
    if not m:
        return None
    delim = m.group("qdelim") or m.group("udelim")
    return (delim, m.group("dash") == "-")

def is_heredoc_end(raw_line, hd):
    delim, allow_tabs = hd
    s = raw_line.rstrip("\r\n")
    return (s.lstrip("\t") if allow_tabs else s) == delim

funcs = []
traps = []
i = 0
while i < len(lines):
    line = lines[i]
    stripped = line.rstrip("\r\n")
    m = func_start_re.match(stripped)
    if m and len(m.group("indent")) == 0:
        rest = m.group("rest")
        if "}" in rest and rest.rstrip().endswith("}"):
            funcs.append(line)
            i += 1
            continue
        block = [line]
        hd = match_heredoc(line)
        i += 1
        while i < len(lines):
            cur = lines[i]
            block.append(cur)
            if hd is not None:
                if is_heredoc_end(cur, hd):
                    hd = None
                i += 1
                continue
            hd = match_heredoc(cur)
            if hd is None and cur.rstrip("\r\n") == "}":
                i += 1
                break
            i += 1
        funcs.extend(block)
        funcs.append("\n")
        continue
    hd_top = match_heredoc(line)
    if hd_top is not None:
        i += 1
        while i < len(lines):
            if is_heredoc_end(lines[i], hd_top):
                i += 1
                break
            i += 1
        continue
    if trap_re.match(stripped):
        traps.append(line if line.endswith("\n") else line + "\n")
    i += 1

with open(funcs_out, "w", encoding="utf-8") as f:
    f.writelines(funcs)
with open(traps_out, "w", encoding="utf-8") as f:
    f.writelines(traps)
PYEOF
}
