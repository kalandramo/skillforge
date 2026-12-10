#!/usr/bin/env bash
# parity-test.sh — gate/loop 的 bash↔ps1 判定对拍（CI 用）
#
# 两套载体靠人手同步注释里的"唯一来源"，防止静默漂移的唯一办法是构造用例
# 让两边各跑一遍、逐一比较 verdict 与退出码。漂移在合并前暴露，而不是在
# "同一份账本两个结论"时才被发现。
#
# loop：构造 (metric, goal, 账本状态) 用例，分别调 loop.sh decide 与
#       dev-loop.ps1 -Command decide，比较 stdout 首行与退出码。
# gate：ps1 不是判定引擎（它直接调 go 命令），改为对拍"规则常量"——从两边
#       源码抽 bench 次数、中位数语义、锁回收窗口、epsilon 等，断言一致。
#
# 用法：bash scripts/parity-test.sh
# 需要：bash + pwsh（缺 pwsh 时 loop 对拍 SKIP 并明确报告，不假装通过）
# 退出码：0 全部一致；1 有漂移；2 环境错误

set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOOP_SH="$REPO/skills/loop/scripts/loop.sh"
LOOP_PS1="$REPO/skills/dev/scripts/dev-loop.ps1"
GATE_SH="$REPO/skills/go-gate/scripts/gate.sh"
GATE_PS1="$REPO/skills/dev/scripts/dev-gate.ps1"

die() { echo "ERROR: $*" >&2; exit 2; }
[ -f "$LOOP_SH" ] || die "未找到 $LOOP_SH"
[ -f "$LOOP_PS1" ] || die "未找到 $LOOP_PS1"
[ -f "$GATE_SH" ] || die "未找到 $GATE_SH"
[ -f "$GATE_PS1" ] || die "未找到 $GATE_PS1"

# 用例目录用相对路径（两侧都要能解析），所以必须先切到仓库根：从别处用绝对
# 路径调用本脚本时，相对 TMP 会在调用方的 cwd 下找不到 .dev，全部用例假失败。
cd "$REPO" || die "无法进入 $REPO"

TMP=""
cleanup() { [ -n "$TMP" ] && [ -d "$REPO/$TMP" ] && rm -rf "$REPO/$TMP" 2>/dev/null; }
trap cleanup EXIT

fail=0
pass=0
skip=0

check() {
  local label="$1" a="$2" b="$3"
  if [ "$a" = "$b" ]; then
    pass=$((pass + 1))
    printf '  [ ok ] %-38s %s\n' "$label" "$a"
  else
    fail=$((fail + 1))
    printf '  [FAIL] %-38s bash=%s ps1=%s\n' "$label" "$a" "$b" >&2
  fi
}

# ---------------------------------------------------------------- 规则常量对拍
echo "=== gate 规则常量对拍 ==="
bash_runs="$(sed -n 's/^BENCH_RUNS="${BENCH_RUNS:-\([0-9]*\)}".*/\1/p' "$GATE_SH" | head -1)"
# 取 ps1 里 $vals = 1..N 的实际上界，与 bash 的默认次数直接比较；
# 只断言"出现过 1..3"那种写法证明不了次数一致（旁边多一个 1..3 就会假通过）。
ps1_runs="$(sed -n 's/.*\$vals[[:space:]]*=[[:space:]]*1\.\.\([0-9][0-9]*\).*/\1/p' "$GATE_PS1" | head -1)"
check 'bench 次数' "${bash_runs:-?}" "${ps1_runs:-?}"

bash_timeout="$(sed -n 's/^BENCH_LOCK_TIMEOUT="${BENCH_LOCK_TIMEOUT:-\([0-9]*\)}".*/\1/p' "$GATE_SH" | head -1)"
ps1_timeout="$(sed -n 's/.*\$LockTimeoutSec = \([0-9]*\).*/\1/p' "$GATE_PS1" | head -1)"
check 'bench 锁超时(秒)' "$bash_timeout" "$ps1_timeout"

bash_reclaim="$(grep -c 'mmin +30' "$GATE_SH")"
ps1_reclaim="$(grep -c 'AddMinutes(-30)' "$GATE_PS1")"
check 'bench 残留锁回收窗口=30min' \
  "$([ "$bash_reclaim" -ge 1 ] && echo 30 || echo none)" \
  "$([ "$ps1_reclaim" -ge 1 ] && echo 30 || echo none)"

check 'go 判据来源声明' \
  "$([ "$(grep -c '规则唯一来源是 gate.sh' "$GATE_PS1")" -ge 1 ] && echo yes || echo no)" yes

# ---------------------------------------------------------------- loop 默认配置对拍
echo
echo "=== loop 默认配置对拍（源码静态）==="
for kv in 'METRIC_DIRECTION lower' 'METRIC_EPSILON_PCT 1.0' 'MAX_ITERATIONS 5' \
          'MAX_NO_IMPROVE 2' 'MAX_GATE_FAILURES 3' 'KEEP_ON_FLAT 1'; do
  key="${kv%% *}"; want="${kv##* }"
  bash_val="$(sed -n "s/.*: *\"\${${key}:=\([^}]*\)}\".*/\1/p" "$LOOP_SH" | head -1)"
  ps1_val="$(sed -n "s/^[[:space:]]*${key}[[:space:]]*=[[:space:]]*'\([^']*\)'.*/\1/p" "$LOOP_PS1" | head -1)"
  check "$key" "${bash_val:-?}" "${ps1_val:-?}"
done

# ---------------------------------------------------------------- loop decide 行为对拍
echo
echo "=== loop decide 行为对拍（运行）==="
if ! command -v pwsh >/dev/null 2>&1 && ! command -v powershell >/dev/null 2>&1; then
  echo "  [SKIP] 未找到 pwsh/powershell，loop 行为对拍跳过（CI 需装 PowerShell 7）"
  skip=$((skip + 1))
else
  PS_EXE="$(command -v pwsh 2>/dev/null || command -v powershell)"
  # 用仓库下的相对 POSIX 路径：mktemp -d 在 Git Bash 下返回 C:\... 形式，
  # 传给 loop.sh 会让 resolve_project 找不到配置；相对路径可被两侧同时解析。
  TMP=".tmp-parity-$$"
  mkdir -p "$REPO/$TMP/.dev"
  # loop.sh 的 cfg_load 强制要求 loop.conf；init 不接受 LOOP_PROJECT，
  # 必须显式传目录参数，否则会在当前仓库的 .dev 里生成/跳过。
  bash "$LOOP_SH" init "$REPO/$TMP" >/dev/null 2>&1

  # pwsh 是 Windows 原生程序，收到 Git Bash 的 /tmp/xxx 无法定位；转成 Windows 路径。
  tmp_win="$(cd "$TMP" && pwd -W 2>/dev/null || printf '%s' "$TMP")"

  run_case() {
    local name="$1" metric="$2" goal="$3" ledger="$4"
    printf '%s\n' "$ledger" > "$TMP/.dev/results.tsv"

    local bash_out bash_rc ps_out ps_rc
    bash_out="$(LOOP_PROJECT="$TMP" bash "$LOOP_SH" decide "$metric" --goal="$goal" 2>/dev/null)"
    bash_rc=$?
    ps_out="$("$PS_EXE" -NoProfile -File "$(cygpath -w "$LOOP_PS1" 2>/dev/null || printf '%s' "$LOOP_PS1")" \
      -Command decide -Metric "$metric" -Goal "$goal" -Root "$tmp_win" 2>/dev/null)"
    ps_rc=$?

    check "decide $name verdict" "$(printf '%s' "$bash_out" | head -1)" "$(printf '%s' "$ps_out" | head -1)"
    check "decide $name exit" "$bash_rc" "$ps_rc"
  }

  HEADER=$'iter\tverdict\tmetric\tdelta_pct\tgate\tgoal\tnote\tts\tasi\tcommit'
  BASELINE="$HEADER"$'\n0\tbaseline\t100\t-\tNA\tfeature\t初始\t2026-01-01T00:00:00\t\t'
  IMPROVED="$BASELINE"$'\n1\tkeep\t80\t-20.00\tPASS\tperf\t快了20%\t2026-01-01T00:01:00\t\t'
  FLAT="$BASELINE"$'\n1\tkeep\t100\t0.00\tPASS\tperf\t持平\t2026-01-01T00:01:00\t\t'
  NA_BASE="$HEADER"$'\n0\tbaseline\tNA\t-\tNA\tfeature\t无bench\t2026-01-01T00:00:00\t\t'

  run_case 'non-numeric' 'abc' 'feature' "$BASELINE"
  run_case 'no-baseline' '90' 'feature' "$HEADER"
  run_case 'baseline-NA' '90' 'perf' "$NA_BASE"
  run_case 'metric-NA' 'NA' 'perf' "$IMPROVED"
  run_case 'improved' '80' 'perf' "$BASELINE"
  run_case 'flat-perf' '100' 'perf' "$FLAT"
  run_case 'flat-feature' '100' 'feature' "$FLAT"
  run_case 'regressed' '200' 'perf' "$IMPROVED"
  run_case 'regressed-feature' '200' 'feature' "$IMPROVED"

  rm -rf "$TMP"
fi

echo
printf '对拍结果：通过 %s，失败 %s，跳过 %s\n' "$pass" "$fail" "$skip"
[ "$fail" -eq 0 ] || exit 1
echo '对拍通过'
