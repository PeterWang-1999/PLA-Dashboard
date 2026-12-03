import CryptoKit
import Foundation
import SafariServices

enum GMCPlaygroundBridge {
    @MainActor
    static func accessToken(replacing previousToken: String? = nil, onStatus: (String) -> Void) async throws -> String {
        let files = FileManager.default
        guard let group = Bundle.main.object(forInfoDictionaryKey: "GMCAppGroup") as? String,
              let container = files.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw GMCProductSyncError.unavailable("无法连接 Safari 扩展的共享目录。")
        }

        let id = UUID()
        let directory = container.appendingPathComponent("GMCPlayground", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
        let key = Curve25519.KeyAgreement.PrivateKey()
        let waitSeconds = previousToken == nil ? 180 : 300
        let fingerprint = previousToken.map { SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", Int($0)) }.joined() }
        let pending = Pending(publicKey: key.publicKey.rawRepresentation, expiresAt: Date().addingTimeInterval(TimeInterval(waitSeconds)),
                              rejectedFingerprint: fingerprint)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        try JSONEncoder().encode(pending).write(to: directory.appendingPathComponent("request.json"), options: .atomic)

        let responseURL = directory.appendingPathComponent("response.json")
        let statusURL = directory.appendingPathComponent("status")
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(waitSeconds)
        var nextWake = clock.now
        var lastStatus: String?
        while clock.now < deadline {
            try Task.checkCancellation()
            if let data = try? Data(contentsOf: responseURL) {
                let response = try JSONDecoder().decode(Response.self, from: data)
                let browserKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: response.publicKey)
                let secret = try key.sharedSecretFromKeyAgreement(with: browserKey)
                let symmetric = secret.hkdfDerivedSymmetricKey(
                    using: SHA256.self, salt: Data(id.uuidString.utf8),
                    sharedInfo: Data("PLA GMC Playground".utf8), outputByteCount: 32
                )
                let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: response.ciphertext), using: symmetric)
                guard let token = String(data: clear, encoding: .utf8) else {
                    throw GMCProductSyncError.unavailable("Safari 扩展返回了无效的令牌。")
                }
                guard token != previousToken else {
                    throw GMCProductSyncError.unavailable("Safari 返回的仍是已失效的令牌，请在 Playground 重新授权。")
                }
                return token
            }
            if let status = try? String(contentsOf: statusURL, encoding: .utf8), status != lastStatus {
                lastStatus = status
                switch status {
                case "no-tab", "wrong-page":
                    onStatus("Safari 已连接，目前没有找到 Playground 标签页。打开后可切回应用等待。")
                case "multiple-tabs":
                    onStatus("找到多个 Playground 标签页。请在你要使用的页面点击扩展中的「填入 PLA Dashboard」。")
                case "unavailable":
                    onStatus("Safari 已连接，但未能读取 Playground。请在该页点击扩展中的「填入 PLA Dashboard」。")
                case "no-token":
                    onStatus("已连接 Playground。请在第 2 步获取或刷新 Access token。")
                case "refreshing":
                    onStatus("正在通过 Playground 刷新令牌。任务会在收到新令牌后继续。")
                case "wrong-scope":
                    onStatus("当前 Playground 授权未包含 Merchant Center 权限。请重新授权 content 范围。")
                default: break
                }
            }
            if clock.now >= nextWake {
                SFSafariApplication.dispatchMessage(
                    withName: "gmcPlaygroundRequested", toExtensionWithIdentifier: GMCProductSync.extensionID,
                    userInfo: nil
                ) { _ in }
                nextWake = clock.now + .seconds(8)
            }
            try await Task.sleep(for: .milliseconds(400))
        }
        throw GMCProductSyncError.unavailable("未收到 Safari 令牌。请在 Safari 的授权页面点击扩展中的「填入 PLA Dashboard」后重试。")
    }

    private struct Pending: Encodable {
        let publicKey: Data
        let expiresAt: Date
        let rejectedFingerprint: String?
    }

    private struct Response: Decodable {
        let publicKey: Data
        let ciphertext: Data
    }
}
