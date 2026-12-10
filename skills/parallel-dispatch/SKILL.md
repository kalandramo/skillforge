---
name: "parallel-dispatch"
version: "1.0.0"
display_name: "并行分发约定（内部参考）"
description: "并行派发的共享约定：并发上限、超时、失败隔离、worker 结果格式与宿主差异，供 arena、swarm、fleet、interrogate 按名引用。改并发或超时规则只改这里，各技能不得再写一份。不单独承担任务。"
user-invocable: false
---

# 并行分发的共享约定

本文件是**不可触发的内部参考**，由 `arena`、`swarm`、`fleet`、`interrogate` 共同引用。它只规定"怎么派发、怎么收口"，不规定"派谁去做什么"——那是各技能自己的职责。改并发/超时/失败规则只改这里，各技能不得再写一份。

> 与 `principles` 同样是参考型技能（`user-invocable: false`）：不占触发列表，但必须随安装一起挂载，否则按名引用会断链。

## 何时用哪种并行

| 并行的东西 | 技能 | 收口方式 |
|---|---|---|
| 同一任务的多个**候选方案** | `arena` | 选基版 + 嫁接落败者长处 |
| 独立**需求**（各一个 worktree） | `fleet` | 各自交付，汇总不自动合并 |
| 同一调查的多个**搜索切片** | `swarm` | 覆盖矩阵合并；竞速/best-of 并入 arena 后，swarm 只留切片 |
| 同一改动/设计的**对抗审查者** | `interrogate` | 发现清单，不改码 |

"赛马比一比""多做几版比比"是**方案竞技**，走 `arena`，不是 swarm。

## 并发上限

```
cap = max(1, min(4, floor(cpu_count / 2)))
```

- `fleet.sh` 的 `nproc_cap()` 已实现此式，是唯一可执行来源；其余技能照此取上限，不得另写数字。
- 超过 cap 的需求分片排队，不一次性全派。
- 每个 worker 必须有**自己可写的输出**：独立 worktree、独立分支或独立输出文件。两人写同一份 state.json 仍是共享可变状态，先消除共享再谈锁（见 `principles` 的 separate-before-serializing-shared-state）。

## 超时与失败隔离

- 一次派发设一个总时限；单个 worker 超时按"掉队"处理，不无限等待。
- worker 掉队或报错 → 用 N-1 继续，并在最终报告里记 gap；**gap 不算通过**，覆盖型任务缺任何必需切片就不算完成。
- 一个 worker 失败不回滚其他 worker 的产出；汇总时逐条标注，不合并成一句"有失败"。
- 后台派发：宿主支持 `run_in_background: true` 就统一用它，避免前台调用占住回合、让其他报告排队。

## 结果格式

每个 worker 的回报必须自包含，至少含：

```
状态: PASS | ISSUES | BLOCKED
证据: <可核对的命令输出 / 文件 / SHA>
方法: <样本数、样本定义、顺序；测量类任务必填>
```

没有证据的 PASS 直接丢弃并重启该 worker 一次；第二次仍缺就记 gap。报告只汇总结论与 gap，不粘贴 worker 原始输出。

## 宿主差异

- WorkBuddy: `Agent`（`subagent_type: general-purpose`）
- ZCode / Qoder: `Task`（`subagent_type: general-purpose`）
- Codex: `spawn_agent`（built-in `default` / `worker` / `explorer`）
- 无子代理工具的宿主：按角色顺序自己跑，并在报告里说明。

模型一律交给宿主自动选，`model` 不写死 slug；宿主拒绝 slug 就退回默认并说明。
