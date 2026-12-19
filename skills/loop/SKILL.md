---
name: loop
display_name: "迭代账本（Loop）"
description: "迭代账本与判定引擎：记录每轮指标、按 epsilon 判 keep 或 revert、执行回滚、账本不变量审计、基准漂移检测与确定性停止条件（含震荡检测）。当用户说「把这几轮指标记下来」「这版要不要回滚」「循环什么时候该停」「基线是多少」时使用。不负责跑验证（build/test/bench 交给 go-gate），也不写业务代码。"
user-invocable: true
---

# loop — 迭代账本与判定引擎

一句话定位：**它不知道你的代码怎么跑，只知道这版比历史最好的是好了还是差了，该不该留、还继续吗——而且账本本身可审计。**

## 为什么单独拆出来

原先把「跑门禁」「算中位数」「判定」「回滚」写在一个脚本里，结果是**换语言就得重写整套判定逻辑**。拆开后：

| 层 | 技能 | 负责 | 不负责 |
|---|---|---|---|
| 验证 | `go-gate` | build/vet/test/race/lint/bench，输出 JSON 与退出码 | 不判定要不要保留 |
| 判定 | `loop`（本技能） | 记录、epsilon 比较、keep/revert、审计、停止条件 | 不知道 Go 是什么 |
| 编排 | `dev` | 决定调谁、调几次、失败怎么办 | 不自己算指标 |

因此非 Go 项目也能用：度量脚本只需打印 `METRIC 名=值` 行，用 `loop metric` 抽值喂给 `loop record` 即可（见下文"任意语言接入"）。

## 四条不可让渡的规则

1. **无度量不得出性能结论。** 指标为 `NA` 时判定一律 `KEEP`（功能性改动），但报告里必须写明"性能结论不成立"。把"没测"写成"没变差"是本领域最常见的造假。
2. **非数值指标必须报错，不得当成 0。** `decide 79.5.0` 返回 `INVALID` 且 rc=2。若静默按 0 处理，会把解析失败伪装成通过——这是最危险的一类假绿。
3. **回滚保留账本与过程资产。** `revert` 用 `git reset --hard` + `git clean -qfd -e .dev -e .arch.json -e tasks`：代码回到上一个 keep，账本、全局契约、设计文档都不丢。这三样在首轮 keep 之前尚未入库，普通 `git clean -fd` 会把它们当垃圾删掉，下一轮只能从零开始。额外要保留的路径写进 `.dev/revert-keep`（一行一个相对路径）。回滚前检查 `git status --short` 和未跟踪文件；该命令会清除当前项目里所有未提交跟踪改动及未保留的未跟踪文件，只继续时确认这些都属于本轮实验。开始循环前先隔离或保存其它工作。
4. **写入账本前过审计。** keep 必须真的改善、轮次必须连续、非 keep 行不得带 commit——违反不变量的记录被拒绝写入，而不是污染账本后再靠人眼发现。审计把"手工编辑 results.tsv 修正结论"从文档禁忌变成机器强制。

## 指导原则（参考 `principles` 技能）

`loop` 的判定纪律与 `principles` 技能这些条目直接对应，不重复展开：

- **基准漂移 / 性能数字**：`explain-the-number`（先写决策与噪声地板，再信数字）、`prove-it-works`（核对真实产物）。
- **每轮 keep/revert**：`sequence-verifiable-units`（单元可验证、未绿不前进）、`subtract-before-you-add`（先减后加）。
- **审计不变量**：`test-behavior-not-implementation`（断言行为契约）、`make-operations-idempotent`（记录操作幂等、可重跑）。
- **停止 / 震荡**：`outcome-oriented-execution`（向可验证终态收敛）。

需要某条的展开说明时，读 `principles` 技能对应条目。

## 用法

```bash
LOOP=/path/to/skills/loop/scripts/loop.sh

# 1) 初始化（生成 .dev/loop.conf，不覆盖已有）
bash $LOOP init

# 2) 写基线（指标由 gate 提供；无 benchmark 传 NA）
#    若配置了 MEASURE_CMD/MEASURE_FILES，此处同时锁定基准指纹（drift 检测起点）
bash $LOOP baseline 49.01          # 或 baseline NA

# 3) 每轮：先跑验证拿指标，再判定。指标名须与 loop.conf 的 METRIC_NAME 一致
M=$(bash /path/to/go-gate/scripts/gate.sh --json --bench --metric-line --metric-name=ns_per_op \
      | bash $LOOP metric --name=ns_per_op 2>/dev/null || echo NA)
V=$(bash $LOOP decide "$M" --goal=perf)   # KEEP | REVERT | INVALID | BASELINE
case "$V" in
  KEEP)   bash $LOOP keep "$ROUND" "$M" "本轮假设" perf \
            --hyp="strings.Join 替换手写拼接" --next="试 bufio 复用" ;;
  REVERT) bash $LOOP revert
          bash $LOOP record "$ROUND" revert "$M" PASS perf "本轮描述" \
            --hyp="扩大缓冲区能降延迟" --rollback="延迟不降反升 1%，方向错误" ;;
  INVALID) echo "指标解析失败，停止" >&2; exit 2 ;;
  BASELINE) echo "账本未建基线，先跑 loop baseline" >&2; exit 2 ;;   # 不是判决
esac

# 门禁失败时不要调 decide，当场记账；STOP:gate_failures 读的就是这些行
bash $LOOP record "$ROUND" gatefail NA FAIL perf "门禁红：build 失败" \
  --hyp="..." --rollback="方向错误，放弃"


# 4) 每轮按脚本判定是否继续；不要为可逆实验强制打断用户
bash $LOOP next   # CONTINUE 3 | STOP:max_rounds | STOP:doom_loop | ...
```

只有用户没有授权连续执行，或下一步涉及不可逆外部动作时才询问是否继续。已获授权的循环直接按 `next` 的确定性停止令牌推进，避免每轮等待一次人工回复。

示例里的 `|| echo NA` 只适用于"本轮确实没有度量"：报错写"可用指标: 无"时按 NA 继续。若报错列出**别的指标名**，说明名字配置漂移了，要按 `INVALID` 停止，不能临时改个名字重试——那会把一个指标的数据安到另一个指标名下。

`--goal` 决定持平时的处置：`perf` 轮持平算没达成（回滚），`feature`/`coverage`/`robustness` 轮持平正常保留（默认）。

## ASI：回滚后唯一存活的记忆

`keep`/`record` 支持三个可选标志，写入账本第 9 列（`asi`）：

| 标志 | 含义 | 什么时候给 |
|---|---|---|
| `--hyp=` | 本轮假设（一句话，可证伪） | 每轮都给 |
| `--next=` | 给下一轮的提示 | 有明确下一步时 |
| `--rollback=` | 为什么放弃这个方向 | revert / gatefail 行 |

代码会被回滚，但"为什么放弃"写在账本里存活下来。下一轮选假设前先读它（`report` 的"弃用方向与理由"一节自动汇总）。震荡检测也优先读 `--hyp`。

## 账本审计（不变量）

`keep`/`record` **写入前**校验整本账本加上候选行；`loop audit` 可随时单独校验。不变量：

| 不变量 | 含义 |
|---|---|
| `event_order` | 非基线行轮次必须连续；允许同轮重记（门禁失败后重试同一轮），倒退与跳号拒绝 |
| `no_baseline` | iter≥1 的行不得先于基线出现（iter=0 的 round-0 修复行豁免） |
| `keep_without_improvement` | `perf` 轮的 keep 指标必须优于保留最优（epsilon 感知；feature 轮豁免——功能性收益不受指标约束） |
| `metric_format` | keep 行指标非数值即拒绝（NA/SKIP 豁免） |
| `discarded_improvement` | gate=PASS 却丢弃了超出 epsilon 的真实改善 → 拒绝；gatefail（守门失败）豁免 |
| `commit_field` | keep 行必须带 commit；非 keep 行不得带 commit（8 列旧账本豁免） |

审计拒绝时 `keep` 不产生 git commit——账本脏了比少一轮实验严重得多。绕过审计：`loop.conf` 设 `AUDIT_BYPASS=1`（不推荐；等于放弃"记录即证据"）。

## 基准漂移检测（drift）

`loop.conf` 配置后，`baseline` 会锁定基准指纹（`cksum`），之后每轮 `decide`/`keep`/`record` 自动比对：

```bash
# loop.conf
MEASURE_CMD="go test -bench=. -run=^$"   # 产生指标的命令
MEASURE_FILES="concat_bench_test.go"      # 基准相关源文件（内容变化视为漂移）
```

- 指纹不一致 → stderr 警告"新旧指标不可比"，不阻断（是否开新段由编排层决定）。
- 显式检查：`loop drift`（输出 `OK` / `DRIFT` / `NOTRACK`，DRIFT 时 rc=1）。
- 有意变更基准：`loop drift --set` 重新锁定；或重记 `baseline` 开新段。
- **中途改基准再比数字 = 造假。** drift 警告出现后，先处理漂移再谈结论。

## 停止条件（`next` 的确定性输出）

按序检查，命中即返回，不再让模型自行判断：

```
STOP:target         最优值已达 METRIC_TARGET（lower: 值 ≤ 目标；higher: 值 ≥ 目标）
STOP:no_improve     连续 MAX_NO_IMPROVE 轮 revert（默认 2，方向耗尽或噪声区）
STOP:gate_failures  连续 MAX_GATE_FAILURES 轮 gatefail（默认 3，假设方向错误）
STOP:doom_loop      窗口内同一假设原文重复（原地打转或 A→B→A 震荡），换结构性方向
STOP:max_rounds     已用轮次达到 MAX_ITERATIONS（默认 5）
CONTINUE <n>        可继续，下一轮编号为 n
```

**"连续"是严格的尾部连续**：中间插入一次 keep 就重新计数。**震荡检测**读最近 6 个非 keep 行的假设（优先 `--hyp`，回退 note），同一假设出现两次即触发——所以假设描述要具体，"又调了下参数"这种通用 note 连续出现会误触发。详细原因走 stderr，stdout 只输出停止令牌。

## 任意语言接入（METRIC 协议）

度量脚本只负责往 stdout 打 `METRIC 名=值` 行，抽值交给 `loop metric`：

```bash
M=$(bash my_measure.sh | bash $LOOP metric)             # 取 METRIC_NAME 指定的指标
M=$(bash my_measure.sh | bash $LOOP metric --name=p99)  # 或显式指定
```

- 找不到对应行 → rc=2 并列出可用指标名，**不会静默给 0**。
- 同名多行取最后一行；`Windows` 输出自带 `\r` 会被清理。

## 迭代钩子（可选）

`.dev/hooks/after.sh` 在每次 `keep`/`record` 记账后运行：fail-open（失败不阻断，rc 记入提示），stdout 作为 `after_steer` 回给调用方。用于 agent 不该自己做的事：通知、防打转、试验日志。钩子应尽快退出（<30s）。 它属于本机 .dev/ 运行状态，默认随整目录忽略；需要团队共享的规则或脚本必须放到仓库根的 scripts/、AGENTS.md 或 CI，不要把 .dev/hooks 当成项目契约。

协议：环境变量 `LOOP_EVENT`（keep/record）、`LOOP_ITER`、`LOOP_VERDICT`、`LOOP_METRIC`、`LOOP_GOAL`、`LOOP_NOTE`、`LOOP_HYPOTHESIS`、`LOOP_NEXT_HINT`、`LOOP_ROLLBACK`、`LOOP_BEST`、`LOOP_ROUNDS_DONE`、`LOOP_STATE_DIR`、`LOOP_PROJECT`。

现成示例在 skills/loop/hooks-examples/（anti-thrash 防打转提示、macos-notify 系统通知、learnings-journal 试验日志）：复制到被管仓库的 .dev/hooks/after.sh 即生效。钩子是本机过程资产，按项目需要复制即可，不要求提交到版本控制。

## 判定矩阵

| 情况 | 输出 | 理由 |
|---|---|---|
| 指标非数值（`loop metric` 报错 / 指标名漂移） | `INVALID`（rc=2） | 最高优先级：拒绝把解析失败当成结论。报错里列出**别的**指标名时更要停——改名重试等于把 A 指标的数据安到 B 名下 |
| 账本还没有 baseline 行 | `BASELINE` | 第一轮需先建立基线；`baseline NA` 是合法基线，不触发此行 |
| 指标 = `NA`/`SKIP` | `KEEP` | 无度量时性能结论不成立，去留交给门禁 |
| 有 baseline 行但无数值最优（baseline=NA） | `KEEP` | 没有可比对象，既不算改善也不算退化；不谈性能提升 |
| 最优值已达 `METRIC_TARGET` | `KEEP` | 优先于 epsilon，`lower` / `higher` 两个方向都判——达标即达标，与"比上一轮快了多少"无关 |
| 改善 ≥ epsilon | `KEEP` | 达到可归因门槛 |
| 改善 < epsilon 且 `--goal=perf` | `REVERT` | 噪声不算成绩 |
| 改善 < epsilon 且非 perf | `KEEP` | 功能性收益不应因"没变快"被丢弃 |
| 劣于最优 | `REVERT` | 退化不保留，除非用户显式要求 |

表内顺序即判定优先级，与 `loop.sh` 的 `decide` 分支一一对应；改实现必须同步改这张表，否则调用方会照错的顺序理解结果。

## 状态文件

```
.dev/
├── .gitignore       init 生成：整目录忽略（含自身）
├── loop.conf        判定参数（本机生成，gitignore；要共享判据写 AGENTS.md）
├── results.tsv      每轮记录（gitignore）
├── measure.cksum    基准指纹（gitignore，由 baseline/drift --set 写入）
├── hooks/after.sh   迭代钩子（可选，本机文件）
├── learnings.md     试验日志（钩子产出，本机文件）
├── revert-keep      额外保留路径（可选，一行一个相对路径）
├── REPORT.md        人读报告（gitignore）
└── gate/<ts>/       门禁日志（由 gate 写入，gitignore）
```

`init` 写入的 `.dev/.gitignore` 忽略整目录（含它自己），这样 `keep` 里的 `git add -A` 不会把 `smell.md`、`intra-before.txt`、门禁日志、甚至 `.dev/.gitignore` 本身误提交成团队约定。判据确实要共享时写进项目 `AGENTS.md`。

`results.tsv` 列：`iter / verdict / metric / delta_pct / gate / goal / note / ts / asi / commit`。`iter=0` 为基线；`asi` 是 `hyp=..|next=..|rollback=..` 编码；`commit` 仅 keep 行有（短 hash）。8 列旧格式行可被审计兼容读取。

## 反模式

- 用 `decide` 的输出替代门禁。判定只在门禁 pass 之后进行一次；门禁失败时**不要**调 `decide`，直接记 `gatefail`。
- 为了"让结果好看"降低 `METRIC_EPSILON_PCT`。epsilon 的作用就是挡住噪声，调它等于自欺。
- 指标抖动时改 `BENCH_RUNS` 之外的东西。正确做法是增加重复次数取中位数，而不是放宽判据。
- 把 `MAX_ITERATIONS` 调大来"多试几次"。轮数不是收敛手段，判据才是。
- 手工编辑 `results.tsv` 修正结论。审计会拒绝与历史矛盾的写入；绕过审计（AUDIT_BYPASS=1）等于宣布记录不再是证据。
- **revert 后不带 `--rollback` 就 record。** 弃用理由是唯一能在回滚后存活的记忆，丢了它下一轮就会重蹈覆辙。
- **基准变了却不 `drift --set` 也不重记 baseline，继续比数字。** 那是在拿两把尺子量出来的数比大小。
- 假设描述写"再试一下""调参数"。震荡检测按原文判重，通用措辞要么漏检真打转、要么误伤正常轮次。

## 与 `dev` 的关系

`dev` 的阶段 6（判定与结算）与"停止条件"两节直接调用本技能，不再由模型自由判断。`dev` 负责说明本轮假设与目标，`loop` 只回答三个问题：留不留、为什么不要（rollback）、还继续吗。
