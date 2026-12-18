#!/usr/bin/env bash
# gate.sh — Go 项目的确定性质量门禁
#
# 设计约束：
#   1. 零外部依赖（不需要 jq）；只用 go / git / grep / awk / sort（arch 段需 python3，缺则 skip）
#   2. 每道门禁只有两种结果：退出码 0 或非 0 —— 不产生"评分"
#   3. lint 默认只检查相对基线的**新增**问题（--new-from-rev），避免存量告警卡死循环
#   4. 依赖文件变更默认视为门禁失败，需 --allow-mod-changes 显式放行
#   5. arch 只在仓库提供 .arch.json 时启用；同样只查基线之后改动的包
#
# 用法：
#   gate.sh [--root DIR] [--json] [--race] [--bench[=PATTERN]]
#           [--base REV] [--allow-mod-changes] [--skip a,b,c]
#           [--arch-config FILE] [--require-arch] [--native-arch PATH]
#           [--metric-line] [--metric-name NAME]
#
# 环境变量：BENCH_RUNS、BENCH_PKG、ARCH_CONFIG（默认 .arch.json）、ARCH_VERIFY（默认 1）、
#           METRIC_NAME（默认 ns_per_op）、
#           BENCH_LOCK（bench 互斥锁目录；为空则不加锁，单需求用法零影响）、
#           BENCH_LOCK_TIMEOUT（等锁上限秒数，默认 1200）
# --require-arch：缺契约直接判失败（dev 循环默认带；无契约就不该声称架构没问题）
# --native-arch：声明项目用原生判定（如 internal/archgate），arch 段跳过并注明原因；
#               判定本身由调用方直接跑那个测试/脚本，不在本门禁内重复实现
# --metric-line：在汇总后打印 "METRIC <名字>=<值>" 供 loop metric 抽取（无 bench则不打印）
# --metric-name：指标名。调用方应与 loop.conf 的 METRIC_NAME 保持一致，避免账本记的
#               名字和实际测的指标不是一回事
#
# 退出码：0 = 全部门禁通过（或跳过）；1 = 有门禁失败；2 = 环境不可用

set -uo pipefail

ROOT="$PWD"
JSON=0
RACE=0
BENCH=0
BENCH_PATTERN="."
BASE_REV=""
ALLOW_MOD=0
REQUIRE_ARCH=0
NATIVE_ARCH=""
METRIC_LINE=0
METRIC_NAME="${METRIC_NAME:-ns_per_op}"
SKIP=""
ARCH_CONFIG="${ARCH_CONFIG:-.arch.json}"
ARCH_BASELINE="${ARCH_BASELINE:-}"
BENCH_RUNS="${BENCH_RUNS:-3}"
BENCH_PKG="${BENCH_PKG:-./...}"
BENCH_LOCK="${BENCH_LOCK:-}"
BENCH_LOCK_TIMEOUT="${BENCH_LOCK_TIMEOUT:-1200}"

while [ $# -gt 0 ]; do
  case "$1" in
    --root)   ROOT="$2"; shift 2 ;;
    --json)   JSON=1; shift ;;
    --race)   RACE=1; shift ;;
    --bench)  BENCH=1; shift ;;
    --bench=*) BENCH=1; BENCH_PATTERN="${1#--bench=}"; shift ;;
    --base)   BASE_REV="$2"; shift 2 ;;
    --allow-mod-changes) ALLOW_MOD=1; shift ;;
    --skip)   SKIP="$2"; shift 2 ;;
    --arch-config) ARCH_CONFIG="$2"; shift 2 ;;
    --tightened-from) ARCH_BASELINE="$2"; shift 2 ;;
    --require-arch) REQUIRE_ARCH=1; shift ;;
    --native-arch) NATIVE_ARCH="$2"; shift 2 ;;
    --native-arch=*) NATIVE_ARCH="${1#--native-arch=}"; shift ;;
    --metric-line) METRIC_LINE=1; shift ;;
    --metric-name) METRIC_NAME="$2"; shift 2 ;;
    --metric-name=*) METRIC_NAME="${1#--metric-name=}"; shift ;;
    -h|--help) awk 'NR>1 { if ($0 == "") exit; sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    *) echo "未知参数: $1" >&2; exit 2 ;;
  esac
done

cd "$ROOT" 2>/dev/null || { echo "路径不存在: $ROOT" >&2; exit 2; }
[ -f go.mod ] || { echo "不是 Go 模块（缺 go.mod）: $ROOT" >&2; exit 2; }
command -v go >/dev/null 2>&1 || { echo "未安装 go" >&2; exit 2; }
if [ -n "$BASE_REV" ] && ! git rev-parse --verify -q "$BASE_REV" >/dev/null 2>&1; then
  echo "无效基线: $BASE_REV" >&2
  exit 2
fi

OUT_DIR="$ROOT/.dev/gate/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT_DIR"

skipped() { case ",$SKIP," in *",$1,"*) return 0 ;; *) return 1 ;; esac; }

# 结果累积：用于最终 JSON 与汇总表
RESULT_NAMES=""; RESULT_STATUS=""; RESULT_RC=""; RESULT_MS=""
METRIC_VALUE=""
FAILED=0

now_ms() {
  local t; t=$(date +%s%3N 2>/dev/null)
  if [[ "$t" =~ ^[0-9]+$ ]] && [ "${#t}" -gt 10 ]; then echo "$t"; else echo $(( $(date +%s) * 1000 )); fi
}

record() {
  RESULT_NAMES="$RESULT_NAMES $1"
  RESULT_STATUS="$RESULT_STATUS $2"
  RESULT_RC="$RESULT_RC $3"
  RESULT_MS="$RESULT_MS $4"
}

# run_stage <name> <command...>
run_stage() {
  local name="$1"; shift
  if skipped "$name"; then
    echo "  [SKIP] $name"
    record "$name" skip 0 0
    return 0
  fi
  local log="$OUT_DIR/$name.log" t0 t1 rc
  t0=$(now_ms)
  ( "$@" ) >"$log" 2>&1
  rc=$?
  t1=$(now_ms)
  if [ "$rc" -eq 0 ]; then
    echo "  [ OK ] $name ($((t1-t0))ms)"
    record "$name" pass 0 $((t1-t0))
    return 0
  fi
  echo "  [FAIL] $name (rc=$rc, $((t1-t0))ms)  日志: $log"
  tail -12 "$log" | sed 's/^/         | /'
  record "$name" fail "$rc" $((t1-t0))
  FAILED=1
  return 1
}

median_of() { grep -E '^-?[0-9]+\.?[0-9]*$' | sort -g | awk '{a[NR]=$1} END{ if (NR==0) exit 1; print a[int((NR+1)/2)] }'; }

# ---- bench 互斥锁（仅 BENCH_LOCK 非空时启用）----
# 多棵 worktree 同时 bench 会争 CPU，ns/op 系统性虚高，loop 据此给出的 KEEP/REVERT 是错的。
# 用 mkdir 而非 flock：Windows Git Bash 没有 flock，而 mkdir 在单一文件系统上是原子的。
bench_lock_acquire() {  # $1=lockdir $2=timeout_sec；占用则轮询，超时返回 1
  local d="$1" t="$2" waited=0
  mkdir -p "$(dirname "$d")" 2>/dev/null || true
  while ! mkdir "$d" 2>/dev/null; do
    # 残留锁：持有者超过 30 分钟未更新，视为进程已死
    if [ -d "$d" ] && [ -n "$(find "$d" -maxdepth 0 -mmin +30 2>/dev/null)" ]; then
      rm -f "$d/owner" 2>/dev/null || true
      rmdir "$d" 2>/dev/null || true
      continue
    fi
    [ "$waited" -ge "$t" ] && return 1
    sleep 5; waited=$((waited + 5))
  done
  printf '%s %s\n' "$$" "$(date '+%Y-%m-%dT%H:%M:%S%z')" > "$d/owner" 2>/dev/null || true
  echo "  [ .. ] bench 已取锁 $d"
  return 0
}

bench_lock_release() {  # $1=lockdir
  local d="$1"
  rm -f "$d/owner" 2>/dev/null || true
  rmdir "$d" 2>/dev/null || true
}

# 基线探测（lint 与 arch 共用）：--base 优先，其次当前分支的 upstream、origin/main、origin/master。
# 刻意不用本地 main/master：本地分支就是当前工作，拿它当基线等于"什么都没改"，门禁会静默放过。
detect_base() {
  if [ -n "$BASE_REV" ]; then
    git rev-parse --verify -q "$BASE_REV" >/dev/null 2>&1 || { echo "无效基线: $BASE_REV" >&2; return 1; }
    return 0
  fi
  git rev-parse --git-dir >/dev/null 2>&1 || return 1
  local up
  up=$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null) || up=""
  for cand in "$up" origin/main origin/master; do
    [ -n "$cand" ] || continue
    if git rev-parse --verify -q "$cand" >/dev/null 2>&1; then BASE_REV="$cand"; return 0; fi
  done
  return 1
}

# python 解释器探测（arch 与 buildtags 共用）
detect_py() {
  GATE_PY=""
  if command -v python3 >/dev/null 2>&1; then GATE_PY=python3
  elif command -v python >/dev/null 2>&1; then GATE_PY=python
  elif command -v py >/dev/null 2>&1; then GATE_PY=py
  fi
}

git_path_changed() {
  local path="$1"
  if [ -n "$BASE_REV" ] && git rev-parse --verify -q "$BASE_REV" >/dev/null 2>&1; then
    git diff --quiet "$BASE_REV" -- "$path" 2>/dev/null || return 0
  fi
  git diff --quiet -- "$path" 2>/dev/null || return 0
  git diff --quiet --cached -- "$path" 2>/dev/null || return 0
  git ls-files --others --exclude-standard -- "$path" | grep -q . && return 0
  return 1
}

validate_arch_baseline() {
  [ -n "$ARCH_BASELINE" ] || return 0
  local base_abs base_real cfg_real root_real
  case "$ARCH_BASELINE" in
    /*) base_abs="$ARCH_BASELINE" ;;
    *) base_abs="$ROOT/$ARCH_BASELINE" ;;
  esac
  [ -f "$base_abs" ] || { echo "  [FAIL] arch_verify (tightened 基线不存在: $base_abs)"; return 1; }
  base_real="$(cd "$(dirname "$base_abs")" 2>/dev/null && pwd)/$(basename "$base_abs")"
  cfg_real="$(cd "$(dirname "$ARCH_CONFIG_ABS")" 2>/dev/null && pwd)/$(basename "$ARCH_CONFIG_ABS")"
  root_real="$(cd "$ROOT" 2>/dev/null && pwd)"
  case "$base_real" in "$root_real"/*) ;; *) echo "  [FAIL] arch_verify (tightened 基线必须位于仓库内: $base_abs)"; return 1 ;; esac
  [ "$base_real" != "$cfg_real" ] || { echo "  [FAIL] arch_verify (tightened 基线不能与当前契约相同文件)"; return 1; }
  return 0
}

echo "=== go-gate @ $ROOT ==="
echo "  日志目录: $OUT_DIR"

# 让依赖守卫与后续 lint/arch 使用同一条基线口径。
detect_base >/dev/null 2>&1 || true

# ---- 1. 依赖守卫：go.mod / go.sum 变更需显式批准 ----
if skipped mod_guard; then
  echo "  [SKIP] mod_guard"; record mod_guard skip 0 0
elif [ "$ALLOW_MOD" -eq 1 ]; then
  echo "  [ OK ] mod_guard (已显式放行 --allow-mod-changes)"; record mod_guard pass 0 0
else
  if git rev-parse --git-dir >/dev/null 2>&1; then
    mod_changed=0
    if [ -n "$BASE_REV" ] && git rev-parse --verify -q "$BASE_REV" >/dev/null 2>&1; then
      git diff --quiet "$BASE_REV" -- go.mod go.sum go.work go.work.sum 2>/dev/null || mod_changed=1
    fi
    git diff --quiet -- go.mod go.sum go.work go.work.sum 2>/dev/null || mod_changed=1
    git diff --quiet --cached -- go.mod go.sum go.work go.work.sum 2>/dev/null || mod_changed=1
    if git ls-files --others --exclude-standard -- go.mod go.sum go.work go.work.sum | grep -q .; then mod_changed=1; fi
    if [ "$mod_changed" -eq 0 ]; then
      echo "  [ OK ] mod_guard (依赖文件未变更)"; record mod_guard pass 0 0
    else
      echo "  [FAIL] mod_guard: Go 模块/工作区依赖文件发生变更"
      git diff --stat "${BASE_REV:-HEAD}" -- go.mod go.sum go.work go.work.sum | sed 's/^/         | /'
      echo "         如属预期，加 --allow-mod-changes 重跑"
      record mod_guard fail 1 0
      FAILED=1
    fi
  else
    echo "  [SKIP] mod_guard (非 git 仓库)"; record mod_guard skip 0 0
  fi
fi

# ---- 2. 编译 ----
run_stage build go build ./... || true

# ---- 3. 静态检查（vet 永远是全量，速度快且基线干净的项目应全绿）----
run_stage vet go vet ./... || true

# ---- 4. 分层依赖门禁（仓库提供 .arch.json 时启用）----
# build / vet / test 都不会因为"domain import 了 infra"而变红——架构违规在测试判据里是零信号，
# 只能靠 import 图判定。检查范围与 lint 对齐：只查基线之后改动的包，存量欠账不阻断循环。
detect_py
ARCH_SCRIPT="$(cd "$(dirname "$0")" 2>/dev/null && pwd)/check-arch.py"
case "$ARCH_CONFIG" in
  /*) ARCH_CONFIG_ABS="$ARCH_CONFIG" ;;
  *)  ARCH_CONFIG_ABS="$ROOT/$ARCH_CONFIG" ;;
esac
if skipped arch; then
  echo "  [SKIP] arch"; record arch skip 0 0
  echo "  [SKIP] arch_verify"; record arch_verify skip 0 0
elif [ -n "$NATIVE_ARCH" ]; then
  # 原生判定优先：一旦声明，绝不读 .arch.json。否则仓库里遗留的旧契约会
  # 在两套规则并存时悄悄顶替原生判定，而且输出还是绿的——正是要防的假判据。
  [ "$REQUIRE_ARCH" -eq 1 ] && echo "  [warn] --require-arch 与 --native-arch 同时给出；原生判定优先"
  case "$NATIVE_ARCH" in
    /*) NATIVE_ARCH_ABS="$NATIVE_ARCH" ;;
    *)  NATIVE_ARCH_ABS="$ROOT/$NATIVE_ARCH" ;;
  esac
  NATIVE_ARCH_REAL="$(cd "$(dirname "$NATIVE_ARCH_ABS")" 2>/dev/null && pwd)/$(basename "$NATIVE_ARCH_ABS")"
  ROOT_REAL="$(cd "$ROOT" 2>/dev/null && pwd)"
  case "$NATIVE_ARCH_REAL" in
    "$ROOT_REAL"|"$ROOT_REAL"/*) NATIVE_ARCH_IN_ROOT=1 ;;
    *) NATIVE_ARCH_IN_ROOT=0 ;;
  esac
  if [ ! -e "$NATIVE_ARCH_ABS" ] || [ "$NATIVE_ARCH_IN_ROOT" -ne 1 ]; then
    echo "  [FAIL] arch (原生契约路径不存在或不在仓库内: $NATIVE_ARCH_ABS)"
    echo "         --native-arch 必须指向仓库内已存在的原生判定目录或文件。"
    record arch fail 2 0; record arch_verify fail 2 0; FAILED=1
  elif [ -f "$ARCH_CONFIG_ABS" ]; then
    echo "  [warn] 仓库仍有 ${ARCH_CONFIG}，但已声明原生判定；本次不读它。"
    echo "         两套分层规则并存必然漂移，请核实后移走或删除旧契约。"
    echo "  [SKIP] arch (原生契约 $NATIVE_ARCH 由调用方直接判定，不另造 .arch.json)"
    record arch skip 0 0; record arch_verify skip 0 0
  else
    echo "  [SKIP] arch (原生契约 $NATIVE_ARCH 由调用方直接判定，不另造 .arch.json)"
    record arch skip 0 0; record arch_verify skip 0 0
  fi
elif [ ! -f "$ARCH_CONFIG_ABS" ]; then
  if [ "$REQUIRE_ARCH" -eq 1 ]; then
    echo "  [FAIL] arch (缺少 ${ARCH_CONFIG}，且已声明 --require-arch：本项目必须先落契约)"
    echo "         目录按层切:  python3 $ARCH_SCRIPT --root $ROOT --init --write"
    echo "         目录不按层切: python3 $ARCH_SCRIPT --root $ROOT --evidence  # 据此写，再 --verify"
    record arch fail 2 0; record arch_verify fail 2 0; FAILED=1
  else
    echo "  [SKIP] arch (仓库无 ${ARCH_CONFIG}，无架构契约可判)"
    echo "         目录按层切:  python3 $ARCH_SCRIPT --root $ROOT --init          # 打印初稿（含反向依赖清单）"
    echo "         目录不按层切: python3 $ARCH_SCRIPT --root $ROOT --evidence    # 包图+重复目录名+文档分层陈述，交给模型写契约"
    echo "         落盘后自检:   python3 $ARCH_SCRIPT --root $ROOT --verify"
    record arch skip 0 0; record arch_verify skip 0 0
  fi
elif [ -z "$GATE_PY" ]; then
  if [ "$REQUIRE_ARCH" -eq 1 ]; then
    echo "  [FAIL] arch (未找到 python3/python/py，无法执行架构门禁)"
    record arch fail 2 0; record arch_verify fail 2 0; FAILED=1
  else
    echo "  [SKIP] arch (未找到 python3/python/py)"; record arch skip 0 0; record arch_verify skip 0 0
  fi
elif [ ! -f "$ARCH_SCRIPT" ]; then
  echo "  [SKIP] arch (缺 check-arch.py，应与 gate.sh 同目录)"; record arch skip 0 0; record arch_verify skip 0 0
else
  ARCH_ARGS=(--root "$ROOT" --config "$ARCH_CONFIG_ABS")
  if [ -z "$ARCH_BASELINE" ] && [ "$(basename "$ARCH_CONFIG_ABS")" = ".arch.json" ] && [ -f "$(dirname "$ARCH_CONFIG_ABS")/.arch.base.json" ]; then
    ARCH_BASELINE="$(dirname "$ARCH_CONFIG_ABS")/.arch.base.json"
  fi
  ARCH_CONFIG_CHANGED=0
  git_path_changed "$ARCH_CONFIG" && ARCH_CONFIG_CHANGED=1
  if [ "$ARCH_CONFIG_CHANGED" -eq 1 ]; then
    echo "  [info] 架构契约已变更，执行全量 import 图检查"
    ARCH_ARGS+=(--all)
  elif detect_base; then
    echo "  [info] arch 仅检查 $BASE_REV 之后改动的包"
    ARCH_ARGS+=(--changed-only --base "$BASE_REV")
  else
    echo "  [info] arch 未探测到基线，全量检查"
  fi
  # 契约自检：前缀写错/包漏归层时，判定会静默全绿——比没有门禁更危险。
  # 校验的是"规则能不能真的触发"，与本次改动无关，所以不做增量。
  VERIFY_FAIL=0
  if ! validate_arch_baseline; then
    VERIFY_FAIL=1
    record arch_verify fail 2 0
  fi
  if [ "$VERIFY_FAIL" -eq 1 ]; then
    :
  elif skipped arch_verify; then
    echo "  [SKIP] arch_verify"
    record arch_verify skip 0 0
  elif [ "${ARCH_VERIFY:-1}" != "1" ]; then
    echo "  [SKIP] arch_verify (ARCH_VERIFY=$ARCH_VERIFY)"
    record arch_verify skip 0 0
  else
    VERIFY_ARGS=(--root "$ROOT" --config "$ARCH_CONFIG_ABS" --verify)
    if [ -n "$ARCH_BASELINE" ]; then VERIFY_ARGS+=(--tightened-from "$ARCH_BASELINE"); fi
    if "$GATE_PY" "$ARCH_SCRIPT" "${VERIFY_ARGS[@]}" >"$OUT_DIR/arch_verify.log" 2>&1; then
      echo "  [ OK ] arch_verify"
      record arch_verify pass 0 0
    else
      VERIFY_FAIL=1
      echo "  [FAIL] arch_verify (契约本身有错)  日志: $OUT_DIR/arch_verify.log"
      tail -12 "$OUT_DIR/arch_verify.log" | sed 's/^/         | /'
      record arch_verify fail 1 0
    fi
  fi
  run_stage arch "$GATE_PY" "$ARCH_SCRIPT" "${ARCH_ARGS[@]}" || true
  if [ "$VERIFY_FAIL" -eq 1 ]; then FAILED=1; fi
fi

# ---- 5. 构建标签门禁（仓库提供 scripts/check-build-tags.py 时启用）----
# 带 -tags 的 test-only 包（integration/soak 之类）不在 ./... 的视野里：
# build/vet/test 全都看不见它们，接口变更只有编译矩阵能抓到（与 CI 对齐）。
# 两层判定：注册表一致性（自定义标签双向登记）+ 按标签只编译 test-only 包。
# GATE_PY 已由第 4 段的 detect_py 探测。
if [ ! -f scripts/check-build-tags.py ]; then
  echo "  [SKIP] buildtags (仓库无 scripts/check-build-tags.py)"; record buildtags skip 0 0
  echo "  [SKIP] buildtags_compile (仓库无 scripts/check-build-tags.py)"; record buildtags_compile skip 0 0
elif [ -z "$GATE_PY" ]; then
  echo "  [SKIP] buildtags (未找到 python3/python/py)"; record buildtags skip 0 0
  echo "  [SKIP] buildtags_compile (未找到 python3/python/py)"; record buildtags_compile skip 0 0
else
  run_stage buildtags "$GATE_PY" scripts/check-build-tags.py || true
  run_stage buildtags_compile "$GATE_PY" scripts/check-build-tags.py --compile || true
fi

# ---- 6. 单元测试 ----
run_stage test go test ./... || true

# ---- 7. 竞态检测（显式开启；比默认测试慢 2-5 倍）----
if [ "$RACE" -eq 1 ]; then
  run_stage race go test -race ./... || true
fi

# ---- 8. lint（仅针对基线之后的新增代码）----
if skipped lint; then
  echo "  [SKIP] lint"; record lint skip 0 0
elif ! command -v golangci-lint >/dev/null 2>&1; then
  echo "  [SKIP] lint (未安装 golangci-lint)"
  record lint skip 0 0
else
  if [ -n "$BASE_REV" ] || detect_base; then
    echo "  [info] lint 仅检查 $BASE_REV 之后的新增问题"
    run_stage lint golangci-lint run --new-from-rev="$BASE_REV" ./... || true
  else
    echo "  [warn] 未找到基线分支，lint 将全量检查（存量告警可能阻断）"
    run_stage lint golangci-lint run ./... || true
  fi
fi

# ---- 9. 性能度量（唯一能支撑"优化"结论的证据）----
run_bench() {
  local log="$OUT_DIR/bench.log" vals="" bench_ok=1 i
  : > "$log"
  for ((i=1; i<=BENCH_RUNS; i++)); do
    out=$(go test -run='^$' -bench="$BENCH_PATTERN" -benchmem -count=1 "$BENCH_PKG" 2>&1)
    rc=$?
    echo "$out" >> "$log"
    if [ "$rc" -ne 0 ]; then
      echo "  [FAIL] bench 第 $i 次执行失败 (rc=$rc)"; echo "$out" | tail -8 | sed 's/^/         | /'
      bench_ok=0; break
    fi
    v=$(echo "$out" | grep -Eo '[0-9.]+ ns/op' | head -1 | grep -Eo '[0-9.]+')
    if [ -z "$v" ]; then
      echo "  [FAIL] bench 未匹配到 ns/op（pattern=${BENCH_PATTERN}）"; bench_ok=0; break
    fi
    echo "  bench run $i/$BENCH_RUNS: $v ns/op"
    vals="$vals$v"$'\n'
  done
  if [ "$bench_ok" -eq 1 ]; then
    med=$(printf '%s' "$vals" | median_of)
    if [ -n "$med" ]; then
      METRIC_VALUE="$med"
      echo "  [ OK ] bench median = $med ns/op"
      record bench pass 0 0
    else
      echo "  [FAIL] bench 中位数解析失败"; record bench fail 1 0; FAILED=1
    fi
  else
    record bench fail 1 0; FAILED=1
  fi
}

if [ "$BENCH" -eq 1 ] && ! skipped bench; then
  if [ -n "$BENCH_LOCK" ]; then
    if bench_lock_acquire "$BENCH_LOCK" "$BENCH_LOCK_TIMEOUT"; then
      run_bench
      bench_lock_release "$BENCH_LOCK"
    else
      echo "  [FAIL] bench 等锁超时（${BENCH_LOCK_TIMEOUT}s）: $BENCH_LOCK"
      record bench fail 1 0; FAILED=1
    fi
  else
    run_bench
  fi
fi

# ---- 汇总 ----
echo "=== 汇总 ==="
i=0
set -- $RESULT_NAMES
names="$*"; set -- $RESULT_STATUS; statuses="$*"; set -- $RESULT_MS; times="$*"
idx=1
for n in $names; do
  s=$(echo "$statuses" | cut -d' ' -f"$idx")
  ms=$(echo "$times" | cut -d' ' -f"$idx")
  printf "  %-10s %-5s %6sms\n" "$n" "$s" "$ms"
  idx=$((idx+1))
done

if [ "$JSON" -eq 1 ]; then
  # 手写 JSON，避免依赖 jq
  j="{"
  j="$j\"root\":\"$(printf '%s' "$ROOT" | sed 's/\\/\\\\/g')\","
  j="$j\"ok\":$([ "$FAILED" -eq 0 ] && echo true || echo false),"
  j="$j\"metric\":{\"name\":\"$(printf '%s' "$METRIC_NAME" | sed 's/\\/\\\\/g; s/"/\\"/g')\",\"value\":\"$METRIC_VALUE\"},"
  j="$j\"stages\":["
  idx=1; first=1
  for n in $names; do
    s=$(echo "$statuses" | cut -d' ' -f"$idx")
    ms=$(echo "$times" | cut -d' ' -f"$idx")
    [ "$first" -eq 0 ] && j="$j,"
    j="$j{\"name\":\"$n\",\"status\":\"$s\",\"ms\":$ms}"
    first=0; idx=$((idx+1))
  done
  j="$j],\"log_dir\":\"$(printf '%s' "$OUT_DIR" | sed 's/\\/\\\\/g')\"}"
  echo "$j"
fi

# 供 loop metric 抽取：只在显式要求时打印，不污染默认输出。
# 名字为空说明本项目不度量，此时宁可不打印，也不要产出一行无从归属的 METRIC。
if [ "$METRIC_LINE" -eq 1 ] && [ -n "$METRIC_VALUE" ] && [ -n "$METRIC_NAME" ]; then
  echo "METRIC $METRIC_NAME=$METRIC_VALUE"
fi

[ "$FAILED" -eq 0 ] && exit 0 || exit 1
