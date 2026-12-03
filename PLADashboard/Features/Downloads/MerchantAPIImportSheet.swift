import AppKit
import SwiftUI

struct MerchantAPIImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AccountStore.self) private var accountStore
    @Environment(BIDownloadStore.self) private var downloads

    let client: DatabaseClient
    let accountName: String
    let workspaceRevision: UInt

    @State private var merchantID = ""
    @State private var accessToken = ""
    @State private var categories: [String] = []
    @State private var firstLevel: FirstLevel = .none
    @State private var secondLevel = ""
    @State private var tokenTask: Task<Void, Never>?
    @State private var tokenFeedback: String?
    @State private var feedback: String?

    private enum FirstLevel: Hashable {
        case none, configured, root(String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("GMC API 下载与导入")
                .font(.title2.weight(.semibold))
            LabeledContent("目标工作区", value: accountName)
            Text("按看板当前周期的消费从高到低处理品类，英语优先。启动后可继续操作看板，导入进度会显示在顶部。")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Merchant Center 商户 ID", text: $merchantID, prompt: Text("商户 ID 数字"))
                SecureField("Access token", text: $accessToken, prompt: Text("粘贴 Playground 第 2 步的令牌"))
                    .onChange(of: accessToken) { _, value in
                        if !value.isEmpty { tokenTask?.cancel() }
                    }
                HStack {
                    if tokenTask == nil {
                        Button("从 Safari 获取令牌", action: requestToken)
                    } else {
                        Button("取消等待") { tokenTask?.cancel() }
                    }
                    Button("在 Safari 打开 Playground", action: openPlayground)
                }
                Picker("一级品类", selection: $firstLevel) {
                    Text("请选择").tag(FirstLevel.none)
                    if configuredRoots.count > 1 {
                        Text("账户默认（\(configuredRoots.count) 个一级品类）").tag(FirstLevel.configured)
                    }
                    ForEach(firstLevels, id: \.self) { Text($0).tag(FirstLevel.root($0)) }
                }
                .onChange(of: firstLevel) { _, _ in secondLevel = "" }
                if firstLevel != .none {
                    Picker("二级品类", selection: $secondLevel) {
                        Text("全部二级品类").tag("")
                        ForEach(secondLevels, id: \.self) { path in
                            Text(firstLevel == .configured ? path : (path.components(separatedBy: ProductCategoryPath.storageSeparator).last ?? path)).tag(path)
                        }
                    }
                }
            }
            .formStyle(.columns)

            if let tokenFeedback {
                Text(tokenFeedback).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            if let feedback {
                Text(feedback)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("关闭", role: .cancel) { dismiss() }
                Spacer()
                Button("开始后台同步", action: download)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedMerchantID.isEmpty || trimmedToken.isEmpty ||
                              selectedCategories.isEmpty || accountStore.isImportInProgress)
            }
        }
        .padding(24)
        .frame(width: 560)
        .task {
            merchantID = AppSettings.gmcMerchantID(accountID: client.accountID)
            do {
                categories = try await client.gmcAPICategories()
                if configuredRoots.count > 1 {
                    firstLevel = .configured
                } else if let root = configuredRoots.first {
                    firstLevel = .root(root)
                }
                if categories.isEmpty { feedback = "工作区还没有可用的二级品类，请先导入 BI 投放产品明细。" }
            } catch {
                feedback = error.localizedDescription
            }
        }
        .onDisappear { tokenTask?.cancel() }
    }

    private var firstLevels: [String] {
        Set(categories.compactMap { $0.components(separatedBy: ProductCategoryPath.storageSeparator).first }).sorted()
    }

    private var secondLevels: [String] {
        let roots: [String]
        switch firstLevel {
        case .none: return []
        case .configured: roots = configuredRoots
        case .root(let name): roots = [name]
        }
        return categories.filter { path in roots.contains { path.hasPrefix($0 + ProductCategoryPath.storageSeparator) } }
    }

    private var configuredRoots: [String] {
        let filters = BIFilters().usingDefaultCategories(downloads.workspace(client.accountID).defaultCategories)
        let paths = filters.selectedCategories?.map(\.path) ?? [filters.category]
        let roots = paths.compactMap {
            $0.replacingOccurrences(of: " / ", with: ProductCategoryPath.storageSeparator)
                .components(separatedBy: ProductCategoryPath.storageSeparator).first
        }
        return firstLevels.filter { level in roots.contains { $0.caseInsensitiveCompare(level) == .orderedSame } }
    }

    private var selectedCategories: Set<String> {
        return secondLevel.isEmpty ? Set(secondLevels) : [secondLevel]
    }

    private var trimmedMerchantID: String { merchantID.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedToken: String { accessToken.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func requestToken() {
        tokenFeedback = "正在等待 Safari。首次使用请启用扩展并允许访问 Playground，也可在该页面点击扩展中的「填入 PLA Dashboard」。"
        tokenTask = Task {
            defer { tokenTask = nil }
            do {
                let token = try await GMCPlaygroundBridge.accessToken { tokenFeedback = $0 }
                try Task.checkCancellation()
                accessToken = token
                tokenFeedback = "已从 Safari 填入本次令牌。"
            } catch is CancellationError {
                tokenFeedback = accessToken.isEmpty ? nil : tokenFeedback
            } catch {
                tokenFeedback = error.localizedDescription
            }
        }
    }

    private func openPlayground() {
        guard let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") else {
            tokenFeedback = "找不到 Safari。"
            return
        }
        NSWorkspace.shared.open([MerchantAPIProbe.playgroundURL], withApplicationAt: safari, configuration: .init()) { _, _ in }
    }

    private func download() {
        do {
            try downloads.synchronizeMerchantAPI(
                merchantID: trimmedMerchantID, token: trimmedToken, categories: selectedCategories,
                client: client, workspaceRevision: workspaceRevision, accountStore: accountStore
            )
            accessToken = ""
            dismiss()
        } catch {
            feedback = error.localizedDescription
        }
    }
}
