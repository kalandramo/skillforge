#!/usr/bin/env bash
# contract_check.sh — 设计文档契约 ↔ 代码实际值的机械对账
#
# 背景：dev 阶段 7 的偏差清单此前完全由模型逐条读出来，"偏差数=0"没有校验器。
# 本脚本把可机械核对的契约写成设计文档里的结构化块，从代码提取路由表、错误码
# 常量、结构体字段做对账，输出退出码。模型不再自报偏差数。
#
# 结构化块（放在设计文档「三、实现契约」章节，一个块一种类型）。格式见
# dev/references/design-doc.md，每行只写"方法 + 路径"这类可机械核对的最小事实：
#
#   ```contract-routes
#   GET /api/v1/users/:id
#   POST /api/v1/users
#   ```
#
# 行内可用 `|` 追加备注（如 `GET /x | auth=required`），但备注**不参与校验**：
# 脚本只比对 `|` 之前的部分，并在结尾提示"已忽略 N 条备注"，避免读者误以为
# 鉴权/入参这类语义也被机械核对过。
#
#   ```contract-errors
#   ErrUserNotFound = USER_NOT_FOUND
#   ErrInvalidInput = INVALID_INPUT
#   ```
#
#   ```contract-fields
#   User.id = int64
#   User.name = string
#   ```
#
# 代码提取（Go，零外部依赖，grep + awk）：
#   routes  : `r.GET("/api/v1/users/:id", ...)` / `HandleFunc("/x", ...)` 等方法+路径
#   errors  : `ErrX = "CODE"` 或 `ErrX = errors.New("CODE")` 常量
#   fields  : `type User struct {` 块内的 `ID int64` / `Name string`
#
# 判定口径：**单向包含**——设计块里声明的每条必须在代码里存在；代码里多出来的
# 条目不判失败（历史欠账与本次无关，见 dev 阶段 7「历史文档的特殊约束」）。
# 这样避免把"没写进设计文档的既有接口"误判成本轮偏差。
#
# 用法：
#   contract_check.sh --doc <设计文档> --root <repo> [--json]
# 退出码：0 全部对上（或未声明任何契约块）；1 有声明的条目在代码里找不到；2 参数/环境错误

set -uo pipefail

DOC=""
ROOT="."
JSON=0

die() { printf 'ERROR: %s\n' "$*" >&2; exit 2; }
usage() { sed -n '2,/^$/s/^# \{0,1\}//p' "$0"; exit "${1:-2}"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --doc) [ -n "${2:-}" ] || die "--doc 需要参数"; DOC="$2"; shift 2 ;;
    --root) [ -n "${2:-}" ] || die "--root 需要参数"; ROOT="$2"; shift 2 ;;
    --json) JSON=1; shift ;;
    -h|--help) usage 0 ;;
    *) die "未知参数: $1" ;;
  esac
done

[ -n "$DOC" ] || die "缺少 --doc"
[ -f "$DOC" ] || die "设计文档不存在: $DOC"
[ -d "$ROOT" ] || die "仓库目录不存在: $ROOT"
ROOT="$(cd "$ROOT" && pwd)"

# ---------- 从设计文档抽取结构化块 ----------
extract_block() {
  local kind="$1"
  awk -v fence="\`\`\`contract-$kind" '
    $0 == fence { inside=1; next }
    inside && $0 ~ /^```/ { inside=0; next }
    inside && NF { sub(/^[[:space:]]+/, ""); sub(/[[:space:]]+$/, ""); print }
  ' "$DOC"
}

ROUTES="$(extract_block routes)"
ERRORS="$(extract_block errors)"
FIELDS="$(extract_block fields)"

# ---------- 从代码抽取实际值（Go）----------
go_sources() { find "$ROOT" -name '*.go' -not -path '*/vendor/*' -not -path '*/.dev/*' 2>/dev/null; }

# 逐文件 grep，不用 xargs：CI / 受限 shell 下环境变量过大会让 xargs 无法 exec。
grep_sources() {
  local pattern="$1" f
  go_sources | while IFS= read -r f; do
    [ -n "$f" ] && grep -hoE "$pattern" "$f" 2>/dev/null
  done
}

extract_code_routes() {
  # 匹配 .GET("/path" / .POST("/path" / HandleFunc("/path" / Handle("/path"
  grep_sources '\.(GET|POST|PUT|DELETE|PATCH|HandleFunc|Handle)\("[^\"]+"' \
    | sed -E 's/^\.//; s/\("([^"]+)"/ \1/' \
    | sed -E 's/^(GET|POST|PUT|DELETE|PATCH|HandleFunc|Handle) /\U\1 /' \
    | sort -u
}

extract_code_errors() {
  # ErrFoo = "CODE" 或 ErrFoo = errors.New("CODE")
  grep_sources 'Err[A-Za-z0-9_]+[[:space:]]*=[[:space:]]*("[^"]+"|errors\.New\("[^"]+"\))' \
    | sed -E 's/[[:space:]]*=[[:space:]]*errors\.New\(/ = /; s/\)$//; s/"//g' \
    | sed -E 's/[[:space:]]+/ /g' | sort -u
}

extract_code_fields() {
  local f type_name field name typ
  go_sources | while IFS= read -r f; do
    awk -v file="$f" '
      /^type[[:space:]]+[A-Za-z0-9_]+[[:space:]]+struct[[:space:]]*\{/ {
        line=$0; sub(/^type[[:space:]]+/, "", line); sub(/[[:space:]]+struct.*/, "", line); t=line; inside=1; next
      }
      inside && /^}/ { inside=0; next }
      inside && $0 ~ /^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]+[A-Za-z_\[\]*0-9]/ {
        s=$0; sub(/^[[:space:]]+/, "", s); split(s, a, /[[:space:]]+/);
        if (a[1] !~ /^\/\// && a[2] != "") print t "." a[1] " = " a[2]
      }
    ' "$f"
  done | sort -u
}

CODE_ROUTES="$(extract_code_routes)"
CODE_ERRORS="$(extract_code_errors)"
CODE_FIELDS="$(extract_code_fields)"

# ---------- 对账：声明的每条必须出现在代码里 ----------
fail=0
checked=0
meta_ignored=0
missing=""
check_kind() {
  local kind="$1" declared="$2" actual="$3"
  [ -z "$declared" ] && return 0
  local line dimension
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    # 行内 `|` 之后是给人看的备注（auth=required 等），不参与机械核对；
    # 保留它们不报错，但结尾要说明忽略了几条，避免读者误以为这些语义也被核对过。
    dimension="${line%%|*}"
    dimension="$(printf '%s' "$dimension" | sed 's/[[:space:]]*$//')"
    [ "$dimension" != "$line" ] && meta_ignored=$((meta_ignored + 1))
    line="$dimension"
    checked=$((checked + 1))
    # routes 归一化：大小写不敏感的方法名 + 路径；errors/fields 精确匹配
    if [ "$kind" = "routes" ]; then
      if printf '%s\n' "$actual" | grep -qiF -- "$line"; then :; else
        missing="$missing\n  [$kind] $line"; fail=1
      fi
    else
      # 字段名大小写不敏感：Go 导出字段是 ID，设计文档常写 id；其余保持精确
      if [ "$kind" = "fields" ]; then
        if printf '%s\n' "$actual" | grep -qiF -- "$line"; then :; else
          missing="$missing\n  [$kind] $line"; fail=1
        fi
      elif printf '%s\n' "$actual" | grep -qF -- "$line"; then :; else
        missing="$missing\n  [$kind] $line"; fail=1
      fi
    fi
  done <<< "$declared"
}

check_kind routes "$ROUTES" "$CODE_ROUTES"
check_kind errors "$ERRORS" "$CODE_ERRORS"
check_kind fields "$FIELDS" "$CODE_FIELDS"

if [ "$JSON" -eq 1 ]; then
  esc_doc="$(printf '%s' "$DOC" | sed 's/\\/\\\\/g; s/"/\\"/g')"
  printf '{"doc":"%s","checked":%s,"ignored_meta":%s,"ok":%s,"missing":[%s]}\n' \
    "$esc_doc" "$checked" "$meta_ignored" "$([ "$fail" -eq 0 ] && echo true || echo false)" \
    "$(printf '%b' "$missing" | grep -v '^$' | sed 's/^/"/; s/$/"/' | paste -sd, -)"
else
  echo "=== contract_check @ $DOC ==="
  echo "  对账条目: $checked"
  if [ "$fail" -eq 0 ]; then
    echo "  [ OK ] 声明的契约条目全部在代码中找到"
  else
    echo "  [FAIL] 以下契约条目在代码中找不到：" >&2
    printf '%b\n' "$missing" >&2
  fi
  if [ "$meta_ignored" -gt 0 ]; then
    echo "  注意: $meta_ignored 条声明带 \`|\` 备注，备注内容未参与校验（只比对了 \`|\` 之前的部分）"
  fi
fi

[ "$fail" -eq 0 ] && exit 0 || exit 1
