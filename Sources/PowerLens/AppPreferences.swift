import AppKit

enum DockIconPreference {
    static let storageKey = "showDockIcon"
    static let defaultValue = false

    static var current: Bool {
        guard UserDefaults.standard.object(forKey: storageKey) != nil else {
            return defaultValue
        }

        return UserDefaults.standard.bool(forKey: storageKey)
    }
}

enum NotificationPreference {
    static let storageKey = "diagnosticsNotificationsEnabled"
    static let defaultValue = false

    static var enabled: Bool {
        guard UserDefaults.standard.object(forKey: storageKey) != nil else {
            return defaultValue
        }

        return UserDefaults.standard.bool(forKey: storageKey)
    }
}

/// The look of PowerLens's windows and popover. It follows the system unless
/// the person picks light or dark. The menu bar icon always follows the menu
/// bar, which the app does not control.
enum AppearancePreference: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    static let storageKey = "appearance"
    static let defaultValue = Self.system.rawValue

    var id: String { rawValue }

    static var current: Self {
        guard let raw = UserDefaults.standard.string(forKey: storageKey),
              let value = Self(rawValue: raw) else {
            return .system
        }
        return value
    }

    /// The appearance to force, or `nil` to follow the system.
    var appearanceName: NSAppearance.Name? {
        switch self {
        case .system:
            nil
        case .light:
            .aqua
        case .dark:
            .darkAqua
        }
    }

    var title: String {
        switch self {
        case .system:
            L10n.text("appearance.system")
        case .light:
            L10n.text("appearance.light")
        case .dark:
            L10n.text("appearance.dark")
        }
    }
}

/// How long full-resolution (minute-level) telemetry samples are kept on disk.
enum RawHistoryWindow: String, CaseIterable, Identifiable {
    case days30
    case days90
    case year1
    case forever

    static let storageKey = "history.rawWindow"
    static let defaultValue = Self.days90.rawValue

    var id: String { rawValue }

    static var current: Self {
        guard let raw = UserDefaults.standard.string(forKey: storageKey),
              let value = Self(rawValue: raw) else {
            return .days90
        }
        return value
    }

    /// Retention length in seconds, or `nil` for unlimited (never pruned).
    var seconds: TimeInterval? {
        switch self {
        case .days30:
            30 * 24 * 3_600
        case .days90:
            90 * 24 * 3_600
        case .year1:
            365 * 24 * 3_600
        case .forever:
            nil
        }
    }

    var title: String {
        switch self {
        case .days30:
            L10n.text("history.window.days30")
        case .days90:
            L10n.text("history.window.days90")
        case .year1:
            L10n.text("history.window.year1")
        case .forever:
            L10n.text("history.window.forever")
        }
    }
}

/// Resolution at which older telemetry is downsampled and kept indefinitely
/// once it ages out of the full-resolution window.
enum LongTermResolution: String, CaseIterable, Identifiable {
    case hourly
    case daily
    case off

    static let storageKey = "history.longTermResolution"
    static let defaultValue = Self.daily.rawValue

    var id: String { rawValue }

    static func requiresDestructiveConfirmation(
        from current: Self,
        to proposed: Self
    ) -> Bool {
        current != .off && proposed == .off
    }

    static var current: Self {
        guard let raw = UserDefaults.standard.string(forKey: storageKey),
              let value = Self(rawValue: raw) else {
            return .daily
        }
        return value
    }

    /// Bucket size in seconds for long-term rollups, or `nil` to discard old data.
    var bucketSeconds: Int? {
        switch self {
        case .hourly:
            3_600
        case .daily:
            86_400
        case .off:
            nil
        }
    }

    var title: String {
        switch self {
        case .hourly:
            L10n.text("history.resolution.hourly")
        case .daily:
            L10n.text("history.resolution.daily")
        case .off:
            L10n.text("history.resolution.off")
        }
    }
}

enum MenuBarDisplayStylePreference: String, CaseIterable, Identifiable {
    case powerLens
    case powerText
    case nativeBattery
    case percentInside
    case nativeBatteryOnly

    static let storageKey = "menuBarDisplayStyle"
    static let defaultValue = Self.powerLens.rawValue

    var id: String { rawValue }

    static var current: Self {
        guard let rawValue = UserDefaults.standard.string(forKey: storageKey),
              let style = Self(rawValue: rawValue) else {
            return .powerLens
        }

        return style
    }

    var title: String {
        switch self {
        case .powerLens:
            L10n.text("menuBarStyle.powerLens.title")
        case .powerText:
            L10n.text("menuBarStyle.powerText.title")
        case .nativeBattery:
            L10n.text("menuBarStyle.nativeBattery.title")
        case .percentInside:
            L10n.text("menuBarStyle.percentInside.title")
        case .nativeBatteryOnly:
            L10n.text("menuBarStyle.nativeBatteryOnly.title")
        }
    }

    var detail: String {
        switch self {
        case .powerLens:
            L10n.text("menuBarStyle.powerLens.detail")
        case .powerText:
            L10n.text("menuBarStyle.powerText.detail")
        case .nativeBattery:
            L10n.text("menuBarStyle.nativeBattery.detail")
        case .percentInside:
            L10n.text("menuBarStyle.percentInside.detail")
        case .nativeBatteryOnly:
            L10n.text("menuBarStyle.nativeBatteryOnly.detail")
        }
    }
}

enum UpdateChannelPreference: String, CaseIterable, Identifiable {
    case stable
    case alpha

    static let storageKey = "updateChannel"
    static let defaultValue = Self.stable.rawValue
    static let stableFeedInfoKey = "SUFeedURL"
    static let alphaFeedInfoKey = "SUAlphaFeedURL"
    static let fallbackStableFeedURL = "https://progresshans.github.io/powerlens/appcast.xml"
    static let fallbackAlphaFeedURL = "https://progresshans.github.io/powerlens/appcast-alpha.xml"

    var id: String { rawValue }

    static var current: Self {
        guard let rawValue = UserDefaults.standard.string(forKey: storageKey),
              let channel = Self(rawValue: rawValue) else {
            return .stable
        }

        return channel
    }

    var title: String {
        switch self {
        case .stable:
            L10n.text("updates.channel.stable")
        case .alpha:
            L10n.text("updates.channel.alpha")
        }
    }

    var detail: String {
        switch self {
        case .stable:
            L10n.text("updates.channel.stable.detail")
        case .alpha:
            L10n.text("updates.channel.alpha.detail")
        }
    }

    static var currentFeedURLString: String? {
        feedURLString(for: current)
    }

    static func feedURLString(for channel: Self, bundle: Bundle = .main) -> String? {
        resolvedFeedURLString(
            for: channel,
            stableFeedURLString: bundle.object(forInfoDictionaryKey: stableFeedInfoKey) as? String,
            alphaFeedURLString: bundle.object(forInfoDictionaryKey: alphaFeedInfoKey) as? String
        )
    }

    static func resolvedFeedURLString(
        for channel: Self,
        stableFeedURLString: String?,
        alphaFeedURLString: String?
    ) -> String? {
        let stableFeed = normalizedFeedURLString(stableFeedURLString) ?? fallbackStableFeedURL

        switch channel {
        case .stable:
            return stableFeed
        case .alpha:
            return normalizedFeedURLString(alphaFeedURLString)
                ?? Self.alphaFeedURLString(derivedFromStableFeedURLString: stableFeed)
                ?? fallbackAlphaFeedURL
        }
    }

    private static func normalizedFeedURLString(_ value: String?) -> String? {
        guard let value else {
            return nil
        }

        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func alphaFeedURLString(derivedFromStableFeedURLString stableFeedURLString: String) -> String? {
        guard var components = URLComponents(string: stableFeedURLString),
              !components.path.isEmpty else {
            return nil
        }

        let directory = (components.path as NSString).deletingLastPathComponent
        components.path = directory == "/" || directory.isEmpty
            ? "/appcast-alpha.xml"
            : "\(directory)/appcast-alpha.xml"
        return components.string
    }
}
