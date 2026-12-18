---
name: "arena"
version: "1.0.0"
display_name: "多方案竞技（Arena）"
description: "同一任务并行做多个候选方案，选一个作基版，再把落败者最强的部分嫁接进来。当用户说「多做几版比比」「几个方案挑一个」「并行试几种做法」「arena」时使用。方案已定、只需执行时用 dev。"
user-invocable: true
---

# Arena

**共享分发约定**：并发上限（cap = max(1, min(4, cpu/2))）、超时、失败隔离、worker 结果格式与宿主差异统一见 `<skills_root>/parallel-dispatch/SKILL.md`（参考型技能，`user-invocable: false`，随安装一起挂载）。本文件只规定 arena 特有的"候选方案 → 选基版 → 嫁接"流程，不再另写一套并发数字。"赛马/best-of"这类同一产物的多候选竞技也归 arena。

Open a todolist with one entry per phase (Frame, Fan out, Cross-judge, Pick, Graft, Verify) before launching anything.

**Fast arena.** When there are exactly two candidates, the rubric has at most four criteria, and the task has no security or architecture risk, skip the extra cross-judge. Score both candidates in the main session, then verify the selected base. Use the full cross-judge phase for three or more candidates, contested picks, or high-risk changes.

## Phase A: Frame

Every candidate gets the same prompt, so the prompt is the contract.

1. State the artifact each candidate is producing.
2. Derive the rubric, 3-6 concrete gradeable criteria for what success looks like on *this* task. It is the picker's tool in Phase D. Candidates only see the task.
3. Pick the runners. WorkBuddy, ZCode, Qoder and Codex all choose the subagent model and effort themselves, so leave `model` unset and give every runner the host default: diversity then has to come from the briefs, not from the slugs. If the host does expose a `model` parameter, put at least two runners on different model families when it lets you choose, and fall back to the host default when it rejects a slug. Spawn more runners when the arena covers multiple design directions. Use the same model N times when the work is generation-bound rather than judgment-sensitive.
4. Give each candidate its own output location (a git worktree where possible, otherwise `/tmp/arena-<slug>/candidate-<n>/`), per the **separate-before-serializing-shared-state** entry in the **principles** skill.

## Phase B: Fan out

Spawn all N subagents in one message with `run_in_background: true`, each with the task, the path to the shared grounding, its own output path, and instructions to produce the artifact and a short rationale naming the alternatives it considered and what it rejected.

If a candidate produces no output, proceed with N-1 and note the dropout.

## Phase C: Cross-judge

After all Phase B candidates complete, spawn one readonly judge subagent unless the fast-arena rule applies. When the host lets you choose its model, put the judge on a different model family from the parent's; when the host picks models itself, run the judge on the host default and say that the family check did not run. If the host rejects the slug you chose, fall back to the default rather than trying another one. The judge sees the rubric and the candidates by path label, scores each criterion, and recommends a base with rationale. It runs in parallel with your reading in Phase D. Don't spawn it while candidates are still writing.

## Phase D: Pick a base

Read every candidate end to end before picking. Score each against the rubric criterion by criterion, not on holistic feel, and compare with the cross-judge when Phase C ran one. Agreement on the base confirms the pick. Disagreement means one of you is biased or the rubric was ambiguous. Read both rationales before deciding.

Pick the base a future maintainer can extend most easily without breaking invariants. When two feel tied, prefer the cleaner boundary or smaller API, per the **laziness-protocol** entry in the **principles** skill.

## Phase E: Graft

Walk each losing candidate once more for what is worth porting into the base, usually one or two things per candidate, not most of it. Fold each graft in by hand, per the **redesign-from-first-principles** entry in the **principles** skill, so the result stays coherent under one mental model. Don't paste mechanically.

If the candidates converge on one shape, that is strong agreement. Note it and ship the consensus shape. No graft is needed. If they wildly diverge, Phase A was under-specified. Reframe and re-run rather than averaging the divergence.

## Phase F: Verify

Verify the synthesized artifact like any other output, per the **prove-it-works** entry in the **principles** skill. If verification finds a problem the arena missed, either Phase A was wrong (re-frame and re-run) or a candidate caught it and you missed the graft (go back to Phase E). Don't paper over it.

## Outputs

One synthesized artifact, with a short synthesis note alongside naming the base and why, the cross-judge's verdict or that Phase C skipped the judge, each graft with its source candidate, what was rejected and why, any convergence or dropouts, and the verification result.

## Boundary

All of the above is a decision made against engineering criteria — tests, benchmarks, correctness — and it ends with one shape chosen for the owner.

When the decision is not yours to make because it rests on the owner's taste (visual direction, tone, product feel), do not pick for them and call it the winner. Produce the candidates as artifacts they can open, state what each trades away, label the provenance of your own suggestions, and hand the choice back — see §4 of the `writing` skill.
