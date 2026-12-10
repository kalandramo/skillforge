# Windows 原生执行细则（Windows 且无 bash 时按需加载）

本文件是 `dev` 在 **Windows 且 PATH 里没有 bash** 时的执行载体说明，只在命中该环境时读取，读完即卸载。其他宿主不需要打开它。

判定规则不在此重复：`decide` 优先级、`next` 检查顺序、`KEEP` 先 commit 再记账、`revert` 保留三类资产、bench 锁语义，全部以 `SKILL.md` 阶段 6 与阶段 4 的正文为准。本文件只回答**命令怎么写**——`.ps1` 是 bash 脚本的等价执行载体，不是另一套规则。

---

## 安装

Windows 用 `install.ps1`（建 Junction，改动实时同步），不要用 `install.sh`。优先 PowerShell 7.x（`pwsh`）；系统自带 5.1（`powershell.exe`）能跑但已弃用，`install.ps1` 会打印提醒但不阻断：

```powershell
winget install --id Microsoft.PowerShell -e   # 可选：装 7.x
& "<skillforge 目录>\install.ps1"
```

## 命令表

`<SR>` = skills 根目录（挂载后的 `skills/`），`<repo>` = 目标项目根。门禁命令在 `<repo>` 执行；判定命令用 `-Root` 指向 `<repo>`。

| 阶段 | 命令 | 说明 |
|---|---|---|
| 阶段 4 门禁（Go） | `pwsh -File "<SR>\dev\scripts\dev-gate.ps1" -SkillsRoot "<SR>" [-Base origin/master] [-BenchPattern '^BenchmarkX$'] [-MetricName ns_per_op] [-LockDir "<repo>\.dev\bench.lock"] [-NativeArch] [-SkipLint]` | 与 `gate.sh` 同判据；bench 3 次取中位数，输出 `METRIC <name>=<值>`；多需求并发必须传 `-LockDir`，取值即 bash 路径的 `BENCH_LOCK`（fleet 会把这个变量放进子代理 prompt——同一把锁的两个入口，路径必须一致） |
| 阶段 4 门禁（TS/JS） | `pwsh -File "<SR>\ts-gate\scripts\dev-ts-gate.ps1" -Root "<repo>" [-Base origin/master] [-Build]` | 与 `ts_gate.sh` 同判据；**原生路径没有 gate-all.ps1**，按本轮改动扩展名分别调用：改了 `.go` 跑上一行，改了 `.ts/.tsx/.js/...` 跑本行，两者都改就都跑，任一失败即失败。不可用"按项目类型择一"代替——那会漏掉混合改动 |
| 阶段 6 判定 | `pwsh -File "<SR>\dev\scripts\dev-loop.ps1" -Command decide -Metric <值> [-Goal perf] -Root "<repo>"` | 输出 `KEEP` / `REVERT` / `BASELINE` / `INVALID`（INVALID 时 exit=2） |
| 阶段 6 停止 | `pwsh -File "<SR>\dev\scripts\dev-loop.ps1" -Command next -Root "<repo>"` | 输出 `CONTINUE n` 或 `STOP:<reason>` |
| 阶段 6 记账 | `pwsh -File "<SR>\dev\scripts\dev-loop.ps1" -Command record -Iter <n> -Verdict <v> -Metric <值> [-Goal perf] [-Note '...'] [-Hyp '...'] -Root "<repo>"` | 10 列 TSV，无 BOM + LF，与 `loop.sh` 字节一致 |
| 阶段 6 回滚 | `pwsh -File "<SR>\dev\scripts\dev-loop.ps1" -Command revert -Root "<repo>"` | 只回滚代码，保留 `.dev/` / `.arch.json` / `tasks/` |
| 阶段 6 最优值 | `pwsh -File "<SR>\dev\scripts\dev-loop.ps1" -Command best -Root "<repo>"` | 含 baseline 的历史最优；空表示无可比值 |

## 两条只在原生路径存在的注意点

- **架构判定不另写。** 原生路径同样调跨平台的 `check-arch.py`，不要为 Windows 再造一套分层判定。原生判定项目（`origin=native`）不生成 `.arch.json`，改跑项目自带判定作为证据；缺 python 就在报告写"未判定分层"，不得声称架构没问题。
- **bench 锁**由 `dev-gate.ps1` 内部完成（mkdir 原子创建 + 30 分钟残留回收 + 超时判 FAIL），与 `gate.sh` 同源；不可跳过锁直接跑。

## 改判据的顺序

**先改 `gate.sh` / `loop.sh`，再同步 `.ps1`。** 反过来做等于让两份判定分叉，而分叉的那天不会有任何报错，只会出现"同一份账本两个结论"。
