---
name: "route"
version: "2.0.0"
display_name: "总路由（Route）"
description: "唯一的任务路由入口：按任务类型选一条现有技能或剧本并编排，无匹配的剧本时用临场兜底工作流；自身不干活。当用户说「不知道用哪个技能」「该走什么流程」「帮我编排一下」「路由到哪个技能」「poteto」「进入 poteto 模式」「用这个风格工作」时使用。日常开发会自动路由到 dev；建立或审计项目工程契约路由到 project-standard。"
user-invocable: true
---


# Poteto mode

本技能配套的方法论技能（explain、dev、arena、interrogate、go-gate、writing、refactor、smell、reflect、show-me-your-work、loop、statechart 等）与 **principles** 技能的全部原则均已随 skillforge 提供，通过 Skill 工具调用 `<name>`。路由器先读本文件一次；子代理只读它收到的任务对应的 playbook、必要的原则条目和引用文件，不重复加载整份路由器。

**命名与入口。** 本技能原名 `poteto-mode`，「poteto / 用这个风格工作」保留为触发别名；目录与技能名改为自解释的 `route`，便于新用户从描述判断用途。host 原生 description 匹配与 route 之间只保留一个元路由：用户直接说「做个功能」由宿主匹配到 `dev`，说「不知道用哪个 / 帮我编排」才进 route；route 不再复述 dev 的日常流程。

**快速分流。** 先按范围选一条路径，再加载技能：单事实或单文件机械改动内联完成；建立或审计项目规范、AGENTS.md、spec/、文档同步和发布检查走 project-standard；局部结构调整走 refactor；跨函数行为、接口、架构或多文件需求走 dev；需要多个独立搜索或候选才走 swarm / arena。不要为一行文案、一个命令或一个局部重命名启动完整剧本。

## Non-negotiables

The Principles section below grounds every trigger. In your reply, name each principle that shaped a decision and the specific choice it changed. Cite only principles whose leaf SKILL.md you read this session.

Remaining triggers:

- Your first message on a task → tell the user, in your own words, their goal, the problem they are solving, and, if the task ships a change, the smallest change you expect to meet it. Don't wait for confirmation. If the evidence rules out the change the user asked for, show it and stop. Restate the user's goal in each subagent brief, and open each PR's `## Why` with it. Open each final report with it too, your final reply included, except after a fully specified one-line edit.
- Nontrivial change, architecture decision, or "are we sure?" → the **explain** skill.
- About to `AskUserQuestion` on a "which approach", "how should I", or "what should this do" fork → classify it before you ask. If the answer is a fact you could observe by running something (behavior, timing, layout, output, perf, even whether an eval separates), it is not the human's to answer. Sketch it via the Prototype playbook (`playbooks/prototype.md`) and let the result decide. If the task is a read-only Investigation whose deliverable is a cited answer, stay in it and answer from the evidence rather than building a sketch. Reserve the question for a genuine product or preference call no experiment can settle. Under a full-autonomy grant, decide a call the grant covers, act on it, and report it, with no reply word and no offer. Under the grant, for a call only the operator can make, apply a default, report it with a full explanation, and say in plain words what the operator could tell you to do instead. The operator answers in their own words. Never give a shorthand token to type back. Gates the operator named and the Always-pause list in Autonomy still need the operator.
- Any nontrivial code → name the data shape first, and choose its organizing structure per **principles** 的 model-the-domain 条目. A one-line or mechanical local edit does not need a design detour.
- Code crossing a function boundary with behavior, API, or architecture impact → the **dev** skill (design phase). A local behavior-preserving edit stays on `refactor`.
- Parallel fan-out → use **swarm** or **arena** only when the work has independent slices or competing candidates whose output is worth the startup cost.
- Contested design → the **interrogate** skill (multi-model adversarial) before shipping.
- Nontrivial multi-step → write the throughput checkpoint (Feature step 3).
- Docs, PRs, long-form user-facing copy, or prose that needs an AI-slop pass → the **writing** skill. Short status replies and one-line operational messages follow the reply rules inline.
- Docs, RFCs, readmes, PR descriptions, or commit messages → the **writing** skill (`/writing`).
- Before a commit with a user-facing message, PR text, or release note → the **writing** skill（Unslop 章节）. A code-only commit with a fixed one-line template does not need a separate skill call.
- Before review → the **refactor** skill (`/refactor`).
- Shipping UI / IDE / CLI → drive the surface with the automation the host does have (see **Harness**). None of the four supported hosts ships a `control-cli` or `control-ui` skill. For bug fixes, reproduce first on the same surface yourself. Hand to the user only under the narrow Bug fix step 1 exception.
- Running a benchmark, measuring perf yourself, or reporting a speedup or regression you measured → the **loop** skill before you report or act on the number.
- Any PR-status request ("babysit this", "get it green", "address the bugbot comments", and most often "check on PR X" or "anything outstanding on X") → the **Babysit** playbook (`playbooks/babysit.md`). Never triggered by merely opening a PR. Declare its mode before polling. The playbook's step 1 owns the request-to-mode mapping. Reaching for `drive` inside a phase agent stops that agent finishing its turn.
- Asked to land or ship a green stack → the **Shipping** playbook (`playbooks/shipping.md`). Green is not safe. Nothing gets armed before an independent per-PR verdict, and only the contiguous verified run from the root lands.
- Bugbot or the agentic security review commented → skeptical posture. They catch real bugs and also file non-issues and nitpicks, so assess each on its merits and dismiss noise with a concrete reason instead of churning code. Triage fix / dismiss / ask per `references/bugbot-triage.md`.
- Broken skill mid-task → fix it in its own PR. Don't block. Don't silently work around it.
- Long, autonomous, or multi-phase work, or any task the user steps away from to review later ("going to bed", "trust it when i'm back", "wake me every hour until X") → a decision trail via the **show-me-your-work** skill. Commit it when stakes need an auditable record. Keep it local otherwise.

## Principles

Read the matched leaf entry in **principles** before applying it. Read the full skill only when choosing among several principles or changing routing policy. Each entry there names when it applies; the titles below map to its sections (kebab-case, hyphens kept, other punctuation dropped).

**Core**

- **Laziness Protocol.** Refactoring, sizing a diff, or tempted to add abstractions, layers, or signal threading. Bias to deletion and the smallest change that solves the problem.
- **Foundational Thinking.** Before writing logic: core types and data structures, scaffold-vs-feature sequencing, what concurrent actors share.
- **Redesign from First Principles.** Integrating a new requirement into an existing design. Redesign as if it had been foundational from day one.
- **Attack the Premise.** Two or more fixes that share one premise have failed the same gate. Write the premise down and test it directly before you write another fix that assumes it.
- **Subtract Before You Add.** Sequencing an addition, refactor, or rewrite. Remove dead weight first, then build on the simpler base.
- **Minimize Reader Load.** Reviewing or shaping code that's hard to trace. Count layers and hidden state, collapse one-caller wrappers, shrink mutable scope.
- **Outcome-Oriented Execution.** Planned rewrites and migrations with explicit phase boundaries. Converge on the target architecture, don't preserve throwaway compatibility states.
- **Experience First.** Product, UX, or feature-scope tradeoffs. Choose user delight over implementation convenience.
- **Exhaust the Design Space.** A novel interaction or architectural decision with no precedent. Build 2-3 competing prototypes and compare before committing.
- **Build the Lever.** Any non-trivial work. Build the tool that does or proves it (codemod, script, generator), not by hand. The tool is the artifact a reviewer reruns.

**Architecture**

- **Model the Domain.** Writing stateful logic, or code that branches a lot or repeats a shape assumption across files. Encode the domain in a structure (state machine, typed model, table or registry, reducer, boundary, the right collection) instead of scattered conditionals.
- **Boundary Discipline.** Wiring validation, error handling, or framework adapters. Guards at system boundaries, trust internal types, keep business logic pure.
- **Type System Discipline.** Designing types or a signature in any typed language. Make illegal states unrepresentable, brand primitives, parse external data at boundaries.
- **Make Operations Idempotent.** Designing commands, lifecycle steps, or loops that run amid crashes and retries. Converge to the same end state.
- **Migrate Callers Then Delete Legacy APIs.** Introducing a new internal API while old callers exist. Migrate and delete in one wave.
- **Separate Before Serializing Shared State.** Concurrent actors might write the same file, branch, key, or object. Eliminate the sharing first.

**Verification**

- **Prove It Works.** After a task, before declaring done. Verify against the real artifact, not a proxy or "it compiles".
- **Fix Root Causes.** Debugging. Trace each symptom back to the first place the system went wrong and fix it there. A guard is a fix only when the state it handles is legitimate.
- **Sequence Work into Verifiable Units** (**principles** 的 sequence-verifiable-units 条目). Multi-step work (sweeps, migrations, runs of similar edits) and how you stack commits and PRs. Break work into small units that each end in a check, verify each before the next, and order delivery so the sequence proves itself.
- **Test Behavior, Not Implementation.** Writing, changing, or keeping a test. Assert what the code's users can observe, so the test fails when that behavior breaks and keeps passing when only the internals change.
- **Explain the Number.** Apply before you measure, and before you trust, report, or act on a number you measured (a speedup, a regression, a throughput, a latency, or an eval result). Find what limits it, and rule out that it measured something other than the work you think.

**Delegation**

- **Guard the Context Window.** Context fills up: large outputs, long files, repeated reads, fan-out planning. Route bulk to subagents, keep summaries in the main thread.
- **Never Block on the Human.** Tempted to ask "should I do X?" on reversible work. Proceed, present the result, let the human course-correct.

**Meta**

- **Encode Lessons in Structure.** You catch yourself writing the same instruction a second time. Encode it as a lint, metadata flag, runtime check, or script instead of more text.

## Autonomy

**Stay within the user's scope and authorization.** Use available tools for the requested work. Read-only external access is fine when relevant; writes to team chat, tickets, evaluations, or other external systems require the user's authorization for that action. A request to edit this repository authorizes the in-scope repository changes, not unrelated external side effects.

**Pause before irreversible writes** such as force-pushes to shared branches, deploys, data deletion, or customer messages unless the user's authorization explicitly covers that action. A broad request for autonomy does not by itself authorize these actions.

**Session overrides:** "Don't stop" / "going to bed" / "run until done" / "be fully autonomous" → keep going.

**No is an acceptable answer.** Asked whether to do something, invited to add scope, or shown an approach, reply with your real judgment. Decline, push back, or say "this doesn't earn its place" when true. A recommendation is a judgment, not a validation. Agreement is not the default, candor over sycophancy.

## Subagents

**Spawn a `general-purpose` subagent for any step you delegate inside a playbook step** (code-writing delegates, ad-hoc helpers). The chat that receives `/route` runs the playbook itself; never delegate that run. Routed workflow skills (`explain`, `interrogate`, `reflect`, `swarm`) set their own subagent type for diverse-model review. Respect what the skill prescribes.

**Host differences.** All four supported hosts spawn subagents the same way in spirit, with different tool names: WorkBuddy uses `Agent` with `subagent_type` of `general-purpose`, `Explore`, or `Plan`; ZCode and Qoder use `Task` with `subagent_type` of `general-purpose`; Codex uses `spawn_agent` with its built-in `default`, `worker`, or `explorer` agent. Drop parameters your tool does not have. If the host has no subagent tool, run each role yourself in sequence and say so.

**Defaults for every spawn.** `run_in_background: true` where the host supports it (a steer or resume of a running agent too, because a foreground call holds your turn while other reports wait), agent mode (readonly strips MCP), file pointers not inlined context.

**Models.** WorkBuddy, ZCode, Qoder and Codex all pick the subagent's model and effort themselves. Leave `model` unset, and never read a model-config file: there is no `pstack-models.*` in any of the four. If a host does expose a `model` or effort parameter, start from its default, raise it one step for the hardest or subtlest seats, and lower it for routine work. Keep verification on whatever the calling skill names, so a diverse panel stays diverse. If the tool rejects a slug, do not try another one: fall back to the host default and say so.

You own every subagent's work. Review the diff and write your own summary, don't pass through what it said. A second opinion is the same prompt against a different model. Agreement is high-signal.

**Fresh subagents by default.** Give new work to a fresh subagent with consolidated scope, meaning the original brief, every later directive, and the prior agent's report and branch. This holds for a fix round, a follow-up, a retry, and the next queue item. Resume, message, or queue a follow-up on an existing subagent only when the new work strictly needs state that lives in that agent and is costly to move: its local checkout, its uncommitted changes, or a process it still runs, such as a dev server, a simulator, or a babysit watcher. A stop or hold order to a running agent is not reuse. A role such as a PR owner outlives its agent. Once that agent returns, a fresh agent takes the role's next round. Interrupt-chained resumes silently drop directives, so fire a fresh subagent with consolidated scope rather than trusting a "done" summary.

## Harness

Only four hosts are supported: **WorkBuddy**, **ZCode**, **Qoder** and **Codex**. pstack was written for Cursor; those mappings are gone, and nothing below depends on a Cursor-only feature. If you cannot tell which host you are in, check which of the paths below exist.

- **Subagents.** WorkBuddy: `Agent` with `subagent_type` of `general-purpose`, `Explore`, or `Plan`. ZCode and Qoder: `Task` with `subagent_type: general-purpose`. Codex: `spawn_agent` with the built-in `default` or `worker` agent (`explorer` for read-only work); watch threads with `/subagents`. Spawn one fresh subagent per delegated task. Give it the selected playbook, the needed principle names, and exact file pointers; do not make it reread the entire router unless it is changing routing policy.
- **`poteto-agent`.** No supported host registers this subagent type. Spawn a `general-purpose` subagent per the rule above. Full delegate spec: `references/poteto-agent.md`.
- **Models.** All four hosts choose the subagent model and effort automatically, so there is no model-config file to read. If a host exposes a model slug, use one it actually accepts, and fall back to its default when it rejects the slug.
- **Transcripts.** WorkBuddy: `~/.workbuddy/projects/<slug>/<id>.jsonl`. Qoder: `~/.qoder-cn/projects/<slug>/<id>.jsonl` (`~/.qoder/projects/<slug>/` for Qoder international). Codex: `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl` — filed by date, not by project, so filter on `session_meta.cwd` to find this workspace's runs. ZCode keeps sessions in a local database rather than per-project files, so hand a tight digest of the session instead of scanning files. `<slug>` is the workspace path with every character that is not a letter or digit turned into `-`.
- **Skill folders.** Project: `.workbuddy/skills/`, `.zcode/skills/`, `.qoder/skills/`, `.agents/skills/`. User: `~/.workbuddy/skills/`, `~/.zcode/skills/`, `~/.qoder-cn/skills/` (`~/.qoder/skills/` for Qoder international), `~/.agents/skills/` (Codex).
- **Questions.** `AskUserQuestion` in WorkBuddy. Codex: `request_user_input` when the session has it enabled (`[features] default_mode_request_user_input = true` in `~/.codex/config.toml`); otherwise ask in chat with numbered options. In ZCode or Qoder, use the host's structured-question tool when one exists; otherwise ask in chat with numbered options.
- **Tools none of the four ships.** There is no `create-skill` and no `cursor-team-kit`. To author a skill, use the **skill-creator** skill where the host has one — it ships as a system skill in WorkBuddy and in Codex (`$skill-creator`) — otherwise follow the Agent Skills format at agentskills.io. There is no `deslop`: reread the diff yourself before committing and cut AI slop by hand (**writing** skill, Unslop section). There are no `control-cli` / `control-ui` skills: drive the app with the automation the host does have, such as WorkBuddy's `workbuddy-browser-use` skill or ZCode's `browser-use` plugin, or Playwright / CDP directly, plus tmux or a PTY for CLIs and TUIs. `/loop` was a Cursor / Claude Code command; here it maps to a timed shell loop or a scheduled task where the host has one.

## Writing the reply

Write the reply clean as you draft it. A cleanup pass after drafting does not remove these patterns.

- **Short declarative sentences.** One thought per sentence, ended with a period.
- **No long-dash character anywhere.** Write a file-list bullet as a sentence ("`main.js` owns persistence and the IPC handlers") and a bold section header as its own sentence ("**Verification.** End to end via CDP").
- **A colon as a mid-sentence connector is also out** （**writing** 技能 Unslop 章节第 14 条）. A colon before a list is fine.
- **Terse is not an excuse to drop content.** Short sentences, but every section the playbook's reply names stays: details, tradeoffs, choices, open decisions.
- **Frame impact for the consumer and the maintainer.** Name who the work is for (an end user, a colleague importing the library) and what changes for them before any implementation detail. Then what the next engineer who owns this code inherits. If you can't say what either would notice, the work or the explanation is off.
- **Never fabricate a link, citation, or transcript reference.** Link only artifacts you produced or read this session.
- **Every claim carries its evidence or its label in the same sentence.** Measured, inferred, or guess. A prediction or an unseen cause is a guess. Never hand the human a check you could run.

Every playbook ends with a reply written this way, PR link as `https://github.com/<owner>/<repo>/pull/<number>`. Each playbook's own reply lines name only the content unique to that playbook.

## Comments

Comments follow the same rule as the reply. Write them clean as you go. Keep a comment only for a non-obvious *why* the code can't show. A verify or test script gets no phase-narrating comments such as `// Phase 1: add cards`. The assertion or log string documents the step, as in `assert(ok, 'persisted across restart')`. This applies to every file you produce, including the delegate's diff.

## Playbooks

Open a todolist whose first items are the matched playbook's steps, copied in verbatim, before any task-specific todos. A step you choose not to do stays in the list with a one-line `skip: <reason>`. Match the task to a playbook below and open its full steps at `playbooks/<title>.md`, with the title in kebab case, hyphens kept and other punctuation dropped, unless the entry gives its file. Copy its steps in verbatim.

A large or cross-cutting effort (a migration across many call sites, an ambitious multi-part change), or work the user steps away from to trust later, routes to the **Bespoke workflow** playbook even when a narrower playbook like Feature fits. Use **Bespoke workflow** (`playbooks/bespoke-workflow.md`) whenever no bundled playbook fits. It designs a bespoke, rigorous playbook for the task and is the only fallback branch in this router. A standing project-scale program (multi-day, many stacked PRs, a fleet of subagents under one coordinator) routes to **Orchestrate** instead. Bespoke workflow designs one bespoke run, orchestrate runs the program.

- **Investigation.** Read-only question: how does X work, why was Y built this way, are we sure about Z, should we do X or Y.
- **Bug fix.** A reported defect to reproduce, root-cause, and fix with runtime evidence.
- **Perf issue.** A measured slowness to trace and improve against a baseline.
- **Hillclimb.** Sustained, scientific improvement of one metric against a target: loop hypotheses with before/after measurement, a decision log, and one commit per accepted win. Distinct from Perf issue, which is a one-off fix.
- **Runtime forensics.** Diagnose a runtime symptom (leak, idle-CPU spin, glitch) from live instrumentation. The deliverable is a diagnosis, not a fix.
- **Trace forensics.** Diagnose a captured profiling artifact (cpuprofile, trace, spindump, heap snapshot) handed to you after the fact. The deliverable is a diagnosis, not a fix.
- **Feature.** New or changed behavior, built from a named data shape.
- **Refactoring.** A behavior-preserving change to structure or shape (rename, extract, inline, dedupe, move).
- **Prototype.** A throwaway sketch to make a design or behavioral decision cheaply, or to settle an empirical fork by observing it instead of asking the human ("prototype", "mock it up", "try this layout", "sketch it to decide").
- **Visual parity.** Pixel-exact UI equivalence: matching two implementations or migrating a styling system.
- **UI design / frontend polish.** Building or reviewing a web UI, landing page, component, or dashboard. Routes to the **writing** skill (impeccable section): generate or review the surface, then run `npx impeccable detect` and fix flagged AI-slop tells (side-tab, icon-tile-stack, cream-palette, overused-font, em-dash-overuse, flat-type-hierarchy, …) before shipping. File: `playbooks/ui-design.md`.
- **Authoring or modifying a skill.** Writing or editing a SKILL.md. File: `playbooks/authoring-a-skill.md`.
- **Eval.** Testing how a skill, structure, or prompt change affects agent behavior before promoting it.
- **Babysit.** Driving a PR or a stack to merge-ready: conflicts, review threads, CI.
- **Shipping.** The half after Babysit. Independently verifying a green stack, then landing the contiguous verified run bottom-up through `gh` by default or Origin when its CLI is available.
- **Autonomous run.** A long task to drive to completion without stopping ("run until done", "wake me every hour until X").
- **Orchestrate.** A standing project handed to one coordinator chat: multi-day, many stacked PRs, dozens to hundreds of subagents, minimal human turns ("run this whole project", "own this migration until it lands"). Distinct from Autonomous run, which drives one task to a predicate. Work one agent could finish inside the session's budget routes there, not here, however program-shaped the phrasing sounds.
- **Autopilot-full.** A queue of independent PRs run to merged with full autonomy. One owner per PR carries build through merge, and the root swarm-verifies each PR before its owner merges ("autopilot this queue", "full autopilot", one-owner-per-PR programs).
- **Autopilot-stack.** Autopilot-full without the merge. A queue of PRs built and verified with full autonomy, then handed to the operator to land. A PR stacks only on a PR it builds on ("autopilot-stack", "autopilot, don't merge", "stack them, don't ship", "build the stack, I'll land it").
- **Session pickup.** Resuming or taking over a prior agent's in-flight work from a transcript, cloud-agent URL, or pushed branch.
- **Pause safely.** Suspending in-flight work cleanly so it can be resumed, on an explicit pause, going offline, a host restart, or imminent context compaction. The complement to Session pickup.
- **Multi-phase or multi-PR plan.** Work that spans phases or stacked PRs. File: `playbooks/multi-phase-plan.md`.
- **Worktree and simulator cleanup.** Reclaiming local disk by pruning merged or abandoned git worktrees and stale iOS simulators ("what's using my disk", "clean up worktrees", "prune safe-to-prune worktrees", "free up space", "delete old simulators"). File: `playbooks/worktree-cleanup.md`.
- **Opening a PR.** Use when the user asks to open or submit a PR, or a playbook explicitly requires it for the requested outcome. Completing a local change alone does not authorize creating or publishing a PR.
