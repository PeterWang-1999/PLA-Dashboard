import Foundation

struct WeeklyReportArchive<Value: Codable>: Codable {
    let version: Int
    let all: Value
    let byCountry: [String: Value]

    init(all: Value, byCountry: [String: Value]) {
        version = 2
        self.all = all
        self.byCountry = byCountry
    }

    init(from decoder: Decoder) throws {
        guard let fields = try? decoder.container(keyedBy: CodingKeys.self), fields.contains(.version) else {
            // Legacy channel arrays and non-string-keyed ad dictionaries were encoded directly.
            self.init(all: try Value(from: decoder), byCountry: [:])
            return
        }
        guard try fields.decode(Int.self, forKey: .version) == 2 else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: fields, debugDescription: "无法识别周报归档版本。")
        }
        self.init(all: try fields.decode(Value.self, forKey: .all),
                  byCountry: try fields.decode([String: Value].self, forKey: .byCountry))
    }
}

extension WeeklyReportArchive: Sendable where Value: Sendable {}
