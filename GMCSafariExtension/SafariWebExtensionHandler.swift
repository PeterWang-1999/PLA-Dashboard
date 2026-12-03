import CryptoKit
import Foundation
import SafariServices
import os

final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let response = NSExtensionItem()
        do {
            guard let request = (context.inputItems.first as? NSExtensionItem)?
                .userInfo?[SFExtensionMessageKey] as? [String: String],
                  let group = Bundle.main.object(forInfoDictionaryKey: "GMCAppGroup") as? String,
                  let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
                throw CocoaError(.fileReadNoPermission)
            }

            let queue = container.appendingPathComponent("GMC", isDirectory: true)
            response.userInfo = [SFExtensionMessageKey: try reply(to: request, in: queue)]
        } catch {
            response.userInfo = [SFExtensionMessageKey: [
                "active": false,
                "message": "Safari 扩展无法访问 GMC 共享目录（\((error as NSError).domain) \((error as NSError).code)）。"
            ]]
        }
        context.completeRequest(returningItems: [response], completionHandler: nil)
    }

    private func reply(to request: [String: String], in queue: URL) throws -> [String: Any] {
        let files = FileManager.default
        let action = request["action"]
        if action == "playgroundRequest" || action == "playgroundToken" || action == "playgroundStatus" {
            let directory = queue.deletingLastPathComponent().appendingPathComponent("GMCPlayground", isDirectory: true)
            return try playgroundReply(to: request, in: directory)
        }
        if action == "next" || action == "peek" || action == "diagnose" {
            try files.createDirectory(at: queue, withIntermediateDirectories: true)
            let jobs = try files.contentsOfDirectory(at: queue, includingPropertiesForKeys: nil)
            if request["probe"] == "true" { return ["active": true] }
            for job in jobs {
                guard let id = UUID(uuidString: job.lastPathComponent),
                      let data = try? Data(contentsOf: job.appendingPathComponent("pending")),
                      let pending = try? JSONDecoder().decode(PendingExport.self, from: data),
                      pending.expiresAt > Date(),
                      (pending.mpn != nil) != (pending.productType != nil),
                      !files.fileExists(atPath: job.appendingPathComponent("started").path) else { continue }
                if action == "diagnose" {
                    if let stage = request["stage"] {
                        let filename = stage.hasPrefix("noProductTab") ? "no-visible-tab" : "diagnostic"
                        try Data(stage.utf8).write(to: job.appendingPathComponent(filename), options: .atomic)
                        Logger(subsystem: "Peter-Wang.PLADashboard", category: "GMC").notice("Safari queue: \(stage, privacy: .public)")
                    }
                    return ["active": true]
                }
                if action == "peek" { return ["pending": true] }
                guard (try? Data().write(to: job.appendingPathComponent("started"), options: .withoutOverwriting)) != nil else {
                    continue
                }
                var result: [String: Any] = ["active": true, "id": id.uuidString]
                result["mpn"] = pending.mpn
                result["productType"] = pending.productType
                return result
            }
            return ["active": true]
        }
        guard let rawID = request["id"], let id = UUID(uuidString: rawID) else {
            return ["active": false]
        }
        let job = queue.appendingPathComponent(id.uuidString, isDirectory: true)
        guard files.fileExists(atPath: job.appendingPathComponent("pending").path),
              files.fileExists(atPath: job.appendingPathComponent("started").path) else {
            return ["active": false]
        }
        if let status = request["status"], ["ready", "missing", "failed"].contains(status) {
            let payload = try JSONEncoder().encode(request)
            try payload.write(to: job.appendingPathComponent("receipt.json"), options: .atomic)
        }
        return ["active": true]
    }

    private func playgroundReply(to request: [String: String], in directory: URL) throws -> [String: Any] {
        let files = FileManager.default
        guard let jobs = try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return ["active": false]
        }
        let now = Date()
        let waiting: [(UUID, URL, PlaygroundRequest)] = jobs.compactMap { job in
            guard let id = UUID(uuidString: job.lastPathComponent),
                  let data = try? Data(contentsOf: job.appendingPathComponent("request.json")),
                  let pending = try? JSONDecoder().decode(PlaygroundRequest.self, from: data) else { return nil }
            guard pending.expiresAt > now else {
                try? files.removeItem(at: job)
                return nil
            }
            guard !files.fileExists(atPath: job.appendingPathComponent("response.json").path) else { return nil }
            return (id, job, pending)
        }
        guard waiting.count == 1, let (id, job, pending) = waiting.first else {
            return ["active": false]
        }
        if request["action"] == "playgroundRequest" {
            var reply: [String: Any] = ["active": true, "id": id.uuidString]
            reply["rejectedFingerprint"] = pending.rejectedFingerprint
            return reply
        }

        guard request["id"] == id.uuidString else { return ["active": false] }
        if request["action"] == "playgroundStatus" {
            guard let status = request["status"],
                  ["no-tab", "unavailable", "no-token", "wrong-scope", "wrong-page", "multiple-tabs", "refreshing"].contains(status) else {
                return ["active": false]
            }
            let statusURL = job.appendingPathComponent("status")
            // An unrelated Safari profile may report no page while the authorized page is already connected.
            if status == "no-tab", let prior = try? String(contentsOf: statusURL, encoding: .utf8),
               ["no-token", "wrong-scope", "multiple-tabs", "unavailable", "refreshing"].contains(prior) {
                return ["active": true]
            }
            try Data(status.utf8).write(to: statusURL, options: .atomic)
            return ["active": true]
        }
        guard let token = request["accessToken"], token.utf8.count <= 4096,
              token.range(of: #"\A[A-Za-z0-9._~+/=-]{20,}\z"#, options: .regularExpression) != nil else {
            return ["active": false]
        }
        let receiver = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: pending.publicKey)
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let secret = try ephemeral.sharedSecretFromKeyAgreement(with: receiver)
        let symmetric = secret.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: Data(id.uuidString.utf8),
            sharedInfo: Data("PLA GMC Playground".utf8), outputByteCount: 32
        )
        let sealed = try AES.GCM.seal(Data(token.utf8), using: symmetric)
        guard let ciphertext = sealed.combined else { return ["active": false] }
        let response = PlaygroundResponse(publicKey: ephemeral.publicKey.rawRepresentation, ciphertext: ciphertext)
        let temporary = job.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: temporary) }
        try JSONEncoder().encode(response).write(to: temporary, options: .withoutOverwriting)
        // Publish a complete reply once, even if the extension popup and background race.
        do {
            try files.linkItem(at: temporary, to: job.appendingPathComponent("response.json"))
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            return ["active": false]
        }
        return ["active": true]
    }

    private struct PlaygroundRequest: Decodable {
        let publicKey: Data
        let expiresAt: Date
        let rejectedFingerprint: String?
    }

    private struct PlaygroundResponse: Encodable {
        let publicKey: Data
        let ciphertext: Data
    }

    private struct PendingExport: Decodable {
        let mpn: String?
        let productType: String?
        let expiresAt: Date
    }
}
