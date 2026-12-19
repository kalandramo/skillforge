# 项目文档模型

## 目录职责

    spec/idea/        还没有承诺实现的想法、RFC、PRD
    spec/spec/        已经决定实现的功能规格
    spec/acceptance/  开发者和验收者使用的行为验收契约
    spec/adr/         架构决策记录
    spec/logs/        需要长期保留的工作记忆
    docs/             面向用户和贡献者的交付文档
    .dev/             单次开发运行的临时状态

## 状态

每份规格至少标明一个状态：

    status: proposed | accepted | implementing | verified | superseded

- proposed：讨论中，不能作为实现契约。
- accepted：已经决定实现，可以进入开发。
- implementing：代码正在跟随规格变化。
- verified：实现和验收均已完成。
- superseded：被新的规格或 ADR 取代，保留历史链接。

不要用文件所在目录猜测状态。状态写在 front matter 或文档开头。

## 事实来源

每个容易漂移的事实必须标明来源：

    source:
      repository: github.com/example/project
      ref: abc1234
      paths:
        - README.md
        - docs/

无法核验的内容写成“待确认”，不要写成确定事实。

## 长期记忆与临时审计

spec/logs/ 保存人类以后还需要理解的上下文、失败尝试和取舍理由。`.audit/` 或 show-me-your-work 生成的 TSV 是机械审计记录，默认是本地临时产物。二者不要互相替代。
