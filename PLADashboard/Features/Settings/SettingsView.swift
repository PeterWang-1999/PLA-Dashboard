import SafariServices
import SwiftUI

struct SettingsView: View {
    @Environment(AccountStore.self) private var accountStore
    @Environment(DashboardSettingsNotifier.self) private var dashboardSettingsNotifier

    @AppStorage(AppSettings.defaultPageSizeKey) private var defaultPageSize = 30

    var body: some View {
        let workspaceRevision = accountStore.workspaceRevision

        Group {
            if let accountID = accountStore.activeAccountID {
                accountScopedForm(accountID: accountID)
                    .id("\(accountID)-\(workspaceRevision)")
            } else {
                ContentUnavailableView {
                    Label("未选择账户", systemImage: "person.crop.circle.badge.questionmark")
                } description: {
                    Text("请先在主窗口选择或创建一个工作区账户。")
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 460, minHeight: 420)
        .navigationTitle("设置")
    }

    @ViewBuilder
    private func accountScopedForm(accountID: String) -> some View {
        let accountName = accountStore.activeAccount?.name ?? accountID

        Form {
            AccountManagementSettings(
                accountID: accountID,
                accountName: accountName,
                supportsBIData: accountStore.activeAccount?.kind == .selfBuilt
            )

            if accountStore.activeAccount?.kind == .selfBuilt {
                CategoryWeeklyBaselineSettings(accountID: accountID)
            }

            Section {
                Picker("每页行数", selection: $defaultPageSize) {
                    Text("20").tag(20)
                    Text("30").tag(30)
                    Text("50").tag(50)
                    Text("100").tag(100)
                }
                .pickerStyle(.radioGroup)
                .onChange(of: defaultPageSize) { _, _ in
                    dashboardSettingsNotifier.notifyChange()
                }
            } header: {
                Text("看板")
            } footer: {
                Text("每页行数为全局设置，更改后将在下次刷新看板时生效。")
            }

            Section {
                Picker(
                    "Ads 日表保留",
                    selection: dataRetentionDaysBinding(accountID: accountID)
                ) {
                    Text("不限制").tag(0)
                    Text("60 天").tag(60)
                    Text("90 天").tag(90)
                    Text("180 天").tag(180)
                }
                .pickerStyle(.radioGroup)
            } header: {
                Text("数据")
            } footer: {
                Text("产品数据页面底栏的“数据维护”菜单可清理当前账户中超过保留期的 Ads 日表；产品主表与导入记录始终保留。")
            }

            if accountStore.activeAccount?.kind == .selfBuilt {
                BIDefaultCategorySettings(accountID: accountID)
            }
        }
    }

    private func dataRetentionDaysBinding(accountID: String) -> Binding<Int> {
        Binding(
            get: { AppSettings.dataRetentionDays(accountID: accountID) },
            set: { newValue in
                AppSettings.setDataRetentionDays(newValue, accountID: accountID)
                AppSettings.setLastRetentionPurgeDay(nil, accountID: accountID)
                dashboardSettingsNotifier.notifyChange()
            }
        )
    }
}

private struct AccountManagementSettings: View {
    @Environment(BIDownloadStore.self) private var downloads
    private enum BIConnectionAction: String, Identifiable {
        case signIn
        case changeAddress

        var id: Self { self }
    }

    @State private var biConnectionAction: BIConnectionAction?
    @State private var showsBrowserError = false
    @State private var downloadFolderMessage: String?

    let accountID: String
    let accountName: String
    let supportsBIData: Bool

    private static let merchantCenterURL = URL(string: "https://merchants.google.com/")!
    private var isBIConnected: Bool { downloads.connectedAccounts.contains(accountID) }

    var body: some View {
        Section {
            LabeledContent("当前账户", value: accountName)
            if supportsBIData {
                LabeledContent("BI Data") {
                    HStack(spacing: 8) {
                        if downloads.busyAccount == accountID && !isBIConnected {
                            ProgressView("正在检查登录…").controlSize(.small)
                        } else {
                            Text(isBIConnected ? "已登录" : "需要登录")
                                .foregroundStyle(.secondary)
                        }
                        if isBIConnected {
                            Button("更改地址…") { biConnectionAction = .changeAddress }
                        } else {
                            Button("登录 BI Data…") { biConnectionAction = .signIn }
                                .disabled(downloads.busyAccount != nil)
                        }
                    }
                }
            }
            LabeledContent("Merchant Center") {
                HStack(spacing: 8) {
                    Button("在 Safari 登录…") {
                        let safari = URL(fileURLWithPath: "/Applications/Safari.app")
                        NSWorkspace.shared.open(
                            [Self.merchantCenterURL], withApplicationAt: safari, configuration: .init()
                        ) { _, error in
                            Task { @MainActor in showsBrowserError = error != nil }
                        }
                    }
                    if supportsBIData {
                        Button("扩展设置…") {
                            SFSafariApplication.showPreferencesForExtension(withIdentifier: GMCProductSync.extensionID) { error in
                                Task { @MainActor in showsBrowserError = error != nil }
                            }
                        }
                    }
                }
            }
            if supportsBIData {
                LabeledContent("Safari 下载位置") {
                    Button("选择文件夹…") {
                        Task {
                            do {
                                let folder = try await GMCDownloadFolder.choose()
                                downloadFolderMessage = "已授权访问「\(folder.lastPathComponent)」。"
                            } catch is CancellationError {
                                return
                            } catch {
                                downloadFolderMessage = error.localizedDescription
                            }
                        }
                    }
                }
            }
        } header: {
            Text("账户管理")
        } footer: {
            if supportsBIData {
                Text("首次同步前，请在 Safari 启用 Merchant Center 扩展、并允许它访问该网站。同步时会自动使用已登录的「所有商品」页面。如需授权下载位置，请选择 Safari 当前使用的文件夹。")
            }
        }
        .task(id: accountID) {
            if supportsBIData { await downloads.checkConnection(accountID) }
        }
        .sheet(item: $biConnectionAction) { action in
            BIConnectionSheet(
                accountID: accountID,
                portal: downloads.workspace(accountID).portal,
                editsAddress: action == .changeAddress
            )
        }
        .alert("Safari 下载位置", isPresented: Binding(
            get: { downloadFolderMessage != nil },
            set: { if !$0 { downloadFolderMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(downloadFolderMessage ?? "")
        }
        .alert("无法打开 Safari", isPresented: $showsBrowserError) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请检查默认浏览器设置后重试。")
        }
    }
}

private struct BIDefaultCategorySettings: View {
    @Environment(BIDownloadStore.self) private var downloads
    @State private var draft = BIFilters()
    @State private var categories: [BICategory] = []
    @State private var error: String?
    @State private var refresh = 0
    @State private var isLoading = true

    let accountID: String

    private struct OptionsRequest: Equatable {
        let portal: URL?
        let connected: Bool
        let attempt: Int
    }

    private var saved: [BICategory]? { downloads.workspace(accountID).defaultCategories }
    private var hasChanges: Bool {
        draft.category.isEmpty && draft.selectedCategories != saved
    }

    var body: some View {
        Section {
            LabeledContent("默认品类") {
                BICategoryPicker(categories: categories, filters: $draft)
                    .disabled(isLoading || categories.isEmpty)
            }
            if isLoading {
                ProgressView("正在加载 BI Data 品类…").controlSize(.small)
            } else if let error {
                HStack {
                    Text(error).foregroundStyle(.secondary)
                    Spacer()
                    Button("重试") { refresh += 1 }
                }
            }
            HStack {
                Button("恢复 Toys & Games") {
                    draft = draft.usingDefaultCategories(nil)
                    if !downloads.resetDefaultCategories(accountID: accountID) {
                        error = "无法恢复默认品类。"
                    }
                }
                .disabled(saved == nil)
                Spacer()
                Button("保存品类") {
                    guard let selected = draft.selectedCategories else { return }
                    error = downloads.saveDefaultCategories(selected, accountID: accountID) ? nil : "无法保存默认品类。"
                }
                .disabled(isLoading || !hasChanges || draft.selectedCategories?.isEmpty != false)
            }
        } header: {
            Text("BI Data")
        } footer: {
            Text("同步数据和默认下载预设使用这些品类。可以同时选择同一层级的多个品类。")
        }
        .task(id: OptionsRequest(
            portal: downloads.workspace(accountID).portal,
            connected: downloads.connectedAccounts.contains(accountID),
            attempt: refresh
        )) {
            draft = BIFilters().usingDefaultCategories(saved)
            isLoading = true
            error = nil
            defer { isLoading = false }
            do {
                categories = try await downloads.loadFilterOptions(for: accountID, merchant: "LITB").categoryTree ?? []
            } catch is CancellationError {
            } catch let failure {
                error = failure.localizedDescription
            }
        }
    }
}

#Preview {
    SettingsView()
        .environment(AccountStore())
        .environment(DashboardSettingsNotifier())
        .environment(BIDownloadStore())
}

private struct CategoryWeeklyBaselineSettings: View {
    let accountID: String
    @Environment(\.locale) private var locale
    @State private var draft = ""
    @State private var invalid = false

    @AppStorage private var countryStyle: String

    init(accountID: String) {
        self.accountID = accountID
        _countryStyle = AppStorage(wrappedValue: WeeklyCountryStyle.bubble.rawValue,
                                   AppSettings.categoryWeeklyCountryStyleKey(accountID: accountID))
    }

    var body: some View {
        Section("类目周报") {
            Picker("国家图表", selection: Binding(
                get: { WeeklyCountryStyle(storedValue: countryStyle) },
                set: { countryStyle = $0.rawValue }
            )) {
                Text("气泡图").tag(WeeklyCountryStyle.bubble)
                Text("世界地图").tag(WeeklyCountryStyle.map)
            }
            .pickerStyle(.segmented)
            TextField("绩效 ROI 基准线", text: $draft, prompt: Text("自动"))
                .onSubmit(save)
            if invalid {
                Text("请输入大于或等于 0 的有效数字。")
                    .foregroundStyle(.red)
            }
            HStack {
                Button("保存自定义基准", action: save)
                Button("恢复自动") {
                    AppSettings.setCategoryWeeklyROIBaseline(nil, accountID: accountID)
                    draft = ""
                    invalid = false
                }
            }
            Text("自动模式使用所选周、当前类目范围的汇总绩效 ROI。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear {
            draft = AppSettings.categoryWeeklyROIBaseline(accountID: accountID)?
                .formatted(.number.locale(locale).grouping(.never).precision(.fractionLength(0...8))) ?? ""
        }
    }

    private func save() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let separator = locale.decimalSeparator ?? "."
        let parts = text.components(separatedBy: separator)
        let digits = parts.joined()
        guard parts.count <= 2, !digits.isEmpty,
              digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Double(parts.joined(separator: ".")), value.isFinite else {
            invalid = true
            return
        }
        AppSettings.setCategoryWeeklyROIBaseline(value, accountID: accountID)
        invalid = false
    }
}
