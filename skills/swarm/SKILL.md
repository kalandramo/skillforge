---
name: "swarm"
version: "1.0.0"
display_name: "并行扇出覆盖（Swarm）"
description: "并行多切片展开：覆盖矩阵、夹击与探索分区，避免单线盲点。当用户说「分头查」「并行覆盖一下」「多切片扫一遍」「swarm」时使用。赛马比一比 / 同题竞速 / 多候选择优用 arena；独立需求并行用 fleet。"
user-invocable: true
---

# Swarm

**共享分发约定**：并发上限（cap = max(1, min(4, cpu/2))）、超时、失败隔离、worker 结果格式与宿主差异统一见 `<skills_root>/parallel-dispatch/SKILL.md`（参考型技能，`user-invocable: false`，随安装一起挂载）。本文件只规定 swarm 特有的"搜索切片覆盖"流程。

**职责收紧**：swarm 只做切片覆盖——覆盖矩阵、夹击、探索分区。同题竞速 / race / best-of / "赛马比一比"属于同一产物的多候选竞技，归 `arena`；本技能不再提供竞速形态。

## Start

Open a todolist with one entry per phase before launching anything.

If the task has one or two light slices, run them inline and keep the coverage matrix in the main session. Fan out only when slices are independent, each needs separate repository or tool work, and the expected work exceeds worker startup and aggregation cost.

1. Frame
2. Fan out
3. Aggregate
4. Report

## Phase A: Frame

1. State the done predicate and the artifact or report the swarm must return.
2. Choose the shape. Partition into slices, race N workers on identical briefs, or mix both. For a race or mixed shape, declare `first pass`, `rank all`, or `best-of` before spawning.
3. Pick the worker model. WorkBuddy, ZCode, Qoder and Codex all choose the subagent model and effort themselves, so leave `model` unset and let every worker run on the host default. If the host exposes a `model` parameter, use one slug it accepts, and name each arm's model up front for a model race. If it rejects a slug, fall back to its default and say so.
4. Give each worker its own writable output when it writes. When workers verify or measure commits, each brief names the exact SHAs. A measurement brief also names the method (sample count, what one sample is, order). The worker records both in its result.

## Phase B: Fan out

Spawn all N workers in one message with `subagent_type: general-purpose`, `run_in_background: true` where the host supports it, and the step 3 model, left unset.

When a worker must start from a non-default pushed branch, pass `cloud_base_branch`.

**Host notes.** WorkBuddy spawns with `Agent`; ZCode and Qoder spawn with `Task`; Codex spawns with `spawn_agent` (built-in agents `explorer`, `worker`, `default`). None of the four runs workers on a cloud VM, so every worker runs locally: give each one its own worktree or output path. Keep the brief. Drop parameters your tool doesn't have. If the host has no subagent tool, run the workers yourself, one after another.

Every brief stands alone. Include the goal, scope, exact slice or race arm, how to verify, and what to report. Reports use `PASS`, `ISSUES`, or `BLOCKED` with evidence. A worker that can prove a defect reports `ISSUES` and lists every issue it can prove, not only the first.

If a worker drops out, proceed with N-1 and note it.

## Phase C: Aggregate

Read the terminal results. Drop a result that does not record the SHAs and method its brief names, and respawn that worker once. After a second miss, record a gap. A gap does not count as a pass. For coverage, every required slice needs a result. For a race, apply the selection rule declared up front. Use first pass, rank all, or best-of. Do not paste raw worker dumps.

## Phase D: Report

Return one consolidated in-chat report with a result table, issue one-liners, gaps or dropouts, and the race rule when used.
