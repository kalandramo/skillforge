# skillforge

给 AI 编码助手装的一套工作方法。主力场景是 Go 后端。带语言绑定的只有四个：`go-gate`、`modern-go` 管 Go，`ts-gate`、`typescript` 管 TS/JS；其余技能与技术栈无关。

装好之后**你不需要记命令，也不用背技能名**——正常说人话就行，助手会自己挑该用哪个。判定类技能（`go-gate`、`ts-gate`、`loop`）都配有能返回退出码的脚本，所以"做完没做完"由程序判定，不由模型自己声称；`writing`、`explain` 这类产出型技能没有退出码，判据是人。

- 第一次用 → [三分钟上手](#三分钟上手)
- 第一次接入项目 → [项目首次接入](#项目首次接入)
- 不知道该怎么说 → [常用台词速查](#常用台词速查)
- 装不上 / 不生效 → [常见困惑](#常见困惑)
- 23 个可触发技能 + 2 个参考技能分别干什么 → [技能速查](#技能速查)

<!-- 数量口径锚点：check-consistency.sh 读取下面这句的可触发数，与 install.sh 的 EXPECTED_SKILLS（安装数，含参考型）分别校验。改数量时两处一起改。 -->

## 三分钟上手

下面以 WorkBuddy 为例。ZCode、Qoder、Codex、Trae CN 用法完全一样，只是技能目录不同，见[安装](#安装)。Codex 另有三处差异（调用方式、描述预算、结构化提问开关），装完先看[Codex 与其余四家的用法差异](#codex-与其余四家的用法差异)。

### 第 1 步：挂载技能

```bash
git clone https://github.com/kalandramo/skillforge.git ~/code/skillforge
bash ~/code/skillforge/install.sh
```

脚本会自己找到你机器上装了的客户端（WorkBuddy / ZCode / Qoder / Trae CN / Codex），把 25 个技能链接进它们的技能目录——其中 23 个可触发，`principles` 与 `parallel-dispatch` 是参考型、不占触发列表但必须安装（其它技能按名引用它们）。成功的唯一判据是结尾那行 `完成：挂载 25，跳过 0，失败 0`——**不要数 `[link]` 行数**，因为 Windows 上会退成 `[copy]`，已有同名目录会记 `[skip]`，行数本来就不等于技能数。装完跑 `install.sh --check` 应输出「全部已同步」。若有个别技能被标成 `[skip]`，说明那个名字你已经装了别的东西，脚本不肯覆盖——先看[常见困惑](#常见困惑)。

Windows 且只有 PowerShell 的话，第二条命令换成 `& "$env:USERPROFILE\code\skillforge\install.ps1"`，其余不变，细节见[安装](#安装)。

### 第 2 步：新开一个会话

技能列表**只在会话启动时读一次**。装完不重开，助手看不见它们——这是最常见的"装了没反应"。

### 第 3 步：确认助手看得见

在新会话里问一句：

> 你现在有哪些技能？

应该能看到 `dev`、`go-gate`、`loop` 这些名字。Codex 里两种查法：输入 `/skills` 看列表，或跑下面这条看模型实际拿到的那份清单（不消耗模型调用，输出里 `r0` 就是技能根目录）：

```bash
codex debug prompt-input | grep -o '<skills_instructions>.*' | head -c 500
```

看不到就跳去看[常见困惑](#常见困惑)。

### 第 4 步：说第一句人话

随便进一个 Go 仓库，在会话里说：

> 帮我实现一个按 ID 查用户的接口，要有测试

助手会自动加载 `dev`，然后一路做下去：问清验收标准 → 看现有代码 → 切小步 → 写实现 → 跑 `go-gate` 门禁 → 派子代理独立审阅 → 告诉你结论。全程你不用打任何命令。

这就是它的正常形态：**你说需求，它走流程，判定交给脚本。**

实际过程大致是这个节奏（措辞每次都会变，骨架不变）：

> **你**：帮我实现一个按 ID 查用户的接口，要有测试
> **助手**：先确认验收标准——查不到时返回 404 还是空结果？性能有要求吗？
> **你**：404，性能没要求
> **助手**：（列出入手点、要改的文件、怎么验证）按这个顺序做，可以吗？
> **你**：可以
> **助手**：做完了。门禁通过（退出码 0），审阅意见和每条的处置都列在下面。

你在中间只需要做两件事：**回答它一次澄清**、**点头一次开工**。

## 项目首次接入

技能安装完成后，先为项目建立工程契约，再进入日常开发。项目源码仓是实现和事实来源，伴生文档仓只负责站点和派生文档。

### 1. 初始化源码仓

进入项目源码仓，执行 `project-standard init`：

```
/project-standard init
```

它会读取项目的 `README`、`docs/`、`CHANGELOG.md`、构建脚本和 CI，建立或审计 `AGENTS.md`、`spec/`、验收文档和 `.dev/` 忽略规则。

如果项目已经有完整的工程契约，使用 `project-standard audit`，不要重复初始化。

### 2. 开发功能

工程契约建立后，功能开发直接使用 `dev`：

```
/dev
```

`dev` 会读取 `AGENTS.md` 和 `spec/`，把功能规格写入 `spec/spec/`，把开发者验收规格写入 `spec/acceptance/`，并把单次运行状态放在被忽略的 `.dev/`。

### 3. 同步伴生文档仓

如果项目有独立的文档仓，进入文档仓执行：

```
/project-standard sync
```

同步配置必须记录源码仓 commit。文档仓不能自行补写源码仓没有的命令、配置键、版本、下载地址或校验值。没有独立文档仓时跳过这一步。

### 4. 发布前检查

版本发布、下载页或版本说明更新前执行：

```
/project-standard release
```

它会检查版本说明、用户文档、安装包、下载链接和校验值是否来自真实发布物。

## 三种用法，按省事程度排

| 方式 | 你怎么做 | 什么时候用 |
|---|---|---|
| **说人话** | 直接把要做的事说出来，话里带上触发词 | 日常首选，九成场景 |
| **点名** | 输入 `/` 从列表里挑，或直接说「用 dev 做这个」 | 助手挑错了技能；或你很清楚要走哪套流程，想跳过判断 |
| **不经过对话** | 终端里直接跑脚本，如 `bash ~/code/skillforge/skills/go-gate/scripts/gate.sh` | CI、定时任务，或只想看门禁结果不想聊天（见[直接在终端跑脚本](#直接在终端跑脚本)） |

点名时写的是斜杠加技能名：`/dev`、`/go-gate`、`/explain`……23 个都支持。

## 常用台词速查

不知道该怎么开口时，查这张表。左列是你的目的，中列是能触发的话（换成你自己的说法也行，关键是那个词），右列是会被加载的技能。

| 我想… | 这么说 | 用到 |
|---|---|---|
| 从头做完一个需求 | 端到端实现这个需求 / 做个功能 / 一条龙做完 | `dev` |
| 建立或审计项目工程契约 | 建立项目规范 / 补齐 AGENTS.md / 整理 spec / 检查文档同步和发布检查 | `project-standard` |
| 只生成设计文档，不写代码 | 只做设计 / 出个设计文档就停 / 写设计文档 / 生成 spec | `dev`（`stop_after=design`，见[只生成设计文档](#只生成设计文档)） |
| 跑完核对设计与实现是否一致 | 同步设计文档 / 文档和代码对一下 | `dev`（完整收尾强制执行，见[收尾的文档同步](docs/design/internal-specs.md#收尾的文档同步)） |
| 第二次优化后回写第一次的功能文档 | 优化这个性能并同步原设计文档 / 更新之前的文档 | `dev`（需求里指定 `doc_path`，见[收尾的文档同步](docs/design/internal-specs.md#收尾的文档同步)） |
| 跑完顺手沉淀踩坑经验 | 这条坑记到 AGENTS.md / 跑完顺手记一下 | `dev`（完整收尾强制执行，见[收尾的经验沉淀](docs/design/internal-specs.md#收尾的经验沉淀)） |
| 做前端界面 / 改 UI 样式 | 加个弹窗 / 响应式表格 / 改暗色模式 / 这个界面太旧 | `dev`（宿主可用时按需检索 `modern-web-guidance`，见[前端开发的四层分工](#前端开发的四层分工)） |
| 只跑质量检查 | 跑门禁 / 验证这个 Go 改动 / Go 质量检查 | `go-gate` |
| 跑 TS 的门禁 | 跑 TS 门禁 / TypeScript 类型检查 / 前端质量检查 | `ts-gate` |
| 确认性能有没有变差 | 性能有没有变差 / bench 对比 | `go-gate`（`loop` 记账） |
| 决定这版要不要留 | 这版要不要回滚 / 循环什么时候该停 | `loop` |
| 先看看代码有什么毛病 | 闻一下这代码 / 有什么坏味道 / 架构哪里不对 | `smell` |
| 只审不改 | 对抗审查一下 / 挑挑这改动的毛病 / 找找漏洞 | `interrogate` |
| 整理烂代码但不改行为 | 重构一下 / 这段代码太乱 / 提取个方法 | `refactor` |
| 换成更现代的 Go 写法 | 现代化这段 Go / 更地道的写法 / modernize | `modern-go` |
| 弄懂一段代码 | 这段代码怎么跑的 / 讲清楚这个 / 为什么这么写 | `explain` |
| 写文档或提交信息 | 写 README / 写 PR 描述 / 写提交信息 / 去 AI 味 | `writing` |
| 定设计方向 / 判断这版好不好 | 这个设计好不好 / 配色 / 设计方向怎么定 | `design-review`（只判断，不改代码） |
| 照截图复刻一个界面 | 照这个截图复刻 / 按参考图做一版 | `dev`（前端分支实现）→ `design-review`（验收） |
| 验收一个界面 | 界面验收 / 这版界面哪里不对 | `design-review` |
| 几个方案挑一个 | 多做几版比比 / 几个方案挑一个 / 并行试几种做法 | `arena` |
| 多个需求同时推进 | 并行推进这几个需求 / 多需求并发 / 同时开几条线 | `fleet`（见[多需求并发推进](#多需求并发推进)） |
| 分头并行地查 | 分头查 / 并行覆盖一下 / 多切片扫一遍 | `swarm` |
| 事后复盘沉淀 | 复盘一下 / 总结经验 / 沉淀成技能 | `reflect` |
| 画状态图 / 形式化验证 | 画状态图 / 这个流程有哪些状态 / TLA+ | `statechart` |
| 留一份能审的决策记录 | 留个决策日志 / 记一下决策 / 我事后要能审 | `show-me-your-work` |
| 把任务想得更深 | 这任务怎么做得更深 / 重写我的提示词 / 专家会怎么做 | `sharpen` |
| 把我的习惯变成技能 | 把我习惯固化下来 / 做个我的工作模式 | `automate-me` |
| 不知道用哪个，让它自己挑 | 不知道用哪个技能 / 该走什么流程 / 帮我编排一下 / 用这个风格工作（poteto） | `route`（无匹配时走兜底剧本） |
| 核实一条结论 | 用 jev 判断 / 核实这条结论 | `jev-judgment`（需先配 MCP） |

## 只生成设计文档

`dev` 默认一条龙跑到实现，但只要你在需求里声明"只做设计"，它会在设计阶段产出文档后停下，不进入实现。

**怎么说**（任选一句）：

- `只做设计，帮我给 XXX 功能出一份设计文档`
- `出个设计文档就停，不要写代码`
- `设计加切片先别实现`（这样会连纵向切片一起产出，再停）

**它会做什么**：

1. **先提问**：按复杂度问 2–8 个选择题（可"1A, 2C"速答），把需求问清楚才动笔。你说"你定"可跳过，但所有自行做的假设会记进文档的"待解问题"。涉及破坏性变更的方向必须你点头。
2. **写一份文档**：`spec/spec/<中文功能名>-设计.md`（文件名与首个一级标题的中文功能名完全一致，如 `# 登录接口限流` → `spec/spec/登录接口限流-设计.md`），一个功能一份，开头是**术语表**（中文 / 英文缩写 / 英文全称三列，覆盖产品技术缩写、领域业务术语、项目工作流术语），正文内含三部分——**产品需求**（做什么）、**设计取舍**（为什么选这条，必含一个被弃方案及原因）、**实现契约**（怎么建，简单功能几段带过，复杂功能给到 API/SQL/测试用例映射的字段级精度）。英文专有名词首次出现必带中文译文，格式为"中文（English 缩写, English 全称）"，如"产品需求文档（PRD, Product Requirements Document）"；后文可直接用缩写，随时回查术语表。简版文档只要有专有名词也要建术语表。
3. **等你确认**：文档写完会呈现给你。配 `只做设计` 时确认的是文档写得对不对，确认后直接停在收尾；未配置停止时，说"继续"才放行进入实现。你说"你定"可跳过确认，但所有自行做的假设会记进"待解问题"。

**文档放哪、要不要提交**：功能规格放 `spec/spec/`，验收规格放 `spec/acceptance/`，二者都在仓库根目录下并由 Git 跟踪。`.dev/` 只保存单次运行状态，必须加入根目录 `.gitignore`。不要把开发中的规格放到 `docs/`，那里是稳定的用户和贡献者文档。需要归档时由你决定，且是移动或生成派生视图，避免两份副本漂移。

**文件名规则**：必须中文，功能规格格式 `spec/spec/<中文功能名>-设计.md`，验收规格格式 `spec/acceptance/<中文功能名>-验收.md`，与文档内一级标题的中文功能名完全一致。仓库里已有的英文文档是历史资产，保留原名、你自己统一改名即可；但它们**不会**成为新文档的命名模板——新文档一律中文。`doc_path` 指向旧英文文档时照常对账，不报错也不自动改名。中文路径如需在 git 里可读显示，设 `git config core.quotepath false`（本机配置，不入库）。

**恢复实现**：确认设计文档后，再发一句"按这份设计继续实现"，`dev` 会从设计的下一阶段接着走，阶段 0 定的验收标准保持有效。

## 前端开发的四层分工

`modern-web-guidance` 与 `typescript` 不是替代关系——前者是"现代 Web 能力怎么写"的按需检索，后者是"TS 类型怎么写才不挖坑"的纪律集。`dev` 两层都要用，各管各的：

| 层 | 技能 | 回答什么 |
|---|---|---|
| 平台 / UI 知识 | `modern-web-guidance` | 弹窗、表格、暗色模式、表单校验、无障碍、核心网页指标等 |
| 类型纪律 | `typescript` | 判别联合、品牌类型、边界校验、禁止 `as` 强转 |
| 确定性判据 | `ts-gate` | `tsc --noEmit`、增量 lint、测试，决定"写完到底对不对" |
| 风格闸门 | `writing` §3 | Impeccable 去 AI 味 |

`dev` 在涉及 UI / CSS / 客户端 JS 的任务动手前，会按 `modern-web-guidance` 的规则先检索指南，只取命中条目，落地后交叉核对；检索到的指南 id 记入 `.dev/REPORT.md`，交付回复末尾附该技能要求的披露段落。浏览器支持策略以用户声明为准。

两个边界值得注意：

- `modern-web-guidance` 是 WorkBuddy 用户级技能，**不在本仓库内**。其它宿主（Codex / Qoder / Trae 等）没有它时，`dev` 会标注"未检索现代 Web 指南"并继续，不阻断——不会因此编造指南内容。
- 该技能对新近落地的 HTML 属性建议局部 `{...({ popover: 'hint' } as any)}`，这是让新属性穿透框架类型的例外，不是放宽 `typescript` 的"禁止 `as` 强转"。断言只允许作用于该属性展开表达式本身，不得扩大到对象整体、返回值或业务数据。

## 内部规范

实现细节、引用口径、技能写作规范已移入 [docs/design/internal-specs.md](docs/design/internal-specs.md)，用户手册不再内嵌。

## 多需求并发推进

`dev` 一次只做一条需求，且拒绝在脏树上开始。两条独立需求要同时推进，用 `fleet` 把它们各放进一个 `git worktree`，每棵树内跑一次 `dev`。

说一句「并行推进这几个需求：订单列表分页、接口限流」，`fleet` 会：

1. 受理校验：仓库根、主树干净、有 `go.mod`、至少两个需求、需求之间文件不重叠。任一项不过就拒绝整批，不硬上。
2. 建树：`.skillforge/worktrees/<slug>/`，分支 `dev/<slug>`，默认并发 2（上限为核数一半，最多 4）。
3. 调度：每个需求一个子代理跑 `dev`，完成一个补一个。单个失败不影响其余。
4. 汇总：一张表给出每个需求的验收、指标、报告路径，外加合并顺序建议。**不自动 merge、不 push、不删 worktree**。

三条硬约束写在技能里：

- **仅后端 Go**（要求 `go.mod`）。TS/JS 未验证，会直接拒绝。
- **仅相互独立的需求**。文件或包有交集就停下来问你，要么改串行，要么确认风险。
- **bench 全局串行**。`gate.sh` 认 `BENCH_LOCK` 环境变量，bench 段用 `mkdir` 原子锁排队。多个 worktree 同时 bench 会让 `ns/op` 虚高，`loop` 的 KEEP/REVERT 会判错。不跑 perf 的需求不受影响，能真正并发。

建树与状态查询也可以直接用脚本：

```bash
bash skills/fleet/scripts/fleet.sh shared                       # 列共享台账候选（受理阶段用）
bash skills/fleet/scripts/fleet.sh init --shared docs/已知缺陷.md order-list rate-limit  # 建树 + 写批次
bash skills/fleet/scripts/fleet.sh verify                       # 按产物验真（截断≠失败）
bash skills/fleet/scripts/fleet.sh status                       # 看进度
bash skills/fleet/scripts/fleet.sh cleanup                      # 只盘点，不删
```

单需求不要用 `fleet`，直接用 `dev`；同一需求的多个方案用 `arena`，不是 `fleet`。

## 第一次用，按这个顺序

不要一上来就用 `dev`（它会跑很久）或 `route`、`swarm`（会一次拉起好几个子代理，又慢又吵）。建议：

1. **`explain`** —— 零风险，随便挑一段代码说「这段代码怎么跑的」，先感受一下"技能被加载"是什么样。
2. **`go-gate`** —— 一句话，几秒出结果，看退出码和 JSON 报告（TS 项目换成 `ts-gate`）。
3. **`dev`** —— 有了前两步的体感，再让它跑完整流程。

## 常见困惑

**安装时某个技能显示 `[skip]`？**
那个名字下已经有别的东西（通常是早先装过的旧版技能），脚本默认不覆盖别人的东西。确认它确实该被替换后，把旧目录改名再重跑：`mv ~/.workbuddy/skills/interrogate ~/.workbuddy/skills/interrogate.bak`，然后重跑一次 `install.sh`。升级场景更省事的做法是在仓库目录下跑 `bash install.sh --prune`，它会按 `retired.txt` 把已废弃的旧技能挪进备份目录。

**说了话但助手没加载对应技能？**
两种可能：一是没重开会话（技能列表在启动时才读）；二是那句话里没有触发词——触发靠模型判断，不是硬字符串匹配。直接点名最快：说「用 dev 做这个」，或输入 `/` 从列表里挑。Codex 里点名的写法是 `$dev`。

**Codex 里看不到技能？**
先确认装在 `~/.agents/skills/`，不是 `~/.codex/skills/`——后者是旧位置。再在 Codex 里输入 `/skills` 看列表。还看不到就重启 Codex（技能在启动时扫描）。`bash install.sh --check` 能确认链接是否真的建好了。

**Codex 里技能不自动触发，非要 `$名字` 才用？**
Codex 给初始技能列表设了预算，技能多时会缩短各条 description——触发词越靠后越容易先丢。本仓库 23 个可触发技能合计约 3.1k 字符，实测在同一台装了 57 个技能的机器上仍未触发缩短；但你另外装得更多时就会。两种解法：把 `~/.codex/config.toml` 的 `skills.max_context_tokens` 调大（上限 10000），或直接用 `$dev` 点名。想确认当前状态，跑 `codex debug prompt-input` 看模型实际拿到的清单。

**感觉它读了很多东西、变慢了？**
技能文档加起来几千行，但设计上**从不整份加载**：`dev` 按阶段只读当下需要的部分，`modern-go` 用一个索引脚本按 Go 版本切片，只抽命中的那一节。如果还是嫌慢，改用单点技能（`go-gate`、`explain`）替掉 `dev`。

**我不写 Go，能用吗？**
能。带语言绑定的只有 `go-gate`、`modern-go`（Go）和 `ts-gate`、`typescript`（TS/JS），其余都是通用技能，不写 Go 自然也不会触发到那四个。`dev` 里把"门禁"换成你语言对应的检查即可——流程、记账、判定逻辑都不用动。

**`jev-judgment` 一直说不可用？**
它是唯一依赖外部服务的技能：需要宿主配置 jev MCP 服务和 `TYPESAFE_API_KEY`。没配就跳过，其余 20 个技能不受影响。

**怎么卸载或回退？**
链接模式直接删对应目录即可，比如 `rm ~/.workbuddy/skills/dev`——删的是链接，仓库里的东西不受影响。`--prune` 清理掉的旧副本都留在 `~/.skillforge-backup/`，原样搬回去就能恢复。

**Windows 上怎么装？**
用 `install.ps1`（建目录联接，不需要管理员权限），或在 Git Bash 里跑 `install.sh`。细节见[安装](#安装)。

## 技能速查

这张表是查手册用的，**用起来不需要背**。技能分两层：

**流程层** 决定做什么、做到什么程度；路由、项目契约、开发闭环和确定性判据各有唯一职责：

| 技能 | 一句话 | 判据来源 |
|---|---|---|
| [`route`](skills/route/SKILL.md) | 唯一元路由：把项目规范、开发、审阅、并行和解释任务送到对应技能 | 路由规则与技能描述 |
| [`project-standard`](skills/project-standard/SKILL.md) | 建立或审计 AGENTS.md、spec/、验收规格、代码与文档仓同步及发布检查 | 项目事实来源与检查结果 |
| [`dev`](skills/dev/SKILL.md) | 一条需求进来，走完判据→读全局契约→诊断→设计→切片→实现→门禁→审阅→判定→收尾（强制核对文档与全局契约、按需沉淀踩坑到 AGENTS.md），内层循环 N 轮 | 调用能力层技能与下列确定性判据 |
| [`go-gate`](skills/go-gate/SKILL.md) | Go 门禁：`mod_guard`/`build`/`vet`/`arch`（+`arch_verify` 契约自检）/`test`/`race`/`lint`/`bench`；契约由 `--init`（目录即层）或 `--evidence`（垂直切片/读文档，模型写）产出 | 进程退出码 + bench 中位数 |
| [`ts-gate`](skills/ts-gate/SKILL.md) | TS/JS 门禁：`dep_guard`/`typecheck`/`lint`（只查改动）/`test`，可选 `build`/`bench` | 进程退出码 |
| [`loop`](skills/loop/SKILL.md) | 记账、epsilon 比较、keep/revert、账本不变量审计、基准漂移检测、确定性停止条件（含震荡检测） | 指标数值 + 账本不变量 |

开发闭环与三个确定性判据职责不能互相替代：`go-gate` / `ts-gate` 答"这版对不对"（按改动语言择一，不要两个都跑），`loop` 答"这版要不要留、还继续吗"，`dev` 答"接下来做什么"。**加一门语言只需照同一份 JSON + 退出码契约再写一个门禁脚本，判定逻辑不动。**

**能力层** 只被按需调用，不参与流程决策：

| 技能 | 行数 | 用在 | 加载方式 |
|---|---:|---|---|
| [`modern-go`](skills/modern-go/SKILL.md) | 1162 | `dev` 阶段 3，改动含 `.go` 时 | **索引脚本**：先取 30–46 行清单，命中后再抽单节 |
| [`refactor`](skills/refactor/SKILL.md) | 716 | `dev` 阶段 5，结构性 blocking 或 `refactor` 轮次 | `grep '^### '` 定位手法，抽一节 |
| [`smell`](skills/smell/SKILL.md) | 见文件 | `dev` 阶段 0.5（存量改造，或 `arch` 报警后的局部 import 图分析），每需求最多 1 次 | **索引脚本**：`smell/scripts/smell_index.sh` 列章节，只抽命中的类别；行数与加载方式由 check-consistency.sh 校验 |
| [`jev-judgment`](skills/jev-judgment/SKILL.md) | 见文件 | 按需：筛查不可信文本、对照证据核实、语义选优/分类、完成门禁 | 全量读；**需宿主配置 jev MCP + TypeSafe API key**，未配置时不可用 |
| [`principles`](skills/principles/SKILL.md) | ~100 | dev/loop/go-gate/refactor/writing 在相应阶段引用 | 按需读（参考型，非单独触发）；由 pstack 的 24 条 principle-* 合并而来，另新增 2 条 |
| [`parallel-dispatch`](skills/parallel-dispatch/SKILL.md) | 见文件 | arena / swarm / fleet / interrogate 派发子代理时引用：并发上限、超时、失败隔离、结果格式、宿主差异 | 按需读（参考型，非单独触发）；改并发或超时规则只改这一份 |
| [`writing`](skills/writing/SKILL.md) | 见文件 | 写 / 审文档、PR 描述、提交信息；润色去 AI 味；前端 UI 的 `npx impeccable` 负面清单 | 全量读；由 pstack 的 technical-writing + unslop + impeccable 合并而来；正向设计判断已拆到 design-review |
| [`design-review`](skills/design-review/SKILL.md) | 见文件 | 只判断不改代码：设计方向与配色取舍、复刻保真档位、界面验收六类发现与验证边界 | 全量读；由 writing §4 拆出，源自 Duoasa-skill 与 DSH-to-Figma |
| [`explain`](skills/explain/SKILL.md) | ~200 | 讲解 / 走查代码（how）、追溯设计动机（why）、大白话传授（teach）、复述目标 | 全量读；由 pstack 的 bro + in-your-own-words + how + why + teach 合并而来 |
| [`statechart`](skills/statechart/SKILL.md) | 见文件 + scripts/ | 用 TLA+ 画状态图并对运行结果做形式化检查 / 可视化 | 全量读；自带 TypeScript 工程（scripts/），需 Node |
| [`automate-me`](skills/automate-me/SKILL.md) | 见文件 | 把用户工作习惯提炼成专属 -mode 技能 | 全量读；改编并合并自 pstack 的 automate-me |
| [`typescript`](skills/typescript/SKILL.md) | 见文件 | 读 / 改 `.ts`/`.tsx` 时的类型纪律；已接入 `dev` 阶段 3 | 全量读；改编自 pstack 的 typescript-best-practices |
| [`arena`](skills/arena/SKILL.md) | 见文件 | 就同一任务并行派 N 个候选，选基版并嫁接落败者最强部分 | 全量读；改编并合并自 pstack 的 arena |
| [`swarm`](skills/swarm/SKILL.md) | 见文件 | 并行多切片扇出覆盖（覆盖矩阵 / 竞速 / 夹击 / 探索分区） | 全量读；改编并合并自 pstack 的 swarm |
| [`fleet`](skills/fleet/SKILL.md) | 见文件 + scripts/ | 多需求并发编排：每个独立需求一个 worktree、并发跑 dev、bench 全局串行、汇总不自动合并；**仅后端 Go** | 全量读；自带 `fleet.sh`（init / status / set / cleanup）；本仓库新增 |
| [`sharpen`](skills/sharpen/SKILL.md) | 见文件 | 把任务做深而非做大，再重写提示词 | 全量读；改编自 pstack 的 sharpen |
| [`interrogate`](skills/interrogate/SKILL.md) | 见文件 | 多模型对抗审查改动 / 设计，只报告发现不自行改 | 全量读；改编自 pstack 的 interrogate |
| [`reflect`](skills/reflect/SKILL.md) | 见文件 | 把长任务经验沉淀成新技能 / 可复用教训，多评审角色协同 | 全量读；改编自 pstack 的 reflect |
| [`show-me-your-work`](skills/show-me-your-work/SKILL.md) | 见文件 | 长任务 / 无人值守决策留痕（TSV：what/why/evidence/result） | 全量读；改编自 pstack 的 show-me-your-work |

前三者合计约 2600 行 / 35k tokens。**任何一轮循环都不整份加载**——读进去却只用上一条规则，等于把后续轮次的上下文预算提前烧掉。这是 `dev` 里"上下文预算"一节的来源。`jev-judgment` 是例外：它没有规则库，只有一份使用协议，且依赖外部服务（宿主未配置 jev MCP 时整体不触发）。`writing` / `explain` / `statechart` / `automate-me` / `typescript` 为沟通与写作类技能；`arena` / `swarm` / `interrogate` / `reflect` / `show-me-your-work` / `sharpen` 为并行探索与评审类技能；`fleet` 是任务级并发编排，只调度 dev、不参与其内层循环。二者均不参与 `dev` 内层循环，按用户显式触发或 `dev` 阶段 3 的 TS 分支加载。`route` 是唯一元路由：按任务自动选现有技能或剧本并编排上述技能，自身不干活；无匹配时走内置 Bespoke workflow 兜底，不再有第二个「你看着办」的入口。

### modern-go 为什么要索引脚本

它有 46 条规则，每条带 Go 版本门控（从 1.0 到 1.27）。原技能假设"一次性现代化整个项目"，而循环里每次只需要改一处。所以配了 `scripts/modern_index.sh`：

```bash
bash skills/modern-go/scripts/modern_index.sh --root <repo>
# 项目 Go 版本: 1.22
# 规则总数: 46
# 可用规则（抽正文: --section <起始行>）:
#    49-61    1.0+   `time.Since`
#   ...
# 汇总: 可用 32 / 不可用 14

bash skills/modern-go/scripts/modern_index.sh --section 391    # 只抽 slices 那一节
```

行号每次运行时从 SKILL.md 现算，**不做硬编码**——在文档里插入内容不会让索引失效。

### 语言知识边界与版本告警

语言特性和弃用的知识由专门技能维护，**不由 `dev` 追踪**——`dev` 只负责按改动语言调用它们。但规则清单是人工维护的静态内容，会过时，所以边界必须显式声明（写在各技能 frontmatter 的 `knowledge_boundary` 字段）：

| 技能 | 知识边界 | 越界时的行为 |
|---|---|---|
| `modern-go` | Go 1.0–1.27 | 项目版本 > 1.27 时告警"语言知识可能过时"，提示人工更新；≤1.27 部分仍按版本门控判定 |
| `typescript` | 不追踪版本（跨版本稳定规则集） | 涉及版本相关语法/配置时告警，以项目 `tsconfig.json` 和所用版本的官方类型定义为准 |

`dev` 在阶段 3 检查该边界：**只告警、不阻断，也不自行推断新版本特性**。看到告警后需要手动更新对应技能里的规则清单与边界声明——这一步不会自动完成。

## 安装

支持五个客户端：**WorkBuddy**（国内/国际版）、**ZCode**、**Qoder**、**Trae CN**、**Codex**。技能目录与插件清单各按各家自己的约定放置：

| 客户端 | 用户级技能目录 | 项目级技能目录 | 插件清单 |
|---|---|---|---|
| WorkBuddy | `~/.workbuddy/skills/`（国际版 `~/.workbuddy-ai/skills/`） | `.workbuddy/skills/` | `.workbuddy-plugin/plugin.json` |
| ZCode | `~/.zcode/skills/` | `.zcode/skills/` | `.zcode-plugin/plugin.json` |
| Qoder | `~/.qoder-cn/skills/`（国际版 `~/.qoder/skills/`） | `.qoder/skills/` | `.qoder-plugin/plugin.json` |
| Trae CN | `~/.trae-cn/skills/` | `.trae/skills/` | —（无插件清单，仅目录挂载） |
| Codex | `~/.agents/skills/` | `.agents/skills/` | —（仅目录挂载） |

挂载脚本是主要安装方式；三份插件清单供按插件形式分发时用（自己用不需要管它），字段各自贴合三家的清单格式。

**Codex 的技能目录不是 `~/.codex/skills`。** 配置在 `~/.codex`（`CODEX_HOME`），技能却在 `~/.agents/skills`；`~/.codex/skills` 是旧位置，已弃用但仍兼容。安装脚本探测 `~/.codex` 存在，落点写 `~/.agents/skills`。Codex 扫描时会跟随符号链接，所以 `install.sh` 的链接方式照常可用。

**首次安装**就是[三分钟上手](#三分钟上手)第 1 步那两条命令（需要 bash，macOS / Linux / Git Bash 自带），这里不再重复。Windows 且只有 PowerShell 时，改用等价的原生脚本（推荐，能建 Junction，改动自动同步）：

> **PowerShell 版本**：建议用 7.x（`pwsh`），不是系统自带的 5.1（`powershell.exe`）。5.1 能跑 `install.ps1`，但微软已于 2026-11 宣布弃用，中文解码、Junction 删除、管道行为都有已知坑；7.x 是官方主线，跨平台且持续更新。装 7.x：`winget install --id Microsoft.PowerShell -e`，之后用 `pwsh` 打开终端。脚本在 5.1 下会打印提醒但不阻断。

```powershell
git clone https://github.com/kalandramo/skillforge.git "$env:USERPROFILE\code\skillforge"
& "$env:USERPROFILE\code\skillforge\install.ps1"
```

### 平台差异

| 环境 | 脚本 | 挂载方式 | 仓库改动后 |
|---|---|---|---|
| macOS / Linux | `install.sh` | 符号链接 | 自动生效 |
| Windows + Git Bash | `install.sh` | 符号链接（需开发者模式），失败则复制 | 复制模式下需重跑脚本 |
| Windows + PowerShell | `install.ps1` | 目录联接 Junction（免管理员） | 自动生效 |

**装完之后**：`dev` 的门禁/循环脚本是 bash 写的，但 Windows 上**不需要因此去找 Git Bash / WSL**。`dev/references/windows-native.md` 给出原生 PowerShell 等价命令——`dev/scripts/dev-gate.ps1` 跑门禁（架构判定直接调跨平台的 `python check-arch.py`），`dev/scripts/dev-loop.ps1` 提供 `decide` / `next` / `record` / `revert` 子命令，判定契约与 bash 脚本逐项相同。PATH 里有 bash 时仍走原脚本；规则唯一来源是 `gate.sh` / `loop.sh`，改判据先改 bash 脚本再同步 `.ps1`。该文件只在 Windows 无 bash 时按需加载，不占常规上下文。

两个脚本都探测**宿主主目录**（装过客户端才有）：`~/.workbuddy`（WorkBuddy 国内版）、`~/.workbuddy-ai`（WorkBuddy 国际版）、`~/.zcode`（ZCode）、`~/.qoder`（Qoder 国际版）、`~/.qoder-cn`（Qoder 中国版）、`~/.trae-cn`（Trae CN），并在其下 `skills/` 挂载，`skills/` 不存在时自动创建——装了几个客户端就挂几个。Codex 是唯一例外：探测 `~/.codex`，却挂到 `~/.agents/skills`。目标已有同名目录但**不带 `.skillforge-origin` 标记**时一律跳过，不覆盖别人的技能。

### Codex 与其余四家的用法差异

挂上就能用，但有三处不同，遇到"装了没反应"先看这里：

| 差异 | 说明 |
|---|---|
| 调用方式 | Codex 里用 `/skills` 或 `$dev`、`$go-gate` 显式点名；其余宿主靠自然语言自动匹配。两种都可用 |
| 技能描述有预算 | Codex 的初始技能列表有上限（2% 上下文窗口，未知窗口时 8000 字符）。实测 0.172.0：57 个技能、21009 字符仍被**全量列出、未截断**，说明实际预算随窗口浮动、比文档的 8000 更宽。但技能很多时 Codex 会先缩短描述，触发词排在末尾的技能会先失去匹配能力。上限定值可用 `skills.max_context_tokens` 调到 10000 |
| 结构化提问要开 | Codex 的 `request_user_input` 在 Default 模式下默认不可用，需要在 `~/.codex/config.toml` 加 `[features]` 段并置 `default_mode_request_user_input = true`。没开时技能会退回聊天里提问，流程不中断 |

子代理、会话记录、MCP 配置这些能力 Codex 都有，只是名字不同：`spawn_agent`（内置 `default`/`worker`/`explorer`）、`~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`（按日期归档，靠 `session_meta.cwd` 定位工作区）、`~/.codex/config.toml` 的 `[mcp_servers.*]`。相关技能已按此写好分支，不用你手动适配。

检查本地安装是否落后于仓库：

```bash
bash install.sh --check
```
```powershell
.\install.ps1 -Check
```

从旧版升级时，早先单独装过、后来被合并或删除的技能会留在宿主目录里，与新技能争抢触发条件（例如旧的 `how` / `why` 与 `explain` 描述重叠）。`--prune` 会把 `retired.txt` 里列出的名字移入备份目录：

```bash
bash install.sh --prune
```
```powershell
.\install.ps1 -Prune
```

只搬不删，落点 `~/.skillforge-backup/<父目录>-skills-pruned-<时间戳>/`，需要时原样取回。仓库 `skills/` 下仍存在的同名技能一律不动——把一个技能加回仓库后，清单里的旧条目不会误伤它。

**装完需新开会话**，技能列表在会话启动时加载。

> Windows 上不必强求 Junction：`install.sh` 在无开发者模式时会退化为复制，功能完全正常，只是改完仓库要再跑一次脚本。`install.ps1` 用 Junction 避免这一步。

## 直接在终端跑脚本

上面两种用法都在会话里。如果你的目的只是"跑一下判定"——接 CI、写定时任务、或者不想聊天——脚本可以完全脱离 AI 单独跑。

在任意 Git 仓库（干净工作树）：

```bash
GATE=~/code/skillforge/skills/go-gate/scripts/gate.sh
LOOP=~/code/skillforge/skills/loop/scripts/loop.sh

bash $LOOP init                      # 生成 .dev/loop.conf，按需改 epsilon / 轮数
bash $GATE --race --bench='^BenchmarkX$' --json   # 基线
# → {"ok":true,"metric":{"name":"ns_per_op","value":49.01},...}
bash $LOOP baseline 49.01

# 改一版代码后
bash $GATE --race --bench='^BenchmarkX$' --json   # → 28.96
bash $LOOP decide 28.96 --goal=perf                # → KEEP
bash $LOOP keep 1 28.96 "改用 strings.Join" perf
bash $LOOP next                                    # → CONTINUE 2
```

完整流程（含审阅与报告）用 `/dev`。脚本层可单独用，适合接进 CI 或自动化任务。

## 目录结构

```
skills/<name>/
├── SKILL.md              协议：何时用、怎么用、反模式
└── scripts/*.sh          执行器：输出 JSON + 退出码，零外部依赖
.dev/                     每个被管理的仓库里的状态目录
├── loop.conf             判定参数（提交到版本控制）
├── results.tsv           每轮记录（gitignore）
├── measure.cksum         基准指纹（gitignore，drift 检测）
├── hooks/after.sh        迭代钩子（可选，提交）
└── REPORT.md             人读报告（gitignore）
```

`dev` 技能额外带两个目录：`references/`（设计文档规范、架构契约细则、Windows 原生脚本细则，按阶段按需加载，不随每次调用进入上下文）和 `scripts/`（Windows 无 bash 时的原生执行载体）。入口规则仍在 `SKILL.md` 正文——每次都可见的硬约束不会外移。

脚本刻意**不依赖 `jq`**：配置用 shell 变量，直接 `source`。少一个隐式依赖就少一类"装完不报错但行为诡异"的故障。

## 来源与关系

### goal-workflow

本仓库的 `dev` 与 `go-gate` 最初在 [smallnest/goal-workflow](https://github.com/smallnest/goal-workflow) 的框架上改造而来，现独立维护：

- 上游的 `review-it` 依赖宿主内置 `/review`、`codex review`。这两个命令只有 Codex 有，WorkBuddy / ZCode / Qoder / Trae CN 都没有，五家行为会因此不一致 → 本仓库改为 `dev` 阶段 5 的自包含子代理审阅，五个客户端走同一条路径，判定契约（blocking 逐条验真、发现须带运行证据）不依赖任何宿主的内置命令
- 上游的判定分散在提示词里 → 本仓库抽成 `loop` 脚本，停止条件有确定性输出
- 上游 21 个技能同时启用会让上下文在第一步就吃紧 → 本仓库只收录 Go 后端链路真正用得上的九个，其余留在上游
- `modern-go` 原样搬入会一次吃掉 15k tokens → 本仓库配了 `modern_index.sh` 做版本切片，按需加载单节

`modern-go`、`refactor`、`smell` 原文来自上游，本仓库只对 `modern-go` 增加了索引脚本与开头使用说明，规则内容未改动。

需要其它能力（`prd`、`to-design`、`to-issues` 等）时，把上游加成 remote 按需取用，不整体合并：

```bash
git remote add upstream https://github.com/smallnest/goal-workflow.git
git fetch upstream
git checkout upstream/master -- skills/prd    # 单独取一个，审视后提交
```

### autoresearch / jev-decisions

`loop` 的账本不变量审计、ASI 记忆（假设/下一步/弃用理由）、基准漂移检测、震荡检测与迭代钩子借鉴了 [karpathy/autoresearch](https://github.com/karpathy/autoresearch) 思路的 zcode 官方 `autoresearch` 插件，按本仓库「零依赖 bash + 退出码判定」原则重写进 `loop.sh`——未引入其 MCP server、宿主 hooks 与 dashboard，护栏智能保留，载体不搬。

`jev-judgment` 改编自 zcode 官方 `jev-decisions` 插件内置技能，原文来自 [`@jkudish/jev-mcp`](https://github.com/jkudish/jev-mcp)（MIT）。宿主绑定（ZCode userConfig）换成了通用 MCP 配置说明，协议内容未改动。它是本仓库唯一依赖外部服务的技能：无脚本、无退出码，定位是"按需读取的判断工具使用协议"，与 dev/loop 的机器可读判据互不替代。

### pstack

`principles` 与 `route` 的 Bespoke workflow 剧本改编并合并自作者本人的 [`kalandramo/pstack`](https://github.com/kalandramo/pstack) 技能集合（同作者，MIT）。`principles` 把原 24 条独立的 `principle-*` 技能聚合为单篇参考（避免 24 个技能同时占表面积），供 dev/loop/go-gate/refactor 在相应阶段按名引用；原 `figure-it-out` 技能的通用兜底编排剧本已并入 `route` 的 `playbooks/bespoke-workflow.md`，跨引用改为指向本仓库的 `principles` 与 `loop`。

另有五组技能同样合并自 pstack（同作者，MIT），把原分散的独立技能聚合成单篇、并解开对 pstack 其它技能（route 等）的硬依赖：`writing`（technical-writing + unslop + impeccable 合并，覆盖文档规范 / 去 AI 味 / 前端 UI 去 AI 味）、`explain`（bro + in-your-own-words + how + why + teach 合并，覆盖讲解 / 走查 / 动机追溯 / 传授，子代理模型改为由宿主自动选定）、`automate-me`（提炼专属 -mode 技能，unslop 引用改为指向本仓库 `writing`）、`typescript`（TS 类型纪律，原 `type-system-discipline` / `boundary-discipline` 原则引用改为指向本仓库 `principles`）、`statechart`（TLA+ 状态图形式化验证，原样迁入并保留自带 TypeScript 工程）。`typescript` 已接入 `dev` 阶段 3 的 `.ts`/`.tsx` 实现分支。

另有七个技能同样迁移自 pstack（同作者，MIT），作为独立技能收编，解开对 pstack 其它技能的硬依赖并把跨引用改写指向本仓库内部技能与 `principles`：`arena`（多候选竞技嫁接）、`swarm`（并行扇出覆盖）、`sharpen`（深化任务重写提示词）、`interrogate`（多模型对抗审查）、`reflect`（复盘沉淀）、`show-me-your-work`（决策留痕）、`route`（总路由元技能，原 poteto-mode，自带 scripts/ 工程与 25 个 playbook，跨引用改写指向 dev / loop / go-gate / writing / explain / principles 等）。这批内容原为 pstack 的 Cursor 版，收编时按多客户端重写：各 playbook 中对 `architect`（→ `dev` 设计阶段）、`unslop`/`deslop`/`impeccable`（→ `writing` 的 Unslop / Impeccable 章节）、`principle-*`（→ `principles` 对应条目）的引用已统一改写为本仓库技能；模型选择一律交给宿主自动选型（删掉了 `~/.cursor/rules/pstack-models.mdc` 这类配置文件与 `claude-opus-5-5-xhigh` / `grok-4.7-xhigh-fast` 这类硬编码 slug）；Cursor 专有的 cloud agent、`control-cli`/`control-ui`、`create-skill` 等引用改为各家各自可行的替代（浏览器自动化、`skill-creator`、Agent Skills 格式）；子代理工具名按 WorkBuddy `Agent` / ZCode 与 Qoder `Task` / Codex `spawn_agent` 区分；会话记录路径补上 Codex 的 `~/.codex/sessions/`（按日期归档，靠 `session_meta.cwd` 定位工作区）。

### Duoasa-skill

`writing` §4（设计判断）与 `principles` 的 `label-the-provenance`、`no-soft-praise` 两条源自 [Duoasa/Duoasa-skill](https://github.com/Duoasa/Duoasa-skill)（MIT，© 2026 Duoasa）的「做自己」。

上游是一个 21 行 / 1551 字节的态度声明：7 条协作准则，无步骤、无判据、无脚本、无产物模板。它主张"不要把审美打包成预设交出去"——这个立场本仓库确实缺，但它本身不构成一个可判定技能。原样收录就是第 23 个纯提醒型技能，与"判定由程序给出"的定位冲突。因此不新增技能，只做两件事：

- 把立场落进 `writing` §4，与 §3（Impeccable 负面清单）配成"不要什么 / 要什么由谁定"的一对；原文缺的依据分档、候选形态、批评写法按本仓库习惯补齐
- 把其中可命名的两条抽成 `principles` 条目（`label-the-provenance`、`no-soft-praise`），供其它技能按名引用

未采纳的部分：上游 README 主张"把时间投在基础设施而非短流程 skill"——那是给工具作者的路线建议，不是给模型的行为约束，搬进来只会变成空话。

### DSH-to-Figma

[Duoasa/DSH-to-Figma](https://github.com/Duoasa/DSH-to-Figma)（MIT，© 2026 Duoasa）是 DSH 原生插件：注册 43 个本地工具，经 `127.0.0.1:3055` 的 HTTP 长轮询队列驱动一个 Figma 配套插件，在 Figma Desktop 的沙箱里执行 Plugin API 读写画布。**代码没有收编，也不建议这么做**：

- 它不是技能，是工具。本仓库是 markdown + bash 的方法集、靠符号链接挂载；这个是 184 个文件的 Node 插件，peer 依赖 `@deepseek-ai/cordis`，只有 DSH 能加载，WorkBuddy / ZCode / Qoder / Codex 都不认它的注册协议。
- 它自带的 `skills/figma-workbench`（40 行 + 17 个 reference）是那 43 个工具的说明书，不是独立方法论。单独挂进来等于让助手去调 43 个不存在的工具——比「悬空技能名」严重得多。
- 桥接协议本身是干净的（`/connect`、`/poll`、`/result` 的 HTTP 队列），理论上可以包成 MCP server 给三家客户端用，但要自己承担 session/workspace 重映射、`.figma/` 工作目录、companion 打包与全套测试；上游在快速迭代（featureVersion 已到 7），fork 必然漂移。

只吸收了与宿主无关的两块方法，写进 `design-review` 第 5–6 条：

- **复刻保真档位**——快速草稿 / 均衡复刻 / 精细复刻，开头确认一次，任何档位都必须真看一眼产物，不承诺百分比保真
- **UI 验收六类**（排版 / 间距 / 颜色 / 素材 / 文案 / 交互）+ 单独写明验证边界，未验的不并进「通过」

真要用 Figma 时：读设计稿直连官方 Dev Mode MCP（`http://127.0.0.1:3845/mcp`，只读，配进客户端 MCP 配置即可）；写画布只能走 DSH 插件本体。

## License

MIT
