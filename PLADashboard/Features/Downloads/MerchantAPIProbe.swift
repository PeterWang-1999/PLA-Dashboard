import Foundation

struct MerchantAPIProbe {
    struct Sample: Sendable {
        let count: Int
        let offerID: String
        let title: String?
        let json: Data
    }

    static let playgroundURL = URL(string: "https://developers.google.com/oauthplayground/")!

    static func readSample(merchantID: String, accessToken: String) async throws -> Sample {
        try validate(merchantID: merchantID, accessToken: accessToken)
        let session = makeSession()
        defer { session.finishTasksAndInvalidate() }
        let data = try await request(session: session, accessToken: accessToken,
                                     path: "/products/v1/accounts/\(merchantID)/products", query: [.init(name: "pageSize", value: "10")])
        return try sample(from: data, merchantID: merchantID)
    }

    static func validate(merchantID: String, accessToken: String) throws {
        guard merchantID.range(of: #"\A[0-9]{1,20}\z"#, options: .regularExpression) != nil else {
            throw ProbeError.invalidMerchantID
        }
        guard accessToken.range(of: #"\A[A-Za-z0-9._~+/=-]+\z"#, options: .regularExpression) != nil else {
            throw ProbeError.invalidToken
        }

    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpMaximumConnectionsPerHost = 16
        return URLSession(configuration: configuration, delegate: RejectRedirects(), delegateQueue: nil)
    }

    static func request(
        session: URLSession, accessToken: String, path: String,
        query: [URLQueryItem] = [], postBody: Data? = nil
    ) async throws -> Data {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "merchantapi.googleapis.com"
        components.path = path
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else { throw ProbeError.invalidResponse }
        var request = URLRequest(url: url, timeoutInterval: postBody == nil ? 45 : 120)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let postBody {
            request.httpMethod = "POST"
            request.httpBody = postBody
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        for attempt in 0...2 {
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch let error as URLError where attempt < 2 &&
                (error.code == .timedOut || error.code == .networkConnectionLost) {
                try await Task.sleep(for: .seconds(1 << attempt))
                continue
            }
            guard let response = response as? HTTPURLResponse else { throw ProbeError.invalidResponse }
            if response.statusCode == 200 { return data }
            guard attempt < 2, response.statusCode == 429 || (500...599).contains(response.statusCode) else {
                throw ProbeError.http(response.statusCode)
            }
            let retryAfter = response.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
            try await Task.sleep(for: .seconds(min(max(retryAfter ?? (1 << attempt), 1), 60)))
        }
        throw ProbeError.invalidResponse
    }

    static func sample(from data: Data, merchantID: String) throws -> Sample {
        guard let page = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProbeError.invalidResponse
        }
        guard let rawProducts = page["products"] else { throw ProbeError.emptyPage }
        guard let products = rawProducts as? [[String: Any]] else { throw ProbeError.invalidResponse }
        guard let product = products.randomElement() else { throw ProbeError.emptyPage }
        let prefix = "accounts/\(merchantID)/products/"
        guard products.allSatisfy({ ($0["name"] as? String)?.hasPrefix(prefix) == true }),
              let offerID = product["offerId"] as? String, !offerID.isEmpty else {
            throw ProbeError.invalidResponse
        }
        let attributes = product["productAttributes"] as? [String: Any]
        let json = try JSONSerialization.data(withJSONObject: product, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return Sample(count: products.count, offerID: offerID, title: attributes?["title"] as? String, json: json)
    }

    private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    enum ProbeError: LocalizedError {
        case invalidMerchantID, invalidToken, invalidResponse, emptyPage, http(Int)

        var errorDescription: String? {
            switch self {
            case .invalidMerchantID: "请填写纯数字的 Merchant Center 商户 ID。"
            case .invalidToken: "请粘贴 Google OAuth Playground 的 Access token。"
            case .invalidResponse: "Google 返回的响应不符合此商户的商品列表格式。"
            case .emptyPage: "Google 返回 HTTP 200，但这一页没有商品。"
            case .http(401): "HTTP 401。请在 Google OAuth Playground 刷新 Access token 后重试。"
            case .http(403): "HTTP 403。请确认已授权 Merchant Center 范围，并使用能访问该商户的 Google 账号。"
            case .http(429): "HTTP 429。Google 限制了请求频率，请稍后重试。"
            case .http(let status): "Google Merchant API 返回 HTTP \(status)。"
            }
        }
    }
}
