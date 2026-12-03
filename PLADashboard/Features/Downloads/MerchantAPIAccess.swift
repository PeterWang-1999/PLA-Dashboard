import Foundation

/// Lets all requests in a sync share one Safari renewal, without discarding their current page or SKU.
actor MerchantAPIAccess {
    private var token: String
    private let session: URLSession
    private let refresh: @Sendable (String) async throws -> String
    private var renewal: Task<String, Error>?
    private var cancelled = false

    init(token: String, session: URLSession, refresh: @escaping @Sendable (String) async throws -> String) {
        self.token = token
        self.session = session
        self.refresh = refresh
    }

    func request(path: String, query: [URLQueryItem] = [], postBody: Data? = nil) async throws -> Data {
        let used = try await renewal?.value ?? token
        do {
            return try await MerchantAPIProbe.request(session: session, accessToken: used, path: path, query: query, postBody: postBody)
        } catch MerchantAPIProbe.ProbeError.http(401) {
            let replacement = try await renew(rejected: used)
            try Task.checkCancellation()
            return try await MerchantAPIProbe.request(session: session, accessToken: replacement, path: path, query: query, postBody: postBody)
        }
    }

    func renew(rejected: String) async throws -> String {
        try Task.checkCancellation()
        guard !cancelled else { throw CancellationError() }
        if token != rejected { return token }
        if let renewal { return try await renewal.value }

        let refresh = self.refresh
        let task = Task { try await refresh(rejected) }
        renewal = task
        defer { renewal = nil }
        let replacement = try await task.value
        guard !cancelled else { throw CancellationError() }
        guard replacement != rejected else { throw MerchantAPIProbe.ProbeError.http(401) }
        token = replacement
        return replacement
    }

    func cancel() {
        cancelled = true
        renewal?.cancel()
    }
}
