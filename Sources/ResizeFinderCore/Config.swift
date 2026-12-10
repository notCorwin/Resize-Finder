import Foundation

public enum SizingMode: String, Codable, Sendable, Equatable { case fixed, ratio }
public enum PlacementMode: String, Codable, Sendable, Equatable { case center, cascade, keepOrigin }

public struct SizingConfig: Codable, Sendable, Equatable {
    public var mode: SizingMode
    public var width, height, widthRatio, heightRatio, minWidth, minHeight: Double
    public static let `default` = SizingConfig()

    public init(
        mode: SizingMode = .fixed, width: Double = 1280, height: Double = 820,
        widthRatio: Double = 0.75, heightRatio: Double = 0.80, minWidth: Double = 640, minHeight: Double = 420
    ) {
        (self.mode, self.width, self.height, self.widthRatio, self.heightRatio, self.minWidth, self.minHeight) =
            (mode, width, height, widthRatio, heightRatio, minWidth, minHeight)
    }
}

public struct PlacementConfig: Codable, Sendable, Equatable {
    public var mode: PlacementMode
    public var screenMargin, cascadeOffsetX, cascadeOffsetY: Double
    public static let `default` = PlacementConfig()

    public init(mode: PlacementMode = .cascade, screenMargin: Double = 24, cascadeOffsetX: Double = 28, cascadeOffsetY: Double = 28) {
        (self.mode, self.screenMargin, self.cascadeOffsetX, self.cascadeOffsetY) = (mode, screenMargin, cascadeOffsetX, cascadeOffsetY)
    }
}

public struct TimingConfig: Codable, Sendable, Equatable {
    public var settleDelayMs, retryCount, retryIntervalMs: Int
    public var permissionPollIntervalSec: Double
    public static let `default` = TimingConfig()

    public init(settleDelayMs: Int = 35, retryCount: Int = 8, retryIntervalMs: Int = 50, permissionPollIntervalSec: Double = 3.0) {
        (self.settleDelayMs, self.retryCount, self.retryIntervalMs, self.permissionPollIntervalSec) =
            (settleDelayMs, retryCount, retryIntervalMs, permissionPollIntervalSec)
    }
}

public struct FilteringConfig: Codable, Sendable, Equatable {
    public var requireSplitGroup: Bool
    public var excludedTitleSuffixes, excludedExactTitles: [String]
    public static let `default` = FilteringConfig()

    public init(
        requireSplitGroup: Bool = true,
        excludedTitleSuffixes: [String] = ["简介", "Info", "设置", "Settings", "偏好设置", "Preferences", "显示选项", "Show View Options"],
        excludedExactTitles: [String] = ["拷贝", "Copy", "正在拷贝", "Copying", "连接服务器", "Connect to Server", "关于访达", "About Finder", "活动", "Activity"]
    ) {
        (self.requireSplitGroup, self.excludedTitleSuffixes, self.excludedExactTitles) =
            (requireSplitGroup, excludedTitleSuffixes, excludedExactTitles)
    }
}

public struct FileDialogConfig: Codable, Sendable, Equatable {
    public var enabled, useSameSizeAsFinder: Bool
    public var width, height: Double
    public static let `default` = FileDialogConfig()

    public init(enabled: Bool = true, useSameSizeAsFinder: Bool = false, width: Double = 1100, height: Double = 740) {
        (self.enabled, self.useSameSizeAsFinder, self.width, self.height) = (enabled, useSameSizeAsFinder, width, height)
    }
}

public struct LoggingConfig: Codable, Sendable, Equatable {
    public var verbose: Bool
    public static let `default` = LoggingConfig()
    public init(verbose: Bool = false) { self.verbose = verbose }
}

public enum ConfigError: Error, LocalizedError, Equatable {
    case invalidValue(String)
    public var errorDescription: String? {
        if case .invalidValue(let detail) = self { return "Invalid configuration: \(detail)" }
        return nil
    }
}

public struct AppConfig: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var sizing: SizingConfig
    public var placement: PlacementConfig
    public var timing: TimingConfig
    public var filtering: FilteringConfig
    public var fileDialogs: FileDialogConfig
    public var logging: LoggingConfig

    public static let `default` = AppConfig()
    public static var defaultConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/resize-finder/config.json")
    }

    public init(
        enabled: Bool = true, sizing: SizingConfig = .default, placement: PlacementConfig = .default,
        timing: TimingConfig = .default, filtering: FilteringConfig = .default,
        fileDialogs: FileDialogConfig = .default, logging: LoggingConfig = .default
    ) {
        (self.enabled, self.sizing, self.placement, self.timing, self.filtering, self.fileDialogs, self.logging) =
            (enabled, sizing, placement, timing, filtering, fileDialogs, logging)
    }

    public func validate() throws {
        let checks: [(Bool, String)] = [
            (sizing.width > 0 && sizing.height > 0, "sizing.width and sizing.height must be > 0"),
            (sizing.widthRatio > 0 && sizing.widthRatio <= 1 && sizing.heightRatio > 0 && sizing.heightRatio <= 1, "sizing.widthRatio and sizing.heightRatio must be in (0, 1]"),
            (sizing.minWidth > 0 && sizing.minHeight > 0, "sizing.minWidth and sizing.minHeight must be > 0"),
            (fileDialogs.width > 0 && fileDialogs.height > 0, "fileDialogs.width and fileDialogs.height must be > 0"),
            (placement.screenMargin >= 0, "placement.screenMargin must be >= 0"),
            (placement.cascadeOffsetX >= 0 && placement.cascadeOffsetY >= 0, "placement.cascadeOffsetX and cascadeOffsetY must be >= 0"),
            (timing.settleDelayMs >= 0 && timing.retryCount >= 0 && timing.retryIntervalMs >= 0, "timing values must be >= 0"),
            (timing.permissionPollIntervalSec > 0, "timing.permissionPollIntervalSec must be > 0"),
        ]
        for (valid, message) in checks where !valid { throw ConfigError.invalidValue(message) }
    }

    public static func decode(from data: Data) throws -> AppConfig {
        let mergedData: Data
        if let overrideDict = try JSONSerialization.jsonObject(with: data) as? [String: Any],
           let defaultData = try? JSONEncoder().encode(AppConfig.default),
           let defaultDict = try JSONSerialization.jsonObject(with: defaultData) as? [String: Any]
        {
            mergedData = try JSONSerialization.data(withJSONObject: deepMerge(defaultDict, with: overrideDict))
        } else {
            mergedData = data
        }
        let config = try JSONDecoder().decode(AppConfig.self, from: mergedData)
        try config.validate()
        return config
    }

    public static func load(from url: URL) throws -> AppConfig { try decode(from: try Data(contentsOf: url)) }

    public func save(to url: URL) throws {
        try validate()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((try encodedJSON() + "\n").utf8).write(to: url, options: .atomic)
    }

    public func encodedJSON() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }

    private static func deepMerge(_ base: [String: Any], with override: [String: Any]) -> [String: Any] {
        override.reduce(into: base) { acc, pair in
            guard !(pair.value is NSNull) else { return }
            if let b = acc[pair.key] as? [String: Any], let o = pair.value as? [String: Any] {
                acc[pair.key] = deepMerge(b, with: o)
            } else {
                acc[pair.key] = pair.value
            }
        }
    }
}
