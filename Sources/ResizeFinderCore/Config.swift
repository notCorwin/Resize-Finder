import Foundation

public enum SizingMode: String, Codable, Sendable, Equatable {
    case fixed
    case ratio
}

public enum PlacementMode: String, Codable, Sendable, Equatable {
    case center
    case cascade
    case keepOrigin
}

public struct SizingConfig: Codable, Sendable, Equatable {
    public var mode: SizingMode
    public var width: Double
    public var height: Double
    public var widthRatio: Double
    public var heightRatio: Double
    public var minWidth: Double
    public var minHeight: Double

    public static let `default` = SizingConfig(
        mode: .fixed,
        width: 1280,
        height: 820,
        widthRatio: 0.75,
        heightRatio: 0.80,
        minWidth: 640,
        minHeight: 420
    )

    public init(
        mode: SizingMode = Self.default.mode,
        width: Double = Self.default.width,
        height: Double = Self.default.height,
        widthRatio: Double = Self.default.widthRatio,
        heightRatio: Double = Self.default.heightRatio,
        minWidth: Double = Self.default.minWidth,
        minHeight: Double = Self.default.minHeight
    ) {
        self.mode = mode
        self.width = width
        self.height = height
        self.widthRatio = widthRatio
        self.heightRatio = heightRatio
        self.minWidth = minWidth
        self.minHeight = minHeight
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self.default
        self.mode = try container.decodeIfPresent(SizingMode.self, forKey: .mode) ?? d.mode
        self.width = try container.decodeIfPresent(Double.self, forKey: .width) ?? d.width
        self.height = try container.decodeIfPresent(Double.self, forKey: .height) ?? d.height
        self.widthRatio = try container.decodeIfPresent(Double.self, forKey: .widthRatio) ?? d.widthRatio
        self.heightRatio = try container.decodeIfPresent(Double.self, forKey: .heightRatio) ?? d.heightRatio
        self.minWidth = try container.decodeIfPresent(Double.self, forKey: .minWidth) ?? d.minWidth
        self.minHeight = try container.decodeIfPresent(Double.self, forKey: .minHeight) ?? d.minHeight
    }
}

public struct PlacementConfig: Codable, Sendable, Equatable {
    public var mode: PlacementMode
    public var screenMargin: Double
    public var cascadeOffsetX: Double
    public var cascadeOffsetY: Double

    public static let `default` = PlacementConfig(
        mode: .cascade,
        screenMargin: 24,
        cascadeOffsetX: 28,
        cascadeOffsetY: 28
    )

    public init(
        mode: PlacementMode = Self.default.mode,
        screenMargin: Double = Self.default.screenMargin,
        cascadeOffsetX: Double = Self.default.cascadeOffsetX,
        cascadeOffsetY: Double = Self.default.cascadeOffsetY
    ) {
        self.mode = mode
        self.screenMargin = screenMargin
        self.cascadeOffsetX = cascadeOffsetX
        self.cascadeOffsetY = cascadeOffsetY
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self.default
        self.mode = try container.decodeIfPresent(PlacementMode.self, forKey: .mode) ?? d.mode
        self.screenMargin = try container.decodeIfPresent(Double.self, forKey: .screenMargin) ?? d.screenMargin
        self.cascadeOffsetX = try container.decodeIfPresent(Double.self, forKey: .cascadeOffsetX) ?? d.cascadeOffsetX
        self.cascadeOffsetY = try container.decodeIfPresent(Double.self, forKey: .cascadeOffsetY) ?? d.cascadeOffsetY
    }
}

public struct TimingConfig: Codable, Sendable, Equatable {
    public var settleDelayMs: Int
    public var retryCount: Int
    public var retryIntervalMs: Int
    public var permissionPollIntervalSec: Double

    public static let `default` = TimingConfig(
        settleDelayMs: 35,
        retryCount: 8,
        retryIntervalMs: 50,
        permissionPollIntervalSec: 3.0
    )

    public init(
        settleDelayMs: Int = Self.default.settleDelayMs,
        retryCount: Int = Self.default.retryCount,
        retryIntervalMs: Int = Self.default.retryIntervalMs,
        permissionPollIntervalSec: Double = Self.default.permissionPollIntervalSec
    ) {
        self.settleDelayMs = settleDelayMs
        self.retryCount = retryCount
        self.retryIntervalMs = retryIntervalMs
        self.permissionPollIntervalSec = permissionPollIntervalSec
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self.default
        self.settleDelayMs = try container.decodeIfPresent(Int.self, forKey: .settleDelayMs) ?? d.settleDelayMs
        self.retryCount = try container.decodeIfPresent(Int.self, forKey: .retryCount) ?? d.retryCount
        self.retryIntervalMs = try container.decodeIfPresent(Int.self, forKey: .retryIntervalMs) ?? d.retryIntervalMs
        self.permissionPollIntervalSec = try container.decodeIfPresent(Double.self, forKey: .permissionPollIntervalSec) ?? d.permissionPollIntervalSec
    }
}

public struct FilteringConfig: Codable, Sendable, Equatable {
    public var requireSplitGroup: Bool
    public var excludedTitleSuffixes: [String]
    public var excludedExactTitles: [String]

    public static let `default` = FilteringConfig(
        requireSplitGroup: true,
        excludedTitleSuffixes: [
            "简介",
            "Info",
            "设置",
            "Settings",
            "偏好设置",
            "Preferences",
            "显示选项",
            "Show View Options",
        ],
        excludedExactTitles: [
            "拷贝",
            "Copy",
            "正在拷贝",
            "Copying",
            "连接服务器",
            "Connect to Server",
            "关于访达",
            "About Finder",
            "活动",
            "Activity",
        ]
    )

    public init(
        requireSplitGroup: Bool = Self.default.requireSplitGroup,
        excludedTitleSuffixes: [String] = Self.default.excludedTitleSuffixes,
        excludedExactTitles: [String] = Self.default.excludedExactTitles
    ) {
        self.requireSplitGroup = requireSplitGroup
        self.excludedTitleSuffixes = excludedTitleSuffixes
        self.excludedExactTitles = excludedExactTitles
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self.default
        self.requireSplitGroup = try container.decodeIfPresent(Bool.self, forKey: .requireSplitGroup) ?? d.requireSplitGroup
        self.excludedTitleSuffixes = try container.decodeIfPresent([String].self, forKey: .excludedTitleSuffixes) ?? d.excludedTitleSuffixes
        self.excludedExactTitles = try container.decodeIfPresent([String].self, forKey: .excludedExactTitles) ?? d.excludedExactTitles
    }
}

public struct FileDialogConfig: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var useSameSizeAsFinder: Bool
    public var width: Double
    public var height: Double

    public static let `default` = FileDialogConfig(
        enabled: true,
        useSameSizeAsFinder: false,
        width: 1100,
        height: 740
    )

    public init(
        enabled: Bool = Self.default.enabled,
        useSameSizeAsFinder: Bool = Self.default.useSameSizeAsFinder,
        width: Double = Self.default.width,
        height: Double = Self.default.height
    ) {
        self.enabled = enabled
        self.useSameSizeAsFinder = useSameSizeAsFinder
        self.width = width
        self.height = height
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self.default
        self.enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        self.useSameSizeAsFinder = try container.decodeIfPresent(Bool.self, forKey: .useSameSizeAsFinder) ?? d.useSameSizeAsFinder
        self.width = try container.decodeIfPresent(Double.self, forKey: .width) ?? d.width
        self.height = try container.decodeIfPresent(Double.self, forKey: .height) ?? d.height
    }
}

public struct LoggingConfig: Codable, Sendable, Equatable {
    public var verbose: Bool

    public static let `default` = LoggingConfig(verbose: false)

    public init(verbose: Bool = Self.default.verbose) {
        self.verbose = verbose
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.verbose = try container.decodeIfPresent(Bool.self, forKey: .verbose) ?? Self.default.verbose
    }
}

public enum ConfigError: Error, LocalizedError, Equatable {
    case invalidValue(String)

    public var errorDescription: String? {
        switch self {
        case .invalidValue(let detail):
            return "Invalid configuration: \(detail)"
        }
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

    public static let `default` = AppConfig(
        enabled: true,
        sizing: .default,
        placement: .default,
        timing: .default,
        filtering: .default,
        fileDialogs: .default,
        logging: .default
    )

    public static var defaultConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("resize-finder", isDirectory: true)
            .appendingPathComponent("config.json", isDirectory: false)
    }

    public init(
        enabled: Bool = true,
        sizing: SizingConfig = .default,
        placement: PlacementConfig = .default,
        timing: TimingConfig = .default,
        filtering: FilteringConfig = .default,
        fileDialogs: FileDialogConfig = .default,
        logging: LoggingConfig = .default
    ) {
        self.enabled = enabled
        self.sizing = sizing
        self.placement = placement
        self.timing = timing
        self.filtering = filtering
        self.fileDialogs = fileDialogs
        self.logging = logging
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.sizing = try container.decodeIfPresent(SizingConfig.self, forKey: .sizing) ?? .default
        self.placement = try container.decodeIfPresent(PlacementConfig.self, forKey: .placement) ?? .default
        self.timing = try container.decodeIfPresent(TimingConfig.self, forKey: .timing) ?? .default
        self.filtering = try container.decodeIfPresent(FilteringConfig.self, forKey: .filtering) ?? .default
        self.fileDialogs = try container.decodeIfPresent(FileDialogConfig.self, forKey: .fileDialogs) ?? .default
        self.logging = try container.decodeIfPresent(LoggingConfig.self, forKey: .logging) ?? .default
    }

    public func validate() throws {
        if sizing.width <= 0 || sizing.height <= 0 {
            throw ConfigError.invalidValue("sizing.width and sizing.height must be > 0")
        }
        if sizing.widthRatio <= 0 || sizing.widthRatio > 1 || sizing.heightRatio <= 0 || sizing.heightRatio > 1 {
            throw ConfigError.invalidValue("sizing.widthRatio and sizing.heightRatio must be in (0, 1]")
        }
        if sizing.minWidth <= 0 || sizing.minHeight <= 0 {
            throw ConfigError.invalidValue("sizing.minWidth and sizing.minHeight must be > 0")
        }
        if fileDialogs.width <= 0 || fileDialogs.height <= 0 {
            throw ConfigError.invalidValue("fileDialogs.width and fileDialogs.height must be > 0")
        }
        if placement.screenMargin < 0 {
            throw ConfigError.invalidValue("placement.screenMargin must be >= 0")
        }
        if placement.cascadeOffsetX < 0 || placement.cascadeOffsetY < 0 {
            throw ConfigError.invalidValue("placement.cascadeOffsetX and cascadeOffsetY must be >= 0")
        }
        if timing.settleDelayMs < 0 || timing.retryCount < 0 || timing.retryIntervalMs < 0 {
            throw ConfigError.invalidValue("timing values must be >= 0")
        }
        if timing.permissionPollIntervalSec <= 0 {
            throw ConfigError.invalidValue("timing.permissionPollIntervalSec must be > 0")
        }
    }

    public static func decode(from data: Data) throws -> AppConfig {
        let decoder = JSONDecoder()
        let config = try decoder.decode(AppConfig.self, from: data)
        try config.validate()
        return config
    }

    public static func load(from url: URL) throws -> AppConfig {
        let data = try Data(contentsOf: url)
        return try decode(from: data)
    }

    public func save(to url: URL) throws {
        try validate()
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let json = try encodedJSON() + "\n"
        try Data(json.utf8).write(to: url, options: .atomic)
    }

    public func encodedJSON() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        return String(decoding: data, as: UTF8.self)
    }
}
