#!/usr/bin/env bash
# smell_index.sh — 按章节抽取 smell 规则，避免全量加载 750 行
#
# smell 的 SKILL.md 有 750 行，整份读入会吃掉每轮循环的上下文预算。
# 本脚本输出「标题 + 行号范围」索引，调用方按需只抽命中类别的那一节。
# 与 modern-go 的 modern_index.sh 同构，但 smell 按诊断阶段/类别而非 Go 版本切片。
#
# 用法：
#   smell_index.sh                    输出全部章节索引
#   smell_index.sh --section 61       抽取指定行号所在的章节正文
#   smell_index.sh --match 'anti-pattern'   只列标题含关键词的章节
#   smell_index.sh --json             输出 JSON 索引
#
# 退出码：0 成功；3 参数或文件错误

set -u

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKILL_MD="$SKILL_DIR/SKILL.md"
die() { echo "smell_index: $*" >&2; exit 3; }
[ -f "$SKILL_MD" ] || die "找不到 $SKILL_MD"

SECTION=""
MATCH=""
JSON=0
while [ $# -gt 0 ]; do
  case "$1" in
    --section) SECTION="${2:-}"; shift 2 || die "--section 缺少参数" ;;
    --match) MATCH="${2:-}"; shift 2 || die "--match 缺少参数" ;;
    --json) JSON=1; shift ;;
    -h|--help) sed -n '2,14p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "未知参数: $1" ;;
  esac
done

case "$SECTION" in ''|*[!0-9]*) : ;; *) SECTION="$SECTION" ;; esac
[ -z "$SECTION" ] || [ "$SECTION" -ge 1 ] 2>/dev/null || die "--section 需要正整数行号"

# 用 awk 一次算出每个标题的起止行（下一个任意级标题前一行）
INDEX="$(awk '
  /^#{2,4} / {
    if (start) print start "\t" NR-1 "\t" title
    title=$0; start=NR
  }
  END { if (start) print start "\t" NR "\t" title }
' "$SKILL_MD")"

if [ -n "$SECTION" ]; then
  range="$(printf '%s\n' "$INDEX" | awk -F'\t' -v s="$SECTION" '$1<=s && s<=$2 {print $1"-"$2"\t"$3; exit}')"
  [ -n "$range" ] || die "行号 $SECTION 不在任何章节内"
  title="$(printf '%s' "$range" | cut -f2-)"
  start="${range%%-*}"
  end="${range#*-}"; end="${end%%$'\t'*}"
  printf '# %s\n(SKILL.md 行 %s-%s)\n' "$title" "$start" "$end"
  sed -n "${start},${end}p" "$SKILL_MD"
  exit 0
fi

if [ -n "$MATCH" ]; then
  INDEX="$(printf '%s\n' "$INDEX" | grep -iF -- "$MATCH" || true)"
fi

if [ "$JSON" -eq 1 ]; then
  printf '{"sections":['
  first=1
  while IFS=$'\t' read -r start end title; do
    [ -n "$start" ] || continue
    [ "$first" -eq 0 ] && printf ','
    t="$(printf '%s' "$title" | sed 's/^#*[[:space:]]*//; s/\\/\\\\/g; s/"/\\"/g')"
    printf '{"start":%s,"end":%s,"title":"%s"}' "$start" "$end" "$t"
    first=0
  done <<< "$INDEX"
  printf ']}\n'
else
  printf '%-8s %-8s %s\n' '起' '止' '章节'
  printf '%s\n' "$INDEX" | while IFS=$'\t' read -r start end title; do
    [ -n "$start" ] || continue
    printf '%-8s %-8s %s\n' "$start" "$end" "$title"
  done
fi
