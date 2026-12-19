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

同步缓存本身应保持可重复：如果把运行时间写入会提交的 manifest，会导致定时重对账每次都产生无意义提交。可将源提交时间用于稳定清单，把真正的构建时间放在不可提交的运行报告或 CI 元数据中。

## 防漂移

- PR 构建使用事件携带的 commit，不默认使用源仓最新分支。
- 定时任务重新核对默认分支，发现站点引用的源 commit 落后时报警。
- 定时任务是 repository_dispatch 的兜底；事件令牌缺失或事件发送失败不能让代码仓 CI 失败。
- 正式 Release 触发下载页和版本博客更新检查。
- 同步失败时保留上一个可用站点，但构建状态必须失败或明确报警。
- 站点自有文案必须标注为整理内容，不能冒充源仓原文。
- 只同步白名单文件；缺失的 CHANGELOG 或发布资产必须记录为缺失，不能用占位版本、链接或校验值补齐。
