#!/usr/bin/env bash
# state-check.sh — dev 流程状态的确定性边界检查
set -uo pipefail

ROOT="."
BEFORE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --root) ROOT="${2:-}"; shift 2 ;;
    --before-phase) BEFORE="${2:-}"; shift 2 ;;
    -h|--help) echo "用法: state-check.sh --root DIR [--before-phase N]"; exit 0 ;;
    *) echo "ERROR: 未知参数: $1" >&2; exit 2 ;;
  esac
done

ROOT="$(cd "$ROOT" 2>/dev/null && pwd)" || { echo "ERROR: 目录不存在" >&2; exit 2; }
STATE="$ROOT/.dev/run.json"
[ -f "$STATE" ] || { echo "ERROR: 缺少 .dev/run.json" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "ERROR: state-check 需要 python3" >&2; exit 2; }

python3 - "$STATE" "$BEFORE" <<'PY'
import json, sys

path, before = sys.argv[1], sys.argv[2]
try:
    with open(path, encoding="utf-8") as fh:
        state = json.load(fh)
except Exception as exc:
    print(f"ERROR: run.json 无法解析: {exc}", file=sys.stderr)
    raise SystemExit(2)

if state.get("version") != 1:
    print("ERROR: run.json.version 必须为 1", file=sys.stderr)
    raise SystemExit(1)
stop_after = state.get("stop_after")
if stop_after not in (None, "design", "slicing"):
    print(f"ERROR: 非法 stop_after: {stop_after}", file=sys.stderr)
    raise SystemExit(1)
phase = state.get("phase")
allowed = {"criteria", "stopped", "design", "slicing", "implement", "gate", "review", "decide", "complete"}
if phase not in allowed:
    print(f"ERROR: 非法 phase: {phase}", file=sys.stderr)
    raise SystemExit(1)
if phase == "stopped":
    if stop_after is None or state.get("stopped_at") != stop_after:
        print("ERROR: stopped 状态缺少一致的 stop_after/stopped_at", file=sys.stderr)
        raise SystemExit(1)
    if before:
        print(f"STOPPED: stop_after={stop_after}", file=sys.stderr)
        raise SystemExit(3)
arch = state.get("arch_contract")
if not isinstance(arch, dict) or arch.get("origin") not in ("native", "existing", "generated", "none"):
    print("ERROR: arch_contract.origin 缺失或非法", file=sys.stderr)
    raise SystemExit(1)
criteria = state.get("criteria")
if not isinstance(criteria, list):
    print("ERROR: criteria 必须是数组", file=sys.stderr)
    raise SystemExit(1)
for index, item in enumerate(criteria):
    if not isinstance(item, dict) or not isinstance(item.get("verify"), str) or not item.get("verify", "").strip():
        print(f"ERROR: criteria[{index}] 缺少可执行 verify", file=sys.stderr)
        raise SystemExit(1)
    if not isinstance(item.get("done"), bool):
        print(f"ERROR: criteria[{index}].done 必须是布尔值", file=sys.stderr)
        raise SystemExit(1)
print(f"OK: phase={phase} stop_after={stop_after or 'null'}")
PY
