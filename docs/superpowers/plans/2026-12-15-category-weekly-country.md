# 类目周报国家视图 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 默认国家气泡图，设置可切换世界地图，完整保留周与交叉筛选。

**Architecture:** 同批次两类归档各自保留全局和国家数据。页面拥有选择，国家卡片拥有排序，两种视图共用索引，类目与国家复用原生气泡绘制。

**Tech Stack:** macOS 14.4、SwiftUI、Swift Charts、Foundation、XCTest、离线 SwiftUI Path。

**Spec:** [国家交叉筛选设计](../specs/2026-12-15-category-weekly-country-design.md)

## Global Constraints

- 设计及本计划待审阅。本次只交付文档。
- 不改下载协议，不引入数据库迁移、多国多选或在线地图。只用合成测试数据入库。
- 全账户可用，偏好按账户保存。切换仅替换国家绘图区。保留 1120 pt 断点和最近四周。
- 原有全局指标保持不变，国家数据不得借用全局广告。沿用项目同步文件夹，确认新增资源进入主应用。

## Review Focus

- 定时清理后旧归档打不开或错误拼接其他批次（1、4）。
- 同名三级或缺失指标导致重复或错误加权（2）。
- 国家不同却同路径，配错上周轨迹（3）。
- 空交集、延迟刷新或切换图表导致筛选丢失（4、5）。
- 小国、孔洞或放大后的地图命中错误（5）。

---

下列任务标题和文件清单即文件分工。每段断言位于 throws 测试方法内，由该步描述的夹具提供局部变量。命令在仓库根目录执行。

### Task 1 · 按国家保留 BI 与广告归档

**Files**　修改 PLADashboard/Features/Dashboard/CategoryWeeklyView.swift 中的两个 reader、CategoryReportArchive 和 load，新增 PLADashboard/Features/Dashboard/WeeklyReportArchive.swift。扩展 PLADashboardTests/CategoryReportReaderTests.swift。

**Interfaces**　沿用 CategoryWeek、CategoryAdTotals 和原 reader.read 全局入口。新增 WeeklyReportArchive<Value: Codable>，字段 version: Int、all: Value、byCountry: [String: Value]，init(all: Value, byCountry: [String: Value]) 固定版本 2。两个 reader 增加 readArchive(_ url: URL) async throws -> WeeklyReportArchive<[CategoryWeek]> 和 readArchive(_ url: URL, sheet: Int) async throws -> WeeklyReportArchive<[[String]: CategoryAdTotals]>。

- [ ] **1. 编写 testCountryArchiveRoundTrip**　合成 CSV 包含官方周总 101、美国总 100 和美国两条明细 60、40。原子归档后删除测试源再读。另测旧数组和旧广告字典、无国家列的广告、两个同路径不同国家广告成本 2 和 3 分开且全局为 5、损坏版本拒读。

```swift
XCTAssertEqual(decoded.byCountry["US"]?.first?.spend, 100)
XCTAssertEqual(decoded.all.first?.spend, 101)
XCTAssertTrue(legacy.byCountry.isEmpty)
```

- [ ] **2. 验证红灯**　运行 `xcodebuild test -project PLADashboard.xcodeproj -scheme PLADashboard -destination 'platform=macOS' -only-testing:PLADashboardTests/CategoryReportReaderTests`，应因缺少归档类型而失败。
- [ ] **3. 实现**　单遍读取。国家代码 trim 后大写，排除空与 Total。渠道仅保留国家总、直接二级小计、完整路径明细，保留原全局重建逻辑。广告复用原三层键累加器，国家为可选列。CategoryReportArchive.readArchive<T: Codable>(_ type: T.Type, for source: URL) throws -> WeeklyReportArchive<T>? 先判版本对象，再兼容裸 T，旧格式国家字典为空。新旧 read 共用解码入口。写入成功才允许现有定时流程删除源。
- [ ] **4. 验证绿灯**　重复步骤 2，预期 TEST SUCCEEDED，原有用例零失败。
- [ ] **5. 提交本任务**

```sh
git add -- PLADashboard/Features/Dashboard/CategoryWeeklyView.swift PLADashboard/Features/Dashboard/WeeklyReportArchive.swift PLADashboardTests/CategoryReportReaderTests.swift
git commit -m "feat: 按国家保留 BI 与广告归档" -- PLADashboard/Features/Dashboard/CategoryWeeklyView.swift PLADashboard/Features/Dashboard/WeeklyReportArchive.swift PLADashboardTests/CategoryReportReaderTests.swift
```

### Task 2 · 构建可复用的国家索引

**Files**　新增 PLADashboard/Features/Dashboard/WeeklyCountryIndex.swift，修改 PLADashboard/Features/Dashboard/CategoryWeeklyView.swift 的快照可见性。新增 PLADashboardTests/WeeklyCountryIndexTests.swift。

**Interfaces**　消费任务 1 的渠道归档。WeeklyCountryIndex.init(channel: WeeklyReportArchive<[CategoryWeek]>) throws，snapshot(for countryCode: String?) -> CategoryReportSnapshot，rows(forWeek week: String, category: [String]) -> [String: CategoryWeek]，isEstimated(_ row: CategoryWeek, in countryCode: String) -> Bool。

- [ ] **1. 编写 testWeightedParent**　同父消费 75 和 25、ROI 1 和 2。再传入直接小计 1.27 应优先且无估算标记。覆盖同名三级不同父、零分母、缺 ROI、负消费、缺销售额、两天覆盖期消费 100 得日均 50。

```swift
XCTAssertEqual(parent.spend, 100)
XCTAssertEqual(try XCTUnwrap(parent.roi), 1.25, accuracy: 0.0001)
XCTAssertTrue(index.isEstimated(parent, in: "US"))
```

- [ ] **2. 验证红灯**　运行 `xcodebuild test -project PLADashboard.xcodeproj -scheme PLADashboard -destination 'platform=macOS' -only-testing:PLADashboardTests/WeeklyCountryIndexTests`，应因缺少国家索引而失败。
- [ ] **3. 实现**　后台按国家、周、父子路径建索引，重复完整键抛 invalidSyncData。nil 国家返回全局，未知国家返回空快照。取全局 daysByWeek 作为共同分母。按设计公式派生缺少的二级行，单独记录估算键。rows 按指定路径返回各国行，不接收国家筛选。
- [ ] **4. 验证绿灯**　重复步骤 2，预期 TEST SUCCEEDED，原有用例零失败。
- [ ] **5. 提交本任务**

```sh
git add -- PLADashboard/Features/Dashboard/WeeklyCountryIndex.swift PLADashboard/Features/Dashboard/CategoryWeeklyView.swift PLADashboardTests/WeeklyCountryIndexTests.swift
git commit -m "feat: 构建可复用的国家索引" -- PLADashboard/Features/Dashboard/WeeklyCountryIndex.swift PLADashboard/Features/Dashboard/CategoryWeeklyView.swift PLADashboardTests/WeeklyCountryIndexTests.swift
```

### Task 3 · 复用原生气泡绘制和轨迹

**Files**　修改 PLADashboard/Features/Dashboard/CategoryWeeklyBubbleData.swift、PLADashboard/Features/Dashboard/CategoryWeeklyBubbleChart.swift、PLADashboard/Features/Dashboard/CategoryWeeklyView.swift。扩展 PLADashboardTests/CategoryWeeklyBubbleDataTests.swift。

**Interfaces**　在 CategoryWeeklyBubbleData 中新增 enum Key: Hashable { case category(String, String), country(String) }。Point 存 id: Key、原 row、name、current、previous、isEstimated。原类目初始化器末尾增加默认参数 isEstimated: (CategoryWeek) -> Bool = { _ in }，并增加 init(week: String, category: [String], index: WeeklyCountryIndex)。图表改为 selectedID: Key? 和 onSelect: (Key) -> Void。

- [ ] **1. 编写 testCountryPairing**　同路径美国和加拿大上周日均消费 10 和 20，移除美国上一周后仅保留更早记录作为 gap。原类目配对、轴域、无销售额、跨年和异常值测试全部保留。

```swift
XCTAssertEqual(point.id, .country("US"))
XCTAssertEqual(point.previous?.dailySpend, 10)
XCTAssertNil(gap.points.first?.previous)
```

- [ ] **2. 验证红灯**　运行 `xcodebuild test -project PLADashboard.xcodeproj -scheme PLADashboard -destination 'platform=macOS' -only-testing:PLADashboardTests/CategoryWeeklyBubbleDataTests`，应因缺少国家点标识而失败。
- [ ] **3. 实现**　两个入口把本周与自然上周行转换成按 Key 配对的输入，复用一次 Metrics、Axis、scopeMetrics 和点生成逻辑。类目回调按路径选中，国家用代码。替换 hoveredID、色彩种子和悬浮面板 ID，包含维度与筛选范围。沿用一个 Swift Charts 绘制循环、轨迹和无障碍按钮。将弹簧、0.28 淡化及指标提示内容抽为本文件内共享视图，减少动态效果时禁用弹跳。
- [ ] **4. 验证绿灯**　重复步骤 2，预期 TEST SUCCEEDED，原有用例零失败。
- [ ] **5. 提交本任务**

```sh
git add -- PLADashboard/Features/Dashboard/CategoryWeeklyBubbleData.swift PLADashboard/Features/Dashboard/CategoryWeeklyBubbleChart.swift PLADashboard/Features/Dashboard/CategoryWeeklyView.swift PLADashboardTests/CategoryWeeklyBubbleDataTests.swift
git commit -m "feat: 复用原生气泡绘制和轨迹" -- PLADashboard/Features/Dashboard/CategoryWeeklyBubbleData.swift PLADashboard/Features/Dashboard/CategoryWeeklyBubbleChart.swift PLADashboard/Features/Dashboard/CategoryWeeklyView.swift PLADashboardTests/CategoryWeeklyBubbleDataTests.swift
```

### Task 4 · 接入双向过滤和国家明细

**Files**　新增 PLADashboard/Features/Dashboard/WeeklySelection.swift、PLADashboard/Features/Dashboard/WeeklyCountryCard.swift，修改 PLADashboard/Features/Dashboard/CategoryWeeklyView.swift。新增 PLADashboardTests/WeeklySelectionTests.swift。

**Interfaces**　WeeklySelection: Equatable 持有 week: String?、category: [String] 默认双 Total、countryCode: String?。mutating func select(_ key: CategoryWeeklyBubbleData.Key)，mutating func reconcile(with index: WeeklyCountryIndex)。WeeklyCountryCard(index: WeeklyCountryIndex, week: String, selection: Binding<WeeklySelection>, customBaseline: Double?)。

- [ ] **1. 编写 testOrderIndependentSelection**　分别按两种顺序选 US 和 Dance/Skating。验证重复点选取消、父级变更、空交集保留、新批次失效清理、跨账户清空、广告延迟到齐、缺广告无全局回退。

```swift
XCTAssertEqual(countryFirst, categoryFirst)
XCTAssertEqual(countryFirst.category, ["Dance", "Skating"])
XCTAssertEqual(countryFirst.countryCode, "US")
```

- [ ] **2. 验证红灯**　运行 `xcodebuild test -project PLADashboard.xcodeproj -scheme PLADashboard -destination 'platform=macOS' -only-testing:PLADashboardTests/WeeklySelectionTests`，应因缺少选择类型而失败。
- [ ] **3. 实现**　用页面 @State 替代散落的 trendCategory、selectedBubbleWeek，保留原路径绑定。去掉 load 成功及广告失败的无条件重置。按设计配对 adRuns，按选中国家切换 report 和 ads。周列表始终取全局最近四周，上一周统一 WeekCalendar.previousPLAWeekKey。趋势保留全轴并标记当前周。按设计重排 reportOverview、接入国家菜单、可折叠表和共享气泡图，排序置于绘图区之外。明细消费环比为本周除以上周减一，缺值或上周为零显示 —。
- [ ] **4. 验证绿灯**　重复步骤 2，预期 TEST SUCCEEDED，原有用例零失败。
- [ ] **5. 提交本任务**

```sh
git add -- PLADashboard/Features/Dashboard/WeeklySelection.swift PLADashboard/Features/Dashboard/WeeklyCountryCard.swift PLADashboard/Features/Dashboard/CategoryWeeklyView.swift PLADashboardTests/WeeklySelectionTests.swift
git commit -m "feat: 接入双向过滤和国家明细" -- PLADashboard/Features/Dashboard/WeeklySelection.swift PLADashboard/Features/Dashboard/WeeklyCountryCard.swift PLADashboard/Features/Dashboard/CategoryWeeklyView.swift PLADashboardTests/WeeklySelectionTests.swift
```

### Task 5 · 离线世界地图与设置切换

**Files**　新增 PLADashboard/Features/Dashboard/WeeklyCountryMap.swift、PLADashboard/Resources/WeeklyWorld.json、scripts/prepare_weekly_world.py，修改 PLADashboard/App/AppSettings.swift、PLADashboard/Features/Settings/SettingsView.swift、PLADashboard/Features/Dashboard/WeeklyCountryCard.swift、PLADashboard/Features/Dashboard/CategoryWeeklyView.swift。新增 PLADashboardTests/WeeklyCountryMapTests.swift。

**Interfaces**　WeeklyCountryStyle: String 枚举 bubble、map，init(storedValue: String?)。AppSettings.categoryWeeklyCountryStyleKey(accountID: String) -> String，键 categoryWeekly.countryStyle.<accountID>。WeeklyWorldGeometry.countryCode(at point: CGPoint) -> String? 接收归一化坐标。WeeklyCountryMap(rows: [String: CategoryWeek], estimatedCodes: Set<String>, baseline: Double?, selectedCode: String?, onSelect: (String) -> Void)。

- [ ] **1. 编写 testAccountStyleAndMap**　隔离 UserDefaults 中 A 账户切换 map 再切回，B 仍默认，selection 保持原周、路径和 US。用合成带孔多边形验证内部、孔洞、离岛、缩放后逆变换、边界缺失、资源损坏及无基准颜色。

```swift
XCTAssertEqual(WeeklyCountryStyle(storedValue: nil), .bubble)
XCTAssertEqual(WeeklyCountryStyle(storedValue: "unknown"), .bubble)
XCTAssertEqual(selection, original)
XCTAssertEqual(geometry.countryCode(at: center), "US")
```

- [ ] **2. 验证红灯**　运行 `xcodebuild test -project PLADashboard.xcodeproj -scheme PLADashboard -destination 'platform=macOS' -only-testing:PLADashboardTests/WeeklyCountryMapTests`，应因缺少地图几何类型而失败。
- [ ] **3. 实现**　从 Natural Earth 1:50m Admin 0 Countries 的本地 GeoJSON 生成按 ISO_A2_EH 归组的归一化环数组，明确记录版本、来源和校验值，跳过无效代码，按反经线分段，等距圆柱投影。只打包 JSON，缓存路径，奇偶填充。缩放 1–14 倍，拖动不触发点击。复用任务 3 的提示与动画。设置和页面绑定同一账户 @AppStorage，为任务 4 卡片初始化器追加 style: WeeklyCountryStyle = .bubble，将样式传给卡片，仅 switch 绘图区。资源缺失提示并回退，不写偏好。
- [ ] **4. 验证绿灯**　重复步骤 2，预期 TEST SUCCEEDED，原有用例零失败。
- [ ] **5. 提交本任务**

```sh
git add -- PLADashboard/Features/Dashboard/WeeklyCountryMap.swift PLADashboard/Resources/WeeklyWorld.json scripts/prepare_weekly_world.py PLADashboard/App/AppSettings.swift PLADashboard/Features/Settings/SettingsView.swift PLADashboard/Features/Dashboard/WeeklyCountryCard.swift PLADashboard/Features/Dashboard/CategoryWeeklyView.swift PLADashboardTests/WeeklyCountryMapTests.swift
git commit -m "feat: 离线世界地图与设置切换" -- PLADashboard/Features/Dashboard/WeeklyCountryMap.swift PLADashboard/Resources/WeeklyWorld.json scripts/prepare_weekly_world.py PLADashboard/App/AppSettings.swift PLADashboard/Features/Settings/SettingsView.swift PLADashboard/Features/Dashboard/WeeklyCountryCard.swift PLADashboard/Features/Dashboard/CategoryWeeklyView.swift PLADashboardTests/WeeklyCountryMapTests.swift
```

## 联合验收

- [ ] 运行 `xcodebuild test -project PLADashboard.xcodeproj -scheme PLADashboard -destination 'platform=macOS'`，记录全套结果，排查相对基线新增失败。
- [ ] 在隔离账户用本地 W50 样本核对设计中的总计和美国滑冰服锚点。选 W50 → Dancewear & Dance Shoes → Figure Skating → US，设置切地图再切气泡，核对 4,242、0.9571、−326 及两级路径、排序、滚动位置均不变，其他市场可继续选。随后反向从美国开始操作。
- [ ] 两窗口分别筛选，设置切换只同步样式。重启确认同账户偏好恢复。验证老归档、无广告、无国家数据、地图加载失败和断网场景。
- [ ] 检查 1119/1120 pt、深浅色、大字号、高对比度、减少动态效果、VoiceOver、键盘选行、悬停退出、地图拖动及回弹。观察切图无重复导入或下载，代码审查确认只有一套气泡绘制与轨迹逻辑。
