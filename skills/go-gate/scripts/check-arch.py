#!/usr/bin/env python3
"""check-arch.py — 分层依赖门禁。

判定"包的 import 是否越过分层边界"，只输出 pass/fail，不打分。
零外部依赖：只用 python3 stdlib + `go list`。

用法：
  python3 scripts/check-arch.py [--root DIR] [--config .arch.json]
                                [--base REV] [--changed-only] [--all]
  python3 scripts/check-arch.py --init [--write] [--force] [--config FILE]
  python3 scripts/check-arch.py --evidence [--depth N]
  python3 scripts/check-arch.py --verify [--config FILE]
  python3 scripts/check-arch.py --blind-spots --governed SPEC [--changed-only] [--base REV]
  python3 scripts/check-arch.py --intra [--within SPEC] [--exclude SPEC]

退出码：0 = 无违规（或初稿/证据生成成功、契约自检通过、改动全部在契约覆盖内）；
        1 = 有违规 / 契约有错 / 有盲区；2 = 配置或环境不可用。

三种"写契约"的路径，选一条：
  --init       目录按惯例分层（domain/app/infra/transport），机械可推导，零猜测。
  --evidence   目录不按层切（垂直切片 internal/<模块>/{domain,app,infra}、按业务分包、
               层名写在文档里）时用这个：把包图 + 重复目录名 + 文档里的分层陈述
               摊成事实清单，交给模型（或人）据此写 .arch.json。
  --verify     契约写完后自检：前缀是否匹配到包、包是否都归了层、多命中、forbid 是否
               永不触发。**模型生成的契约必须过这一关**——前缀写错时规则永不触发，
               门禁长期全绿，比没有门禁更危险。

配置（默认 .arch.json，放仓库根）：
{
  "layers": {
    "domain":    ["example.com/proj/internal/domain"],
    "app":       ["example.com/proj/internal/app"],
    "infra":     ["example.com/proj/internal/infra"],
    "transport": ["example.com/proj/internal/transport"]
  },
  "allow": {
    "domain":    [],
    "app":       ["domain"],
    "infra":     ["domain", "app"],
    "transport": ["app", "domain"]
  },
  "forbid": [
    {"from": "domain", "to": ["gorm.io/*", "database/sql"]}
  ],
  "ignore": ["example.com/proj/internal/generated"],
  "strict": {"require_layer_under": ["example.com/proj/internal"]}
}

语义（刻意保持最小）：
  - 包归属哪个层：在 layers 的 prefix 里取最长匹配（按路径段对齐，不匹配半截）。
  - 层 -> 层：只有 allow[from] 里列出的层可依赖；**同层依赖恒允许**；
    某层未出现在 allow 里 = 该层不得依赖任何其它层。
  - 非层目标（标准库、第三方库）：只受 forbid 约束。
  - forbid 的 from 可以是层名，也可以是包路径前缀；to 支持尾部 `*` 通配。
  - ignore 里的包不检查、也不作为违规目标。
  - 任何非 main 包都必须属于某个层；strict.require_layer_under 仍用于校验
    契约覆盖范围和路径是否写错。
  - 只统计非测试 import（go list .Imports），测试包可自由 import 基础设施。

初稿生成（--init）：
  按目录惯例分层（容器目录 internal / pkg / src 的后一段为层名，否则首段为层名），
  再按惯例定序（domain < app < infra < transport < cmd），allow 只写"外层依赖内层"。
  **代码里现有的反向依赖不会写进 allow**——那等于把漂移固化成规范。它们会被列进
  "需人工定夺"清单，由人决定清理还是显式放行。去掉这一步人工作业，等于让门禁
  抄一份现状当标准。

覆盖度（--blind-spots）——第二种假判据的解药：
  --verify 管的是"规则写了但永不触发"（前缀拼错）。它管不到另一种：**这次改动的
  包根本不在任何规则的 source 集合里**。此时门禁是绿的，但绿的不是它——加十条规则
  也不影响那些包。原生契约（如 `internal/archgate` 的 forbiddenImports）只有 5 个
  key，91 个包里 73 个没有 source 规则，就是这种状态。

  这里只做集合运算，**不反推分层**：受约束范围由 --governed 显式给出——
    --governed host/**,controlplane,telemetry   模块相对包前缀或通配
    --governed @config                            从 .arch.json 的 layers 自动取
  main 包自动排除：装配根不可被 import，天然没有"它能否依赖谁"的问题。

层内方向（--intra）——七层管不到的地方：
  "依赖只向下"在**同一层内部**没有定义：层内谁在上是团队约定，脚本不裁决。
  它只给事实：强连通分量（真环）、双向直接依赖、以及**枢纽包**（层内既依赖别人
  又被别人依赖）。枢纽包是层内需要细分的信号，不是违规——所以默认只 WARN，
  出现真环才返回 1。
"""

import argparse
import json
import os
import re
import subprocess
import sys


def die(msg, code=2):
    sys.stderr.write("check-arch: %s\n" % msg)
    sys.exit(code)


def norm_prefix(p, mod):
    """包前缀归一化为绝对 import path。

    契约允许两种写法：绝对路径（`example.com/x/internal/domain`，--init 生成的写法）
    或模块相对路径（`internal/domain`，手写时的习惯）。匹配前必须统一，
    否则 layer_of() 对模块相对写法恒返回 None，门禁会**静默放过所有包**——
    这是真空绿，比报错更危险。以 * 打头的裸通配无从补前缀，原样保留。
    """
    if not mod or not p:
        return p
    if p == mod or p.startswith(mod + "/"):
        return p
    if p.startswith("*"):
        return p
    return mod + "/" + p


def load_config(root, path):
    full = path if os.path.isabs(path) else os.path.join(root, path)
    if not os.path.isfile(full):
        die("找不到配置文件: %s" % full)
    try:
        with open(full, "r", encoding="utf-8") as fh:
            cfg = json.load(fh)
    except Exception as exc:  # noqa: BLE001 - 配置错误即环境错误
        die("配置不是合法 JSON (%s): %s" % (full, exc))
    if not isinstance(cfg.get("layers"), dict) or not cfg["layers"]:
        die("配置缺 layers（对象：层名 -> 包路径前缀数组）")
    for name, prefixes in cfg["layers"].items():
        if not isinstance(prefixes, list) or not prefixes:
            die("layers.%s 必须是非空数组" % name)

    # 所有包前缀统一成绝对路径，后面 check/verify/blind-spots/intra 共用同一套语义。
    mod = module_path(root)
    for name in list(cfg["layers"]):
        cfg["layers"][name] = [norm_prefix(p, mod) for p in cfg["layers"][name]]
    allow = cfg.get("allow", {})
    if not isinstance(allow, dict):
        die("allow 必须是对象：层名 -> 允许依赖的层名数组")
    for name, deps in allow.items():
        if not isinstance(deps, list):
            die("allow.%s 必须是数组" % name)
        for dep in deps:
            if dep not in cfg["layers"]:
                die("allow.%s 引用了未定义的层: %s" % (name, dep))
    for rule in cfg.get("forbid", []):
        if "from" not in rule or "to" not in rule:
            die("forbid 条目必须同时有 from 与 to")
        if not isinstance(rule["to"], list):
            die("forbid.to 必须是数组")
        if rule["from"] in cfg["layers"]:
            continue
        # from 也可以是包路径前缀（此时归一化到绝对路径）；无法覆盖的情形无从校验，放行
        rule["from"] = norm_prefix(rule["from"], mod)
    if isinstance(cfg.get("ignore"), list):
        cfg["ignore"] = [norm_prefix(p, mod) for p in cfg["ignore"]]
    strict = cfg.get("strict")
    if isinstance(strict, dict) and isinstance(strict.get("require_layer_under"), list):
        strict["require_layer_under"] = [norm_prefix(p, mod) for p in strict["require_layer_under"]]
    return cfg


def in_prefix(path, prefix):
    """按路径段对齐匹配：pkg == prefix 或 pkg 以 prefix + '/' 开头。"""
    return path == prefix or path.startswith(prefix + "/")


def layer_prefix_match(pkg, prefix):
    """层前缀匹配：不含 * 按路径段前缀；含 * 时 * 只吃一个路径段（支持 internal/*/domain，
    且仍覆盖其子包），用于垂直切片/按业务分包的仓库。"""
    if "*" not in prefix:
        return in_prefix(pkg, prefix)
    psegs = pkg.split("/")
    pat = prefix.split("/")
    if len(psegs) < len(pat):
        return False
    for seg, want in zip(psegs, pat):
        if want == "*":
            continue
        if seg != want:
            return False
    return True


def layer_of(pkg, layers):
    best, best_len = None, -1
    for name, prefixes in layers.items():
        for prefix in prefixes:
            if layer_prefix_match(pkg, prefix) and len(prefix) > best_len:
                best, best_len = name, len(prefix)
    return best


def glob_match(path, pattern):
    if pattern.endswith("/*"):
        return in_prefix(path, pattern[:-2]) or path == pattern[:-2]
    if pattern.endswith("*"):
        return path.startswith(pattern[:-1])
    return path == pattern or in_prefix(path, pattern)


def go_list(root):
    cmd = ["go", "list", "-f", "{{.ImportPath}}\t{{.Dir}}\t{{join .Imports \" \"}}", "./..."]
    try:
        proc = subprocess.run(cmd, cwd=root, capture_output=True, text=True)
    except FileNotFoundError:
        die("未安装 go")
    if proc.returncode != 0:
        sys.stderr.write(proc.stderr.strip() + "\n")
        die("go list 失败（rc=%d）：包无法解析时分层检查无从进行" % proc.returncode)
    pkgs = []
    for line in proc.stdout.splitlines():
        parts = line.split("\t")
        if len(parts) < 2:
            continue
        pkg = parts[0]
        pkg_dir = parts[1]
        imports = parts[2].split() if len(parts) > 2 and parts[2] else []
        pkgs.append((pkg, pkg_dir, imports))
    return merge_source_packages(root, pkgs)


def source_imports(path):
    """读取非测试 Go 源文件的 import 字符串，覆盖未启用的 build-tag 文件。"""
    imports = set()
    try:
        names = sorted(n for n in os.listdir(path)
                       if n.endswith(".go") and not n.endswith("_test.go"))
    except OSError:
        return imports
    single = re.compile(r'^\s*import\s+"([^"]+)"')
    block = re.compile(r'^\s*import\s*\((.*?)\)', re.MULTILINE | re.DOTALL)
    quoted = re.compile(r'"([^"]+)"')
    for name in names:
        try:
            with open(os.path.join(path, name), "r", encoding="utf-8", errors="replace") as fh:
                text = fh.read()
        except OSError:
            continue
        match = single.search(text)
        if match:
            imports.add(match.group(1))
        for group in block.findall(text):
            imports.update(quoted.findall(group))
    return imports


def merge_source_packages(root, listed):
    """把默认 go list 看不见的 build-tag 包纳入架构判定。"""
    mod = module_path(root)
    by_dir = {os.path.realpath(d): [p, os.path.realpath(d), set(imps)] for p, d, imps in listed}
    skip = {".git", ".dev", "vendor", "node_modules", "testdata"}
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [d for d in dirnames if d not in skip]
        if "go.mod" in filenames and os.path.realpath(dirpath) != os.path.realpath(root):
            dirnames[:] = []
            continue
        gofiles = [n for n in filenames if n.endswith(".go") and not n.endswith("_test.go")]
        if not gofiles:
            continue
        absdir = os.path.realpath(dirpath)
        imports = source_imports(dirpath)
        if absdir in by_dir:
            by_dir[absdir][2].update(imports)
            continue
        rel = os.path.relpath(dirpath, root).replace(os.sep, "/")
        pkg = mod if rel == "." else mod + "/" + rel
        by_dir[absdir] = [pkg, dirpath, imports]
    return [(p, d, sorted(imps)) for p, d, imps in by_dir.values()]


def changed_dirs(root, base):
    """返回本次改动涉及的 .go 文件所在目录集合；探测失败返回 None（=不限制）。

    三个来源取并集，避免漏判：分支提交（base...HEAD）、工作树已跟踪改动（HEAD）、
    未跟踪新文件。任一路径来源可用即视为探测成功；base 本身无效则退化为不限制。
    """
    probe = subprocess.run(
        ["git", "rev-parse", "--verify", "-q", base],
        cwd=root, capture_output=True, text=True,
    )
    if probe.returncode != 0:
        return None
    specs = [
        ["diff", "--name-only", "%s...HEAD" % base, "--", "*.go"],
        ["diff", "--name-only", "HEAD", "--", "*.go"],
        ["ls-files", "--others", "--exclude-standard", "--", "*.go"],
    ]
    files, ok = set(), False
    for spec in specs:
        proc = subprocess.run(["git"] + spec, cwd=root, capture_output=True, text=True)
        if proc.returncode == 0:
            ok = True
            files.update(p.strip() for p in proc.stdout.splitlines() if p.strip())
    if not ok:
        return None
    return {os.path.realpath(os.path.join(root, os.path.dirname(rel))) for rel in files}


def autodetect_base(root):
    """基线：当前分支 upstream → origin/main → origin/master。

    **刻意不用本地 main/master**：本地分支就是当前工作，`git diff master...HEAD`
    在未推送时恒为空，changed-only 会静默放过一切。gate.sh 的 detect_base 同此口径。
    """
    proc = subprocess.run(
        ["git", "rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"],
        cwd=root, capture_output=True, text=True,
    )
    if proc.returncode == 0:
        up = proc.stdout.strip()
        if up:
            return up
    for cand in ("origin/main", "origin/master"):
        proc = subprocess.run(
            ["git", "rev-parse", "--verify", "-q", cand],
            cwd=root, capture_output=True, text=True,
        )
        if proc.returncode == 0:
            return cand
    return None


def parse_prefixes(spec, mod):
    """逗号分隔的包前缀 → 绝对包路径列表。归一化规则见 norm_prefix。"""
    out = []
    for item in (s.strip().rstrip("/") for s in spec.split(",")):
        if not item:
            continue
        out.append(norm_prefix(item, mod))
    return out


def go_list_names(root):
    """{包路径: 包名}。用来识别 main 包（装配根不可被 import，不该算盲区）。"""
    proc = subprocess.run(
        ["go", "list", "-f", "{{.ImportPath}}\t{{.Name}}", "./..."],
        cwd=root, capture_output=True, text=True,
    )
    if proc.returncode != 0:
        return {}
    out = {}
    for line in proc.stdout.splitlines():
        parts = line.split("\t")
        if len(parts) == 2:
            out[parts[0]] = parts[1]
    return out


def top_group(pkg, mod):
    """分组键：模块相对路径中第一个有语义的段，跳过 internal/pkg/src 容器目录。

    不能直接取首段：Go 仓库绝大多数包都在 internal/ 下，取首段会让所有包落进
    同一个 "internal" 组，--intra 于是把单向链的中间层（top→mid→leaf 的 mid，
    合法地既出又入）误判成"与同一组双向相连"。跳过容器段才落到真正的分组名。
    """
    rel = pkg[len(mod) + 1:] if mod and pkg.startswith(mod + "/") else pkg
    segs = [s for s in rel.split("/") if s]
    if not segs:
        return pkg
    if len(segs) > 1 and segs[0] in CONTAINERS:
        return segs[1]
    return segs[0]


def find_import_site(pkg_dir, imp):
    """在包目录的非测试 .go 文件里定位 import 出现处，返回 (文件, 行号) 或 None。"""
    needle = '"%s"' % imp
    try:
        names = sorted(n for n in os.listdir(pkg_dir) if n.endswith(".go") and not n.endswith("_test.go"))
    except OSError:
        return None
    for name in names:
        full = os.path.join(pkg_dir, name)
        try:
            with open(full, "r", encoding="utf-8", errors="replace") as fh:
                for idx, line in enumerate(fh, 1):
                    if needle in line:
                        return full, idx
        except OSError:
            continue
    return None


def module_path(root):
    try:
        with open(os.path.join(root, "go.mod"), "r", encoding="utf-8") as fh:
            for line in fh:
                s = line.strip()
                if s.startswith("module "):
                    return s.split(None, 1)[1].strip().strip('"')
    except OSError:
        pass
    return ""


# 目录惯例：层名 -> 由内到外的序号（0 最内）。只用于"给初稿定序"，不参与判定。
LAYER_RANKS = {
    "domain": 0, "domainmodel": 0, "entity": 0, "entities": 0, "model": 0, "models": 0, "core": 0,
    "app": 1, "application": 1, "usecase": 1, "usecases": 1, "service": 1, "services": 1,
    "port": 1, "ports": 1, "biz": 1, "logic": 1,
    "infra": 2, "infrastructure": 2, "adapter": 2, "adapters": 2, "repo": 2, "repos": 2,
    "repository": 2, "repositories": 2, "store": 2, "storage": 2, "persistence": 2, "dao": 2,
    "transport": 3, "handler": 3, "handlers": 3, "api": 3, "http": 3, "grpc": 3, "server": 3,
    "delivery": 3, "controller": 3, "controllers": 3, "web": 3, "rpc": 3,
    "cmd": 4, "main": 4,
}

CONTAINERS = ("internal", "pkg", "src")
GENERATED_NAMES = ("generated", "gen", "mock", "mocks", "pb", "proto", "third_party")

# 最内层不该出现的实现依赖（只提出"代码里真的在用"的那些）
INNER_FORBIDDEN = (
    "database/sql", "gorm.io/", "entgo.io/", "github.com/jackc/pgx/", "github.com/lib/pq",
    "github.com/go-redis/", "github.com/redis/go-redis/", "net/http", "github.com/gin-gonic/",
    "github.com/labstack/", "github.com/gofiber/", "github.com/segmentio/kafka-go",
)


def rel_segments(pkg, mod):
    mp = mod.split("/") if mod else []
    parts = pkg.split("/")
    if mp and parts[:len(mp)] == mp:
        return parts[len(mp):], True
    return parts, False


def infer_layer(pkg, mod):
    """按目录惯例推层：容器目录（internal/pkg/src）后一段为层名，否则首段为层名。"""
    rest, under_mod = rel_segments(pkg, mod)
    if not rest:
        return None, None
    if rest[0] in CONTAINERS and len(rest) > 1:
        name, depth = rest[1], 2
    else:
        name, depth = rest[0], 1
    head = (mod.split("/") + rest[:depth]) if under_mod else rest[:depth]
    return name, "/".join(head)


def find_generated_prefixes(root, mod):
    out = []
    for container in CONTAINERS:
        for name in GENERATED_NAMES:
            if os.path.isdir(os.path.join(root, container, name)):
                out.append("/".join([p for p in (mod,) if p] + [container, name]))
    for name in GENERATED_NAMES:
        if os.path.isdir(os.path.join(root, name)):
            out.append("/".join([p for p in (mod,) if p] + [name]))
    return sorted(set(out))


SKIP_DIRS = {".git", ".dev", ".idea", ".vscode", "node_modules", "vendor", "dist", "build", "testdata"}

# 文档里表达"分层/依赖方向"的句子。只用来挑候选行，不做语义判断。
DOC_LAYER_RE = re.compile(
    r"分层|层次结构|架构|依赖|不得|禁止|只允许|只能|单向|反向|向上|向下|不依赖|解耦"
    r"|layer|layering|architect|depend|must not|may not|cannot import|boundar",
    re.IGNORECASE,
)


def logical_segments(pkg, mod):
    """去掉模块前缀与容器目录（internal/pkg/src）后的逻辑路径段。"""
    rest, _ = rel_segments(pkg, mod)
    if rest and rest[0] in CONTAINERS and len(rest) > 1:
        return rest[1:]
    return rest


def group_key(pkg, mod, depth):
    segs = logical_segments(pkg, mod)
    return "/".join(segs[:depth]) if segs else ""


def doc_files(root):
    """根级 md + docs/ 下两层 md + 任意 architect*.md；总量封顶 15 个。"""
    out = []
    try:
        for name in sorted(os.listdir(root)):
            full = os.path.join(root, name)
            if os.path.isfile(full) and name.lower().endswith((".md", ".markdown")):
                out.append(full)
    except OSError:
        pass
    docs = os.path.join(root, "docs")
    if os.path.isdir(docs):
        for dirpath, dirnames, filenames in os.walk(docs):
            dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS)
            if os.path.relpath(dirpath, docs).count(os.sep) > 1:
                dirnames[:] = []
                continue
            for name in sorted(filenames):
                if name.lower().endswith((".md", ".markdown")):
                    out.append(os.path.join(dirpath, name))
    return out[:15]


def doc_excerpts(root, per_file=6, total=60):
    """抽出文档里讲分层/依赖方向的行，带上 文件:行号，供模型判断，不做结论。"""
    picked, seen = [], set()
    for full in doc_files(root):
        if full in seen:
            continue
        seen.add(full)
        rel = os.path.relpath(full, root)
        try:
            with open(full, "r", encoding="utf-8", errors="replace") as fh:
                lines = fh.readlines()
        except OSError:
            continue
        n = 0
        for idx, line in enumerate(lines, 1):
            text = line.strip()
            if not text or len(text) > 240:
                continue
            hit = bool(DOC_LAYER_RE.search(text)) or (
                text.startswith("#") and ("architect" in rel.lower() or "架构" in rel)
            )
            if not hit:
                continue
            picked.append((rel, idx, text))
            n += 1
            if n >= per_file or len(picked) >= total:
                break
        if len(picked) >= total:
            break
    return picked


def group_rank(key):
    """分组名按"最后一段"查惯例层序（order/domain -> domain -> 0），未知返回 None。"""
    return LAYER_RANKS.get(key.rsplit("/", 1)[-1].lower())


def do_evidence(root, depth):
    """把"这个项目的层在哪"摊成事实清单，交给模型/人写契约。本身不下判定。"""
    mod = module_path(root)
    if not mod:
        die("go.mod 里没有 module 行，无法推断包结构")
    pkgs = go_list(root)
    ignores = find_generated_prefixes(root, mod)

    def ignored(pkg):
        return any(in_prefix(pkg, p) for p in ignores)

    live = [p for p, _d, _i in pkgs if not ignored(p)]
    pkg_group = {}
    groups = {}
    for pkg in live:
        k = group_key(pkg, mod, depth)
        pkg_group[pkg] = k
        groups.setdefault(k, []).append(pkg)

    print("check-arch --evidence：模块 %s，%d 个包（已排除生成目录 %s）"
          % (mod, len(live), ", ".join(ignores) or "无"))
    print("\n[1] 目录分组（逻辑路径 = 去掉 internal/pkg/src 容器，按前 %d 段聚合）" % depth)
    for k in sorted(groups):
        r = group_rank(k)
        tag = "  [惯例层%s]" % (" rank=%d" % r if r is not None else "") if r is not None else ""
        print("    %-34s %2d 个包   例：%s%s" % (k, len(groups[k]), groups[k][0], tag))

    edges = {}
    for pkg, _dir, imports in pkgs:
        if ignored(pkg):
            continue
        frm = pkg_group.get(pkg)
        for imp in imports:
            to = pkg_group.get(imp)
            if not frm or not to or frm == to:
                continue
            edges.setdefault((frm, to), []).append((pkg, imp, _dir))
    print("\n[2] 实际 import 方向（同分组内不计；\"疑似反向\" = 两侧的末段都是惯例层名，")
    print("    且方向是\"内层 -> 外层\"，这正是需要人工确认的边）")
    if not edges:
        print("    （无跨分组依赖，各分组互相独立）")
    for (frm, to), hits in sorted(edges.items(), key=lambda kv: (-len(kv[1]), kv[0])):
        rf, rt = group_rank(frm), group_rank(to)
        mark = "  ← 疑似反向" if (rf is not None and rt is not None and rt > rf) else ""
        print("    %-32s -> %-32s %2d 处%s" % (frm, to, len(hits), mark))

    name_parents = {}
    for pkg in live:
        segs = logical_segments(pkg, mod)
        # 末段也要算：垂直切片里"层目录自己就是一个包"，层名只会出现在最后一段
        for idx, seg in enumerate(segs):
            name_parents.setdefault(seg, set()).add("/".join(segs[:idx]) or ".")
    repeated = [(n, ps) for n, ps in name_parents.items() if len(ps) >= 2]
    repeated.sort(key=lambda kv: (-len(kv[1]), kv[0]))
    print("\n[3] 在多个父路径下重复出现的目录名（这是垂直切片项目的典型特征：")
    print("    名字不是\"模块\"而是\"层\"，层在深度 2 而不在深度 1）")
    if not repeated:
        print("    （无重复名，层名应当就在第 1 段）")
    for name, parents in repeated[:12]:
        hint = "（惯例层名）" if name.lower() in LAYER_RANKS else ""
        print("    %-14s %d 个父路径：%s %s"
              % (name, len(parents), ", ".join(sorted(parents)[:5]) + ("…" if len(parents) > 5 else ""), hint))
    if repeated:
        cand = [n for n, ps in repeated if n.lower() in LAYER_RANKS]
        if cand:
            print("    → 若确认是层，layers 里可用通配前缀，新切片自动纳管，无需逐个枚举：")
            for n in sorted(cand)[:4]:
                print("       \"%s\": [\"%s/*/%s\"]" % (n, mod + "/internal", n))

    print("\n[4] 文档里的分层陈述（只摘候选行，语义由模型/人判断）")
    excerpts = doc_excerpts(root)
    if not excerpts:
        print("    （README/AGENTS/docs 里没有提到分层或依赖方向的行）")
    for rel, idx, text in excerpts:
        print("    %s:%d  %s" % (rel, idx, text))

    print("\n[5] 下一步")
    print("    按上面的事实写 %s（层名 -> 包路径前缀；allow 只写允许的方向）。" % ".arch.json")
    print("    写完必须自检：python3 %s --root %s --verify" % (os.path.basename(__file__), root))
    return 0


def check_tightened_from(root, config_path, baseline_path):
    """--evidence 写出的契约只能收紧 --init 的推断结果，不能放宽。

    放宽 = 新增 allow 边、删除 forbid 规则、把包从 strict 覆盖范围挪出去。
    这三条都是"模型自己出题自己答题"最容易放水的方向：把不允许的依赖写进
    allow 就绿了。收紧（删 allow 边、加 forbid、扩大 strict）一律允许。
    """
    cfg = load_config(root, config_path)
    base = load_config(root, baseline_path)
    errs = []
    allow_new = cfg.get("allow", {})
    allow_old = base.get("allow", {})
    for src, deps in allow_new.items():
        old = set(allow_old.get(src, []))
        added = [d for d in deps if d not in old]
        if added:
            errs.append("allow.%s 新增了基线里没有的依赖边: %s（--evidence 只能收紧，不能放宽）"
                        % (src, ", ".join(added)))
    # forbid 是 dict 列表，不能直接放进 set；用稳定序列化后的字符串比较
    def forbid_keys(cfg):
        return set(json.dumps(r, sort_keys=True, ensure_ascii=False)
                   for r in cfg.get("forbid", []))
    removed = forbid_keys(base) - forbid_keys(cfg)
    if removed:
        errs.append("删除了基线里的 forbid 规则: %s（只能加不能删）"
                    % ", ".join(sorted(removed)))
    strict_new = set(cfg.get("strict", {}).get("require_layer_under", []))
    strict_old = set(base.get("strict", {}).get("require_layer_under", []))
    shrunk = strict_old - strict_new
    if shrunk:
        errs.append("strict.require_layer_under 缩小了基线覆盖范围: %s（只能扩不能缩）"
                    % ", ".join(sorted(shrunk)))

    def layer_owners(config):
        owners = {}
        for name, prefixes in config.get("layers", {}).items():
            for prefix in prefixes:
                owners[prefix] = name
        return owners

    old_layers = layer_owners(base)
    new_layers = layer_owners(cfg)
    moved = [prefix for prefix, name in old_layers.items() if new_layers.get(prefix) != name]
    if moved:
        errs.append("layers 改变了基线前缀的层归属: %s（--evidence 不能通过重映射层来放宽）"
                    % ", ".join(sorted(moved)))

    old_ignore = set(base.get("ignore", []))
    new_ignore = set(cfg.get("ignore", []))
    added_ignore = new_ignore - old_ignore
    if added_ignore:
        errs.append("ignore 新增了基线没有的豁免: %s（只能收紧，不能扩大豁免）"
                    % ", ".join(sorted(added_ignore)))
    return errs


def do_verify(root, config_path, tightened_from=None):
    """契约自检：写在契约里但永不触发的规则、漏归层的包、多命中，都要在这里暴露。"""
    mod = module_path(root)
    cfg = load_config(root, config_path)
    layers = cfg["layers"]
    ignores = cfg.get("ignore", [])
    pkgs = go_list(root)
    all_pkgs = [p for p, _d, _i in pkgs]
    all_imports = {imp for _p, _d, imps in pkgs for imp in imps}

    def ignored(pkg):
        return any(in_prefix(pkg, p) for p in ignores)

    live = [p for p in all_pkgs if not ignored(p)]
    errors, warns = [], []

    covered = {}
    for pkg in live:
        name = layer_of(pkg, layers)
        if name:
            covered.setdefault(name, []).append(pkg)

    for name in sorted(layers):
        for prefix in layers[name]:
            n = sum(1 for pkg in live if layer_prefix_match(pkg, prefix))
            if n == 0:
                errors.append("layers.%s 的前缀 %s 匹配不到任何包 —— 该规则永不触发（多半路径写错）"
                              % (name, prefix))

    multi = {}
    for pkg in live:
        hits = [n for n, pres in layers.items() if any(layer_prefix_match(pkg, x) for x in pres)]
        if len(hits) > 1:
            multi[pkg] = sorted(hits)
    for pkg, hits in sorted(multi.items())[:10]:
        errors.append("包 %s 同时命中多个层: %s（判定取最长前缀，但语义已含糊，应收窄）"
                      % (pkg, ", ".join(hits)))
    if len(multi) > 10:
        errors.append("… 另有 %d 个包多命中未列出" % (len(multi) - 10))

    names = go_list_names(root)
    uncovered = [p for p in live if not layer_of(p, layers)]
    uncovered_non_main = [p for p in uncovered if names.get(p) != "main"]
    if uncovered_non_main:
        errors.append("%d/%d 个非 main 包不属于任何层（新包会绕过分层判定）"
                      % (len(uncovered_non_main), len(live)))
        for pkg in uncovered_non_main[:8]:
            errors.append("  未归层：%s" % pkg)
        if len(uncovered_non_main) > 8:
            errors.append("  … 另有 %d 个" % (len(uncovered_non_main) - 8))
    uncovered_main = [p for p in uncovered if names.get(p) == "main"]
    if uncovered_main:
        warns.append("%d 个 main 包不属于任何层（装配根不参与可导入的层间判定）" % len(uncovered_main))

    for rule in cfg.get("forbid", []):
        frm = rule["from"]
        srcs = [p for p in live if (p == frm or in_prefix(p, frm) or layer_of(p, layers) == frm)]
        if not srcs:
            warns.append("forbid 的 from=%s 匹配不到任何包（规则永不触发）" % frm)
        for pat in rule["to"]:
            if not any(glob_match(imp, pat) for imp in all_imports):
                warns.append("forbid 的 to=%s 在现有 import 里不存在（可能写错，或被清理后失效）" % pat)

    under = (cfg.get("strict") or {}).get("require_layer_under") or []
    for prefix in under:
        if not any(in_prefix(p, prefix) for p in live):
            errors.append("strict.require_layer_under 的 %s 下没有任何包（路径写错）" % prefix)

    if tightened_from:
        tighten_errs = check_tightened_from(root, config_path, tightened_from)
        for msg in tighten_errs:
            errors.append(msg)

    total = len(live) or 1
    print("check-arch --verify：%s（模块 %s）" % (config_path, mod or "?"))
    if tightened_from:
        print("  相对基线 %s：只接受收紧（删 allow 边 / 加 forbid / 扩 strict）" % tightened_from)
    print("  层覆盖：%d/%d 层有包；%d/%d 个包已归层（%d%%）"
          % (len(covered), len(layers), len(live) - len(uncovered), len(live),
             round(100.0 * (len(live) - len(uncovered)) / total)))
    for name in sorted(layers):
        print("    %-14s %3d 个包  ← %s" % (name, len(covered.get(name, [])), ", ".join(layers[name])))
    for msg in errors:
        print("  [FAIL] %s" % msg)
    for msg in warns:
        print("  [WARN] %s" % msg)
    if errors:
        print("  结论：契约有 %d 处必须修正 —— arch_verify 会让门禁失败，避免后续分层判定失效。" % len(errors))
        return 1
    print("  结论：契约可用%s" % ("（仍有见上 WARN，可接受但不建议长期保留）" if warns else ""))
    return 0


def do_blind_spots(root, config_path, governed_spec, exclude_spec, changed_only, base):
    """契约覆盖度：改动的包里，哪些不在契约的 source 集合内。

    契约存在 ≠ 契约管得住这次改动，这是 --verify 管不到的第二种假判据：
    规则全对、门禁全绿，但本次改动的包一条规则都不涉及它。只做集合运算，
    受约束范围必须由调用方显式给出（--governed），脚本不反推分层。
    """
    mod = module_path(root)
    if not mod:
        die("读不到模块路径（go.mod 的 module 行）")

    if governed_spec == "@config":
        cfg_path = os.path.join(root, config_path)
        if not os.path.isfile(cfg_path):
            die("%s 不存在，无法从 layers 取受约束范围；改用 --governed <包前缀,...>" % config_path)
        cfg = load_config(root, config_path)
        governed = []
        for _name, pres in cfg["layers"].items():
            governed.extend(pres)
    else:
        governed = parse_prefixes(governed_spec, mod)
    if not governed:
        die("--governed 为空：受约束范围必须显式给出，否则全部包都会被算成盲区")

    excludes = parse_prefixes(exclude_spec, mod) if exclude_spec else []
    names = go_list_names(root)
    pkgs = go_list(root)
    pkg_dirs = {p: d for p, d, _i in pkgs}

    def excluded(pkg):
        return any(in_prefix(pkg, x) for x in excludes)

    def governed_by(pkg):
        for prefix in governed:
            if layer_prefix_match(pkg, prefix):
                return prefix
        return None

    def is_main(pkg):
        name = names.get(pkg)
        if name is not None:
            return name == "main"
        # go list -f {{.Name}} 失败时退化：装配根习惯落在 cmd/*/ 下
        return "/cmd/" in "/" + pkg or pkg.endswith("/main")

    mains = [p for p in pkg_dirs if is_main(p) and not excluded(p)]
    candidates = [p for p in pkg_dirs if not is_main(p) and not excluded(p)]
    covered = [p for p in candidates if governed_by(p)]
    blind = [p for p in candidates if not governed_by(p)]

    restrict = None
    mode = "all"
    if changed_only:
        base_rev = base or autodetect_base(root)
        if not base_rev:
            print("  [warn] 未探测到基线（无 upstream、无 origin/main），退化为全量")
        else:
            dirs = changed_dirs(root, base_rev)
            if dirs is None:
                print("  [warn] 无法计算 %s 之后的变更，退化为全量" % base_rev)
            else:
                restrict = dirs
                mode = "changed-only(%s)" % base_rev

    if restrict is not None:
        touched = [p for p in candidates if os.path.realpath(pkg_dirs[p]) in restrict]
        blind = [p for p in touched if not governed_by(p)]
        covered_touched = len(touched) - len(blind)
    else:
        touched = candidates
        covered_touched = len(covered)

    print("check-arch --blind-spots：模块 %s，%d 个包（%d 个 main 包已排除，mode=%s）"
          % (mod, len(candidates), len(mains), mode))
    print("  受契约约束 %d 个（%d 条前缀）；无 source 规则 %d 个"
          % (len(covered), len(governed), len(blind)))

    if restrict is not None:
        print("  本次改动 %d 个包，其中 %d 个受约束 / %d 个盲区"
              % (len(touched), covered_touched, len(blind)))

    if not blind:
        print("  [ OK ] 改动包全部在契约覆盖内 —— 分层门禁对这些包是有效判据")
        return 0

    groups = {}
    for pkg in blind:
        groups.setdefault(top_group(pkg, mod), []).append(pkg)
    print("  无 source 规则的包，按顶层分组：")
    for name in sorted(groups, key=lambda k: (-len(groups[k]), k))[:12]:
        members = sorted(groups[name])
        sample = ", ".join(m[len(mod) + 1:] if m.startswith(mod + "/") else m for m in members[:3])
        print("    %-18s %3d 个包   例：%s" % (name, len(members), sample))
    if len(groups) > 12:
        print("    … 另有 %d 个分组未列出" % (len(groups) - 12))

    scope = "本次改动的 %d 个包" % len(blind) if restrict is not None else "这 %d 个包" % len(blind)
    print("  [FAIL] %s 不在契约的 source 集合里 —— 这些包上的 arch 门禁是真空的绿。" % scope)
    print("         处置二选一：① 在契约里补规则（改裁决，需人确认）；② 若该层内"
          "「有意不设墙」已有文档裁决，登记为 decided 并在报告里写明出处。")
    print("         不得把这条静默跳过：green 不代表判据成立，只代表判据没看它。")
    return 1


def suggest_prefix(raw, pkgs, mod):
    """给写错的包前缀找一个候选：把 raw 当作某个路径段，返回截到该段的完整前缀。

    存在意义是 `--within host` 这类写法：包其实在 internal/host 下，
    少写一层就匹配不到任何包。报错必须直接给出可复制的正确写法，
    否则用户只会看到"范围内没有任何包"然后去猜。
    """
    raw = raw.strip().strip("/")
    if not raw:
        return None
    for p in sorted(pkgs, key=len):
        segs = (p[len(mod) + 1:] if mod and p.startswith(mod + "/") else p).split("/")
        if raw in segs:
            return "/".join(segs[:segs.index(raw) + 1])
    return None


def do_intra(root, within_spec, exclude_spec):
    """层内方向事实：哪个包与哪一组"既在上又在下"。

    为什么**不查环**：Go 编译器本身禁止 import cycle，`go list` 遇到环直接报错，
    所以"真环"在 Go 里不可能存在。七层模型管不到 L6 内部，不是因为那里有环，
    而是因为那里**没有环、方向却互不一致**。

    为什么不用"既出又入"做判据：正常的分层链 top→mid→leaf 里，mid 也是既出又入，
    但它是干净的中间层，报它就是假阳性。真正的信号是**同一个包与同一组包双向相连**：
    controlplane → host/{audience,membership,receipts,routing}，同时又
    host/{authz,channelops,dispatch,sessionops} → controlplane —— 对 host 这一组，
    它既在上又在下，不存在自洽的层序。分组键取模块相对路径首段，
    所以 top/mid/leaf 这种平铺模块不会互相误判。

    脚本只给事实，谁该在上是团队约定，不裁决；已有文档裁决的（如 host/* 之间
    允许互相 import）登记出处即可，不必改代码。
    """
    mod = module_path(root)
    pkgs = go_list(root)
    pkg_dirs = {p: d for p, d, _i in pkgs}

    scope = set(pkg_dirs)
    if within_spec:
        prefixes = parse_prefixes(within_spec, mod)
        scope = {p for p in pkg_dirs if any(layer_prefix_match(p, x) for x in prefixes)}
    if exclude_spec:
        for x in parse_prefixes(exclude_spec, mod):
            scope = {p for p in scope if not in_prefix(p, x)}
    if not scope:
        hints = []
        for raw in (within_spec or "").split(","):
            cand = suggest_prefix(raw, pkg_dirs, mod)
            if cand and cand != raw.strip().strip("/"):
                hints.append("%s → 写成 %s" % (raw.strip(), cand))
        msg = "--within 范围内没有任何包，检查写法（模块相对路径，逗号分隔）"
        if hints:
            msg += "\n  包里存在同名段，但前缀少了一层：" + "；".join(hints)
        die(msg)

    out_by, in_by = {}, {}
    for pkg, _d, imports in pkgs:
        if pkg not in scope:
            continue
        for imp in imports:
            if imp not in scope or imp == pkg:
                continue
            out_by.setdefault(pkg, set()).add(imp)
            in_by.setdefault(imp, set()).add(pkg)

    def short(p):
        return p[len(mod) + 1:] if mod and p.startswith(mod + "/") else p

    def group(p):
        return top_group(p, mod)

    label = "全模块" if not within_spec else within_spec
    total_edges = sum(len(v) for v in out_by.values())
    print("check-arch --intra：范围 %s，%d 个包，内部边 %d 条" % (label, len(scope), total_edges))
    if not total_edges:
        print("  [ OK ] 范围内没有包间依赖，不存在层内方向问题")
        return 0

    conflicts = []
    for pkg in sorted(scope):
        outs, ins = out_by.get(pkg, set()), in_by.get(pkg, set())
        if not outs or not ins:
            continue
        shared = {group(x) for x in outs} & {group(x) for x in ins}
        if not shared:
            continue
        for g in sorted(shared):
            to_g = sorted(short(x) for x in outs if group(x) == g)
            from_g = sorted(short(x) for x in ins if group(x) == g)
            conflicts.append((pkg, g, to_g, from_g))

    if not conflicts:
        print("  方向一致：没有任何包与同一组包双向相连 —— 该范围可视为一个自洽的层，无需细分")
        return 0

    print("  方向不一致 %d 处（同一个包对同一组包既在上又在下，层内不存在自洽层序）：" % len(conflicts))
    for pkg, g, to_g, from_g in conflicts[:10]:
        print("    %s  ⇄  %s 组" % (short(pkg), g))
        print("        → %s" % ", ".join(to_g))
        print("        ← %s" % ", ".join(from_g))
    if len(conflicts) > 10:
        print("    … 另有 %d 处未列出" % (len(conflicts) - 10))
    print("  处置：给该包定一个方向（另一个方向改成端口注入），或把该组拆成两个子层。")
    print("        若「这一组内部不设墙」已有文档裁决，登记出处即可，不必改代码——")
    print("        但登记要能在报告里查到，否则下一轮还会重新发现同一个问题。")
    return 0


def do_init(root, config_path, write, force):
    mod = module_path(root)
    if not mod:
        die("go.mod 里没有 module 行，无法推断层前缀")
    ignores = find_generated_prefixes(root, mod)
    pkgs = go_list(root)

    def is_ignored(pkg):
        return any(in_prefix(pkg, p) for p in ignores)

    layer_prefixes, layer_count, pkg_layer = {}, {}, {}
    for pkg, _dir, _imports in pkgs:
        if is_ignored(pkg):
            continue
        name, prefix = infer_layer(pkg, mod)
        if not name:
            continue
        layer_prefixes.setdefault(name, set()).add(prefix)
        layer_count[name] = layer_count.get(name, 0) + 1
        pkg_layer[pkg] = name

    if not layer_prefixes:
        die("没能从目录结构推断出任何层，请手工编写 .arch.json")

    ranks = {n: LAYER_RANKS.get(n.lower()) for n in layer_prefixes}
    known_ranks = [r for r in ranks.values() if r is not None]

    edges = {}
    for pkg, _dir, imports in pkgs:
        src = pkg_layer.get(pkg)
        if not src:
            continue
        for imp in imports:
            tgt = pkg_layer.get(imp)
            if not tgt or tgt == src:
                continue
            edges.setdefault((src, tgt), []).append((pkg, imp, _dir))

    allow, pending = {}, []
    for name, rank in ranks.items():
        if rank is None:
            # 未识别层的名字无法定序：先放开（可依赖任意层），并在复核清单里点名
            allow[name] = sorted(n for n in layer_prefixes if n != name)
            continue
        allow[name] = sorted(n for n, r in ranks.items()
                             if n != name and r is not None and r < rank)
    for (src, tgt), hits in sorted(edges.items()):
        if tgt not in allow.get(src, []):
            pending.append((src, tgt, hits))

    # 最内层：对"代码里真的在 import 的实现依赖"提 forbid
    innermost = {n for n, r in ranks.items() if r is not None and r == min(known_ranks)} if known_ranks else set()
    forbid = []
    for layer in sorted(innermost):
        hits = set()
        for pkg, _dir, imports in pkgs:
            if pkg_layer.get(pkg) != layer:
                continue
            for imp in imports:
                for bad in INNER_FORBIDDEN:
                    if imp == bad.rstrip("/") or imp.startswith(bad):
                        hits.add(bad)
        for bad in sorted(hits):
            forbid.append({"from": layer, "to": [bad + "*" if bad.endswith("/") else bad]})

    containers_used = set()
    mod_parts = mod.split("/")
    for prefixes in layer_prefixes.values():
        for p in prefixes:
            parts = p.split("/")
            if parts[:len(mod_parts)] != mod_parts:
                continue
            rest = parts[len(mod_parts):]
            if rest and rest[0] in CONTAINERS:
                containers_used.add(rest[0])
    require_under = [mod + "/" + c for c in sorted(containers_used) if os.path.isdir(os.path.join(root, c))]

    cfg = {"_note": "由 check-arch.py --init 生成；allow 是按目录惯例的初稿，需人工复核后再提交"}
    cfg["layers"] = {n: sorted(v) for n, v in sorted(layer_prefixes.items())}
    cfg["allow"] = {n: allow[n] for n in sorted(allow)}
    cfg["forbid"] = forbid
    if ignores:
        cfg["ignore"] = ignores
    if require_under:
        cfg["strict"] = {"require_layer_under": require_under}

    print("check-arch --init：模块 %s，推断出 %d 层、%d 个包" % (mod, len(layer_prefixes), len(pkg_layer)))
    print("  层（按目录惯例由内到外）：")
    for name in sorted(layer_prefixes, key=lambda n: (ranks[n] is None, ranks[n] if ranks[n] is not None else 0, n)):
        r = ranks[name]
        print("    %-12s %2d 个包  %-8s %s"
              % (name, layer_count[name], "内层" if r == 0 else ("未定序" if r is None else "rank=%d" % r),
                 ", ".join(sorted(layer_prefixes[name]))))
    print("  allow 矩阵（外层可依赖内层；同层恒允许）：")
    for name in sorted(allow):
        print("    %-12s -> %s" % (name, ", ".join(allow[name]) or "（无）"))

    if pending:
        print("  ⚠ 现有代码里有 %d 组反向依赖，**未**写入 allow（需人工定夺）：" % len(pending))
        for src, tgt, hits in pending:
            site = find_import_site(hits[0][2], hits[0][1])
            where = "%s:%d" % (site[0], site[1]) if site else hits[0][2]
            print("    %s -> %s  (%d 处)  例：%s" % (src, tgt, len(hits), where))
        print("    处置：确认是历史欠账就清理；确认是合法方向，就把该边加进 allow 并写明理由。")
    unranked = sorted(n for n, r in ranks.items() if r is None)
    if unranked:
        print("  ⚠ 无法按惯例定序的层：%s（已置为可依赖任意层，请人工收紧）" % ", ".join(unranked))
    if forbid:
        print("  已为最内层 %s 提出 forbid：%s"
              % (", ".join(sorted(innermost)), "; ".join("%s→%s" % (r["from"], ",".join(r["to"])) for r in forbid)))
    if ignores:
        print("  已忽略生成目录：%s" % ", ".join(ignores))

    body = json.dumps(cfg, indent=2, ensure_ascii=False, sort_keys=False) + "\n"
    target = config_path if os.path.isabs(config_path) else os.path.join(root, config_path)
    if write:
        if os.path.exists(target) and not force:
            die("%s 已存在；确认要覆盖请加 --force" % target)
        with open(target, "w", encoding="utf-8") as fh:
            fh.write(body)
        print("  已写入 %s —— 请复核 allow 矩阵与上面列出的反向依赖，确认后再提交。" % target)
    else:
        print("  （未写入文件。确认无误后加 --write 落盘，或用 --config 指定别的位置）")
        print(body)
    return 0


def main():
    ap = argparse.ArgumentParser(add_help=True)
    ap.add_argument("--root", default=os.getcwd())
    ap.add_argument("--config", default=".arch.json")
    ap.add_argument("--base", default=None)
    ap.add_argument("--changed-only", action="store_true")
    ap.add_argument("--all", action="store_true")
    ap.add_argument("--init", action="store_true", help="从目录结构推断分层，生成 .arch.json 初稿")
    ap.add_argument("--write", action="store_true", help="配合 --init：把初稿写入 --config 指定的文件")
    ap.add_argument("--force", action="store_true", help="配合 --init --write：允许覆盖已存在的配置文件")
    ap.add_argument("--evidence", action="store_true",
                    help="目录不按层切时用：打印包图、重复目录名与文档里的分层陈述，供模型/人写契约")
    ap.add_argument("--depth", type=int, default=2, help="配合 --evidence：按逻辑路径前 N 段聚合（默认 2）")
    ap.add_argument("--verify", action="store_true",
                    help="契约自检：前缀是否匹配到包、包是否都归层、多命中、forbid 是否永不触发")
    ap.add_argument("--tightened-from", default=None, metavar="FILE",
                    help="配合 --verify：--evidence 写出的契约只允许相对该基线收紧。"
                         "新增 allow 边 / 删除 forbid / 缩小 strict 都判 FAIL，"
                         "堵住模型自己出题自己答题时把不允许的依赖写进 allow 放水")
    ap.add_argument("--blind-spots", action="store_true",
                    help="契约覆盖度：改动包中哪些不在契约的 source 集合里（第二种假判据）")
    ap.add_argument("--governed", default="@config",
                    help="配合 --blind-spots：受约束的包前缀，逗号分隔；@config 表示从 layers 取")
    ap.add_argument("--exclude", default=None,
                    help="配合 --blind-spots/--intra：排除的包前缀，逗号分隔（生成目录、测试夹具）")
    ap.add_argument("--intra", action="store_true",
                    help="层内方向事实：枢纽包（层内既有出边又有入边；不裁决谁该在上）")
    ap.add_argument("--within", default=None,
                    help="配合 --intra：只看这个包前缀范围内（默认全模块）")
    args = ap.parse_args()

    root = os.path.abspath(args.root)
    if not os.path.isdir(root):
        die("目录不存在: %s" % root)
    if not os.path.isfile(os.path.join(root, "go.mod")):
        die("不是 Go 模块（缺 go.mod）: %s" % root)
    if args.init:
        return do_init(root, args.config, args.write, args.force)
    if args.evidence:
        if args.depth < 1 or args.depth > 3:
            die("--depth 只能是 1、2、3")
        return do_evidence(root, args.depth)
    # 静默失效比不设防更坏：带了收紧基线却没走 --verify，等于这道闸门从未执行。
    if args.tightened_from and not args.verify:
        die("--tightened-from 只能配合 --verify 使用；单独给出不会执行任何收紧校验"
            "（漏写 --verify 时它会被静默忽略，正是要避免的情形）")
    if args.verify:
        return do_verify(root, args.config, args.tightened_from)
    if args.blind_spots:
        return do_blind_spots(root, args.config, args.governed, args.exclude,
                              args.changed_only and not args.all, args.base)
    if args.intra:
        return do_intra(root, args.within, args.exclude)

    cfg = load_config(root, args.config)
    layers = cfg["layers"]
    allow = cfg.get("allow", {})
    forbid = cfg.get("forbid", [])
    ignore = cfg.get("ignore", [])
    strict = cfg.get("strict", {}) or {}
    require_layer_under = strict.get("require_layer_under", [])
    if not isinstance(require_layer_under, list):
        die("strict.require_layer_under 必须是数组")

    pkgs = go_list(root)
    package_names = go_list_names(root)

    restrict = None
    if args.changed_only and not args.all:
        base = args.base or autodetect_base(root)
        if base:
            restrict = changed_dirs(root, base)
            if restrict is None:
                print("[warn] 无法计算 %s 之后的变更，退化为全量检查" % base)
    if args.all:
        restrict = None

    def ignored(path):
        return any(in_prefix(path, p) for p in ignore)

    violations = []
    scanned = 0
    for pkg, pkg_dir, imports in pkgs:
        if ignored(pkg):
            continue
        if restrict is not None and os.path.realpath(pkg_dir) not in restrict:
            continue
        scanned += 1
        src_layer = layer_of(pkg, layers)
        allowed_layers = set(allow.get(src_layer, [])) if src_layer else set()

        # 0) 非 main 包必须先在契约里定层；否则本次改动的架构判据为空。
        if src_layer is None and package_names.get(pkg) != "main":
            violations.append({
                "pkg": pkg, "dir": pkg_dir, "imp": "",
                "rule": "未分层：%s 不归属任何已声明的层，需先在 .arch.json 里给它定层与允许的依赖方向" % pkg,
            })
            continue

        for imp in imports:
            if imp.startswith("vendor/") or ignored(imp):
                continue
            tgt_layer = layer_of(imp, layers)

            # 1) 层 -> 层 越界
            if src_layer and tgt_layer and tgt_layer != src_layer and tgt_layer not in allowed_layers:
                violations.append({
                    "pkg": pkg, "dir": pkg_dir, "imp": imp,
                    "rule": "层依赖越界：%s 不允许依赖 %s（allow[%s]=%s）"
                            % (src_layer, tgt_layer, src_layer, sorted(allowed_layers) or "空"),
                })
                continue
            # 2) 从某层/某前缀出发的显式禁止
            for rule in forbid:
                frm = rule["from"]
                hit_from = (frm == src_layer) if frm in layers else in_prefix(pkg, frm)
                if not hit_from:
                    continue
                if any(glob_match(imp, pat) for pat in rule["to"]):
                    violations.append({
                        "pkg": pkg, "dir": pkg_dir, "imp": imp,
                        "rule": "显式禁止：%s 不得 import %s" % (frm, " 或 ".join(rule["to"])),
                    })
                    break

    mode = "changed-only" if restrict is not None else "all"
    print("check-arch: %d 个层, 扫描 %d/%d 个包 (mode=%s)"
          % (len(layers), scanned, len(pkgs), mode))

    if not violations:
        print("  [ OK ] 无分层依赖违规")
        return 0

    for v in violations:
        print("  [FAIL] %s" % v["rule"])
        if v["imp"]:
            site = find_import_site(v["dir"], v["imp"])
            where = "%s:%d" % (site[0], site[1]) if site else v["pkg"]
            print("         %s -> %s" % (where, v["imp"]))
    print("  违规 %d 条。修方向：把依赖倒过来（下层定义接口、上层实现），"
          "或把跨界代码挪到允许该方向的层；不要放宽 allow 来消除违规。"
          % len(violations))
    return 1


if __name__ == "__main__":
    sys.exit(main())
