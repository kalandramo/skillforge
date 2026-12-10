---
name: "fleet"
version: "1.0.0"
display_name: "多需求并发编排（Fleet）"
description: "把 N 个相互独立的后端 Go 需求各放进一个 git worktree，并发跑 dev，性能度量全局串行，汇总结果而不自动合并。当用户说「并行推进这几个需求」「多需求并发」「这几个需求一起做」「同时开几条线」「fleet」时使用。单需求用 dev，同一需求多方案用 arena。"
user-invocable: true
---

# Fleet

Fleet 只做三件事：把需求隔离到各自的 worktree、在并发上限内调度 dev、把结果收成一张表。代码由 dev 写，判定由门禁与 loop 给，fleet 不重复任何一层。

**共享分发约定**：并发上限（cap = max(1, min(4, cpu/2))，脚本里的 `nproc_cap()` 是唯一可执行来源）、超时、失败隔离、worker 结果格式与宿主差异统一见 `<skills_root>/parallel-dispatch/SKILL.md`（参考型技能，`user-invocable: false`，随安装一起挂载）。fleet 特有的全局 bench 锁与事后文件交集检查仍以本文件和 `fleet.sh` 为准。

## 边界

| 约束 | 判定方式 |
|---|---|
| **仅 bash 环境** | 宿主 PATH 无 bash 时不受理（`fleet.sh` 与各树 dev 的门禁都是 bash 载体），提示先装 Git Bash，或改用单需求 `dev`（它有 Windows 原生路径） |
| **仅后端 Go** | `go.mod` 存在才受理。TS/JS 未验证，直接拒绝并说明原因 |
| **仅相互独立需求** | 文件/包交集非空就停下来问，不自动裁决 |
| **不接单需求** | N < 2 退回 dev。单需求用 fleet 是纯开销 |
| **不实现** | 不给 fleet 写业务代码。每个 worktree 内由 dev 执行 |
| **不合并** | 不 merge、不 rebase、不 push、不建 PR、不删 worktree |

## 为什么必须是 worktree

dev 一次只做一条需求，且拒绝在脏树上开始。两个需求共享一棵工作树，只能串行：A 跑完、清树、切分支，B 才能开始。worktree 把 `.dev/run.json`、`results.tsv`、门禁日志、报告基线全部隔开，这是 `principles` 的 separate-before-serializing-shared-state 的直接应用。

## 状态文件

```
.skillforge/fleet/current               最新批次 ID
.skillforge/fleet/<batch>/batch.conf    批次参数（base、并发度、创建时间）
.skillforge/fleet/<batch>/fleet.tsv     机读清单：slug / branch / worktree / status / note
.skillforge/fleet/<batch>/fleet.md      人读汇总（阶段 6 写）
```

`.skillforge/` 不入库。不要把这些塞进任何一棵 worktree 的 `.dev/`：那是单棵树的 dev 状态，fleet 需要跨树的全局视角。

`status` 取值只有六个：`pending` / `running` / `done` / `failed` / `stalled` / `skipped`。由编排层用 `fleet.sh set` 回填，不从 `run.json` 猜。子代理被轮次上限截断**不新增第七种状态**：按产物验真后仍是 `done`，原因写进 note。

## 阶段 0：受理校验

八项全部通过才进下一阶段，任一不过就拒绝整批并说明原因。

1. **在仓库内**：`git rev-parse --show-toplevel` 成功。
2. **Go 模块**：`go.mod` 存在。
3. **主工作树干净**：`git status --porcelain` 除 `.skillforge/` 外为空。脏树一开始就停，不在脏树上建树。
4. **需求数**：N ≥ 2。
5. **slug 合法且唯一**：只允许字母、数字、`. _ -`。slug 同时是 worktree 目录名与分支名，定了就不改。
6. **相互独立**：脚本判不了，只能你判。
7. **共享台账预判**：`fleet.sh shared` 列出仓库里的台账候选（`docs/`、`CHANGELOG*`、`README*`、`go.mod`、`Taskfile.yml`、`.github/workflows/`）。两个需求都会动同一个，就在 `init` 时用 `--shared` 登记成**已知冲突点**，并在 brief 里写死解冲突规则。
8. **编排目录隔离**：`.gitignore` 必须含 `.skillforge/`（`init` 自检）。目标仓库若有全仓遍历类判据（archgate 那种 WalkDir 扫全仓），受理时就提醒把 `.skillforge/` 加进它的跳过名单——worktree 是整份仓库副本，不跳会被数两遍、报成多处违规，而这是本机编排产物、不属交付面。

### 独立性怎么判

1. 从每个需求提取会碰的路径：模块名、包名、表名、路由前缀。
2. 用 `git grep -l '<关键词>' -- '*.go'`，或直接看目标目录，得出每个需求的文件集合。
3. 逐对求交集。交集非空就列出来，让用户二选一：
   - 改串行，先 A 后 B，各自用 dev；
   - 确认是同一批文件的不同区域，风险自负。
4. **代码零交集不等于能合**。三枝代码可以互不重叠，但都要在 `docs/已知缺陷.md` 里删掉自己那一节，合并时照样撞。台账/清单/CI 配置这类文件在受理阶段就预判成已知冲突点，别等合并时才发现——那时两枝都已完成，只能人工裁决。

不要把"看起来不一样"当成独立。同一张表的两个字段、同一个 handler 的两条路由，都算重叠。worktree 隔离后，B 拿不到 A 的未合并代码，重叠部分必然在合并时撞车。

### perf 需求要先统计

数一下有几个需求要跑 perf 轮。两个以上就在受理阶段告知：bench 全局串行，这几个需求的性能段落只能排队，总时长接近各自之和。不跑 perf 的需求能真正并发。这是瓶颈声明，不是缺陷，提前说比跑到一半发现快不了更好。

## 阶段 1：建树

```bash
bash <skills_root>/fleet/scripts/fleet.sh init --concurrency 2 --shared docs/已知缺陷.md <slug>...
```

`--root` 可省：cwd 落在某棵 worktree 里时，脚本认得出这是链接工作树（git-dir ≠ common-dir）并自动换回主工作树，只在 stderr 提示一句。别在 worktree 里手拼相对路径去凑批次目录。

`init` 负责：

- 复核阶段 0 的仓库、脏树、go.mod、slug 唯一性；
- `--shared` 登记的台账路径写进 `batch.conf` 的 `SHARED_FILES`，`cleanup` 据此把交集分成"预期冲突"而不是"漏判"；
- 并发度默认 2，上限 `min(4, 核数/2)`，超了自动压回并提示；
- 幂等：worktree 已存在就复用，分支已存在就挂现有分支，**绝不 reset**；
- 新建失败的，只回滚本次新建的那些，不碰别人的树；
- 输出宿主格式路径（Windows 下是 `D:/...` 而不是 `/d/...`），子代理只认前者。

`init` 打印的 `bench 锁` 路径要记下来，阶段 2 每次调 gate.sh 都要用。

## 阶段 2：调度

并发上限是 `batch.conf` 里的 `CONCURRENCY`。起满后，完成一个补一个，不整批等待。

每个需求一个子代理，`general-purpose`，`run_in_background: true`。brief 照下面写：

> 工作目录：`<worktree 宿主路径>`
> 只在该目录内工作。不要切换分支，不要 push，不要创建 PR。
>
> 需求：`<原文>`
> 验收标准：`<C1 ...；C2 ...>`
>
> 按 dev 技能走完整流程。调用 gate.sh 跑 bench 时必须前置环境变量
> `BENCH_LOCK=<锁路径>`，多个 worktree 同时 bench 会让 ns/op 虚高。
>
> 共享台账 `<已登记路径>`：只删/只改你这一节，不要动别的节，也不要重排顺序。
>
> 完成后回报：`.dev/REPORT.md` 的路径、验收逐条结果、指标值、未解决问题。

dev 完全不需要知道自己被 fleet 调度。不要在 brief 里让子代理读 fleet 的 SKILL.md，也不要让它改 fleet 的状态文件。

## 阶段 3：bench 必须全局串行

`go test -bench` 连跑 `BENCH_RUNS` 次取中位数，脚本里没有任何并发保护。四棵树同时 bench 会争 CPU，`ns/op` 系统性虚高，`loop` 基于失真数字给出的 KEEP/REVERT 是错的。这比合并冲突严重：合并冲突看得见，错误判定看不见。

机制编码在脚本里，不靠纪律：`gate.sh` 认 `BENCH_LOCK`，bench 段前后用 `mkdir` 原子锁，持锁超过 30 分钟视为残留自动回收，等锁超过 `BENCH_LOCK_TIMEOUT`（默认 1200 秒）判 FAIL 而不是静默继续。

子代理的命令形如：

```bash
BENCH_LOCK=<锁路径> bash <skills_root>/go-gate/scripts/gate.sh --bench=...
```

不设这个变量等于不加锁。单需求直接跑 `go-gate` 时不用设，行为与从前一致。

## 阶段 4：监控与失败隔离

- **先看产物，再谈摘要**：`fleet.sh verify` 给出每棵树的提交数、改动文件数、报告有无、验收集计，并按产物给判定建议。判定顺序固定为「worktree 产物 → `.dev/REPORT.md` 逐条 → 聊天摘要（只作线索）」。
- **子代理撞轮次上限不是失败**。上限截断发生在提交之后时，产物是完整的，只是聊天摘要剩半句。此时 `verify` 会报「产物齐（可判 done）」，按 done 回填并在 note 写「摘要被截断，按产物判定」，不要重启——重启等于把已完成的 100+ 轮再烧一遍。
- 子代理返回后读它 worktree 里的 `.dev/REPORT.md`，**不读聊天摘要做结论**。摘要会说"完成了"，报告里有验收逐条结果和指标。
- 每次状态变化都回填：`fleet.sh set <slug> running|done|failed|stalled "一句话原因"`。
- **卡死判定**：连续 20 分钟没有新 round commit（`git -C <wt> log -1 --format=%ct` 不变），且 `.dev/` 无新写入，判 `stalled`，中断该子代理。已经有产物但摘要被截断的，不在此列。
- **重启用新子代理**，不 resume。中断链的 resume 会丢指令。同一需求最多重启 1 次，第二次失败就标 `failed` 并继续别的。
- 单个需求失败不停止整批。其余继续跑，汇总时标注。

## 阶段 5：汇总

一张表，逐行来自 `fleet.sh status` 加各需求的 `REPORT.md`：

```
| slug | 状态 | 验收 | 指标 | 分支 | 报告 |
| order-list | done | 5/5 | - | dev/order-list | .skillforge/worktrees/order-list/.dev/REPORT.md |
| rate-limit | failed | 3/5 | 412 ns/op | dev/rate-limit | ... |
```

合并顺序建议按两条规则给，不做别的：

1. 改动文件交集小的先合，冲突面小；
2. 用户给了优先级就按优先级。

交集面看 `cleanup` 的四档输出，别一律当冲突：

| 标记 | 含义 | 处置 |
|---|---|---|
| `[!!]` 独占文件交集 | 受理阶段没预判到，两枝改了同一文件 | 逐条裁决：真冲突就分 PR 串行；同文件不同行在审阅里说明 |
| `[=]` 已登记共享台账 | `init --shared` 登记过 | 按 brief 里的规则解（如两边删除都保留），合完 grep 核对残留 |
| `[~]` 疑似台账未登记 | 命中内置台账模式但没登记 | 先定解冲突规则再合，下次受理补 `--shared` |
| `[ i ]` 同目录文件不同 | git 按文件合并 | 不处理，只是提示 |

目录级交集是提示不是冲突：同一 `scripts/` 下各加一个文件，git 按文件合并就行。真冲突只发生在同一文件。`.dev/` 与 `.skillforge/` 不参与交集计算——那是编排产物，各树本来就各写各的。

**明确不做**：不自动 merge、不 rebase、不 push、不建 PR。多个 `dev/*` 分支的合并顺序与冲突处理是人的决定，fleet 只给建议。

## 阶段 6：收尾

1. 写 `.skillforge/fleet/<batch>/fleet.md`：汇总表、每个需求的判定与未解决问题、合并顺序建议、**已登记共享台账及解冲突规则**、本次的调度层踩坑。
2. 列出清理命令，不执行：

```bash
bash <skills_root>/fleet/scripts/fleet.sh cleanup                 # 只盘点
bash <skills_root>/fleet/scripts/fleet.sh cleanup --remove a,b    # 删指定
bash <skills_root>/fleet/scripts/fleet.sh cleanup --all           # 删所有可清理的
```

`cleanup` 默认只列。有未提交改动的一律保留，除非显式 `--force`。worktree 删除后分支保留，commit 不会丢。

3. **经验沉淀只写调度层**：并发度设太高导致等锁超时、brief 漏了 BENCH_LOCK、独立性判错导致合并冲突。具体的代码坑由各棵树的 dev 在自己的收尾里产出，fleet 汇总时去重呈现，不重复采集。

## 失败处理

| 现象 | 处置 |
|---|---|
| 主工作树不干净 | 停止，要求 stash 或提交。不在脏树上建树 |
| 缺 `go.mod` | 拒绝整批，说明 TS/JS 未验证 |
| 需求间文件重叠 | 列出重叠路径，要求改串行或确认风险 |
| 两枝都要改同一台账文件 | 受理阶段就 `--shared` 登记 + brief 写死解冲突规则，不要留到合并 |
| worktree 路径已被占用 | `init` 报错并回滚本次新建的，不碰别人的树 |
| 分支已存在且被别处 checkout | `init` 报错，让用户先处理那个 worktree |
| 等 bench 锁超时 | 该需求 bench FAIL，其余继续。不要提高并发度硬扛 |
| 子代理撞轮次上限（提交之后被截断） | `verify` 验产物；提交与报告齐判 `done`，不重启 |
| 子代理中断（无产物） | 标 `stalled`，新起子代理重启 1 次 |
| 需求失败 | 隔离，其余继续，汇总标注 |
| 全仓扫描判据报出多份副本 | `.skillforge/` 加进该判据的跳过名单（与 node_modules 同档），单独提交，不并进 merge commit |
| 合并冲突 | 不自动解，给顺序建议，交给人 |

## 反模式

- 让多个 worktree 同时 bench，或 prompt 里漏写 `BENCH_LOCK`。
- 需求之间有依赖还并行；或把"同一张表的两个字段"当成独立需求。
- 只按代码文件判独立：三枝代码零交集，但都要改 `docs/已知缺陷.md`，合并照样撞。
- 把子代理的聊天摘要被截断当失败重启，重烧一遍已完成的轮次。
- 目标仓库有全仓遍历判据，却没把 `.skillforge/` 加进跳过名单，让同一段代码被报三遍。
- 自动 merge、push、删 worktree。
- 用 fleet 跑单需求。
- 把 TS/JS 项目塞进来。
- 主树脏着就开始。
- 用子代理的聊天摘要代替 `.dev/REPORT.md` 做判定。
- 并发度设成 8 期待更快：bench 串行会把有效并行度压回接近 1，其余阶段再并行也补不回来。

## 与其他技能的关系

| 技能 | 关系 |
|---|---|
| `dev` | 每棵 worktree 内执行一次，fleet 不改它、不替它做设计或判定 |
| `go-gate` | 提供 `BENCH_LOCK` 互斥；fleet 只负责把变量传下去 |
| `arena` | 同一任务的多个方案竞技，选一个作基版；fleet 是多个不同任务并行 |
| `swarm` | 同一任务的多切片扇出覆盖；fleet 是任务级并行 |
| `route` / worktree-cleanup | 清理思路同源；`fleet.sh cleanup` 已覆盖本场景 |
| `reflect` | 需要系统性复盘或产出新技能时用它，fleet 只记录调度层踩坑 |
