#!/usr/bin/env bash
# gate-all.sh — 语言门禁薄分发器（dev 阶段 4 的唯一入口）
#
# 职责：按本轮改动文件的扩展名**并集**触发对应门禁，汇总退出码，输出一份
# 符合 go-gate / ts-gate 同一份契约的 JSON。它自己不含任何验证规则——判据
# 全在 go-gate/scripts/gate.sh 与 ts-gate/scripts/ts_gate.sh，新增语言只需
# 在这里加一个分支，dev 的调用行不用改。
#
# 触发规则（按 git diff 的文件名，非按项目类型）：
#   .go / go.mod / go.sum / go.work / go.work.sum / .arch.json / .arch.base.json / AGENTS.md → go-gate
#   .ts .tsx .js .jsx .mts .cts .mjs .cjs → ts-gate
#   两者都改 → 都跑；任一失败即失败。都不涉及 → 不跑门禁，明确报告"本轮无门禁覆盖的语言"。
#   这条规则堵住的是"Go 后端 + TS 前端单仓库同时改两边，择一只跑一边"的漏检。
#
# 两条必须同时成立的触发条件，缺一不可：
#   1. 改动文件里出现该语言的扩展名或 Go 工作区/契约文件；
#   2. ROOT 下存在该语言的项目标记（go.mod / package.json）。
# 只有 1 没有 2 时按 skip 处理并写明原因——子门禁在缺标记时是直接 rc=1 退出的，
# 把"没有这个项目"当成"门禁失败"会让无关改动把整轮判红。
#
# 改动文件一律**限定在 ROOT 内、按 ROOT 相对路径**取：裸 `git diff` 覆盖整个仓库
# 且返回仓库根相对路径，当 ROOT 是 monorepo 子目录时，兄弟目录的改动会被算成本轮
# 改动并触发错误的语言门禁（纯 Go 服务因兄弟目录的 .ts 改动而被判红）。
#
# 退出码：0 = 全通过（含未触发）；1 = 至少一个门禁失败；2 = 参数或环境错误。
#
# 输出契约：
#   --json 时 stdout 只允许两类行——可选的 `METRIC <名>=<值>`（仅 --metric-line
#   且确有度量时）+ **唯一一行** JSON（JSON 永远是最后一行，解析用 `tail -1`）。
#   人类可读的进度与子门禁日志一律走 stderr；否则 stdout 会混入子门禁自己的 JSON，
#   任何 JSON 消费者都会解析失败。
#   非 --json 时人类可读输出走 stdout。
#
# 用法：
#   gate-all.sh --root DIR [--base REV] [--json] [--dry-run]
#               [--require-arch] [--native-arch PATH] [--arch-config FILE]
#               [--bench[=PAT]]
#               [--metric-line] [--metric-name NAME] [--race] [--allow-mod-changes]
#               [--skip-go a,b,c] [--build] [--bench-ts] [--allow-dep-changes]
#               [--skip-ts a,b,c]

set -uo pipefail

ROOT="."
BASE=""
JSON=0
DRY_RUN=0
GO_REQUIRE_ARCH=1
GO_NATIVE_ARCH=""
GO_ARCH_CONFIG=""
GO_BENCH=""
GO_METRIC_LINE=0
GO_METRIC_NAME=""
GO_RACE=0
GO_ALLOW_MOD=0
GO_SKIP=""
TS_BUILD=0
TS_BENCH=0
TS_ALLOW_DEP=0
TS_SKIP=""

die() { printf 'ERROR: %s\n' "$*" >&2; exit 2; }

usage() {
  sed -n '2,/^$/s/^# \{0,1\}//p' "$0"
  exit 0
}

while [ $# -gt 0 ]; do
  case "$1" in
    --root)              ROOT="${2:-}"; shift 2 ;;
    --base)              BASE="${2:-}"; shift 2 ;;
    --json)              JSON=1; shift ;;
    --dry-run)           DRY_RUN=1; shift ;;
    --require-arch)      GO_REQUIRE_ARCH=1; shift ;;
    --native-arch)       GO_NATIVE_ARCH="${2:-}"; shift 2 ;;
    --native-arch=*)     GO_NATIVE_ARCH="${1#*=}"; shift ;;
    --arch-config)       GO_ARCH_CONFIG="${2:-}"; shift 2 ;;
    --arch-config=*)     GO_ARCH_CONFIG="${1#*=}"; shift ;;
    --bench)             GO_BENCH="."; shift ;;
    --bench=*)           GO_BENCH="${1#*=}"; shift ;;
    --metric-line)       GO_METRIC_LINE=1; shift ;;
    --metric-name)       GO_METRIC_NAME="${2:-}"; shift 2 ;;
    --metric-name=*)     GO_METRIC_NAME="${1#*=}"; shift ;;
    --race)              GO_RACE=1; shift ;;
    --allow-mod-changes) GO_ALLOW_MOD=1; shift ;;
    --skip-go)           GO_SKIP="${2:-}"; shift 2 ;;
    --build)             TS_BUILD=1; shift ;;
    --bench-ts)          TS_BENCH=1; shift ;;
    --allow-dep-changes) TS_ALLOW_DEP=1; shift ;;
    --skip-ts)           TS_SKIP="${2:-}"; shift 2 ;;
    -h|--help)           usage ;;
    *)                   die "未知参数: $1" ;;
  esac
done

# 先解析自身路径再 cd：相对路径调用时，cd 之后 ${BASH_SOURCE[0]} 会指向错误位置
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILLS_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

[ -d "$ROOT" ] || die "目录不存在: $ROOT"
ROOT="$(cd "$ROOT" && pwd)"
cd "$ROOT" || die "无法进入 $ROOT"

GO_GATE="$SKILLS_ROOT/go-gate/scripts/gate.sh"
TS_GATE="$SKILLS_ROOT/ts-gate/scripts/ts_gate.sh"
STATE_CHECK="$SKILLS_ROOT/dev/scripts/state-check.sh"
[ -f "$GO_GATE" ] || die "未找到 go-gate: $GO_GATE"
[ -f "$TS_GATE" ] || die "未找到 ts-gate: $TS_GATE"
if [ -f "$ROOT/.dev/run.json" ]; then
  bash "$STATE_CHECK" --root "$ROOT" --before-phase 4 || die "dev 状态不允许进入阶段 4"
fi
if compgen -G "$ROOT/.dev/tasks/*.md" >/dev/null 2>&1; then
  bash "$SKILLS_ROOT/dev/scripts/slice-check.sh" --root "$ROOT" || die "切片 verify 未通过"
fi

# 人类可读输出通道：--json 时必须走 stderr，否则会污染 stdout 的唯一 JSON
emit() { if [ "$JSON" -eq 1 ]; then printf '%s\n' "$*" >&2; else printf '%s\n' "$*"; fi; }
# 子门禁日志：--json 时同样走 stderr，stdout 只留 JSON
show_log() { if [ "$JSON" -eq 1 ]; then tail -25 "$1" >&2; else tail -25 "$1"; fi; }

# 基线探测：与 gate.sh 同口径——不用本地 main/master（当前工作即本地分支，
# 拿它当基线等于什么都没改）。显式 --base 优先。
detect_base() {
  if [ -n "$BASE" ]; then
    git rev-parse --verify -q "$BASE" >/dev/null 2>&1 || die "无效基线: $BASE"
    return 0
  fi
  git rev-parse --git-dir >/dev/null 2>&1 || return 1
  local up
  up="$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null)" || up=""
  local cand
  for cand in "$up" origin/main origin/master; do
    [ -n "$cand" ] || continue
    if git rev-parse --verify -q "$cand" >/dev/null 2>&1; then BASE="$cand"; return 0; fi
  done
  return 1
}

# 本轮改动文件：base..工作树，含已提交 / 暂存 / 未暂存 / 未跟踪四类。
# 未跟踪文件必须显式纳入：新建的 .go/.ts 在 dev 里 commit 之前不在任何 diff 里，
# 漏掉它们就等于新语言文件不过门禁——正是"择一"要堵的那类漏检。
# --relative 让路径变成 ROOT 相对，`-- .` 让范围限定在 ROOT 内，二者缺一不可。
changed_files() {
  local anchor
  if detect_base; then anchor="$BASE"; else anchor=HEAD; fi
  {
    git diff --name-only --relative "$anchor" -- .
    git diff --name-only --relative --cached -- .
    git ls-files --others --exclude-standard -- .
  } 2>/dev/null | sort -u
}

GIT_OK=0
git rev-parse --git-dir >/dev/null 2>&1 && GIT_OK=1

# 项目标记：语言门禁只在对应标记存在时才真正可执行
GO_MARKER=0; [ -f "$ROOT/go.mod" ] && GO_MARKER=1
TS_MARKER=0; [ -f "$ROOT/package.json" ] && TS_MARKER=1

HAS_GO=0; HAS_TS=0
GO_N=0; TS_N=0

if [ "$GIT_OK" -eq 1 ]; then
  CHANGED_LIST="$(mktemp 2>/dev/null || printf '%s' "$ROOT/.dev-gate-all-changed.$$")"
  changed_files > "$CHANGED_LIST"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    case "$f" in
      *.go|go.mod|go.sum|go.work|go.work.sum) HAS_GO=1; GO_N=$((GO_N + 1)) ;;
      .arch.json|.arch.base.json|AGENTS.md)
        HAS_GO=1; GO_N=$((GO_N + 1)) ;;
      *.ts|*.tsx|*.js|*.jsx|*.mts|*.cts|*.mjs|*.cjs) HAS_TS=1; TS_N=$((TS_N + 1)) ;;
    esac
    if [ -n "$GO_ARCH_CONFIG" ] && [ "$f" = "$GO_ARCH_CONFIG" ]; then
      HAS_GO=1; GO_N=$((GO_N + 1))
    fi
  done < "$CHANGED_LIST"
  rm -f "$CHANGED_LIST"
  CHANGE_SCOPE="按 ROOT 内的 git 改动"
else
  # 无 git 时无法判定"本轮改动"。静默跳过等于不设防，改为按项目标记全量触发并告警。
  CHANGE_SCOPE="无 git 基线：按项目标记全量触发（无法判定本轮改动）"
  [ "$GO_MARKER" -eq 1 ] && HAS_GO=1
  [ "$TS_MARKER" -eq 1 ] && HAS_TS=1
fi

# 触发条件 2：有改动但没项目标记 → skip，而不是让子门禁以环境错退出
RUN_GO=0; [ "$HAS_GO" -eq 1 ] && [ "$GO_MARKER" -eq 1 ] && RUN_GO=1
RUN_TS=0; [ "$HAS_TS" -eq 1 ] && [ "$TS_MARKER" -eq 1 ] && RUN_TS=1

STAMP="$(date '+%Y%m%d-%H%M%S')"
LOG_DIR="$ROOT/.dev/gate-all/$STAMP"

emit "=== gate-all @ $ROOT ==="
[ -n "$BASE" ] && emit "  基线: $BASE"
emit "  改动范围: $CHANGE_SCOPE"
if [ "$GIT_OK" -eq 1 ]; then
  emit "  本轮改动: Go $GO_N 个，TS/JS $TS_N 个"
else
  # 无 git 时 N 恒为 0，报"0 个"与"照跑了门禁"互相矛盾，改成报告标记状态
  emit "  本轮改动: 无法计数；按项目标记触发（go.mod=$( [ "$GO_MARKER" -eq 1 ] && echo yes || echo no)，package.json=$( [ "$TS_MARKER" -eq 1 ] && echo yes || echo no)）"
fi
[ "$HAS_GO" -eq 1 ] && [ "$GO_MARKER" -eq 0 ] && emit "  [SKIP] 有 .go 改动但 ROOT 下无 go.mod：不调 go-gate（会以环境错退出）"
[ "$HAS_TS" -eq 1 ] && [ "$TS_MARKER" -eq 0 ] && emit "  [SKIP] 有 TS/JS 改动但 ROOT 下无 package.json：不调 ts-gate（会以环境错退出）"

if [ "$DRY_RUN" -eq 1 ]; then
  [ "$RUN_GO" -eq 1 ] && emit "  [dry-run] 将调用: bash $GO_GATE --root $ROOT ..."
  [ "$RUN_TS" -eq 1 ] && emit "  [dry-run] 将调用: bash $TS_GATE --root $ROOT ..."
  [ "$RUN_GO" -eq 0 ] && [ "$RUN_TS" -eq 0 ] && emit "  [dry-run] 本轮无可用门禁"
  [ "$JSON" -eq 1 ] && echo '{"ok":true,"dry_run":true,"gates":[]}'
  exit 0
fi

if [ "$RUN_GO" -eq 0 ] && [ "$RUN_TS" -eq 0 ]; then
  emit "  本轮无可用门禁：不跑门禁。**不得**用模型自评代替（见 dev 阶段 4）。"
  [ "$JSON" -eq 1 ] && echo '{"ok":true,"gates":[],"note":"no_gate_language"}'
  exit 0
fi

mkdir -p "$LOG_DIR" || die "无法创建日志目录 $LOG_DIR"

FAILED=0
GATES_JSON=""
GO_OK=true; TS_OK=true
GO_METRIC_RAW=""

if [ "$RUN_GO" -eq 1 ]; then
  args=(--root "$ROOT" --json)
  [ -n "$BASE" ] && args+=(--base "$BASE")
  [ "$GO_REQUIRE_ARCH" -eq 1 ] && [ -z "$GO_NATIVE_ARCH" ] && args+=(--require-arch)
  [ -n "$GO_NATIVE_ARCH" ] && args+=(--native-arch "$GO_NATIVE_ARCH")
  [ -n "$GO_ARCH_CONFIG" ] && args+=(--arch-config "$GO_ARCH_CONFIG")
  [ -n "$GO_BENCH" ] && args+=(--bench="$GO_BENCH")
  [ "$GO_METRIC_LINE" -eq 1 ] && args+=(--metric-line)
  [ -n "$GO_METRIC_NAME" ] && args+=(--metric-name "$GO_METRIC_NAME")
  [ "$GO_RACE" -eq 1 ] && args+=(--race)
  [ "$GO_ALLOW_MOD" -eq 1 ] && args+=(--allow-mod-changes)
  [ -n "$GO_SKIP" ] && args+=(--skip "$GO_SKIP")

  bash "$GO_GATE" "${args[@]}" > "$LOG_DIR/go.log" 2>&1
  grc=$?
  show_log "$LOG_DIR/go.log"
  [ "$grc" -eq 0 ] || { FAILED=1; GO_OK=false; }
  # 指标名与值都从 gate.sh 自己的 METRIC 行取：它才是名字的来源，
  # 在这里另起一个默认名会让账本记的名字与实际测的指标悄悄分叉。
  GO_METRIC_RAW="$(grep -o 'METRIC [^=]*=[^ ]*' "$LOG_DIR/go.log" | tail -1)"
  [ -n "$GATES_JSON" ] && GATES_JSON+=","
  GATES_JSON+="{\"lang\":\"go\",\"passed\":$GO_OK,\"rc\":$grc}"
fi

if [ "$RUN_TS" -eq 1 ]; then
  args=(--root "$ROOT" --json)
  [ -n "$BASE" ] && args+=(--base "$BASE")
  [ "$TS_BUILD" -eq 1 ] && args+=(--build)
  [ "$TS_BENCH" -eq 1 ] && args+=(--bench)
  [ "$TS_ALLOW_DEP" -eq 1 ] && args+=(--allow-dep-changes)
  [ -n "$TS_SKIP" ] && args+=(--skip "$TS_SKIP")

  bash "$TS_GATE" "${args[@]}" > "$LOG_DIR/ts.log" 2>&1
  trc=$?
  show_log "$LOG_DIR/ts.log"
  [ "$trc" -eq 0 ] || { FAILED=1; TS_OK=false; }
  [ -n "$GATES_JSON" ] && GATES_JSON+=","
  GATES_JSON+="{\"lang\":\"ts\",\"passed\":$TS_OK,\"rc\":$trc}"
fi

# skip 的门禁也要记录：否则"没跑"与"跑了通过"在调用方看来完全一样
if [ "$HAS_GO" -eq 1 ] && [ "$RUN_GO" -eq 0 ]; then
  [ -n "$GATES_JSON" ] && GATES_JSON+=","
  GATES_JSON+="{\"lang\":\"go\",\"passed\":true,\"skipped\":true,\"reason\":\"no_go_mod\"}"
fi
if [ "$HAS_TS" -eq 1 ] && [ "$RUN_TS" -eq 0 ]; then
  [ -n "$GATES_JSON" ] && GATES_JSON+=","
  GATES_JSON+="{\"lang\":\"ts\",\"passed\":true,\"skipped\":true,\"reason\":\"no_package_json\"}"
fi

# METRIC 行（stdout）：值来自 gate.sh，名字优先用 gate.sh 实际打印的那个
MNAME=""; MVALUE=""
if [ -n "$GO_METRIC_RAW" ]; then
  MNAME="$(printf '%s' "$GO_METRIC_RAW" | sed 's/^METRIC //; s/=.*//')"
  MVALUE="${GO_METRIC_RAW#*=}"
fi
[ -z "$MNAME" ] && MNAME="$GO_METRIC_NAME"
if [ "$GO_METRIC_LINE" -eq 1 ] && [ -n "$MVALUE" ] && [ -n "$MNAME" ]; then
  echo "METRIC $MNAME=$MVALUE"
fi

if [ "$JSON" -eq 1 ]; then
  esc_root="$(printf '%s' "$ROOT" | sed 's/\\/\\\\/g; s/"/\\"/g')"
  esc_log="$(printf '%s' "$LOG_DIR" | sed 's/\\/\\\\/g; s/"/\\"/g')"
  esc_mname="$(printf '%s' "$MNAME" | sed 's/\\/\\\\/g; s/"/\\"/g')"
  esc_mval="$(printf '%s' "$MVALUE" | sed 's/\\/\\\\/g; s/"/\\"/g')"
  printf '{"root":"%s","ok":%s,"gates":[%s],"metric":{"name":"%s","value":"%s"},"log_dir":"%s"}\n' \
    "$esc_root" "$([ "$FAILED" -eq 0 ] && echo true || echo false)" "$GATES_JSON" \
    "$esc_mname" "$esc_mval" "$esc_log"
fi

[ "$FAILED" -eq 0 ] && exit 0 || exit 1
