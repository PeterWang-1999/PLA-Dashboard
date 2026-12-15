import Foundation
import Observation

@MainActor
@Observable
final class BIDownloadStore {
    enum ProductSyncScope {
        case all
        case merchantCenter
    }

    enum SyncPhase {
        case connecting
        case downloading(completed: Int, total: Int)
        case importing(BIReport, ImportProgress)
        case finishing(String)
        case preparingMerchantCenter
        case merchantCenter(completed: Int, total: Int, message: String)
        case merchantAPI(MerchantAPICatalogImport.Progress, importedSKUs: Int)
        case renewingMerchantAPI(String)
        case cancelling

        var canCancel: Bool {
            switch self {
            case .connecting, .downloading, .importing, .preparingMerchantCenter, .merchantCenter, .merchantAPI, .renewingMerchantAPI: true
            case .finishing, .cancelling: false
            }
        }
    }

    private(set) var workspaces: [String: BIWorkspace] = [:]
    private(set) var connectedAccounts: Set<String> = []
    private(set) var busyAccount: String?
    var errorMessage: String?
    private(set) var syncPhase: SyncPhase?
    var syncResult: String?

    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var command: Task<Void, Never>?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var connectionCheckDays: [String: String] = [:]
    private(set) var checkingAccounts: Set<String> = []
    private(set) var connectionCheckErrors: [String: String] = [:]
    @ObservationIgnored private var activeRuns: Set<UUID> = []
    @ObservationIgnored private var preparingRun: UUID?
    private var storage: URL?

    func workspace(_ accountID: String) -> BIWorkspace {
        workspaces[accountID] ?? BIWorkspace()
    }

    func start() {
        guard loop == nil else { return }
        do {
            let root = try WorkspacePaths.applicationSupportRoot().appendingPathComponent("BI Data", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let file = root.appendingPathComponent("tasks.json")
            if FileManager.default.fileExists(atPath: file.path) {
                workspaces = try JSONDecoder().decode([String: BIWorkspace].self, from: Data(contentsOf: file))
            }
            storage = root
        } catch {
            errorMessage = "无法打开 BI Data 任务记录。\(error.localizedDescription)"
            return
        }

        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.dispatchNext()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    func loginSession(_ accountID: String, address: String) throws -> BIWebSession {
        guard let portal = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(portal.scheme?.lowercased() ?? ""),
              portal.host != nil, portal.user == nil, portal.password == nil,
              let account = UUID(uuidString: accountID) else {
            throw BIWebSession.Failure(status: .connectionFailed, message: "请粘贴有效的 BI Data 网页地址。")
        }
        let browser = BIWebSession(portal: portal, accountID: account, allowsLoginLayout: true)
        browser.open()
        return browser
    }

    func saveConnection(_ accountID: String, portal: URL) throws {
        guard change(accountID, {
            if $0.portal != portal { $0.options = BIFilterOptions() }
            $0.portal = portal
        }) else {
            throw BIWebSession.Failure(status: .failed, message: "无法保存 BI Data 连接。")
        }
        connectedAccounts.insert(accountID)
        connectionCheckDays[accountID] = BIReportCalendar.dayLabel(.now)
        connectionCheckErrors[accountID] = nil
    }

    func checkConnection(_ accountID: String) async {
        let today = BIReportCalendar.dayLabel(.now)
        guard connectionCheckDays[accountID] != today,
              !checkingAccounts.contains(accountID),
              let portal = workspaces[accountID]?.portal,
              let account = UUID(uuidString: accountID) else { return }

        checkingAccounts.insert(accountID)
        connectionCheckErrors[accountID] = nil
        defer { checkingAccounts.remove(accountID) }
        let browser = BIWebSession(portal: portal, accountID: account)
        browser.open()
        let authenticated = (try? await browser.waitForAuthentication()) == true
        guard !Task.isCancelled, workspaces[accountID]?.portal == portal,
              connectionCheckDays[accountID] != today else { return }

        connectionCheckDays[accountID] = today
        if authenticated {
            connectedAccounts.insert(accountID)
        } else {
            connectedAccounts.remove(accountID)
            connectionCheckErrors[accountID] = "暂未确认登录状态"
        }
    }

    func refreshFilterOptions(for accountID: String, merchant: String?) async throws {
        let portal = workspaces[accountID]?.portal
        let options = try await loadFilterOptions(for: accountID, merchant: merchant)
        guard workspaces[accountID]?.portal == portal else { return }
        change(accountID) { $0.options = options }
    }

    func loadFilterOptions(for accountID: String, merchant: String?) async throws -> BIFilterOptions {
        guard let portal = workspaces[accountID]?.portal,
              let account = UUID(uuidString: accountID) else {
            throw BIWebSession.Failure(status: .needsLogin, message: "请先在「设置 → 账户管理」登录 BI Data。")
        }
        let browser = BIWebSession(portal: portal, accountID: account)
        browser.open()
        do {
            let options = try await browser.options(merchant: merchant)
            try Task.checkCancellation()
            return options
        } catch let failure as BIWebSession.Failure {
            try Task.checkCancellation()
            if failure.status == .needsLogin, workspaces[accountID]?.portal == portal {
                connectedAccounts.remove(accountID)
            }
            throw failure
        }
    }

    func saveDefaultCategories(_ categories: [BICategory], accountID: String) -> Bool {
        guard let level = categories.first?.level, categories.allSatisfy({ $0.level == level }) else { return false }
        return change(accountID) { $0.defaultCategories = categories }
    }

    func resetDefaultCategories(accountID: String) -> Bool {
        change(accountID) { $0.defaultCategories = nil }
    }

    func synchronizeProductData(
        accountStore: AccountStore,
        refreshDashboard: @escaping @MainActor @Sendable () async -> Void,
        scope: ProductSyncScope = .all
    ) {
        guard syncTask == nil, let account = accountStore.activeAccount, account.kind == .selfBuilt,
              let client = accountStore.activeDatabaseClient, client.accountID == account.id else { return }
        let workspace = workspace(account.id)
        let accountUUID = UUID(uuidString: account.id)
        if scope == .all, workspace.portal == nil || accountUUID == nil {
            syncResult = "请先在「设置 → 账户管理」登录 BI Data，再同步产品数据。"
            return
        }
        let operationID: UUID
        do {
            operationID = try accountStore.beginImport(accountID: account.id, workspaceRevision: accountStore.workspaceRevision)
        } catch {
            syncResult = error.localizedDescription
            return
        }
        syncPhase = switch scope {
        case .all: .connecting
        case .merchantCenter: .preparingMerchantCenter
        }
        syncResult = nil
        let filters = BIFilters().usingDefaultCategories(workspace.defaultCategories)
        syncTask = Task {
            defer {
                accountStore.endImport(operationID)
                syncPhase = nil
                syncTask = nil
            }
            switch scope {
            case .all:
                guard let portal = workspace.portal, let accountUUID else { return }
                await runProductSync(
                    filters: filters, portal: portal, accountUUID: accountUUID,
                    client: client, accountStore: accountStore, operationID: operationID,
                    refreshDashboard: refreshDashboard
                )
            case .merchantCenter:
                await synchronizeGMC(filters: filters, client: client, accountStore: accountStore)
            }
        }
    }

    func cancelProductSync() {
        guard syncPhase?.canCancel == true else { return }
        syncPhase = .cancelling
        syncTask?.cancel()
    }

    func synchronizeMerchantAPI(
        merchantID: String, token: String, categories: Set<String>, client: DatabaseClient,
        workspaceRevision: UInt, accountStore: AccountStore
    ) throws {
        try MerchantAPIProbe.validate(merchantID: merchantID, accessToken: token)
        guard syncTask == nil else { throw WorkspaceAccountError.importInProgress }
        let operationID = try accountStore.beginImport(accountID: client.accountID, workspaceRevision: workspaceRevision)
        AppSettings.setGMCMerchantID(merchantID, accountID: client.accountID)
        syncResult = nil
        syncPhase = .preparingMerchantCenter
        syncTask = Task {
            defer {
                accountStore.endImport(operationID)
                syncPhase = nil
                syncTask = nil
            }
            await runMerchantAPI(merchantID: merchantID, token: token, categories: categories,
                                 client: client, accountStore: accountStore)
        }
    }

    private func runMerchantAPI(
        merchantID: String, token: String, categories: Set<String>, client: DatabaseClient, accountStore: AccountStore
    ) async {
        var progress: MerchantAPICatalogImport.Progress?
        var imported = 0
        var needsRefresh = false
        let clock = ContinuousClock()
        var lastRefresh: ContinuousClock.Instant?
        defer {
            if needsRefresh { accountStore.notifyMerchantProductsChanged(accountID: client.accountID) }
        }
        do {
            let targets = try await client.gmcAPITargets(categories: categories)
            guard !targets.isEmpty else {
                syncResult = "所选品类没有可匹配的 LSIN。"
                return
            }
            let spend = try await client.gmcAPISpendByProduct()
            let existing = try await client.gmcDownloadedProductIDs()
            let summary = try await MerchantAPICatalogImport.download(
                merchantID: merchantID, accessToken: token, categories: targets, spendByProduct: spend,
                existingProductIDs: existing, refreshToken: { rejected in
                    try await self.renewMerchantAPI(rejected: rejected)
                }
            ) { update in
                progress = update
                if !Task.isCancelled {
                    if case .renewingMerchantAPI = self.syncPhase { return }
                    self.syncPhase = .merchantAPI(update, importedSKUs: imported)
                }
            } importBatch: { batch in
                try await client.applyGMCBatch(batch.items)
                imported += batch.items.count
                needsRefresh = true
                let now = clock.now
                if lastRefresh.map({ now - $0 >= .seconds(1.5) }) ?? true {
                    accountStore.notifyMerchantProductsChanged(accountID: client.accountID)
                    lastRefresh = now
                    needsRefresh = false
                }
            }
            var message = "GMC 已更新 \(summary.productIDs.count) 件商品，导入 \(imported) 条 SKU，跳过 \(summary.skipped) 条无法核对的 SKU。"
            if !summary.unresolvedCategories.isEmpty {
                message += " \(summary.unresolvedCategories.count) 个品类无法确定 GMC 类目代码，已跳过（\(summary.unresolvedCategories.prefix(3).joined(separator: "、"))）。"
            }
            syncResult = message
        } catch {
            let reason: String
            if Task.isCancelled {
                reason = "已取消后续下载。"
            } else if (error as? URLError)?.code == .timedOut {
                let stage = progress.map { "\($0.category) · \($0.language) · \($0.message)。" } ?? ""
                reason = "\(stage)Google 请求超时，自动重试后仍未完成。"
            } else {
                reason = error.localizedDescription
            }
            syncResult = "已导入 \(imported) 条 SKU。\(reason)"
        }
    }

    private func renewMerchantAPI(rejected: String) async throws -> String {
        let prior = syncPhase
        syncPhase = .renewingMerchantAPI("令牌已过期，正在等待 Safari 刷新…")
        let token = try await GMCPlaygroundBridge.accessToken(replacing: rejected) { status in
            if !Task.isCancelled { self.syncPhase = .renewingMerchantAPI(status) }
        }
        try Task.checkCancellation()
        syncPhase = prior
        return token
    }

    private func runProductSync(
        filters: BIFilters, portal: URL, accountUUID: UUID,
        client: DatabaseClient, accountStore: AccountStore, operationID: UUID,
        refreshDashboard: @escaping @MainActor @Sendable () async -> Void
    ) async {
        let accountID = client.accountID
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(operationID.uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = Date()
        let runs = BIDownloadRun.batch(origin: .sync, filters: filters.resolved(through: now), createdAt: now)
        var detailResult: ImportResult?
        var salesImported = false
        do {
            try Task.checkCancellation()
            let files = try await downloadSyncReports(runs, to: folder, portal: portal, accountID: accountUUID)
            try Task.checkCancellation()
            connectedAccounts.insert(accountID)
            guard let details = files[.productDetail], let firstDetail = details.first,
                  let sales = files[.productSales], let firstSales = sales.first else {
                throw ImportPipelineError.invalidSyncData("同步所需的 BI Data 报表不完整。")
            }
            let result = try await PlaDeliveryDetailImporter(databaseClient: client).importFile(
                sourceURL: firstDetail, additionalSyncFiles: Array(details.dropFirst()), incrementalSync: true
            ) { [weak self] progress in
                await self?.updateSyncProgress(progress, report: .productDetail)
            }
            detailResult = result
            let salesResult = try await SalesReportImporter(databaseClient: client).importFile(
                sourceURL: firstSales, additionalSyncFiles: Array(sales.dropFirst()), incrementalSync: true
            ) { [weak self] progress in
                await self?.updateSyncProgress(progress, report: .productSales)
            }
            salesImported = true
            try await ImportPipelineRunner.finishImport(
                sourceKind: .plaDeliveryDetail, result: result, databaseClient: client,
                accountKind: .selfBuilt,
                onProgress: { [weak self] progress in await self?.updateSyncProgress(progress, report: .productDetail) },
                reloadFilterCatalogs: {},
                refreshDashboard: {
                    await refreshDashboard()
                    await accountStore.notifyDataChanged(accountID: accountID)
                }
            )
            let adsCount = try await client.countAdsProductDaily(importId: result.importId)
            let salesCount = try await client.countSalesDaily(importId: salesResult.importId)
            let biResult = "BI Data 已更新 \(adsCount) 条投放记录、\(salesCount) 条销售记录。"
            await synchronizeGMC(filters: filters, client: client, accountStore: accountStore, biResult: biResult)
        } catch {
            if (error as? BIWebSession.Failure)?.status == .needsLogin {
                connectedAccounts.remove(accountID)
            }
            if salesImported {
                accountStore.notifyDataChanged(accountID: accountID)
                syncResult = "两份报表已写入，更新看板时发生错误。\(error.localizedDescription)"
            } else if let detailResult {
                let cancelled = Task.isCancelled
                syncPhase = .finishing("正在刷新已导入的投放产品明细…")
                let refresh = Task {
                    try await ImportPipelineRunner.finishImport(
                        sourceKind: .plaDeliveryDetail, result: detailResult, databaseClient: client,
                        accountKind: .selfBuilt, onProgress: { _ in }, reloadFilterCatalogs: {},
                        refreshDashboard: { await accountStore.notifyDataChanged(accountID: accountID) }
                    )
                }
                var message = cancelled
                    ? "已取消同步。投放产品明细已更新，Product Sales 保留原有数据。"
                    : "投放产品明细已写入，Product Sales 导入未完成。\(error.localizedDescription)"
                if case let .failure(refreshError) = await refresh.result {
                    accountStore.notifyDataChanged(accountID: accountID)
                    message += " 刷新看板失败。\(refreshError.localizedDescription)"
                }
                syncResult = message
            } else if Task.isCancelled {
                accountStore.notifyDataChanged(accountID: accountID)
                syncResult = "已取消同步，原有数据已保留。"
            } else {
                syncResult = "同步未完成。\(error.localizedDescription)"
            }
        }
    }

    private func synchronizeGMC(
        filters: BIFilters, client: DatabaseClient, accountStore: AccountStore, biResult: String = ""
    ) async {
        var completed = 0
        var total = 0
        var updatedIDs = Set<String>()
        do {
            try Task.checkCancellation()
            let paths = (filters.selectedCategories?.map(\.path) ?? [filters.category]).map { path in
                path.components(separatedBy: " / ").joined(separator: ProductCategoryPath.storageSeparator)
            }
            let products = try await client.gmcProductsBySpend(categoryPaths: paths)
            guard !products.isEmpty else {
                syncResult = biResult + "当前品类和看板数据周期内没有可更新的 GMC 商品。"
                return
            }
            let targets = Dictionary(products.map { ($0.mpn, $0.productID) }, uniquingKeysWith: { first, _ in first })
            let folder = try await GMCDownloadFolder.access()
            defer { folder.stop() }
            let gmc = GMCProductSync()
            var batches: [GMCProductTypeBatch: Int] = [:]
            let separator = ProductCategoryPath.storageSeparator
            var categoryOrder: [String] = []
            var groups: [String: [GMCProduct]] = [:]
            for product in products {
                let depth = GMCProductSync.batchDepth(for: product.categoryPath, within: paths)
                let category = product.categoryPath.components(separatedBy: separator)
                    .prefix(depth).joined(separator: separator)
                if groups[category] == nil { categoryOrder.append(category) }
                groups[category, default: []].append(product)
            }
            var unmappedPaths = 0

            // Read a high-spend sample per batch category to learn the actual localized GMC names.
            for (index, path) in categoryOrder.enumerated() {
                try Task.checkCancellation()
                syncPhase = .merchantCenter(
                    completed: index, total: categoryOrder.count, message: "正在识别 GMC 商品类型和语言"
                )
                var found = false
                for product in (groups[path] ?? []).prefix(3) {
                    guard let sample = try await gmc.export(.product(product), from: folder.url) else { continue }
                    let localized = GMCProductSync.batches(for: product, samples: sample.productTypes, within: paths)
                    try await client.applyGMCBatch(sample.items)
                    updatedIDs.insert(product.productID)
                    accountStore.notifyDataChanged(accountID: client.accountID)
                    try sample.removeSourceFile()
                    guard !localized.isEmpty else { continue }
                    for batch in localized { batches[batch] = min(batches[batch] ?? index, index) }
                    found = true
                    break
                }
                if !found { unmappedPaths += 1 }
            }

            var seenPrefixes = Set<String>()
            let ordered = batches.keys.sorted {
                let left = ($0.language == "en" ? 0 : 1, batches[$0] ?? 0, $0.language, $0.prefix)
                let right = ($1.language == "en" ? 0 : 1, batches[$1] ?? 0, $1.language, $1.prefix)
                return left < right
            }.filter { seenPrefixes.insert($0.prefix.lowercased()).inserted }
            total = ordered.count
            guard !ordered.isEmpty else {
                throw GMCProductSyncError.unavailable("GMC 样本未提供可用的商品类型路径和语言。")
            }
            for batch in ordered {
                try Task.checkCancellation()
                let category = batch.prefix.components(separatedBy: ProductCategoryPath.selfBuiltLevelSeparator)
                    .last.map(ProductCategoryPath.displayName(fromSelfBuiltSegment:)) ?? batch.prefix
                let title = "\(category) · \(batch.language)"
                syncPhase = .merchantCenter(completed: completed, total: total, message: "正在下载 \(title)")
                if let result = try await gmc.export(.productType(batch, targets: targets), from: folder.url) {
                    try Task.checkCancellation()
                    syncPhase = .merchantCenter(completed: completed, total: total, message: "正在导入 \(title)")
                    try await client.applyGMCBatch(result.items)
                    updatedIDs.formUnion(result.items.map(\.productId))
                    if !result.items.isEmpty { accountStore.notifyDataChanged(accountID: client.accountID) }
                    try result.removeSourceFile()
                }
                completed += 1
            }
            let outstanding = products.count - updatedIDs.count
            syncResult = biResult + "GMC 已处理 \(completed) 批，更新 \(updatedIDs.count) 件商品，另有 \(outstanding) 件尚未核对。"
            if unmappedPaths > 0 { syncResult? += "有 \(unmappedPaths) 个 BI 类目未能匹配 GMC 商品类型。" }
        } catch is CancellationError {
            syncResult = biResult + "已取消 GMC 同步，已更新 \(updatedIDs.count) 件商品。"
        } catch {
            let progress = total > 0 ? "已完成 \(completed) / \(total) 批。" : ""
            syncResult = biResult + "GMC 同步未完成。\(progress)\(error.localizedDescription)"
        }
    }

    private func downloadSyncReports(
        _ runs: [BIDownloadRun], to folder: URL, portal: URL, accountID: UUID
    ) async throws -> [BIReport: [URL]] {
        let outputs = runs.map { run in
            folder.appendingPathComponent(run.id.uuidString).appendingPathExtension(run.reportKind.fileExtension)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        syncPhase = .downloading(completed: 0, total: runs.count)
        try await withThrowingTaskGroup(of: Void.self) { group in
            let maxConcurrentDownloads = 2
            let downloads = zip(runs, outputs)
            var pending = downloads.dropFirst(maxConcurrentDownloads).makeIterator()
            var completed = 0

            for (run, output) in downloads.prefix(maxConcurrentDownloads) {
                group.addTask {
                    try await Self.downloadSyncReport(run, to: output, portal: portal, accountID: accountID)
                }
            }
            while try await group.next() != nil {
                try Task.checkCancellation()
                completed += 1
                syncPhase = .downloading(completed: completed, total: runs.count)

                if let (run, output) = pending.next() {
                    group.addTask {
                        try await Self.downloadSyncReport(run, to: output, portal: portal, accountID: accountID)
                    }
                }
            }
        }

        // Import files in category order even when downloads finish out of order.
        var files: [BIReport: [URL]] = [:]
        for (run, output) in zip(runs, outputs) {
            files[run.reportKind, default: []].append(output)
        }
        return files
    }

    private static func downloadSyncReport(_ run: BIDownloadRun, to output: URL, portal: URL, accountID: UUID) async throws {
        try Task.checkCancellation()
        // A session owns its download destination and cancellation state.
        let browser = BIWebSession(portal: portal, accountID: accountID)
        browser.open()
        try await browser.export(run, to: output, onSubmissionStarted: {}) { _ in }
    }

    private func updateSyncProgress(_ progress: ImportProgress, report: BIReport) {
        guard !Task.isCancelled else { return }
        switch progress.phase {
        case .finalizing, .rebuildingMetrics, .refreshingDashboard, .completed:
            syncPhase = .finishing(progress.message ?? "正在完成同步…")
        case .failed, .cancelled:
            break
        default:
            syncPhase = .importing(report, progress)
        }
    }

    @discardableResult
    func savePreset(_ preset: BIPreset, accountID: String) -> Bool {
        change(accountID) { $0.presets.append(preset) }
    }

    @discardableResult
    func saveSchedule(_ schedule: BISchedule, accountID: String) -> Bool {
        var schedule = schedule
        schedule.updateNextRun(after: .now)
        return change(accountID) { workspace in
            if let index = workspace.schedules.firstIndex(where: { $0.id == schedule.id }) {
                workspace.schedules[index] = schedule
            } else {
                workspace.schedules.append(schedule)
            }
        }
    }

    @discardableResult
    func enqueue(_ filters: BIFilters, origin: BIDownloadRun.Origin, accountID: String, includeProductDetail: Bool = false) -> Bool {
        guard workspaces[accountID]?.portal != nil else { return false }
        let now = Date()
        let runs = BIDownloadRun.batch(origin: origin, filters: filters.resolved(through: now), createdAt: now, includeProductDetail: includeProductDetail)
        guard change(accountID, { $0.runs.insert(contentsOf: runs, at: 0) }) else { return false }
        dispatchNext()
        return true
    }

    func retry(_ id: UUID, accountID: String) {
        updateRun(id, accountID: accountID) {
            $0.status = .queued
            $0.detail = nil
        }
        dispatchNext()
    }

    func downloadURL(for run: BIDownloadRun, accountID: String) -> URL? {
        accountDirectory(accountID)?.appendingPathComponent(run.id.uuidString)
            .appendingPathComponent(run.reportKind.rawValue).appendingPathExtension(run.reportKind.fileExtension)
    }

    func hasImportedReport(_ run: BIDownloadRun, accountID: String) -> Bool {
        guard run.origin == .scheduled, run.status == .completed,
              let source = downloadURL(for: run, accountID: accountID) else { return false }
        return FileManager.default.fileExists(atPath: CategoryReportArchive.url(for: source).path)
    }

    static func copyToDownloads(_ source: URL, for run: BIDownloadRun) throws -> URL {
        let files = FileManager.default
        let folder = try files.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let weeks = [run.filters.firstWeek, run.filters.lastWeek].compactMap { $0 }.filter {
            $0.range(of: #"^[0-9]{4}-W[0-9]{2}$"#, options: .regularExpression) != nil
        }
        let stem = ([run.reportKind.rawValue] + weeks + [String(run.id.uuidString.prefix(8))]).joined(separator: "_")
        let fileExtension = run.reportKind.fileExtension
        var destination = folder.appendingPathComponent(stem).appendingPathExtension(fileExtension)
        var copy = 2
        while files.fileExists(atPath: destination.path) {
            if files.contentsEqual(atPath: source.path, andPath: destination.path) { return destination }
            destination = folder.appendingPathComponent("\(stem)_\(copy)").appendingPathExtension(fileExtension)
            copy += 1
        }
        try files.copyItem(at: source, to: destination)
        return destination
    }

    private func accountDirectory(_ accountID: String) -> URL? {
        guard UUID(uuidString: accountID) != nil else { return nil }
        return storage?.appendingPathComponent(accountID, isDirectory: true)
    }

    @discardableResult
    private func change(_ id: String, _ edit: (inout BIWorkspace) -> Void) -> Bool {
        guard let storage else { return false }
        var updated = workspaces
        edit(&updated[id, default: BIWorkspace()])
        do {
            try JSONEncoder().encode(updated).write(to: storage.appendingPathComponent("tasks.json"), options: .atomic)
            workspaces = updated
            return true
        } catch {
            errorMessage = "无法保存 BI Data 任务。\(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    private func updateRun(_ id: UUID, accountID: String, _ edit: (inout BIDownloadRun) -> Void) -> Bool {
        change(accountID) {
            guard let index = $0.runs.firstIndex(where: { $0.id == id }) else { return }
            edit(&$0.runs[index])
        }
    }

    private func dispatchNext() {
        guard storage != nil else { return }

        let now = Date()
        for (id, workspace) in workspaces.sorted(by: { $0.key < $1.key }) {
            guard workspace.portal != nil else { continue }
            let due = workspace.schedules.filter { schedule in
                schedule.enabled && schedule.nextRun.map { $0 <= now } == true
            }
            if !due.isEmpty {
                guard change(id, { updated in
                    for schedule in due {
                        guard let index = updated.schedules.firstIndex(where: { $0.id == schedule.id }),
                              let preset = updated.effectivePresets.first(where: { $0.id == schedule.presetID }),
                              let occurrence = BIReportCalendar.occurrence(
                                  hour: schedule.hour, minute: schedule.minute, near: now, next: false
                              ) else { continue }
                        let runs = BIDownloadRun.batch(
                            origin: .scheduled,
                            filters: preset.filters.resolved(through: occurrence),
                            createdAt: now
                        )
                        updated.runs.insert(contentsOf: runs, at: 0)
                        updated.schedules[index].updateNextRun(after: now)
                    }
                }) else { return }
            }
        }

        guard preparingRun == nil else { return }
        let pending = workspaces.flatMap { id, workspace in
            workspace.runs.filter {
                [.queued, .submitting, .generating, .downloading].contains($0.status) && !activeRuns.contains($0.id)
            }.map { (id, $0) }
        }
        if let (id, run) = pending.min(by: { $0.1.submittedAt < $1.1.submittedAt }) {
            export(run, accountID: id)
        }
    }

    private func export(_ run: BIDownloadRun, accountID: String) {
        guard let portal = workspaces[accountID]?.portal,
              let account = UUID(uuidString: accountID),
              let output = downloadURL(for: run, accountID: accountID) else { return }
        preparingRun = run.id
        activeRuns.insert(run.id)
        if run.status == .queued {
            updateRun(run.id, accountID: accountID) { $0.status = .submitting }
        }
        Task { [weak self] in
            guard let self else { return }
            defer {
                self.activeRuns.remove(run.id)
                if self.preparingRun == run.id { self.preparingRun = nil }
            }
            let browser = BIWebSession(portal: portal, accountID: account)
            browser.open()
            do {
                try await browser.export(run, to: output, onSubmissionStarted: {
                    self.preparingRun = nil
                    self.dispatchNext()
                }) { status in
                    self.connectedAccounts.insert(accountID)
                    self.updateRun(run.id, accountID: accountID) { $0.status = status }
                }
                if run.origin == .scheduled {
                    await self.importScheduledReport(run, from: output, accountID: accountID)
                    return
                }
                self.updateRun(run.id, accountID: accountID) {
                    $0.status = .completed
                    $0.detail = nil
                }
                do {
                    _ = try Self.copyToDownloads(output, for: run)
                } catch {
                    self.errorMessage = "报表已保存在应用中，但无法复制到「下载」。\(error.localizedDescription)"
                }
            } catch {
                let failure = error as? BIWebSession.Failure
                if failure?.status == .needsLogin { self.connectedAccounts.remove(accountID) }
                self.updateRun(run.id, accountID: accountID) {
                    $0.status = failure?.status ?? .failed
                    $0.detail = failure?.message ?? "无法完成 BI Data 操作，请检查报表页面后重试。"
                }
            }
        }
    }

    private func importScheduledReport(_ run: BIDownloadRun, from source: URL, accountID: String) async {
        do {
            try await CategoryReportArchive.importReport(run.reportKind, from: source,
                                                         countrySummary: run.summaryForRunID != nil)
        } catch {
            updateRun(run.id, accountID: accountID) {
                $0.status = .failed
                $0.detail = "下载成功，但导入失败。原文件已保存在应用中。\(error.localizedDescription)"
            }
            return
        }
        guard updateRun(run.id, accountID: accountID, {
            $0.status = .completed
            $0.detail = nil
        }) else { return }
        do {
            try FileManager.default.removeItem(at: source)
        } catch {
            updateRun(run.id, accountID: accountID) {
                $0.detail = "报表已导入，但无法删除原文件。\(error.localizedDescription)"
            }
        }
    }

    private func launch(_ accountID: String, operation: @escaping @MainActor () async -> Void) {
        busyAccount = accountID
        command = Task { [weak self] in
            await operation()
            self?.busyAccount = nil
            self?.command = nil
        }
    }
}
