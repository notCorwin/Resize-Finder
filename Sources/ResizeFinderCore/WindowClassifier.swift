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

        guard snapshot.isSizeSettable else {
            return .ignored(reason: "window size is not settable")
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

    /// Returns `true` when an `.ignored` classification is likely caused by a newly created
    /// Finder window that has not finished initializing its Accessibility hierarchy yet.
    public static func isTransientlyUnready(
        _ snapshot: WindowSnapshot,
        classification: ClassificationResult
    ) -> Bool {
        guard case .ignored(let reason) = classification else {
            return false
        }

        if snapshot.isMinimized || snapshot.isFullScreen {
            return false
        }

        if reason.contains("excluded") {
            return false
        }

        if isMissingOrUnknown(snapshot.role) || isMissingOrUnknown(snapshot.subrole) {
            return true
        }

        if snapshot.role == "AXWindow" && snapshot.subrole == "AXStandardWindow" {
            if !snapshot.isSizeSettable {
                return true
            }
            if reason.contains("AXSplitGroup") || reason.contains("AXToolbar") {
                return true
            }
        }

        return false
    }

    private static func isMissingOrUnknown(_ value: String?) -> Bool {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return true
        }
        return trimmed == "AXUnknown"
    }
}

public struct FileDialogSnapshot: Sendable, Equatable {
    public let role: String?
    public let subrole: String?
    public let identifier: String?
    public let title: String?
    public let isMinimized: Bool
    public let isFullScreen: Bool
    public let isSizeSettable: Bool
    public let isFromPanelService: Bool
    public let hasFileDialogIdentifier: Bool
    public let hasSplitGroup: Bool
    public let hasFileBrowserView: Bool
    public let hasFileActionButton: Bool
    public let frame: CGRect?

    public init(
        role: String?,
        subrole: String?,
        identifier: String?,
        title: String?,
        isMinimized: Bool = false,
        isFullScreen: Bool = false,
        isSizeSettable: Bool = true,
        isFromPanelService: Bool = false,
        hasFileDialogIdentifier: Bool = false,
        hasSplitGroup: Bool = false,
        hasFileBrowserView: Bool = false,
        hasFileActionButton: Bool = false,
        frame: CGRect? = nil
    ) {
        self.role = role
        self.subrole = subrole
        self.identifier = identifier
        self.title = title
        self.isMinimized = isMinimized
        self.isFullScreen = isFullScreen
        self.isSizeSettable = isSizeSettable
        self.isFromPanelService = isFromPanelService
        self.hasFileDialogIdentifier = hasFileDialogIdentifier
        self.hasSplitGroup = hasSplitGroup
        self.hasFileBrowserView = hasFileBrowserView
        self.hasFileActionButton = hasFileActionButton
        self.frame = frame
    }
}

public enum FileDialogClassification: Sendable, Equatable {
    case fileDialog(isSheet: Bool)
    case ignored(reason: String)

    public var isFileDialog: Bool {
        if case .fileDialog = self { return true }
        return false
    }
}

public enum FileDialogClassifier {
    public static let panelIdentifierFragments: [String] = [
        "open-panel",
        "save-panel",
        "NSNavPanel",
        "NSNavBrowser",
        "NSNavOutlineView",
        "NSNavSidebar",
        "FILocationPopUp",
        "FI_TBrowser",
        "FI_TSidebar",
    ]

    public static let fileActionButtonTitles: Set<String> = [
        "open",
        "save",
        "choose",
        "select",
        "upload",
        "export",
        "import",
        "attach",
        "new folder",
        "打开",
        "存储",
        "保存",
        "选取",
        "选择",
        "上传",
        "导出",
        "导入",
        "附加",
        "新建文件夹",
    ]

    public static func matchesPanelIdentifier(_ identifier: String?) -> Bool {
        guard let identifier, !identifier.isEmpty else { return false }
        let lowered = identifier.lowercased()
        return panelIdentifierFragments.contains { lowered.contains($0.lowercased()) }
    }

    public static func classify(_ snapshot: FileDialogSnapshot) -> FileDialogClassification {
        let isSheet = (snapshot.role == "AXSheet") || (snapshot.subrole == "AXSheet")
        guard snapshot.role == "AXSheet" || snapshot.role == "AXWindow" else {
            return .ignored(reason: "role is \(snapshot.role ?? "nil"), expected AXWindow or AXSheet")
        }

        if snapshot.role == "AXWindow" {
            let allowedSubroles: Set<String> = ["AXDialog", "AXStandardWindow", "AXSheet"]
            guard let subrole = snapshot.subrole, allowedSubroles.contains(subrole) else {
                return .ignored(reason: "subrole is \(snapshot.subrole ?? "nil"), not a file panel subrole")
            }
        }

        if snapshot.isMinimized {
            return .ignored(reason: "panel is minimized")
        }

        if snapshot.isFullScreen {
            return .ignored(reason: "panel is full-screen")
        }

        let loweredSelfID = snapshot.identifier?.lowercased() ?? ""
        let isExplicitOpenPanel = loweredSelfID == "open-panel"
        let isExplicitSavePanel = loweredSelfID == "save-panel"
        let matchedIdentifier = isExplicitOpenPanel
            || isExplicitSavePanel
            || snapshot.hasFileDialogIdentifier
            || matchesPanelIdentifier(snapshot.identifier)

        // Guard against collapsed NSSavePanel (small filename-only sheet without file browser).
        if isExplicitSavePanel && !snapshot.hasSplitGroup && !snapshot.hasFileBrowserView {
            return .ignored(reason: "save-panel appears collapsed (missing file browser view)")
        }

        guard snapshot.isSizeSettable else {
            return .ignored(reason: "panel size is not settable")
        }

        // Strong match 1: Explicit AppKit / FinderKit file-panel identifier.
        if matchedIdentifier {
            if snapshot.hasSplitGroup || snapshot.hasFileBrowserView || isExplicitOpenPanel {
                return .fileDialog(isSheet: isSheet)
            }
            return .ignored(reason: "panel identifier matched but browser hierarchy not ready yet")
        }

        // Strong match 2: Window hosted directly by com.apple.appkit.xpc.openAndSavePanelService.
        if snapshot.isFromPanelService {
            if snapshot.hasSplitGroup || snapshot.hasFileBrowserView {
                return .fileDialog(isSheet: isSheet)
            }
            return .ignored(reason: "openAndSavePanelService window missing browser view")
        }

        // Strong match 3: Fallback for remote sheets/dialogs whose identifier was stripped.
        // Never match arbitrary AXStandardWindow without an explicit panel identifier.
        if (isSheet || snapshot.subrole == "AXDialog")
            && snapshot.hasSplitGroup
            && snapshot.hasFileBrowserView
            && snapshot.hasFileActionButton
        {
            return .fileDialog(isSheet: isSheet)
        }

        return .ignored(reason: "not a file open/save panel")
    }

    public static func isTransientlyUnready(
        _ snapshot: FileDialogSnapshot,
        classification: FileDialogClassification
    ) -> Bool {
        guard case .ignored(let reason) = classification else {
            return false
        }

        if snapshot.isMinimized || snapshot.isFullScreen {
            return false
        }

        if isMissingOrUnknown(snapshot.role) {
            return true
        }

        if snapshot.role == "AXWindow" && isMissingOrUnknown(snapshot.subrole) {
            return true
        }

        let matchedIdentifier = snapshot.hasFileDialogIdentifier || matchesPanelIdentifier(snapshot.identifier)
        if matchedIdentifier || snapshot.isFromPanelService {
            return !snapshot.isSizeSettable
                || reason.contains("browser")
                || reason.contains("collapsed")
        }

        // Sheets and dialogs from regular apps may still be mounting their remote XPC FinderKit view.
        let isSheetOrDialog = (snapshot.role == "AXSheet")
            || (snapshot.subrole == "AXSheet")
            || (snapshot.subrole == "AXDialog")
        if isSheetOrDialog && (!snapshot.isSizeSettable || !snapshot.hasSplitGroup) {
            return true
        }

        return false
    }

    private static func isMissingOrUnknown(_ value: String?) -> Bool {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return true
        }
        return trimmed == "AXUnknown"
    }
}
