import CoreGraphics
import Foundation

private func isMissingOrUnknown(_ value: String?) -> Bool {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return true }
    return trimmed == "AXUnknown"
}

public struct WindowSnapshot: Sendable, Equatable {
    public let role, subrole, identifier, title: String?
    public let isMinimized, isFullScreen, isSizeSettable, hasSplitGroup, hasToolbar: Bool
    public let frame: CGRect?

    public init(
        role: String?, subrole: String?, identifier: String?, title: String?,
        isMinimized: Bool = false, isFullScreen: Bool = false, isSizeSettable: Bool = true,
        hasSplitGroup: Bool = false, hasToolbar: Bool = false, frame: CGRect? = nil
    ) {
        (self.role, self.subrole, self.identifier, self.title) = (role, subrole, identifier, title)
        (self.isMinimized, self.isFullScreen, self.isSizeSettable, self.hasSplitGroup, self.hasToolbar, self.frame) =
            (isMinimized, isFullScreen, isSizeSettable, hasSplitGroup, hasToolbar, frame)
    }
}

public enum ClassificationResult: Sendable, Equatable {
    case browserWindow
    case ignored(reason: String)
    public var isBrowserWindow: Bool { self == .browserWindow }
}

public enum WindowClassifier {
    private static let excludedIdentifierFragments = [
        "InfoWindow", "GetInfo", "Inspector", "ProgressWindow", "Preferences",
        "Settings", "ViewOptions", "ConnectToServer", "AboutWindow", "QuickLook",
    ]

    public static func classify(_ snapshot: WindowSnapshot, config: FilteringConfig = .default) -> ClassificationResult {
        guard snapshot.role == "AXWindow" else { return .ignored(reason: "role is \(snapshot.role ?? "nil"), expected AXWindow") }
        guard snapshot.subrole == "AXStandardWindow" else { return .ignored(reason: "subrole is \(snapshot.subrole ?? "nil"), expected AXStandardWindow") }
        if snapshot.isMinimized { return .ignored(reason: "window is minimized") }
        if snapshot.isFullScreen { return .ignored(reason: "window is full-screen") }

        if let id = snapshot.identifier, !id.isEmpty,
           let matched = excludedIdentifierFragments.first(where: { id.localizedCaseInsensitiveContains($0) })
        {
            return .ignored(reason: "identifier '\(id)' matched excluded fragment '\(matched)'")
        }
        if let title = snapshot.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            if config.excludedExactTitles.contains(where: { $0.caseInsensitiveCompare(title) == .orderedSame }) {
                return .ignored(reason: "title '\(title)' is in excludedExactTitles")
            }
            if let suffix = config.excludedTitleSuffixes.first(where: { !$0.isEmpty && title.hasSuffix($0) }) {
                return .ignored(reason: "title '\(title)' ends with excluded suffix '\(suffix)'")
            }
        }
        guard snapshot.isSizeSettable else { return .ignored(reason: "window size is not settable") }
        if config.requireSplitGroup {
            guard snapshot.hasSplitGroup else { return .ignored(reason: "missing AXSplitGroup child (non-browser Finder window)") }
        } else if !snapshot.hasSplitGroup && !snapshot.hasToolbar {
            return .ignored(reason: "missing both AXSplitGroup and AXToolbar")
        }
        return .browserWindow
    }

    public static func isTransientlyUnready(_ snapshot: WindowSnapshot, classification: ClassificationResult) -> Bool {
        guard case .ignored(let reason) = classification, !snapshot.isMinimized, !snapshot.isFullScreen, !reason.contains("excluded") else { return false }
        if isMissingOrUnknown(snapshot.role) || isMissingOrUnknown(snapshot.subrole) { return true }
        return snapshot.role == "AXWindow" && snapshot.subrole == "AXStandardWindow"
            && (!snapshot.isSizeSettable || reason.contains("AXSplitGroup") || reason.contains("AXToolbar"))
    }
}

public struct FileDialogSnapshot: Sendable, Equatable {
    public let role, subrole, identifier, title: String?
    public let isMinimized, isFullScreen, isSizeSettable, isFromPanelService: Bool
    public let hasFileDialogIdentifier, hasSplitGroup, hasFileBrowserView, hasFileActionButton: Bool
    public let frame: CGRect?

    public init(
        role: String?, subrole: String?, identifier: String?, title: String?,
        isMinimized: Bool = false, isFullScreen: Bool = false, isSizeSettable: Bool = true, isFromPanelService: Bool = false,
        hasFileDialogIdentifier: Bool = false, hasSplitGroup: Bool = false, hasFileBrowserView: Bool = false, hasFileActionButton: Bool = false,
        frame: CGRect? = nil
    ) {
        (self.role, self.subrole, self.identifier, self.title) = (role, subrole, identifier, title)
        (self.isMinimized, self.isFullScreen, self.isSizeSettable, self.isFromPanelService) = (isMinimized, isFullScreen, isSizeSettable, isFromPanelService)
        (self.hasFileDialogIdentifier, self.hasSplitGroup, self.hasFileBrowserView, self.hasFileActionButton, self.frame) =
            (hasFileDialogIdentifier, hasSplitGroup, hasFileBrowserView, hasFileActionButton, frame)
    }
}

public enum FileDialogClassification: Sendable, Equatable {
    case fileDialog(isSheet: Bool)
    case ignored(reason: String)
    public var isFileDialog: Bool { if case .fileDialog = self { return true }; return false }
}

public enum FileDialogClassifier {
    public static let panelIdentifierFragments = [
        "open-panel", "save-panel", "NSNavPanel", "NSNavBrowser", "NSNavOutlineView",
        "NSNavSidebar", "FILocationPopUp", "FI_TBrowser", "FI_TSidebar",
    ]

    public static let fileActionButtonTitles: Set<String> = [
        "open", "save", "choose", "select", "upload", "export", "import", "attach", "new folder",
        "打开", "存储", "保存", "选取", "选择", "上传", "导出", "导入", "附加", "新建文件夹",
    ]

    public static func matchesPanelIdentifier(_ identifier: String?) -> Bool {
        guard let identifier, !identifier.isEmpty else { return false }
        return panelIdentifierFragments.contains { identifier.localizedCaseInsensitiveContains($0) }
    }

    public static func classify(_ snapshot: FileDialogSnapshot) -> FileDialogClassification {
        let isSheet = snapshot.role == "AXSheet" || snapshot.subrole == "AXSheet"
        guard snapshot.role == "AXSheet" || snapshot.role == "AXWindow" else {
            return .ignored(reason: "role is \(snapshot.role ?? "nil"), expected AXWindow or AXSheet")
        }
        if snapshot.role == "AXWindow" {
            guard let subrole = snapshot.subrole, ["AXDialog", "AXStandardWindow", "AXSheet"].contains(subrole) else {
                return .ignored(reason: "subrole is \(snapshot.subrole ?? "nil"), not a file panel subrole")
            }
        }
        if snapshot.isMinimized { return .ignored(reason: "panel is minimized") }
        if snapshot.isFullScreen { return .ignored(reason: "panel is full-screen") }

        let loweredID = snapshot.identifier?.lowercased() ?? ""
        let isExplicitOpen = loweredID == "open-panel"
        let hasBrowser = snapshot.hasSplitGroup || snapshot.hasFileBrowserView
        let matchedID = isExplicitOpen || loweredID == "save-panel" || snapshot.hasFileDialogIdentifier || matchesPanelIdentifier(snapshot.identifier)

        if loweredID == "save-panel" && !hasBrowser { return .ignored(reason: "save-panel appears collapsed (missing file browser view)") }
        guard snapshot.isSizeSettable else { return .ignored(reason: "panel size is not settable") }
        if matchedID { return (hasBrowser || isExplicitOpen) ? .fileDialog(isSheet: isSheet) : .ignored(reason: "panel identifier matched but browser hierarchy not ready yet") }
        if snapshot.isFromPanelService { return hasBrowser ? .fileDialog(isSheet: isSheet) : .ignored(reason: "openAndSavePanelService window missing browser view") }
        if (isSheet || snapshot.subrole == "AXDialog") && snapshot.hasSplitGroup && snapshot.hasFileBrowserView && snapshot.hasFileActionButton {
            return .fileDialog(isSheet: isSheet)
        }
        return .ignored(reason: "not a file open/save panel")
    }

    public static func isTransientlyUnready(_ snapshot: FileDialogSnapshot, classification: FileDialogClassification) -> Bool {
        guard case .ignored(let reason) = classification, !snapshot.isMinimized, !snapshot.isFullScreen else { return false }
        if isMissingOrUnknown(snapshot.role) || (snapshot.role == "AXWindow" && isMissingOrUnknown(snapshot.subrole)) { return true }
        let loweredID = snapshot.identifier?.lowercased() ?? ""
        if loweredID.contains("alert") { return false }
        if snapshot.hasFileDialogIdentifier || matchesPanelIdentifier(snapshot.identifier) || snapshot.isFromPanelService {
            return !snapshot.isSizeSettable || reason.contains("browser") || reason.contains("collapsed")
        }
        let isSheetOrDialog = snapshot.role == "AXSheet" || snapshot.subrole == "AXSheet" || snapshot.subrole == "AXDialog"
        return isSheetOrDialog && (!snapshot.isSizeSettable || !snapshot.hasSplitGroup || !snapshot.hasFileBrowserView || !snapshot.hasFileActionButton)
    }
}
