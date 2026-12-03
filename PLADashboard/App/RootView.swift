import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @Environment(AccountStore.self) private var accountStore
    @Environment(DashboardSettingsNotifier.self) private var dashboardSettingsNotifier
    @Environment(BIDownloadStore.self) private var downloads
    @SceneStorage("dashboard.sidebarVisible") private var sidebarVisibleStorage = true

    @State private var windowState = WindowState()
    @State private var dashboardViewModel = DashboardViewModel(followsVisiblePage: true)
    @State private var importViewModel = ImportViewModel()
    @State private var selectedNavigationItem: AppNavigationItem? = .dashboard
    @State private var showImportBlockingAlert = false
    @State private var loadedWorkspaceRevision: UInt?

    private struct ContentRevision: Hashable {
        let workspace: UInt
        let data: UInt
    }

    private static var importAllowedContentTypes: [UTType] {
        var types: [UTType] = [
            .commaSeparatedText,
            .tabSeparatedText,
            .plainText,
            .text,
            .data,
            .spreadsheet
        ]
        if let xlsx = UTType(filenameExtension: "xlsx") {
            types.append(xlsx)
        }
        return types
    }

    var body: some View {
        let workspaceRevision = accountStore.workspaceRevision
        let settingsRevision = dashboardSettingsNotifier.revision

        NavigationSplitView(columnVisibility: $windowState.columnVisibility) {
            sidebar
        } detail: {
            detailContent
                .safeAreaInset(edge: .top, spacing: 0) {
                    if let phase = downloads.syncPhase {
                        BISyncProgressBanner(phase: phase, onCancel: downloads.cancelProductSync)
                    }
                }
                .focusedSceneValue(\.triggerImportPicker) {
                    selectedNavigationItem = .imports
                    importViewModel.presentImportPicker()
                }
                .focusedSceneValue(\.refreshDashboardAggregation) {
                    Task { @MainActor in
                        guard let accountID = accountStore.activeAccountID else { return }
                        await dashboardViewModel.rebuildMetricsAndRefresh {
                            accountStore.notifyDataChanged(accountID: accountID)
                        }
                    }
                }
        }
        .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 280)
        .fileImporter(
            isPresented: $importViewModel.showFileImporter,
            allowedContentTypes: RootView.importAllowedContentTypes,
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                importViewModel.handleImportedURLs(urls)
            case .failure(let error):
                importViewModel.errorMessage = ImportUserFacingError.message(for: error)
            }
        }
        .onAppear {
            windowState.syncFromSceneStorage(sidebarVisibleStorage)
            dashboardViewModel.setVisiblePage(selectedNavigationItem ?? .dashboard)
        }
        .onChange(of: windowState.columnVisibility) { _, visibility in
            windowState.isSidebarVisible = visibility != .detailOnly
            sidebarVisibleStorage = windowState.isSidebarVisible
        }
        .onChange(of: selectedNavigationItem) { _, page in
            dashboardViewModel.setVisiblePage(page ?? .dashboard)
        }
        .onDisappear { dashboardViewModel.cancelVisibleRefresh() }
        .task(id: ContentRevision(workspace: workspaceRevision, data: accountStore.dataRevision)) {
            if loadedWorkspaceRevision != workspaceRevision {
                await reloadWorkspaceContent()
                guard !Task.isCancelled, workspaceRevision == accountStore.workspaceRevision else { return }
                loadedWorkspaceRevision = workspaceRevision
            } else {
                dashboardViewModel.cancelVisibleRefresh()
                await dashboardViewModel.reloadFilterCatalogsFromDatabase()
                guard !Task.isCancelled, workspaceRevision == accountStore.workspaceRevision else { return }
                await dashboardViewModel.handleImportCompleted()
                await importViewModel.loadHistory()
            }
        }
        .onChange(of: settingsRevision) { _, _ in
            dashboardViewModel.handleSettingsDidChange()
        }
        .onChange(of: accountStore.merchantProductRevision) { _, _ in
            dashboardViewModel.refreshMerchantProductRows()
        }
        .alert("无法切换账户", isPresented: $showImportBlockingAlert) {
            Button("好", role: .cancel) {}
        } message: {
            Text("导入进行中，请先取消导入或等待完成。")
        }
        .alert("同步数据", isPresented: Binding(
            get: { downloads.syncResult != nil },
            set: { if !$0 { downloads.syncResult = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(downloads.syncResult ?? "")
        }
    }

    private var sidebarNavigationItems: [AppNavigationItem] {
        accountStore.activeCapabilities?.sidebarNavigationItems ?? AppNavigationItem.defaultSidebarCases
    }

    @ViewBuilder
    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: $selectedNavigationItem) {
                Section("导航") {
                    ForEach(sidebarNavigationItems) { item in
                        Label(item.rawValue, systemImage: item.systemImage)
                            .tag(item)
                    }
                }
            }
            .listStyle(.sidebar)

            Divider()

            AccountSwitcherView(
                isImportInProgress: accountStore.isImportInProgress,
                onSwitchBlocked: { showImportBlockingAlert = true }
            )
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .navigationTitle("PLA Dashboard")
    }

    @ViewBuilder
    private var detailContent: some View {
        switch selectedNavigationItem ?? .dashboard {
        case .dashboard:
            NavigationStack {
                DashboardView(
                    viewModel: dashboardViewModel,
                    windowState: windowState,
                    accountKind: accountStore.activeAccount?.kind ?? .thirdParty,
                    onRequestDataUpdate: {
                        selectedNavigationItem = .imports
                        importViewModel.presentImportPicker()
                    }
                )
            }
        case .dataDashboard:
            NavigationStack {
                DataDashboardView(
                    viewModel: dashboardViewModel,
                    accountKind: accountStore.activeAccount?.kind ?? .thirdParty,
                    onRequestDataUpdate: {
                        selectedNavigationItem = .imports
                        importViewModel.presentImportPicker()
                    }
                )
            }
        case .categoryWeekly:
            if let account = accountStore.activeAccount, account.kind == .selfBuilt {
                CategoryWeeklyView(accountID: account.id).id(account.id)
            }
        case .downloads:
            if let account = accountStore.activeAccount, account.kind == .selfBuilt {
                NavigationStack {
                    BIDownloadsView(accountID: account.id)
                }
                .id(account.id)
            }
        case .imports:
            NavigationStack {
                ImportsView(viewModel: importViewModel)
            }
        }
    }

    private func reloadWorkspaceContent() async {
        guard let activeAccountID = accountStore.activeAccountID,
              let databaseClient = accountStore.activeDatabaseClient,
              databaseClient.accountID == activeAccountID else {
            return
        }

        if let selectedNavigationItem, !sidebarNavigationItems.contains(selectedNavigationItem) {
            self.selectedNavigationItem = .dashboard
        }
        dashboardViewModel.setVisiblePage(selectedNavigationItem ?? .dashboard)
        dashboardViewModel.resetForAccountSwitch()
        importViewModel.resetForAccountSwitch()
        configureViewModels(databaseClient: databaseClient)
        await dashboardViewModel.reloadFilterCatalogsFromDatabase()
        await dashboardViewModel.bootstrapDashboard()
        await importViewModel.loadHistory()
    }

    private func configureViewModels(databaseClient: DatabaseClient) {
        let capabilities = accountStore.activeCapabilities
            ?? WorkspaceCapabilities.forKind(.thirdParty)

        dashboardViewModel.configure(
            databaseClient: databaseClient,
            accountKind: accountStore.activeAccount?.kind ?? .thirdParty
        ) {
            await dashboardViewModel.bootstrapDashboard()
        }
        importViewModel.configure(
            databaseClient: databaseClient,
            accountStore: accountStore,
            capabilities: capabilities,
            accountKind: accountStore.activeAccount?.kind ?? .thirdParty,
            onReloadFilterCatalogs: {
                // 统一由共享 dataRevision 驱动各窗口刷新，避免本窗口重复查询。
            },
            onImportCompleted: {
                await MainActor.run {
                    accountStore.notifyDataChanged(accountID: databaseClient.accountID)
                }
            }
        )
    }
}
