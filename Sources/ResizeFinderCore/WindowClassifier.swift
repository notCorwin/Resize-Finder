import CoreGraphics
import Foundation

public struct WindowSnapshot: Sendable, Equatable {
    public let role: String?
    public let subrole: String?
    public let identifier: String?
    public let title: String?
    public let isMinimized: Bool
    public let isFullScreen: Bool
    public let isSizeSettable: Bool
    public let hasSplitGroup: Bool
    public let hasToolbar: Bool
    public let frame: CGRect?

    public init(
        role: String?,
        subrole: String?,
        identifier: String?,
        title: String?,
        isMinimized: Bool = false,
        isFullScreen: Bool = false,
        isSizeSettable: Bool = true,
        hasSplitGroup: Bool = false,
        hasToolbar: Bool = false,
        frame: CGRect? = nil
    ) {
        self.role = role
        self.subrole = subrole
        self.identifier = identifier
        self.title = title
        self.isMinimized = isMinimized
        self.isFullScreen = isFullScreen
        self.isSizeSettable = isSizeSettable
        self.hasSplitGroup = hasSplitGroup
        self.hasToolbar = hasToolbar
        self.frame = frame
    }
}

public enum ClassificationResult: Sendable, Equatable {
    case browserWindow
    case ignored(reason: String)

    public var isBrowserWindow: Bool {
        if case .browserWindow = self { return true }
        return false
    }
}

public enum WindowClassifier {
    private static let excludedIdentifierFragments: [String] = [
        "InfoWindow",
        "GetInfo",
        "Inspector",
        "ProgressWindow",
        "Preferences",
        "Settings",
        "ViewOptions",
        "ConnectToServer",
        "AboutWindow",
        "QuickLook",
    ]

    public static func classify(
        _ snapshot: WindowSnapshot,
        config: FilteringConfig = .default
    ) -> ClassificationResult {
        guard snapshot.role == "AXWindow" else {
            return .ignored(reason: "role is \(snapshot.role ?? "nil"), expected AXWindow")
        }

        guard snapshot.subrole == "AXStandardWindow" else {
            return .ignored(reason: "subrole is \(snapshot.subrole ?? "nil"), expected AXStandardWindow")
        }

        if snapshot.isMinimized {
            return .ignored(reason: "window is minimized")
        }

        if snapshot.isFullScreen {
            return .ignored(reason: "window is full-screen")
        }

        guard snapshot.isSizeSettable else {
            return .ignored(reason: "window size is not settable")
        }

        if let identifier = snapshot.identifier, !identifier.isEmpty {
            let lowered = identifier.lowercased()
            if let matched = excludedIdentifierFragments.first(where: { lowered.contains($0.lowercased()) }) {
                return .ignored(reason: "identifier '\(identifier)' matched excluded fragment '\(matched)'")
            }
        }

        if let rawTitle = snapshot.title {
            let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty {
                if config.excludedExactTitles.contains(where: { $0.caseInsensitiveCompare(title) == .orderedSame }) {
                    return .ignored(reason: "title '\(title)' is in excludedExactTitles")
                }

                for suffix in config.excludedTitleSuffixes where !suffix.isEmpty {
                    if title.hasSuffix(suffix) {
                        return .ignored(reason: "title '\(title)' ends with excluded suffix '\(suffix)'")
                    }
                }
            }
        }

        if config.requireSplitGroup {
            guard snapshot.hasSplitGroup else {
                return .ignored(reason: "missing AXSplitGroup child (non-browser Finder window)")
            }
        } else if !snapshot.hasSplitGroup && !snapshot.hasToolbar {
            return .ignored(reason: "missing both AXSplitGroup and AXToolbar")
        }

        return .browserWindow
    }
}
