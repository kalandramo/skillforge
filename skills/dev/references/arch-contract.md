# 架构契约细则（阶段 0a 按需加载）

本文件是 `dev` 技能阶段 0a 的详细操作手册，只在**需要认领或生成全局架构契约时**读取，读完即卸载，不留在后续轮次上下文。

硬约束在 `SKILL.md` 的 0a 正文里（分层规则是判据输入、三处来源、必须已有原生判定或生成 `.arch.json`），那里每次都可见，本文件不重复。本文件只管：**怎么判形态、怎么生成与 verify、盲区怎么处置、层内方向怎么看、复述格式**。

读取时机：阶段 0a 判定需要认领/生成契约后、动手之前完整读一遍。遇到具体失败处理见 `SKILL.md`「失败处理」表。

---

| 位置 | 读什么 | 用途 |
|---|---|---|
| `AGENTS.md`（项目根） | 规则化条目：架构约定、禁止的依赖、易错配置 | 转成验收标准；收尾也写回这里（见"经验沉淀"） |
| `.arch.json`（或 `--arch-config` 指向的文件） | 层表 + allow 矩阵 + forbid + strict | 直接决定 `arch` 门禁能否过；缺失时先判形态：目录即层用 `--init`，目录是业务切片或只写在文档里用 `--evidence`（见下） |
| `tasks/*-设计.md` 第三部分（历史英文名文档同样读） | 既有模块的层表、接口口径 | 新需求**沿用**它，不要拿"当前代码现状"重新描述架构；但沿用内容不等于沿用命名，新文档仍按中文格式命名 |

规则：

- **先查项目有没有原生架构判定，有就沿用它，别再落 `.arch.json`。** 顺序不能反：`internal/archgate`（Go 测试形式的 import 方向门禁）、`.golangci.yml` 里的 `depguard`、`scripts/check-arch*.sh`、自研 analyzer——任一存在即为该项目的权威契约。此时把它的**路径 + 判定口径**写进 criteria 的 `verify`（直接跑那个测试/脚本），`arch_contract.origin = native`，**不再生成 `.arch.json`**：两套分层规则并存必然漂移，失败日志还会互相矛盾（`go-gate` 文档里的反模式同款）。
- **没有原生判定 = 无契约 = 当场生成，不是问用户"要不要落一份"。** 一旦把这件事变成选择题，答案常常是"先不用"，此后 criteria、门禁、审阅、对账四处的分层判定全部失效——"跑了多次 dev 仍然没有 `.arch.json`"就是这么来的。正确顺序是：直接按形态生成，再请用户复核 `allow` 矩阵（复核意见走"待解问题"，不阻塞开工）。先判形态：

  | 形态（先 `ls internal`） | 生成方式 |
  |---|---|
  | 已有原生判定：`internal/archgate` / `depguard` / `scripts/check-arch*` | **不生成**，沿用它；criteria 的 `verify` 指向它 |
  | 目录即层：出来的是 `domain / app / infra` | `check-arch.py --init --write` |
  | 业务切片：出来的是 `order / user / billing`，每个下面又有 `domain / app / infra` | `--evidence` → 据此写 → `--verify` |
  | 平铺包 / 按功能分包 / 无 `internal/` | `--evidence --depth 1` → 据此写 → `--verify` |

  生成后必须 `--verify` 通过才算落成；`--init` 给出的"反向依赖"清单逐条看，保留还是清理的结论写进设计文档"待解问题"。
- **不生成 `.arch.json` 的合法情形只有三种**：① 项目已有原生架构判定（沿用它，报告写"分层由 `<路径>` 判定"）；② 用户明确说"本次不要动架构契约"；③ 项目没有 `go.mod`——`check-arch.py` 依赖 `go list`，非 Go 项目没有机械判定手段，此时把层表写进 `AGENTS.md` 交给阶段 5 审阅判定，并在报告标注"分层由审阅判定，非门禁判定"。②③ 必须在 `REPORT.md` 写"未判定分层（原因）"，`criteria` 里的架构条目保持 `done=false` 并注明原因——**不得**在报告里写"架构没问题"。除此之外，"忘了生成"不属于可接受理由。
- **切片类项目要读文档，别硬套目录惯例。** 上表第二、三行的项目，层不在深度 1，目录名只能给出候选。用 `check-arch.py --evidence` 取事实清单——分组与包数、真实 import 方向、在多父路径下重复出现的目录名、`README` / `AGENTS.md` / `docs` 里提到分层的行（带 `文件:行号`）——再据此写 `.arch.json`，切片用通配前缀 `internal/*/domain` 那种写法，新切片自动纳管。
- **模型可以写契约，但未经自检的契约不许生效。** 写完必须跑 `check-arch.py --verify`：前缀匹配不到任何包 = 规则永不触发；一个包同时命中多个层 = 语义含糊；有非 main 包不属于任何层 = 新包会绕过判定；现在也按 FAIL 处理。前两条是 FAIL，必须改到过。假契约比没有契约更坏：没有契约时人知道自己在裸奔，假契约让人以为有保护。`--init` 生成的初稿同样要过 `--verify`。

- **`--evidence` 写出的契约只能收紧，不能放宽。** `--init` 的初稿先过 `--verify` 并**交用户确认一次**后落盘为基线（例如 `.arch.base.json`）。之后若用 `--evidence` 针对切片类项目重写契约，verify 必须带 `--tightened-from <基线>`：

  ```bash
  python3 scripts/check-arch.py --verify --tightened-from .arch.base.json
  ```

  相对基线新增 `allow` 边、删除 `forbid` 规则、缩小 `strict.require_layer_under` 覆盖范围、改变已有层前缀归属或新增 `ignore` 豁免，任一出现即 FAIL。这堵住"模型自己写契约自己 verify、把不允许的依赖写进 allow 就变绿"的循环。收紧方向（删 allow 边、加 forbid、扩大 strict）一律允许。基线需用户确认后只读，不再自动改写；确需放宽时走方向性变更，由用户明确同意后更新基线。
- **契约存在 ≠ 管得住这次改动（第二种假判据）。** `--verify` 管的是"规则写了但永不触发"（前缀拼错）；它管不到另一种：**本次要改的包根本不在任何规则的 source 集合里**。此时门禁是绿的，但绿的不是它——再加十条规则也不影响那些包。认领契约后必须立刻算覆盖度：

  ```bash
  # 原生契约：先把 source key 映射为真实模块相对包前缀，再传给 --governed。
  # 例如 forbiddenImports 的 key=session，实际包前缀是 internal/session。
  python3 <skills_root>/go-gate/scripts/check-arch.py --root . \
    --blind-spots --governed internal/session,internal/kernel,internal/agent,internal/runner,internal/channel
  # .arch.json 契约：从 layers 直接取
  python3 <skills_root>/go-gate/scripts/check-arch.py --root . --blind-spots --governed @config
  ```

  输出按顶层分组聚合、带退出码（有盲区 = 1），main 包自动排除（装配根不可被 import，没有"它能否依赖谁"的问题）。
- **盲区必须处置，不许只记录。** 只有"本次会改到"的组才算相关（写进 `blind_spots[].touched`）；无关的组只记总数，否则每轮都刷同一屏于是被忽略。相关盲区每条二选一：① 在契约里补规则——这是改架构裁决，**必须用户确认**；② 登记 `verdict=decided` + 文档出处（例："§5.8：host/* 之间允许互相 import"），或写进"待解问题"且用户明确说本轮不动。`disposal` 为空的盲区**不许进入阶段 1**。`disposal` 还必须是**已经做出的具体处置**——写明裁决出处，或写明补了哪条规则（含用户确认），或写明"用户明确本轮不动，已登记待解问题"；"本轮补规则 / 登记待解问题"这类二选一占位符能骗过非空检查，但等于没裁决，不许通过闸门。
- **层内方向单独看，因为它不受"只向下"约束。** 本次涉及的组（无论是否已被 layers 覆盖）若本身是整层（如 L6 同时装着 `telemetry` / `controlplane` / `host/*` / 装配根），跑一次：

  ```bash
  python3 <skills_root>/go-gate/scripts/check-arch.py --root . \
    --intra --within telemetry,controlplane,host
  ```

  前缀按**包里真实的模块相对路径**写：层在顶层就写 `host`，层在 `internal/` 下就写 `internal/host`。写错不会静默——直接报"范围内没有任何包"并给出可复制的正确前缀。它只报事实：**哪个包与哪一组既在上又在下**（`→ host/audience` 同时 `← host/authz`）。两点刻意不做：不查环（Go 编译器本来就禁止 import cycle，查环是死判据）；不把"既出又入"当问题（正常分层链的中间层就是既出又入，拿它当信号会满屏假阳性）。输出存 `.dev/intra-before.txt` 作基线，阶段 5/7 比对新增项。
- **Go 项目的 `criteria` 必须有一条专管分层**（见 `SKILL.md` 阶段 0 的 `run.json` 示例中的 `C3`），`verify` 指向 `arch` 门禁。这样门禁红了是"某条验收标准没过"，而不是一句可以商量的"建议改进"。契约未能落下时，该条写成 `done=false` 并注明"未判定分层"，不得删除该条来回避。
- **契约优先于代码现状。** 契约说 domain 不依赖 infra、代码早就依赖了 → 把冲突写进"待解问题"，不在实现阶段顺手清历史欠账（那是独立 `refactor` 轮次的事）。
- **`--init` 的初稿只翻译目录惯例**：`allow` 只写外层→内层，代码里现存的反向依赖不进 `allow`，而是作为"需人工定夺"清单列出（带文件:行号）。这份清单必须逐条看——确认是欠账就在本需求之外单独立项清理，确认是合法方向才加进 `allow` 并写理由。直接把初稿提交，等于用工具给漂移盖章认证。

向用户复述的格式：

```
需求：<一句话>
验收：C1 <...> → <verify>；C2 ...
门禁：go-gate | ts-gate（race=<是/否>, bench=<pattern 或 关闭>, arch=<原生判定路径 | .arch.json 的层数 | 未判定分层（原因）>）
循环：N=5 轮，指标 <name> 方向 <lower/higher> 基线 <值或"未度量">
停止点：<走满全流程 | 设计后停（产出一份合并文档 tasks/<中文功能名>-设计.md） | 切片后停（产出 .dev/tasks/<id>.md）>
对账文档：<doc_path 或"本次阶段 1 产出"或"无（不回写已有文档）">
全局契约：<`internal/archgate`（原生，N 条 forbid）| `.arch.json` 路径（N 层，K 个通配前缀，verify pass；已存在 / 本次生成）| 未落契约（用户要求不动 / 非 Go）>
契约覆盖：<本次改动 M 个包全部在覆盖内 | 相关盲区 K 组（逐条给 disposal）>
层内方向：<无冲突 | `.dev/intra-before.txt` 记录了 K 处（逐条给处置）>
出口：dev/<slug> 分支，不推送不合并
```
