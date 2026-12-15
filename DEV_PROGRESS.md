# PLA Dashboard 开发进度

## 当前状态

当前文档对应的 GitHub 安装包为 `v1.2`，版本 `1.2 (4)`。`main` 在该版本之后已有工作区隔离、查询、导入和图片加载改进。下载入口见 [README](README.md)，面向用户的变更见 [更新日志](CHANGELOG.md)。

## 2026-12-15

- `main` 已包含定时报表导入归档与源文件清理、下载记录自适应高度、类目周报加载状态及趋势浮窗修复。相关代码提交为 `c05c053`、`61729e5` 和 `06a3b1a`。
- 已完成 macOS Debug 构建及 3 项周报读取测试。测试验证了删除原始 CSV 后仍可读取导入的数据。新版主窗口已确认显示，用户确认修改后的表现符合预期。真实 BI Data 定时任务的端到端执行尚无独立验收记录。
- 主应用和 Safari 扩展在本机以团队 `UP7Y8A6WK2` 完成过开发签名验证。提交 `eff06d9` 已将 Apple Development 显式配置限定在 Debug，公开安装包尚未重新签名、公证或发布。
- 提交 `82a3f23` 将旧分支的周趋势图样式、Liquid Glass 悬停浮窗和 BI Data 登录日检移植到 `main`。趋势图使用报表原始渠道边贡合计，表格沿用日均口径。周报加载、类目筛选、表头与冻结列、散点图、定时报表清理和下载记录详情沿用 `main` 的实现。
- 整合后的 Xcode Debug 构建和 3 项 `CategoryReportReaderTests` 通过，已确认新版主窗口显示。回归测试覆盖周报读取和归档，玻璃浮窗的实际渲染及真实 BI 账户过期后的登录复查尚未单独验收。
- 已移除干净的 `PLA_Dashboard-Weekly` 工作树。整合提交推送并确认远端收到后，删除了本地分支 `codex/category-weekly-layout` 和 `codex/category-weekly-ux`。当时本地与远端均只剩 `main`，仅有主工作树。后续 GMC 实验另存于本地 `codex/gmc-sync-followup`，暂未合入 `main`。

- 类目周报右侧加入可切最近四周的气泡图。横轴为日均消费，纵轴为绩效 ROI，面积表示日均 BI 销售额。气泡和上周虚线箭头共用弹簧插值，色板沿用左侧周趋势图。基准线按账户支持自动或自定义。
- Xcode Debug 构建及 7 项定向测试通过，已重启并确认主窗口显示。实现与验收记录见 [气泡图设计](docs/superpowers/specs/2026-12-15-category-weekly-bubble-trails-design.md) 和 [实施计划](docs/superpowers/plans/2026-12-15-category-weekly-bubble-trails.md)。

## 2026-11-24

GMC 自动下载与导入已暂停，真实账户连续同步尚未通过验收。需求、故障演变、代码入口和复测步骤见 [GMC 商品同步跟进记录](GMC_SYNC_FOLLOWUP.md)。

## 2026-11-12

- 数据导入页的空历史提示移到导入按钮下方。macOS Debug 构建通过，并用 SwiftUI 预览检查浅色、深色及较窄窗口。
- 当时本地与 GitHub 均只有 `main`，已为本地 `main` 设置 `origin/main` 上游跟踪。
- 移除本地 Xcode 项目对自身的引用。共享方案使用默认计划运行完整测试目标，并提供 `PLADashboardPerformance` 计划单独运行导入与查询基准。
- 验证默认计划下 4 项 Debug 导入回归和性能计划下 6 项 Release 基准全部通过。两次运行均使用临时本地测试签名设置。
- 整理使用说明、更新日志和性能基准，保留可复跑命令与历史数据的测量条件。

## 2026-09-30 至 2026-10-02

- 协调多窗口导入与账户切换，丢弃过时查询结果，修复导出快照及保存反馈。
- 数据看板解除 CSV 导出上限对图表的影响，按可见页面刷新，在数据库中汇总周趋势和 Top 10。
- 移除旧预警标签功能。GMC 目录匹配提示和 Merchant Center 自定义标签继续提供。
- 图片后台缩略，复用同尺寸请求。优化 Merchant 导入收尾、产品表计数和投放、销售导入后的周指标重算。
- 增量重算的历史验证包含 Debug 36 项定向回归、Release 12 项测试。计时范围和边界见 [性能基准](BenchmarkReport.md)。

较早的开发记录与详细优化过程可查阅 [整理前的 Git 快照](https://github.com/PeterWang-1999/PLA-Dashboard/tree/75f2961522476a3df3ece8f9af5064caa3e54238)。
