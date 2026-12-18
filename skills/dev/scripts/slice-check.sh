#!/usr/bin/env bash
# slice-check.sh — 执行 .dev/tasks/*.md 中每片声明的 verify 命令
set -uo pipefail

ROOT="."
while [ $# -gt 0 ]; do
  case "$1" in
    --root) ROOT="${2:-}"; shift 2 ;;
    -h|--help) echo "用法: slice-check.sh --root DIR"; exit 0 ;;
    *) echo "ERROR: 未知参数: $1" >&2; exit 2 ;;
  esac
done
ROOT="$(cd "$ROOT" 2>/dev/null && pwd)" || { echo "ERROR: 目录不存在" >&2; exit 2; }
shopt -s nullglob
files=("$ROOT"/.dev/tasks/*.md)
[ "${#files[@]}" -eq 0 ] && { echo "OK: 没有切片"; exit 0; }

if [ -f "$ROOT/.dev/run.json" ]; then
  command -v python3 >/dev/null 2>&1 || { echo "ERROR: 存在 run.json 但缺少 python3，无法检查切片" >&2; exit 2; }
  current_fingerprint="$(python3 - "$ROOT"/.dev/tasks/*.md <<'PY2'
import hashlib, sys
h = hashlib.sha256()
for path in sorted(sys.argv[1:]):
    h.update(path.encode())
    with open(path, "rb") as fh:
        h.update(fh.read())
print(h.hexdigest())
PY2
  )"
  previous_fingerprint="$(python3 - "$ROOT/.dev/run.json" <<'PY2'
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        print(json.load(fh).get("slice_checks_fingerprint", ""))
except Exception:
    print("")
PY2
  )"
  if [ -n "$current_fingerprint" ] && [ "$current_fingerprint" = "$previous_fingerprint" ]; then
    echo "OK: 切片 verify 已按指纹验证（跳过重复执行）"
    exit 0
  fi
fi

count=0
for file in "${files[@]}"; do
  found=0
  index=0
  while IFS= read -r line; do
    if [[ "$line" =~ ^[[:space:]]*verify:[[:space:]]*(.+)$ ]]; then
      found=1; count=$((count + 1)); index=$((index + 1)); cmd="${BASH_REMATCH[1]}"
      echo "RUN: $(basename "$file"): $cmd"
      (cd "$ROOT" && bash -lc "$cmd")
      rc=$?
      if [ -f "$ROOT/.dev/run.json" ]; then
        command -v python3 >/dev/null 2>&1 || { echo "ERROR: 存在 run.json 但缺少 python3，无法镜像切片 verify" >&2; exit 2; }
        python3 - "$ROOT/.dev/run.json" "$(basename "$file")" "$index" "$cmd" "$([ "$rc" -eq 0 ] && echo true || echo false)" <<'PY'
import json, sys
path, filename, index, command, done = sys.argv[1:]
with open(path, encoding="utf-8") as fh:
    state = json.load(fh)
criteria = state.setdefault("criteria", [])
item_id = f"slice:{filename}:{index}"
item = {"id": item_id, "text": f"切片 {filename} 的 verify", "verify": command, "done": done == "true"}
for i, existing in enumerate(criteria):
    if isinstance(existing, dict) and existing.get("id") == item_id:
        criteria[i] = item
        break
else:
    criteria.append(item)
with open(path, "w", encoding="utf-8") as fh:
    json.dump(state, fh, ensure_ascii=False, indent=2)
    fh.write("\n")
PY
      fi
      [ "$rc" -eq 0 ] || { echo "FAIL: $(basename "$file")" >&2; exit 1; }
    fi
  done < "$file"
  [ "$found" -eq 1 ] || { echo "ERROR: 切片缺少 verify: $file" >&2; exit 1; }
done
echo "OK: 已执行 $count 条切片 verify"
if [ -f "$ROOT/.dev/run.json" ]; then
  python3 - "$ROOT/.dev/run.json" "$current_fingerprint" <<'PY2'
import json, sys
path, fingerprint = sys.argv[1:]
with open(path, encoding="utf-8") as fh:
    state = json.load(fh)
state["slice_checks_fingerprint"] = fingerprint
with open(path, "w", encoding="utf-8") as fh:
    json.dump(state, fh, ensure_ascii=False, indent=2)
    fh.write("\n")
PY2
fi
