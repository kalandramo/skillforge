---
name: project-standard
description: "建立或审计一个项目的工程契约，维护 AGENTS.md、spec/ 规格体系、验收文档、代码与文档仓同步规则及发布检查。用于初始化新项目、补齐已有项目规范，或检查项目规范是否仍能约束开发。"
user-invocable: true
metadata:
  short-description: "项目工程契约与规格体系"
---

# 项目工程契约

这个技能维护项目的长期工程契约。它不实现业务功能，也不替代 dev 的单次开发循环。

## 入口

支持四种工作模式：

- init：检查仓库并建立项目契约。
- audit：检查现有契约、规格和文档是否互相一致。
- sync：定义或检查代码仓与文档仓的事实来源和同步链路。
- release：检查版本说明、用户文档、安装包和校验值是否来自真实发布物。

用户说“建立项目规范”“补齐 AGENTS.md”“整理 spec”“检查文档同步”时进入本技能。用户要实现一个功能时进入 dev；dev 读取本技能定义的契约，但不重新定义契约。

## 先读项目，再写规范

按顺序检查：

1. 根目录 AGENTS.md、README、docs/、CHANGELOG.md、构建脚本和 CI。
2. 语言、框架、数据库、部署方式、测试命令和发布方式。
3. 代码仓与文档仓是否分离，以及哪个仓库是各类事实的来源。先检查 git remote、仓库目录和已有 CI；不要因为当前会话只打开了一个仓库就断言不存在伴生文档仓。
4. 已实现内容、设计内容、未来计划和已废弃内容。四者必须分开标记。
5. 现有 docs/ 文件和公共文档页面的迁移关系。先生成清单，逐项等待或记录人工归属决定，不批量搬移原文。

写入前先给出项目的事实来源表。无法从仓库核验的内容标为待确认，不得补写成事实。

## 规范产物

默认建立以下结构。小项目可以省略不适用的目录，但不能把不同职责混在同一个文件里。

    AGENTS.md
    docs/
      quickstart/
      configuration/
      operations/
      reference/
      release/
    spec/
      idea/
      spec/
      acceptance/
      adr/
      logs/
      index.md

- AGENTS.md 只放跨任务稳定成立的项目宪法、边界、命令、事实来源和不可违反的规则。
- spec/idea/ 放想法、RFC 和 PRD。它们没有承诺实现。
- spec/spec/ 放已经决定实现的功能规格。
- spec/acceptance/ 放开发者和验收者使用的验收契约。每条验收标准必须有可执行的验证方式或明确的人工操作步骤。
- spec/adr/ 放架构取舍，记录选择、放弃的方案和理由。
- spec/logs/ 放需要长期保留的工作记录。原始上下文和失败尝试不能只留在聊天里；会话导出文件要先提炼决策、证据、失败原因和未决边界，再删除或加入本机忽略规则，不把整份 transcript 当作项目事实。
- docs/ 是面向用户和贡献者的交付文档，不是开发过程的临时工作区。

.dev/ 是单次 dev 运行的临时状态目录。它包含 run.json、results.tsv、门禁日志、切片和报告，默认必须加入项目根 .gitignore。不能把 .dev/ 里的临时状态误当成项目长期规格，也不能让 dev 的自动提交把它带入业务提交。

## 文件职责边界

建立或审计时，检查这些边界：

| 内容 | 唯一归属 |
| --- | --- |
| 项目使命、全局约束、事实来源 | AGENTS.md |
| 想法、RFC、PRD | spec/idea/ |
| 功能如何实现 | spec/spec/ |
| 如何证明功能完成 | spec/acceptance/ |
| 为什么选择这个架构 | spec/adr/ |
| 长期工作记忆 | spec/logs/ |
| 用户如何使用和部署 | docs/ |
| 本次运行状态和门禁日志 | .dev/ |

发现同一事实存在两份长期副本时，选择一个事实来源，另一份改为链接、生成物或明确的派生视图。不要靠提醒 Agent“记得同步”来维持两份副本。

## 开发协作契约

dev 开始前必须能找到项目的 AGENTS.md 和架构约束。设计阶段产出的功能规格写入 spec/spec/，对应验收文档写入 spec/acceptance/。代码变更和规格变更在同一轮完成；如果实现推翻了方向性决策，新增或更新 ADR，不要把理由埋在代码注释里。

dev 的临时产物必须满足：

    .dev/

如果项目已有 .gitignore，只补充缺失项并保留原有规则。写入后运行 git check-ignore -v .dev/run.json 验证规则生效。不要为了忽略 .dev/ 而忽略 spec/、AGENTS.md 或其他长期文档。

## 同步模式

代码仓和文档仓分离时，先声明同步模式：

    source_of_truth:
      code: code-repository
      public_docs: companion-docs-repository
      release: github-release
    sync:
      trigger: repository-dispatch
      ref: commit-sha
      scheduled_reconcile: true

同步链路必须能回答：

- 本次网站构建使用了代码仓哪个 commit。
- 哪些文件是直接同步，哪些是站点整理或翻译。
- Release、安装包和校验值来自哪个正式发布物。
- 同步失败时如何发现，而不是静默使用旧内容。

实现同步时优先采用可复现的白名单脚本和文档仓工作流：按事件携带的 commit SHA 检出源仓，复制 README、CHANGELOG（存在时）和 docs/**/*.md，生成带文件校验值的 manifest，再只在内容变化时提交。定时重对账作为事件通知的兜底；事件令牌缺失不得让源仓 CI 失败。初始化或审计只负责建立机制和清单，不擅自改写站点双语页面。

## 发布检查

发布前检查：

- 版本说明与实现和变更记录一致。
- 文档中的命令、配置键、路径、版本和校验值来自可核验来源。
- 未实现和计划中的功能没有写成已支持。
- 下载链接、安装包和 SHA-256 来自真实 Release。
- 用户快速上手路径能按 spec/acceptance/ 的步骤完成。

不创建虚构版本、下载地址、校验值、性能数字、用户案例或测试结果。

需要详细模板时，按需读取：

- references/artifact-model.md：文档类型和状态模型。
- references/acceptance.md：验收规格写法。
- references/sync-models.md：代码仓与文档仓同步方案。
- references/release-checklist.md：版本发布检查表。
