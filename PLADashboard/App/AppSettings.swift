import SwiftUI

enum WeeklyCountryStyle: String {
    case bubble, map

    init(storedValue: String?) {
        self = storedValue.flatMap(Self.init(rawValue:)) ?? .bubble
    }
}

enum AppSettings {
    static func categoryWeeklyCountryStyleKey(accountID: String) -> String {
        "categoryWeekly.countryStyle.\(accountID)"
    }

    static let defaultPageSizeKey = "dashboard.defaultPageSize"
    static let sidebarVisibleKey = "dashboard.sidebarVisible"

    static let legacyDataRetentionDaysKey = "data.retentionDays"
    static let legacyLastRetentionPurgeDayKey = "data.lastRetentionPurgeDay"

    static let scopedDataRetentionDaysSuffix = "data.retentionDays"
    static let scopedLastRetentionPurgeDaySuffix = "data.lastRetentionPurgeDay"

    static var defaultPageSize: Int {
        let value = UserDefaults.standard.integer(forKey: defaultPageSizeKey)
        return value > 0 ? value : 30
    }

    static func scopedKey(accountID: String, suffix: String) -> String {
        "accounts.\(accountID).\(suffix)"
    }

    static func categoryWeeklyROIBaselineKey(accountID: String) -> String {
        scopedKey(accountID: accountID, suffix: "categoryWeekly.roiBaseline")
    }

    static func categoryWeeklyROIBaseline(accountID: String, userDefaults: UserDefaults = .standard) -> Double? {
        let key = categoryWeeklyROIBaselineKey(accountID: accountID)
        guard let value = userDefaults.object(forKey: key) as? Double,
              value.isFinite, value >= 0 else { return nil }
        return value
    }

    static func setCategoryWeeklyROIBaseline(
        _ value: Double?, accountID: String, userDefaults: UserDefaults = .standard
    ) {
        let key = categoryWeeklyROIBaselineKey(accountID: accountID)
        if let value {
            guard value.isFinite, value >= 0 else { return }
            userDefaults.set(value, forKey: key)
        } else {
            userDefaults.removeObject(forKey: key)
        }
    }

    static func gmcMerchantID(accountID: String, userDefaults: UserDefaults = .standard) -> String {
        userDefaults.string(forKey: scopedKey(accountID: accountID, suffix: "gmc.merchantID")) ?? ""
    }

    static func setGMCMerchantID(_ value: String, accountID: String, userDefaults: UserDefaults = .standard) {
        userDefaults.set(value, forKey: scopedKey(accountID: accountID, suffix: "gmc.merchantID"))
    }

    static func dataRetentionDays(accountID: String, userDefaults: UserDefaults = .standard) -> Int {
        let key = scopedKey(accountID: accountID, suffix: scopedDataRetentionDaysSuffix)
        if userDefaults.object(forKey: key) != nil {
            return userDefaults.integer(forKey: key)
        }
        return 0
    }

    static func setDataRetentionDays(
        _ value: Int,
        accountID: String,
        userDefaults: UserDefaults = .standard
    ) {
        let key = scopedKey(accountID: accountID, suffix: scopedDataRetentionDaysSuffix)
        userDefaults.set(value, forKey: key)
    }

    static func lastRetentionPurgeDay(accountID: String, userDefaults: UserDefaults = .standard) -> String? {
        let key = scopedKey(accountID: accountID, suffix: scopedLastRetentionPurgeDaySuffix)
        return userDefaults.string(forKey: key)
    }

    static func setLastRetentionPurgeDay(
        _ value: String?,
        accountID: String,
        userDefaults: UserDefaults = .standard
    ) {
        let key = scopedKey(accountID: accountID, suffix: scopedLastRetentionPurgeDaySuffix)
        if let value {
            userDefaults.set(value, forKey: key)
        } else {
            userDefaults.removeObject(forKey: key)
        }
    }

    static func hasScopedSettings(accountID: String, userDefaults: UserDefaults = .standard) -> Bool {
        let suffixes = [
            scopedDataRetentionDaysSuffix,
            scopedLastRetentionPurgeDaySuffix,
        ]
        return suffixes.contains { suffix in
            userDefaults.object(forKey: scopedKey(accountID: accountID, suffix: suffix)) != nil
        }
    }
}
