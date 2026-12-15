# Category Weekly Bubble Trails Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 让用户在「类目周报」右侧比较类目规模与效率的周变化，并可按账户调整绩效 ROI 基准线。

**Architecture:** 周报快照提供各周及各类目指标。独立的数据映射负责严格周配对和基准解析，Swift Charts 提供坐标轴和基准线，图表覆盖层以同一套可插值坐标绘制气泡和虚线箭头。账户设置只存用户覆盖值，通过观测状态刷新图卡。

**Tech Stack:** Xcode、SwiftUI、Swift Charts、UserDefaults、XCTest。

**Spec:** [类目周报气泡图设计](../specs/2026-12-15-category-weekly-bubble-trails-design.md)

## Global Constraints

- 最低支持 macOS 14.4，维持 Xcode 工程与现有依赖。
- 继续使用 SwiftUI、Swift Charts 和现有趋势浮窗控制器。箭头使用图表坐标投影，点击和悬停以本周气泡的实际屏幕位置为准。
- 复用现有 BI 周报快照与账户设置存储，原有本地周报及已导入归档均可读取。

## Review Focus

- 跨年 53 周及历史缺周，检查真实紧邻周和无箭头状态。任务 1。
- 同名三级类目及覆盖天数不同，检查匹配和日均口径。任务 1。
- 输入无效或切换账户，检查有效设置及基准立即更新。任务 2。
- 气泡边缘、短位移、零销售及窄图卡，检查可读性和命中范围。任务 3。
- 选择历史周后刷新或下钻，检查周次、范围和其他卡片的状态。任务 3。

---

### 任务 1 — 周序与气泡数据

**文件**

- 修改 `PLADashboard/Data/Analytics/WeekCalendar.swift`
- 新建 `PLADashboard/Features/Dashboard/CategoryWeeklyBubbleData.swift`
- 新建 `PLADashboardTests/CategoryWeeklyBubbleDataTests.swift`

**接口**

- `WeekCalendar.previousPLAWeekKey(for week: String) -> String?` 接受、返回报表的 `yyyyww` 键。
- `CategoryWeeklyBubbleData.init(week: String, parent: String?, rowsByWeek: [String: [CategoryWeek]], daysByWeek: [String: Double])` 输出 `previousWeek: String?`、`points: [Point]`、`automaticBaseline: Double?`。每个 `Point` 保留当前 `row: CategoryWeek` 和 `current: Metrics`、`previous: Metrics?`。每个 `Metrics` 有 `dailySpend: Double`、`roi: Double` 和 `dailySales: Double?`。类目身份用完整路径，父级为空表示全类目的二级范围。

- [ ] 添加 `testPreviousWeekDoesNotSkipMissingWeeks`，断言 `202701 → 202653`，`202602 → 202601`，并在仅有 W49 和 W51 时断言 W51 的上周坐标为空。无效周键如 `202654` 返回空。
- [ ] 添加 `testPairsByFullPathAndUsesEachWeeksCoverage`，用两个二级目录下的同名三级类目，断言只匹配当前父级。断言本周 600 ÷ 3 = 200，上周 700 ÷ 7 = 100；覆盖未知时日均销售为空；无效消费或 ROI 不入图；零销售保留零值。断言自动基准选用所选周范围汇总行的 ROI。
- [ ] 运行下方定向测试命令，确认新增测试先因缺失接口失败。
- [ ] 实现接口。用现有 PLA 周日历反推所选周周六，校验周键后回退七天，并用同一套周规则生成前周键。用周报快照已有的覆盖天数，按完整类目路径建立前周索引。
- [ ] 重跑 `-only-testing:PLADashboardTests/CategoryWeeklyBubbleDataTests`，预期全部通过。

### 任务 2 — 可自定义的账户基准线

**文件**

- 修改 `PLADashboard/App/AppSettings.swift`、`PLADashboard/Features/Settings/SettingsView.swift`
- 新建 `PLADashboardTests/CategoryWeeklyBaselineTests.swift`

**接口**

- `AppSettings.categoryWeeklyROIBaselineKey(accountID: String) -> String`
- `AppSettings.categoryWeeklyROIBaseline(accountID: String, userDefaults: UserDefaults = .standard) -> Double?`。空值代表自动。
- `AppSettings.setCategoryWeeklyROIBaseline(_ value: Double?, accountID: String, userDefaults: UserDefaults = .standard)`。空值删除覆盖，拒绝写入负数和非有限值。

- [ ] 添加 `testBaselineIsAccountScopedAndCanReturnToAutomatic`，用隔离的 UserDefaults 断言新账户返回空，保存 A 为 1.2 不影响 B，显式 0 有效，负数和无穷值保留原值，重置 A 返回空。
- [ ] 运行 `-only-testing:PLADashboardTests/CategoryWeeklyBaselineTests`，确认新增测试先因缺失接口失败。
- [ ] 实现账户设置。在自建站设置表单加入「绩效 ROI 基准线」，按地区解析输入，全字符串无效时显示行内提示。提交有效数值后保存，提供「恢复自动」操作。
- [ ] 重跑基准线测试并在设置中手动录入 1.20、空值、负数及区域小数格式。预期只有有效值落盘，自建站 A 的设置不影响 B。

### 任务 3 — 接入图卡与下钻

**文件**

- 修改 `PLADashboard/Features/Dashboard/CategoryWeeklyView.swift`
- 新建 `PLADashboard/Features/Dashboard/CategoryWeeklyBubbleChart.swift`

**接口**

- `CategoryWeeklyBubbleChart(data: CategoryWeeklyBubbleData, baseline: Double?, isCustomBaseline: Bool, onSelect: (CategoryWeek) -> Void)`。由周报图卡负责周选择器和范围，由图表负责标记、坐标、悬停与命中。
- `CategoryWeeklyView` 以 `@AppStorage` 或现有等价的可观测设置绑定读取任务 2 的账户键。默认基准使用任务 1 的 `automaticBaseline`。

- [ ] 将右侧散点图替换为新图卡，默认选最新周，提供最近四个可用周的 macOS 原生分段选择器。历史周使用独立状态，更新快照时在所选周移出最近四周后回退。复用 `selectCategory(_:) → Void`。
- [ ] 绘制 Swift Charts 本周气泡。按同范围所有可用周的有效日均销售额共用线性面积比例，以平方根换算半径，缺失与零使用小型可点标记。以所选周及紧邻上周的有效坐标和当前基准计算动态轴域，极端值贴边显示，并预留最大气泡半径和轴边距。周次切换复用现有看板弹簧过渡。空图显示提示。将基准绘制为 `RuleMark`，在左端上方以两行显示来源名称和 ROI 数值。
- [ ] 在绘图区投影前后坐标。画空心起点、同色虚线和指向本周气泡边缘的箭头，短位移及无前周省略箭头。气泡及整条轨迹共用弹簧插值和左图色板。箭头层忽略点击，气泡保留悬停、下钻及辅助功能标签。图底省略说明。类目选择触发表格行淡入淡出和选中高亮，气泡图随范围切换过渡。悬停用同一弹簧过渡突出当前气泡，并降低其他气泡和轨迹的透明度。
- [ ] 运行任务 1、2 的测试和已有 `CategoryReportReaderTests`。用包含 W49、W50、W51 的报表在 macOS 应用内复查。切换为 W50 并点击气泡下钻，右侧仍为 W50，左侧趋势与下面表格继续按原口径。刷新后验证历史周保留及删除后回退。缩窄窗口，检查箭尾无裁切、短箭头省略、零销售可点。更改设置，检查已打开图卡的基准立即更新，切换账户后只使用该账户设置。

## 验证命令

在仓库根目录运行，任务 1 或 2 可只保留对应的 `-only-testing`。

```bash
xcodebuild -project PLADashboard.xcodeproj \
  -scheme PLADashboard -configuration Debug -destination 'platform=macOS' \
  -only-testing:PLADashboardTests/CategoryWeeklyBubbleDataTests \
  -only-testing:PLADashboardTests/CategoryWeeklyBaselineTests \
  -only-testing:PLADashboardTests/CategoryReportReaderTests test
```

预期 `TEST SUCCEEDED`。自动化测试覆盖指标、周序和设置，图表视觉及鼠标交互按任务 3 的应用内验收确认。

## 实施验证结果

Xcode Debug 定向测试 7 项通过，包括极端 ROI 坐标轴、跨年、缺周、同名类目和账户设置隔离。最终构建已重新启动并确认主窗口显示。用户在应用里确认了最终效果。
