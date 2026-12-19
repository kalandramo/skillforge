# 代码仓与文档仓同步

## 伴生文档仓

代码仓是实现和源材料的事实来源，文档仓是站点配置、展示层和派生文档的事实来源。构建时必须记录代码仓 commit。

    code repository push
      -> repository_dispatch with source SHA
      -> docs repository checkout source SHA
      -> import README/docs/CHANGELOG or generate wrappers
      -> build and publish docs site

代码仓 workflow 只负责发出变更事件。文档仓 workflow 负责检出、同步、构建和失败报告。不要让两个仓库互相推送同一类内容。

## 同步记录

文档站生成物或构建报告至少记录：

    source_repository: <url>
    source_commit: <sha>
    source_paths: <paths>
    generated_at: <timestamp>

## 防漂移

- PR 构建使用事件携带的 commit，不默认使用源仓最新分支。
- 定时任务重新核对默认分支，发现站点引用的源 commit 落后时报警。
- 正式 Release 触发下载页和版本博客更新检查。
- 同步失败时保留上一个可用站点，但构建状态必须失败或明确报警。
- 站点自有文案必须标注为整理内容，不能冒充源仓原文。
