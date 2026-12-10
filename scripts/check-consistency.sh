#!/usr/bin/env bash
# check-consistency.sh — 技能数量与 description 口径的机械校验（CI 用）
#
# 单一真相源是 skills/ 目录。两个口径分开校验，不能混用：
#   安装总数 = 含 SKILL.md 的目录数，对应 install.sh 的 EXPECTED_SKILLS
#              （参考型技能也要安装，否则按名引用断链）
#   可触发数 = user-invocable: true 的条数，对应用户能点名的技能名
# 另外校验：README 里**所有**手写数字副本（不只顶部锚点）、description 单条字节
# 预算、大文件的索引脚本存在性、以及"数 [link] 行判断成功"这类旧口径是否回潮。
#
# 退出码：0 全部一致；1 存在不一致或超限。

set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKILLS="$REPO/skills"
README="$REPO/README.md"
INSTALL="$REPO/install.sh"

die() { echo "ERROR: $*" >&2; exit 1; }

[ -d "$SKILLS" ] || die "未找到 $SKILLS"
[ -f "$README" ] || die "未找到 $README"
[ -f "$INSTALL" ] || die "未找到 $INSTALL"

fail=0
installed=0
invocable=0
for d in "$SKILLS"/*/; do
  [ -f "$d/SKILL.md" ] || continue
  installed=$((installed + 1))
  grep -q '^user-invocable:[[:space:]]*true' "$d/SKILL.md" && invocable=$((invocable + 1))
done

# 两个口径不能混用：install.sh 的 EXPECTED_SKILLS 是安装总数（含参考型），
# README 顶部写的是可触发数（用户实际能说出来的技能名）。
expected="$(sed -n 's/^EXPECTED_SKILLS=\([0-9][0-9]*\).*/\1/p' "$INSTALL" | head -1)"
readme_n="$(sed -n 's/^- \([0-9][0-9]*\) 个可触发技能.*/\1/p' "$README" | head -1)"

printf '技能数: 安装=%s 可触发=%s | install.sh 期望安装=%s | README 可触发=%s\n' \
  "$installed" "$invocable" "${expected:-未设置}" "${readme_n:-未找到}"
[ -n "$expected" ] && [ "$installed" -eq "$expected" ] || { echo "  [FAIL] install.sh 的 EXPECTED_SKILLS 与安装数不符" >&2; fail=1; }
[ -n "$readme_n" ] && [ "$invocable" -eq "$readme_n" ] || { echo "  [FAIL] README 的可触发数与实际不符" >&2; fail=1; }

# 数字写死后，README 不应再出现"数行判断成功"的旧口径
if grep -q '出现 [0-9][0-9]* 行 `\[link\]`' "$README"; then
  echo "  [FAIL] README 仍要求数 [link] 行" >&2
  fail=1
fi

# 大文件的分节索引必须存在，且 README 速查表不得再写"全量读"误导加载方式
for pair in 'modern-go:modern_index.sh' 'smell:smell_index.sh'; do
  name="${pair%%:*}"; script="${pair#*:}"
  if [ ! -f "$SKILLS/$name/scripts/$script" ]; then
    echo "  [FAIL] $name 缺少索引脚本 $script" >&2
    fail=1
  fi
done
if grep -qE '^\| \[`(smell|modern-go|refactor)`\].*\| 全量读' "$README"; then
  echo "  [FAIL] README 速查表仍把大文件标成全量读" >&2
  fail=1
fi

# README 里所有手写数字副本都要对得上：只校验顶部那一句等于留了三个后门，
# 正文随手加一句"其中 N 个可触发"就会与真值分叉而无人发现。
check_readme_number() {  # $1=正则（含一个捕获组）  $2=期望值  $3=说明
  local re="$1" want="$2" what="$3" got n bad=""
  got="$(grep -oE "$re" "$README" | grep -oE '[0-9]+' | sort -u)"
  [ -n "$got" ] || return 0
  for n in $got; do
    [ "$n" -eq "$want" ] || bad="$bad $n"
  done
  [ -z "$bad" ] && return 0
  # 不用 `管道 && fail=1`：set -o pipefail 下前段命令的非零退出会让 && 短路，
  # 结果是"报了错但退出码仍是 0"，检查形同虚设。
  echo "  [FAIL] README 的「$what」写成$bad，实际 $want" >&2
  fail=1
}
check_readme_number '[0-9]+ 个可触发' "$invocable" '可触发技能数'
check_readme_number '[0-9]+ 个都支持' "$invocable" '斜杠点名支持数'
check_readme_number '[0-9]+ 个技能链接进' "$installed" '安装链接数'
check_readme_number '挂载 [0-9]+，' "$installed" '安装完成提示的挂载数'

# description 字节预算：与 README「单条 ≤ 480 字节」同一口径，超限即失败。
# 参考型技能（user-invocable: false）虽然不占触发列表，但仍受同一上限约束，
# 避免它长到把按名引用也变得昂贵。
MAX_DESC="${MAX_DESC:-480}"
total=0
over=0
echo
printf '%-22s %s\n' '技能' 'description 字节数'
for f in "$SKILLS"/*/SKILL.md; do
  name="$(basename "$(dirname "$f")")"
  desc="$(awk '/^description:/{sub(/^description:[[:space:]]*/, ""); print; exit}' "$f")"
  [ -n "$desc" ] || { echo "  [FAIL] $name 缺 description" >&2; fail=1; continue; }
  bytes="$(printf '%s' "$desc" | wc -c | tr -d ' ')"

  total=$((total + bytes))
  printf '%-22s %s\n' "$name" "$bytes"
  if [ "$bytes" -gt "$MAX_DESC" ]; then
    echo "  [FAIL] $name description $bytes > $MAX_DESC 字节" >&2
    over=$((over + 1)); fail=1
  fi
done
printf '\ndescription 总量: %s 字节（单条上限 %s，超限 %s 条）\n' "$total" "$MAX_DESC" "$over"

if [ "$fail" -eq 0 ]; then
  echo "一致性校验通过"
else
  echo "一致性校验失败" >&2
fi
exit "$fail"
