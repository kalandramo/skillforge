#!/usr/bin/env bash
# fleet.sh — 多需求并发的 worktree 生命周期与状态汇总
#
# 设计约束：
#   1. 零外部依赖（不需要 jq）；只用 git / grep / sed / awk
#   2. 只做机械部分：建树、读状态、列清理对象。并发调度与合并顺序判断不在此脚本
#   3. 幂等：重复 init 复用既有 worktree 与分支，绝不 reset 已有工作
#   4. 路径一律从 `git worktree list` 取，不按约定硬拼
#   5. 只支持后端 Go 项目（要求 go.mod）；TS/JS 未验证
#
# 用法：
#   fleet.sh init    [--root DIR] [--base REV] [--concurrency N] [--shared a,b]... <slug>...
#   fleet.sh status  [--root DIR] [--batch ID] [--json]
#   fleet.sh verify  [--root DIR] [--batch ID] [--json] [slug...]
#   fleet.sh set     [--root DIR] [--batch ID] <slug> <status> [note]
#   fleet.sh shared  [--root DIR]
#   fleet.sh cleanup [--root DIR] [--batch ID] [--remove a,b|--all] [--force]
#
# --root 可省：cwd 落在 fleet 的 worktree 里时自动换回主工作树（状态文件只在主树）
#
# status 取值：pending | running | done | failed | stalled | skipped
#
# 状态文件（不入库）：
#   .skillforge/fleet/current              最新批次 ID
#   .skillforge/fleet/<batch>/batch.conf   批次参数（shell 变量，可直接 source）
#   .skillforge/fleet/<batch>/fleet.tsv    机读清单（slug / branch / worktree / status / note）
#
# 退出码：0 = 成功；1 = 校验失败；2 = 环境不可用

set -uo pipefail

ROOT=""
BASE=""
CONC=""
BATCH=""
AS_JSON=0
REMOVE_ALL=0
FORCE=0
REMOVE_LIST=""
SHARED_LIST=""
SLUGS=()
FLEET_DIR=""

usage() {
  awk 'NR > 1 { if ($0 == "") exit; sub(/^# ?/, ""); print }' "$0"
}

die() {  # $1=退出码 $2=消息
  echo "fleet: $2" >&2
  exit "$1"
}

nproc_cap() {  # 并发上限 min(4, 核数/2)，至少 1
  local n c
  n=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)
  case "$n" in *[!0-9]*|"") n=4 ;; esac
  c=$(( n / 2 ))
  [ "$c" -lt 1 ] && c=1
  [ "$c" -gt 4 ] && c=4
  printf '%s\n' "$c"
}

# 主工作树：worktree 与主树共享同一 git 目录，`git worktree list` 第一条即主树
main_worktree() {
  git -C "$1" worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p' | head -1
}

# 绝对化 git 返回的目录（可能是相对 cwd 的 .git）
abs_git_dir() {
  case "$1" in
    ""|/*|[A-Za-z]:*) printf '%s\n' "$1" ;;
    *) printf '%s\n' "$2/$1" ;;
  esac
}

resolve_root() {
  local gd gcd main_wt
  if [ -z "$ROOT" ]; then
    ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || die 2 "不在 git 仓库内；用 --root DIR 指定仓库根"
  fi
  [ -d "$ROOT" ] || die 2 "路径不存在: $ROOT"
  ROOT=$(cd "$ROOT" && pwd -P)
  git -C "$ROOT" rev-parse --show-toplevel >/dev/null 2>&1 || die 2 "不是 git 仓库: $ROOT"

  # cwd（或显式 --root）落在 fleet 建的 worktree 里时，toplevel 是这个 worktree，
  # 而 .skillforge/fleet 只在主树存在 —— 于是"没有可读批次"。链接工作树的 git-dir
  # 与 common-dir 不同，可据此认出来并自动换回主工作树，等价于用户手写 --root。
  gd=$(abs_git_dir "$(git -C "$ROOT" rev-parse --git-dir 2>/dev/null)" "$ROOT")
  gcd=$(abs_git_dir "$(git -C "$ROOT" rev-parse --git-common-dir 2>/dev/null)" "$ROOT")
  if [ -n "$gd" ] && [ -n "$gcd" ] &&
     [ "$(cd "$gd" 2>/dev/null && pwd -P)" != "$(cd "$gcd" 2>/dev/null && pwd -P)" ]; then
    main_wt=$(main_worktree "$ROOT")
    if [ -n "$main_wt" ] && [ -d "$main_wt" ]; then
      main_wt=$(cd "$main_wt" && pwd -P)
      echo "fleet: 当前位于 worktree（${ROOT}），改用主工作树 $main_wt" >&2
      ROOT="$main_wt"
    fi
  fi
  FLEET_DIR="$ROOT/.skillforge/fleet"
}

# 主仓库 .git 的绝对路径：worktree 与主树共用同一份，锁天然全局
git_common_dir() {
  local g
  g=$(git -C "$ROOT" rev-parse --git-common-dir 2>/dev/null) || die 2 "无法定位 .git"
  case "$g" in
    /*|[A-Za-z]:*) ;;
    *) g="$ROOT/$g" ;;
  esac
  printf '%s\n' "${g%/}"
}

lock_path() { printf '%s/fleet-bench.lock\n' "$(git_common_dir)"; }

# Git Bash 的 /d/x 转成 D:/x，子代理与宿主工具只认后者；其他平台原样返回
host_path() {
  local p="$1"
  case "$(uname -s 2>/dev/null)" in
    MINGW*|MSYS*|CYGWIN*)
      case "$p" in
        /?/*) printf '%s:/%s\n' "$(printf '%s' "${p:1:1}" | tr 'a-z' 'A-Z')" "${p:3}" ;;
        *) printf '%s\n' "$p" ;;
      esac
      ;;
    *) printf '%s\n' "$p" ;;
  esac
}

worktree_has() {  # $1=绝对路径；用 pwd -P 归一化后再比，否则 /tmp 与 git 记录的 Windows 路径对不上
  local target p line found=1
  target=$(cd "$1" 2>/dev/null && pwd -P) || return 1
  while IFS= read -r line; do
    case "$line" in
      "worktree "*) ;;
      *) continue ;;
    esac
    p="${line#worktree }"
    [ "$(cd "$p" 2>/dev/null && pwd -P)" = "$target" ] && { found=0; break; }
  done <<< "$(git -C "$ROOT" worktree list --porcelain 2>/dev/null)"
  return "$found"
}

rollback_new() {  # $1=空格分隔的本次新建路径；只回滚自己建的，别人的一概不碰
  local p
  for p in $1; do
    [ -d "$p" ] && git -C "$ROOT" worktree remove --force "$p" >/dev/null 2>&1
  done
}

current_batch() {
  if [ -n "$BATCH" ]; then
    printf '%s\n' "$BATCH"
  else
    cat "$FLEET_DIR/current" 2>/dev/null || true
  fi
}

load_batch() {  # 设定 BATCH / BATCH_DIR / BASE_BRANCH / CONCURRENCY
  BATCH=$(current_batch)
  [ -n "$BATCH" ] || die 1 "没有可读批次；先跑 fleet.sh init"
  BATCH_DIR="$FLEET_DIR/$BATCH"
  [ -f "$BATCH_DIR/batch.conf" ] || die 1 "批次不存在或已清理: $BATCH"
  # shellcheck disable=SC1090
  . "$BATCH_DIR/batch.conf"
}

# ---------- init ----------

cmd_init() {
  resolve_root
  [ -f "$ROOT/go.mod" ] || die 1 "不是 Go 模块（缺 go.mod）。fleet 第一版只支持后端 Go，TS/JS 未验证"

  local dirty s seen="" cap wt br note created="" batch base_rev
  # 宿主中立路径必须进目标仓库的 .gitignore，否则 fleet 状态文件会污染 git status，
  # 下一次 init 又会因"工作树不干净"把自己卡住。显式自检，不依赖用户记得配。
  if ! git -C "$ROOT" check-ignore -q .skillforge/fleet 2>/dev/null; then
    die 1 "目标仓库未忽略 .skillforge/：在 .gitignore 加一行 .skillforge/ 后重试"
  fi
  dirty=$(git -C "$ROOT" status --porcelain | awk '$2 !~ /^\.skillforge\//')
  [ -z "$dirty" ] || die 1 "主工作树不干净，先 stash 或提交：
$dirty"

  [ ${#SLUGS[@]} -ge 2 ] || die 1 "至少两个需求；单需求直接用 dev"

  for s in "${SLUGS[@]}"; do
    case "$s" in
      ""|*[!A-Za-z0-9._-]*) die 1 "slug 非法: '$s'（只允许字母、数字、. _ -）" ;;
    esac
    case " $seen " in *" $s "*) die 1 "slug 重复: $s" ;; esac
    seen="$seen $s"
  done

  [ -n "$BASE" ] || BASE=$(git -C "$ROOT" rev-parse --abbrev-ref HEAD)
  git -C "$ROOT" rev-parse --verify -q "$BASE" >/dev/null || die 1 "base 不存在: $BASE"

  if [ -z "$CONC" ]; then CONC=2; fi
  case "$CONC" in *[!0-9]*|"") die 1 "--concurrency 需为正整数" ;; esac
  [ "$CONC" -ge 1 ] || die 1 "--concurrency 需 >= 1"
  cap=$(nproc_cap)
  [ "$CONC" -le "$cap" ] || { echo "fleet: 并发压到上限 ${cap}（本机核数的一半）" >&2; CONC=$cap; }

  batch="$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$FLEET_DIR/$batch" || die 2 "无法创建 $FLEET_DIR/$batch"
  printf 'slug\tbranch\tworktree\tstatus\tnote\n' > "$FLEET_DIR/$batch/fleet.tsv"

  for s in "${SLUGS[@]}"; do
    wt="$ROOT/.skillforge/worktrees/$s"
    br="dev/$s"
    if worktree_has "$wt"; then
      note="复用已有 worktree"
    elif git -C "$ROOT" show-ref --verify --quiet "refs/heads/$br"; then
      git -C "$ROOT" worktree add "$wt" "$br" >/dev/null 2>&1 \
        || { rollback_new "$created"; die 1 "建树失败: ${wt}（分支 $br 已存在，可能被别处占用）"; }
      note="复用已有分支"
      created="$created $wt"
    else
      git -C "$ROOT" worktree add -b "$br" "$wt" "$BASE" >/dev/null 2>&1 \
        || { rollback_new "$created"; die 1 "建树失败: $wt"; }
      note="新建"
      created="$created $wt"
    fi
    printf '%s\t%s\t%s\t%s\t%s\n' "$s" "$br" "$wt" "pending" "$note" \
      >> "$FLEET_DIR/$batch/fleet.tsv"
  done

  base_rev=$(git -C "$ROOT" rev-parse --short "$BASE")
  {
    printf 'BATCH=%q\n' "$batch"
    printf 'BASE_BRANCH=%q\n' "$BASE"
    printf 'BASE_REV=%q\n' "$base_rev"
    printf 'CONCURRENCY=%q\n' "$CONC"
    printf 'SHARED_FILES=%q\n' "$SHARED_LIST"
    printf 'CREATED_AT=%q\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')"
    printf 'REPO_ROOT=%q\n' "$ROOT"
  } > "$FLEET_DIR/$batch/batch.conf"
  printf '%s\n' "$batch" > "$FLEET_DIR/current"

  echo "=== fleet init ==="
  echo "批次:   $batch"
  echo "基线:   $BASE@$base_rev"
  echo "并发:   ${CONC}（上限 $(nproc_cap)）"
  echo "bench 锁: $(lock_path)"
  echo
  printf '%-22s %-14s %s\n' "slug" "分支" "worktree"
  while IFS=$'\t' read -r s br wt note; do
    [ "$s" = "slug" ] && continue
    printf '%-22s %-14s %s\n' "$s" "$br" "$(host_path "$wt")"
  done < "$FLEET_DIR/$batch/fleet.tsv"
  echo
  echo "worktree：新建 $(printf '%s' "$created" | wc -w | tr -d ' ')，复用 $(( ${#SLUGS[@]} - $(printf '%s' "$created" | wc -w | tr -d ' ') ))"
  echo
  [ -z "$SHARED_LIST" ] || echo "已登记共享台账（合并时预期冲突）：$SHARED_LIST"
  echo "下一步："
  echo "  1) 每个 worktree 起一个子代理跑 dev，prompt 里带 BENCH_LOCK=$(host_path "$(lock_path)")"
  echo "  2) 完成后 fleet.sh status 看汇总"
  echo "  3) 合并后 fleet.sh cleanup 列清理对象（默认不删）"
}

# ---------- status ----------

cmd_status() {
  resolve_root
  load_batch
  local ts="$BATCH_DIR/fleet.tsv" slug br wt st note phase dn tot rep first=1
  [ -f "$ts" ] || die 1 "批次清单缺失: $ts"

  if [ "$AS_JSON" -eq 1 ]; then
    printf '{\n  "batch": "%s",\n  "requirements": [\n' "$BATCH"
    while IFS=$'\t' read -r slug br wt st note; do
      [ "$slug" = "slug" ] && continue
      phase="-"; dn=0; tot=0
      if [ -f "$wt/.dev/run.json" ]; then
        phase=$(sed -n 's/.*"phase"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$wt/.dev/run.json" | head -1)
        dn=$(grep -o '"done": *true' "$wt/.dev/run.json" 2>/dev/null | wc -l | tr -d ' ')
        tot=$(grep -o '"id": *"C' "$wt/.dev/run.json" 2>/dev/null | wc -l | tr -d ' ')
      fi
      [ "$first" -eq 1 ] || printf ',\n'
      first=0
      printf '    {"slug": "%s", "branch": "%s", "status": "%s", "phase": "%s", "criteria_done": %s, "criteria_total": %s, "report": %s}' \
        "$slug" "$br" "$st" "$phase" "${dn:-0}" "${tot:-0}" \
        "$([ -f "$wt/.dev/REPORT.md" ] && echo true || echo false)"
    done < "$ts"
    printf '\n  ]\n}\n'
    return 0
  fi

  echo "=== fleet status · 批次 ${BATCH}（基线 $BASE_BRANCH@${BASE_REV}）==="
  printf '%-22s %-9s %-10s %-7s %s\n' "slug" "状态" "phase" "验收" "报告"
  while IFS=$'\t' read -r slug br wt st note; do
    [ "$slug" = "slug" ] && continue
    phase="-"; dn=0; tot=0
    if [ -f "$wt/.dev/run.json" ]; then
      phase=$(sed -n 's/.*"phase"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$wt/.dev/run.json" | head -1)
      dn=$(grep -o '"done": *true' "$wt/.dev/run.json" 2>/dev/null | wc -l | tr -d ' ')
      tot=$(grep -o '"id": *"C' "$wt/.dev/run.json" 2>/dev/null | wc -l | tr -d ' ')
    fi
    rep="无"; [ -f "$wt/.dev/REPORT.md" ] && rep="有"
    printf '%-22s %-9s %-10s %-7s %s\n' "$slug" "${st:-?}" "${phase:--}" "${dn:-0}/${tot:-0}" "$rep"
  done < "$ts"
  echo
  echo "注：'验收' 为 run.json 中 done=true 的条数与总条数；状态列由编排层回填。"
}

# ---------- verify ----------

# 单棵 worktree 的产物证据：提交数 / 改动文件数 / 报告 / 验收条数
worktree_evidence() {  # $1=worktree 路径；输出 commits<TAB>files<TAB>report<TAB>dn<TAB>tot
  local wt="$1" commits files report="no" dn=0 tot=0 changed
  if [ ! -d "$wt" ]; then printf '0\t0\tno\t0\t0\n'; return 0; fi
  commits=$(git -C "$wt" rev-list --count "$BASE_BRANCH..HEAD" 2>/dev/null || echo 0)
  changed=$(
    {
      git -C "$wt" diff --name-only "$BASE_BRANCH..HEAD" 2>/dev/null
      git -C "$wt" diff --name-only --cached 2>/dev/null
      git -C "$wt" diff --name-only 2>/dev/null
      git -C "$wt" ls-files --others --exclude-standard 2>/dev/null
    } | grep -v -e '^\.dev/' -e '^\.skillforge/' | sort -u | wc -l | tr -d ' '
  )
  files=${changed:-0}
  [ -f "$wt/.dev/REPORT.md" ] && report="yes"
  if [ -f "$wt/.dev/run.json" ]; then
    dn=$(grep -o '"done": *true' "$wt/.dev/run.json" 2>/dev/null | wc -l | tr -d ' ')
    tot=$(grep -o '"id": *"C' "$wt/.dev/run.json" 2>/dev/null | wc -l | tr -d ' ')
  fi
  printf '%s\t%s\t%s\t%s\t%s\n' "${commits:-0}" "$files" "$report" "${dn:-0}" "${tot:-0}"
}

# 产物优先的判定建议：子代理是否被截断、摘要是否完整都不参与判定
evidence_hint() {  # $1=worktree 存在 1/0，$2=commits，$3=改动文件数，$4=报告 yes/no
  if [ "$1" -eq 0 ]; then printf 'no-worktree'; return 0; fi
  if [ "$2" -gt 0 ] && [ "$4" = "yes" ]; then printf '产物齐（可判 done）'; return 0; fi
  if [ "$2" -gt 0 ]; then printf '有提交无报告（needs-review）'; return 0; fi
  if [ "$3" -gt 0 ]; then printf '仅未提交改动（needs-review）'; return 0; fi
  printf '无产物（failed 可确认）'
}

cmd_verify() {
  resolve_root
  load_batch
  local ts="$BATCH_DIR/fleet.tsv" slug br wt st note want=" ${SLUGS[*]-} "
  local ev commits files report dn tot hint exists first=1 header=1 known s
  [ -f "$ts" ] || die 1 "批次清单缺失: $ts"

  # 先校验 slug 再输出，避免表头打了一半才报错
  if [ -n "${SLUGS[*]-}" ]; then
    known=" $(awk -F'\t' 'NR>1{printf "%s ", $1}' "$ts")"
    for s in ${SLUGS[*]-}; do
      case "$known" in *" $s "*) ;; *) die 1 "批次里没有 slug: $s" ;; esac
    done
  fi

  if [ "$AS_JSON" -eq 1 ]; then
    printf '{\n  "batch": "%s",\n  "evidence": [\n' "$BATCH"
  fi

  while IFS=$'\t' read -r slug br wt st note; do
    [ "$slug" = "slug" ] && continue
    if [ -n "${SLUGS[*]-}" ]; then
      case "$want" in *" $slug "*) ;; *) continue ;; esac
    fi
    exists=1; [ -d "$wt" ] || exists=0
    ev=$(worktree_evidence "$wt")
    IFS=$'\t' read -r commits files report dn tot <<< "$ev"
    hint=$(evidence_hint "$exists" "$commits" "$files" "$report")
    if [ "$AS_JSON" -eq 1 ]; then
      [ "$first" -eq 1 ] || printf ',\n'
      first=0
      printf '    {"slug": "%s", "status": "%s", "commits": %s, "changed_files": %s, "report": %s, "criteria_done": %s, "criteria_total": %s, "verdict": "%s"}' \
        "$slug" "${st:-?}" "${commits:-0}" "${files:-0}" \
        "$([ "$report" = "yes" ] && echo true || echo false)" "${dn:-0}" "${tot:-0}" "$hint"
    else
      if [ "$header" -eq 1 ]; then
        echo "=== fleet verify · 批次 ${BATCH}（基线 $BASE_BRANCH@${BASE_REV}）==="
        printf '%-22s %-9s %-6s %-9s %-5s %s\n' "slug" "状态" "提交" "改动文件" "报告" "产物判定"
        header=0
      fi
      printf '%-22s %-9s %-6s %-9s %-5s %s\n' "$slug" "${st:-?}" "${commits:-0}" "${files:-0}" "$report" "$hint"
    fi
  done < "$ts"

  if [ "$AS_JSON" -eq 1 ]; then
    printf '\n  ]\n}\n'
    return 0
  fi
  echo
  echo "注：判定只看 worktree 产物。子代理撞轮次上限、聊天摘要只剩半句都不是失败判据——"
  echo "    提交与报告齐就回填 done 并在 note 里注明「摘要被截断，按产物判定」，不要重启。"
}

# ---------- shared ----------

# 仓库里典型的"共享台账"：两个需求同时改必然撞车的文件，受理阶段就该预判
SHARED_GLOB='^(docs/|CHANGELOG|README|go\.mod$|go\.sum$|go\.work$|Makefile$|Taskfile\.ya?ml$|AGENTS\.md$|\.github/workflows/)'

is_registered_shared() {  # $1=相对路径；是否在受理阶段用 --shared 显式登记过
  local f="$1" s
  for s in ${SHARED_FILES:-}; do
    [ "$f" = "$s" ] && return 0
    case "$f" in "$s"/*) return 0 ;; esac
  done
  return 1
}

is_shared_file() {  # $1=相对路径；登记过，或落在内置台账模式里
  is_registered_shared "$1" && return 0
  printf '%s' "$1" | grep -Eq "$SHARED_GLOB"
}

cmd_shared() {
  resolve_root
  local files
  files=$(git -C "$ROOT" ls-files | grep -E "$SHARED_GLOB" | head -40 || true)
  echo "=== 共享台账候选 · $ROOT ==="
  echo "两个需求同时改同一个台账文件，合并必然冲突。受理阶段就用 --shared 登记，"
  echo "并在 brief 里写死解冲突规则（典型：各自只删自己那一节，两边删除都保留）。"
  echo
  if [ -z "$files" ]; then
    echo "  （未发现常见台账文件）"
  else
    printf '%s\n' "$files" | sed 's/^/  /'
  fi
  echo
  echo "用法：fleet.sh init --shared docs/已知缺陷.md,... [--shared 其他台账] <slug>..."
}

# ---------- set ----------

cmd_set() {  # 回填某个需求的状态，供 status 汇总
  resolve_root
  load_batch
  [ ${#SLUGS[@]} -ge 2 ] || die 1 "用法：fleet.sh set <slug> <status> [note]"
  local slug="${SLUGS[0]}" st="${SLUGS[1]}" note="${SLUGS[2]:-}"
  case "$st" in
    pending|running|done|failed|stalled|skipped) ;;
    *) die 1 "status 非法: ${st}（pending | running | done | failed | stalled | skipped）" ;;
  esac
  local ts="$BATCH_DIR/fleet.tsv" tmp="$BATCH_DIR/fleet.tsv.tmp" hit=0
  while IFS=$'\t' read -r s br wt cur n; do
    if [ "$s" = "$slug" ]; then
      hit=1
      printf '%s\t%s\t%s\t%s\t%s\n' "$s" "$br" "$wt" "$st" "${note:-$n}"
    else
      printf '%s\t%s\t%s\t%s\t%s\n' "$s" "$br" "$wt" "$cur" "$n"
    fi
  done < "$ts" > "$tmp" && mv "$tmp" "$ts"
  [ "$hit" -eq 1 ] || die 1 "批次里没有 slug: $slug"
  echo "$slug -> $st${note:+（${note}）}"
}

# ---------- cleanup ----------

cmd_cleanup() {
  resolve_root
  load_batch
  local ts="$BATCH_DIR/fleet.tsv" slug br wt st note
  local ahead dirty merged verdict todo="" do_all=0

  [ "$REMOVE_ALL" -eq 1 ] && do_all=1

  echo "=== fleet cleanup · 批次 $BATCH ==="
  printf '%-22s %-8s %-8s %-8s %s\n' "slug" "提交" "未提交" "已合并" "结论"
  while IFS=$'\t' read -r slug br wt st note; do
    [ "$slug" = "slug" ] && continue
    if [ ! -d "$wt" ]; then
      printf '%-22s %-8s %-8s %-8s %s\n' "$slug" "-" "-" "-" "worktree 已不存在"
      continue
    fi
    ahead=$(git -C "$wt" rev-list --count "$BASE_BRANCH..HEAD" 2>/dev/null || echo "?")
    dirty=$(git -C "$wt" status --porcelain 2>/dev/null | wc -l | tr -d ' ')
    if git -C "$ROOT" merge-base --is-ancestor "$br" "$BASE_BRANCH" 2>/dev/null; then
      merged="是"
    else
      merged="否"
    fi

    if [ "$dirty" -gt 0 ] 2>/dev/null; then
      verdict="有未提交改动，保留（--force 才删）"
    elif [ "$merged" = "是" ]; then
      verdict="可清理"
    else
      verdict="未合并，保留"
    fi
    printf '%-22s %-8s %-8s %-8s %s\n' "$slug" "$ahead" "$dirty" "$merged" "$verdict"

    case ",$REMOVE_LIST," in
      *",$slug,"*) todo="$todo $slug" ;;
      *)
        if [ "$do_all" -eq 1 ] && [ "$verdict" = "可清理" ]; then todo="$todo $slug"; fi
        ;;
    esac
  done < "$ts"

  # 事后独立性检查：受理阶段只能按需求文本估路径，真交集要等各树有了改动才看得见。
  # 这里分三档输出，因为三者处置完全不同：
  #   F+已登记共享台账 -> 预期冲突，按 brief 里写死的规则解，不算漏判
  #   F+未登记          -> 受理阶段漏判，合并前必须人工裁决
  #   D 同目录          -> git 按文件合并，通常不是冲突，只作提示，不标 [!!]
  local changed_bucket
  changed_bucket="$BATCH_DIR/.changed-files"
  : > "$changed_bucket"
  while IFS=$'\t' read -r slug br wt st note; do
    [ "$slug" = "slug" ] && continue
    [ -d "$wt" ] || continue
    # 用 $BASE..HEAD 的实际提交改动；未提交改动也纳入（cleanup 会保留它们）。
    # .dev/ 是每棵树自己的 dev 状态（按设计各写各的），.skillforge/ 是本机编排产物，
    # 两者都不属交付面：算进交集会把"两棵树都有 REPORT.md"误报成代码冲突。
    {
      git -C "$wt" diff --name-only "$BASE_BRANCH..HEAD" 2>/dev/null
      git -C "$wt" diff --name-only --cached 2>/dev/null
      git -C "$wt" diff --name-only 2>/dev/null
      git -C "$wt" ls-files --others --exclude-standard 2>/dev/null
    } | grep -v -e '^\.dev/' -e '^\.skillforge/' | sed "s|^|$slug\t|" >> "$changed_bucket"
  done < "$ts"

  local overlaps shared_hit="" guess_hit="" code_hit="" dir_hint="" k a b p
  overlaps="$(
    awk -F'\t' '
      NF>=2 {
        file=$2
        k="F\t" file
        if (!(k in seen)) seen[k]=$1
        else if (seen[k]!=$1) print "F\t" seen[k] "\t" $1 "\t" file
        # 根级文件没有"所在目录"可言：把它们的 dir 一律当 "." 会让两个需求各改一个
        # 不同根文件（README.md 与 go.mod）也报成同目录交集，纯噪声。
        dir=file; sub(/\/[^\/]*$/,"",dir)
        if (dir != file) {
          k="D\t" dir
          if (!(k in seen)) seen[k]=$1
          else if (seen[k]!=$1) print "D\t" seen[k] "\t" $1 "\t" dir
        }
      }' "$changed_bucket" | sort -u
  )"
  while IFS=$'\t' read -r k a b p; do
    [ -n "$k" ] || continue
    case "$k" in
      F)
        if is_registered_shared "$p"; then
          shared_hit="${shared_hit:+$shared_hit
}       $a ↔ $b : $p"
        elif is_shared_file "$p"; then
          guess_hit="${guess_hit:+$guess_hit
}       $a ↔ $b : $p"
        else
          code_hit="${code_hit:+$code_hit
}       $a ↔ $b : $p"
        fi
        ;;
      D) dir_hint="${dir_hint:+$dir_hint
}       $a ↔ $b : $p/" ;;
    esac
  done <<< "$overlaps"

  if [ -n "$code_hit" ]; then
    echo
    echo "  [!!] 需求间独占文件交集（受理阶段漏判，合并前逐条裁决）："
    printf '%s\n' "$code_hit"
    echo "       真冲突就分 PR 串行；同文件不同行也需在审阅里说明。"
  fi
  if [ -n "$shared_hit" ]; then
    echo
    echo "  [=] 共享台账交集（受理时已登记，按预定的解冲突规则合并）："
    printf '%s\n' "$shared_hit"
    echo "       典型规则：各自只删自己那一节，两边删除都保留；合完用 grep 核对残留条目。"
  fi
  if [ -n "$guess_hit" ]; then
    echo
    echo "  [~] 疑似共享台账交集（受理阶段未登记，先定解冲突规则再合）："
    printf '%s\n' "$guess_hit"
    echo "       下次受理用 --shared <路径> 登记，cleanup 就会按预期冲突处理而不是临时裁决。"
  fi
  if [ -n "$dir_hint" ]; then
    echo
    echo "  [ i ] 同目录但文件不同（仅提示）："
    printf '%s\n' "$dir_hint"
  fi
  if [ -z "$code_hit" ] && [ -z "$shared_hit" ] && [ -z "$guess_hit" ] && [ -z "$dir_hint" ]; then
    echo
    echo "  [ ok ] 各 worktree 改动文件无交集"
  fi

  if [ -z "$todo" ]; then
    echo
    if [ "$do_all" -eq 1 ] || [ -n "$REMOVE_LIST" ]; then
      echo "没有符合条件的清理对象：未合并、或有未提交改动的都保留（后者需 --force）。"
    else
      echo "未指定删除目标（--remove a,b 或 --all）。以上仅为盘点。"
    fi
    return 0
  fi

  echo
  local target p
  for target in $todo; do
    while IFS=$'\t' read -r slug br wt st note; do
      [ "$slug" = "$target" ] || continue
      [ -d "$wt" ] || continue
      dirty=$(git -C "$wt" status --porcelain 2>/dev/null | wc -l | tr -d ' ')
      if [ "$dirty" -gt 0 ] && [ "$FORCE" -ne 1 ]; then
        echo "跳过 ${slug}：$dirty 个未提交改动（确认要丢再带 --force）"
        continue
      fi
      if git -C "$ROOT" worktree remove --force "$wt" >/dev/null 2>&1; then
        echo "已移除 $slug -> ${wt}（分支 $br 保留）"
      else
        echo "移除失败 ${slug}：$wt 被占用或有进程在工作目录内"
      fi
    done < "$ts"
  done
  git -C "$ROOT" worktree prune >/dev/null 2>&1
  echo "已 prune。未合并的分支保留，需要时自行 git branch -d。"
}

# ---------- 主流程 ----------

CMD="${1:-}"
[ -n "$CMD" ] || { usage; exit 1; }
shift

while [ $# -gt 0 ]; do
  case "$1" in
    --root) ROOT="$2"; shift 2 ;;
    --root=*) ROOT="${1#--root=}"; shift ;;
    --base) BASE="$2"; shift 2 ;;
    --base=*) BASE="${1#--base=}"; shift ;;
    --concurrency) CONC="$2"; shift 2 ;;
    --concurrency=*) CONC="${1#--concurrency=}"; shift ;;
    --batch) BATCH="$2"; shift 2 ;;
    --batch=*) BATCH="${1#--batch=}"; shift ;;
    --remove) REMOVE_LIST="$REMOVE_LIST ${2//,/ }"; shift 2 ;;
    --remove=*) REMOVE_LIST="$REMOVE_LIST ${1#--remove=}"; REMOVE_LIST="${REMOVE_LIST//,/ }"; shift ;;
    --shared) SHARED_LIST="$SHARED_LIST ${2//,/ }"; shift 2 ;;
    --shared=*) SHARED_LIST="$SHARED_LIST ${1#--shared=}"; SHARED_LIST="${SHARED_LIST//,/ }"; shift ;;
    --json) AS_JSON=1; shift ;;
    --all) REMOVE_ALL=1; shift ;;
    --force) FORCE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) die 2 "未知参数: $1" ;;
    *) SLUGS+=("$1"); shift ;;
  esac
done

# 列表型 flag 可重复给；同名路径只登记一次（保留首次出现的顺序）
if [ -n "$SHARED_LIST" ]; then
  _sw="" _nl=""
  for _w in $SHARED_LIST; do
    case " $_sw " in *" $_w "*) continue ;; esac
    _sw="$_sw $_w" _nl="$_nl $_w"
  done
  SHARED_LIST="${_nl# }"
fi
if [ -n "$REMOVE_LIST" ]; then
  _sw="" _nl=""
  for _w in $REMOVE_LIST; do
    case " $_sw " in *" $_w "*) continue ;; esac
    _sw="$_sw $_w" _nl="$_nl $_w"
  done
  REMOVE_LIST="${_nl# }"
fi

case "$CMD" in
  init) cmd_init ;;
  status) cmd_status ;;
  verify) cmd_verify ;;
  set) cmd_set ;;
  shared) cmd_shared ;;
  cleanup) cmd_cleanup ;;
  -h|--help|help) usage ;;
  *) die 2 "未知子命令: ${CMD}（init | status | verify | set | shared | cleanup）" ;;
esac
