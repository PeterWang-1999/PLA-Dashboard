import SwiftUI
import UniformTypeIdentifiers

struct MerchantAPIProbeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var merchantID = ""
    @State private var accessToken = ""
    @State private var requestTask: Task<Void, Never>?
    @State private var sample: MerchantAPIProbe.Sample?
    @State private var feedback: String?
    @State private var showsExporter = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("GMC API 试读")
                .font(.title2.weight(.semibold))

            Text("使用 Google OAuth Playground 第 2 步的 Access token，读取最多 10 条商品并随机保存一条 JSON。令牌仅用于本次请求。")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Link("打开 Google OAuth Playground", destination: MerchantAPIProbe.playgroundURL)

            Form {
                TextField("Merchant Center 商户 ID", text: $merchantID, prompt: Text("商户 ID 数字"))
                    .onChange(of: merchantID) { _, _ in
                        sample = nil
                        feedback = nil
                    }
                SecureField("Access token", text: $accessToken)
            }
            .formStyle(.columns)
            .disabled(requestTask != nil)

            if requestTask != nil {
                ProgressView("正在读取 GMC 商品…")
                    .controlSize(.small)
            }

            if let sample {
                VStack(alignment: .leading, spacing: 4) {
                    Text("HTTP 200 · 读取 \(sample.count) 条商品")
                        .fontWeight(.medium)
                    Text(sample.offerID)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                    if let title = sample.title {
                        Text(title)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .accessibilityElement(children: .combine)
            }

            if let feedback {
                Text(feedback)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("关闭", role: .cancel) { dismiss() }
                Spacer()
                Button("读取商品", action: startRequest)
                    .disabled(trimmedMerchantID.isEmpty || accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || requestTask != nil)
                if sample != nil {
                    Button("保存样本 JSON…") { showsExporter = true }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 500)
        .fileExporter(
            isPresented: $showsExporter,
            document: sample.map { MerchantSampleDocument(data: $0.json) },
            contentType: .json,
            defaultFilename: "gmc-product-sample"
        ) { result in
            switch result {
            case .success(let url):
                feedback = "已保存 \(url.lastPathComponent)。"
            case .failure:
                feedback = ExportSaveFeedback.message(for: result)
            }
        }
        .onDisappear { requestTask?.cancel() }
    }

    private var trimmedMerchantID: String {
        merchantID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func startRequest() {
        let id = trimmedMerchantID
        let token = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        accessToken = ""
        feedback = nil
        sample = nil
        requestTask = Task {
            defer { requestTask = nil }
            do {
                let result = try await MerchantAPIProbe.readSample(merchantID: id, accessToken: token)
                try Task.checkCancellation()
                sample = result
            } catch {
                guard !Task.isCancelled else { return }
                feedback = (error as? LocalizedError)?.errorDescription ?? "无法连接 Google Merchant API，请检查网络后重试。"
            }
        }
    }
}

private struct MerchantSampleDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let contents = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        data = contents
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
