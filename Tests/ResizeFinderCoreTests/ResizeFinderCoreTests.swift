import CoreGraphics
import Foundation
import Testing
@testable import ResizeFinderCore

@Suite("Config Tests")
struct ConfigTests {
    @Test("Default config round-trips through JSON and validates")
    func defaultRoundTrip() throws {
        let json = try AppConfig.default.encodedJSON()
        let decoded = try AppConfig.decode(from: Data(json.utf8))
        #expect(decoded == AppConfig.default)
    }

    @Test("Partial JSON inherits defaults for omitted keys")
    func partialOverride() throws {
        let json = """
        {
          "sizing": {
            "mode": "ratio",
            "widthRatio": 0.7
          },
          "placement": {
            "mode": "center"
          }
        }
        """
        let config = try AppConfig.decode(from: Data(json.utf8))
        #expect(config.sizing.mode == .ratio)
        #expect(config.sizing.widthRatio == 0.7)
        #expect(config.sizing.heightRatio == AppConfig.default.sizing.heightRatio)
        #expect(config.placement.mode == .center)
        #expect(config.placement.screenMargin == AppConfig.default.placement.screenMargin)
        #expect(config.filtering == AppConfig.default.filtering)
    }

    @Test("Invalid ratio throws validation error")
    func invalidRatioFails() {
        let json = """
        {
          "sizing": {
            "widthRatio": 1.5
          }
        }
        """
        #expect(throws: ConfigError.self) {
            _ = try AppConfig.decode(from: Data(json.utf8))
        }
    }

    @Test("Negative margin throws validation error")
    func negativeMarginFails() {
        let json = """
        {
          "placement": {
            "screenMargin": -10
          }
        }
        """
        #expect(throws: ConfigError.self) {
            _ = try AppConfig.decode(from: Data(json.utf8))
        }
    }

    @Test("Config save and load round-trip on disk")
    func saveAndLoadRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("resize-finder-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json")
        var config = AppConfig.default
        config.enabled = false
        config.sizing.mode = .ratio
        config.sizing.widthRatio = 0.7
        config.placement.mode = .center

        try config.save(to: configURL)
        let reloaded = try AppConfig.load(from: configURL)
        #expect(reloaded == config)
    }
}

@Suite("Geometry Tests")
struct GeometryTests {
    @Test("AppKit to Quartz conversion handles primary and secondary displays")
    func appKitToQuartzConversion() {
        let primaryHeight: CGFloat = 1080
        // Primary screen visible frame: 25px menu bar at top, 60px Dock at bottom
        // In AppKit: origin (0, 60), height = 1080 - 60 - 25 = 995
        let primaryVisibleAppKit = CGRect(x: 0, y: 60, width: 1920, height: 995)
        let primaryVisibleQuartz = CoordinateConverter.appKitToQuartz(
            rect: primaryVisibleAppKit,
            primaryScreenHeight: primaryHeight
        )
        #expect(primaryVisibleQuartz == CGRect(x: 0, y: 25, width: 1920, height: 995))

        // Secondary display positioned above the primary display:
        // AppKit origin (0, 1080), size 2560x1440 -> Quartz origin (0, -1440), size 2560x1440
        let upperDisplayAppKit = CGRect(x: 0, y: 1080, width: 2560, height: 1440)
        let upperDisplayQuartz = CoordinateConverter.appKitToQuartz(
            rect: upperDisplayAppKit,
            primaryScreenHeight: primaryHeight
        )
        #expect(upperDisplayQuartz == CGRect(x: 0, y: -1440, width: 2560, height: 1440))

        // Secondary display positioned to the right, bottom-aligned in AppKit
        let rightDisplayAppKit = CGRect(x: 1920, y: 0, width: 1440, height: 900)
        let rightDisplayQuartz = CoordinateConverter.appKitToQuartz(
            rect: rightDisplayAppKit,
            primaryScreenHeight: primaryHeight
        )
        #expect(rightDisplayQuartz == CGRect(x: 1920, y: 180, width: 1440, height: 900))
    }

    @Test("Selects display with largest intersection area")
    func selectsDominantScreen() {
        let primary = ScreenDescriptor(
            frame: CGRect(x: 0, y: 0, width: 1710, height: 1107),
            visibleFrame: CGRect(x: 0, y: 37, width: 1710, height: 1020)
        )
        let secondary = ScreenDescriptor(
            frame: CGRect(x: 1710, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 1710, y: 25, width: 2560, height: 1415)
        )

        // Window straddling boundary, mostly on secondary display
        let windowFrame = CGRect(x: 1650, y: 200, width: 920, height: 492)
        let selected = WindowFramePlanner.selectScreen(for: windowFrame, screens: [primary, secondary])
        #expect(selected == secondary)
    }

    @Test("Fixed sizing clamps to visible frame minus margins on smaller screens")
    func clampsFixedSize() {
        let smallScreen = ScreenDescriptor(
            frame: CGRect(x: 0, y: 0, width: 1280, height: 800),
            visibleFrame: CGRect(x: 0, y: 25, width: 1280, height: 735)
        )
        var config = AppConfig.default
        config.sizing.mode = .fixed
        config.sizing.width = 1600
        config.sizing.height = 1000
        config.placement.screenMargin = 20

        let size = WindowFramePlanner.targetSize(on: smallScreen, config: config)
        #expect(size == CGSize(width: 1240, height: 695))
    }

    @Test("Ratio sizing computes proportional size within visible frame")
    func ratioSizing() {
        let screen = ScreenDescriptor(
            frame: CGRect(x: 0, y: 0, width: 2000, height: 1200),
            visibleFrame: CGRect(x: 0, y: 30, width: 2000, height: 1100)
        )
        var config = AppConfig.default
        config.sizing.mode = .ratio
        config.sizing.widthRatio = 0.75
        config.sizing.heightRatio = 0.80
        config.placement.mode = .center

        let frame = WindowFramePlanner.targetFrame(
            for: CGRect(x: 100, y: 100, width: 920, height: 464),
            on: screen,
            existingWindowFrames: [],
            config: config
        )
        #expect(frame.size == CGSize(width: 1500, height: 880))
        #expect(frame.origin == CGPoint(x: 250, y: 140))
    }

    @Test("Cascade mode offsets from occupied window positions")
    func cascadeAvoidsOverlap() {
        let screen = ScreenDescriptor(
            frame: CGRect(x: 0, y: 0, width: 1710, height: 1107),
            visibleFrame: CGRect(x: 0, y: 37, width: 1710, height: 1020)
        )
        var config = AppConfig.default
        config.sizing.mode = .fixed
        config.sizing.width = 1280
        config.sizing.height = 820
        config.placement.mode = .cascade
        config.placement.cascadeOffsetX = 28
        config.placement.cascadeOffsetY = 28

        let first = WindowFramePlanner.targetFrame(
            for: CGRect(x: 395, y: 318, width: 920, height: 492),
            on: screen,
            existingWindowFrames: [],
            config: config
        )
        #expect(first == CGRect(x: 215, y: 137, width: 1280, height: 820))

        let second = WindowFramePlanner.targetFrame(
            for: CGRect(x: 395, y: 318, width: 920, height: 492),
            on: screen,
            existingWindowFrames: [first],
            config: config
        )
        #expect(second == CGRect(x: 243, y: 165, width: 1280, height: 820))

        let third = WindowFramePlanner.targetFrame(
            for: CGRect(x: 395, y: 318, width: 920, height: 492),
            on: screen,
            existingWindowFrames: [first, second],
            config: config
        )
        #expect(third == CGRect(x: 271, y: 193, width: 1280, height: 820))
    }

    @Test("KeepOrigin mode preserves origin while clamping into visible bounds")
    func keepOriginClamps() {
        let screen = ScreenDescriptor(
            frame: CGRect(x: 0, y: 0, width: 1710, height: 1107),
            visibleFrame: CGRect(x: 0, y: 37, width: 1710, height: 1020)
        )
        var config = AppConfig.default
        config.sizing.mode = .fixed
        config.sizing.width = 1280
        config.sizing.height = 820
        config.placement.mode = .keepOrigin
        config.placement.screenMargin = 20

        let frame = WindowFramePlanner.targetFrame(
            for: CGRect(x: 1000, y: 600, width: 920, height: 464),
            on: screen,
            existingWindowFrames: [],
            config: config
        )
        // maxX = 1710 - 1280 - 20 = 410; maxY = 37 + 1020 - 820 - 20 = 217
        #expect(frame == CGRect(x: 410, y: 217, width: 1280, height: 820))
    }
}

@Suite("WindowClassifier Tests")
struct WindowClassifierTests {
    @Test("Accepts standard Finder browser window")
    func acceptsBrowserWindow() {
        let snapshot = WindowSnapshot(
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: "FinderWindow",
            title: "Downloads",
            isMinimized: false,
            isFullScreen: false,
            isSizeSettable: true,
            hasSplitGroup: true,
            hasToolbar: true,
            frame: CGRect(x: 395, y: 318, width: 920, height: 492)
        )
        #expect(WindowClassifier.classify(snapshot) == .browserWindow)
    }

    @Test("Rejects Get Info window by title suffix and missing split group")
    func rejectsGetInfo() {
        let cnInfo = WindowSnapshot(
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: nil,
            title: "Downloads 简介",
            isSizeSettable: true,
            hasSplitGroup: false,
            hasToolbar: false
        )
        #expect(!WindowClassifier.classify(cnInfo).isBrowserWindow)

        let enInfo = WindowSnapshot(
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: "InfoWindow",
            title: "Downloads Info",
            isSizeSettable: true,
            hasSplitGroup: true,
            hasToolbar: false
        )
        #expect(!WindowClassifier.classify(enInfo).isBrowserWindow)
    }

    @Test("Rejects Finder Settings, Copy Progress, Floating, and FullScreen windows")
    func rejectsNonBrowserWindows() {
        let settings = WindowSnapshot(
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: nil,
            title: "访达设置",
            isSizeSettable: false,
            hasSplitGroup: false,
            hasToolbar: true
        )
        #expect(!WindowClassifier.classify(settings).isBrowserWindow)

        let copyProgress = WindowSnapshot(
            role: "AXWindow",
            subrole: "AXDialog",
            identifier: "ProgressWindow",
            title: "拷贝",
            isSizeSettable: false,
            hasSplitGroup: false,
            hasToolbar: false
        )
        #expect(!WindowClassifier.classify(copyProgress).isBrowserWindow)

        let fullscreen = WindowSnapshot(
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: "FinderWindow",
            title: "Desktop",
            isFullScreen: true,
            isSizeSettable: true,
            hasSplitGroup: true,
            hasToolbar: true
        )
        #expect(!WindowClassifier.classify(fullscreen).isBrowserWindow)
    }

    @Test("Marks transient initialization states as retryable while rejecting permanent exclusions")
    func transientRetryClassification() {
        let notYetResizable = WindowSnapshot(
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: "FinderWindow",
            title: "公路工程课程设计",
            isSizeSettable: false,
            hasSplitGroup: true,
            hasToolbar: true
        )
        #expect(WindowClassifier.isTransientlyUnready(
            notYetResizable,
            classification: WindowClassifier.classify(notYetResizable)
        ))

        let unknownSubrole = WindowSnapshot(
            role: "AXWindow",
            subrole: "AXUnknown",
            identifier: nil,
            title: nil,
            isSizeSettable: false,
            hasSplitGroup: false,
            hasToolbar: false
        )
        #expect(WindowClassifier.isTransientlyUnready(
            unknownSubrole,
            classification: WindowClassifier.classify(unknownSubrole)
        ))

        let missingSplitGroup = WindowSnapshot(
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: "FinderWindow",
            title: "iCloud 云盘",
            isSizeSettable: true,
            hasSplitGroup: false,
            hasToolbar: true
        )
        #expect(WindowClassifier.isTransientlyUnready(
            missingSplitGroup,
            classification: WindowClassifier.classify(missingSplitGroup)
        ))

        let dialog = WindowSnapshot(
            role: "AXWindow",
            subrole: "AXDialog",
            identifier: nil,
            title: "拷贝",
            isSizeSettable: false,
            hasSplitGroup: false,
            hasToolbar: false
        )
        #expect(!WindowClassifier.isTransientlyUnready(
            dialog,
            classification: WindowClassifier.classify(dialog)
        ))

        let settingsTitle = WindowSnapshot(
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: nil,
            title: "访达设置",
            isSizeSettable: true,
            hasSplitGroup: false,
            hasToolbar: true
        )
        #expect(!WindowClassifier.isTransientlyUnready(
            settingsTitle,
            classification: WindowClassifier.classify(settingsTitle)
        ))
    }
}

@Suite("FileDialog Tests")
struct FileDialogTests {
    @Test("Standalone file dialog centers within visible frame and clamps size")
    func standaloneDialogCenters() {
        let screen = ScreenDescriptor(
            frame: CGRect(x: 0, y: 0, width: 1710, height: 1112),
            visibleFrame: CGRect(x: 0, y: 44, width: 1710, height: 1008)
        )
        var config = AppConfig.default
        config.fileDialogs.useSameSizeAsFinder = false
        config.fileDialogs.width = 1100
        config.fileDialogs.height = 740
        config.placement.screenMargin = 24

        let frame = WindowFramePlanner.targetFrameForFileDialog(
            for: CGRect(x: 400, y: 200, width: 800, height: 500),
            isSheet: false,
            on: screen,
            config: config
        )
        #expect(frame == CGRect(x: 305, y: 178, width: 1100, height: 740))
    }

    @Test("Sheet file dialog preserves origin and clamps height to screen bottom margin")
    func sheetPreservesOriginAndClampsHeight() {
        let screen = ScreenDescriptor(
            frame: CGRect(x: 0, y: 0, width: 1710, height: 1112),
            visibleFrame: CGRect(x: 0, y: 44, width: 1710, height: 1008)
        )
        var config = AppConfig.default
        config.fileDialogs.useSameSizeAsFinder = false
        config.fileDialogs.width = 1100
        config.fileDialogs.height = 800
        config.placement.screenMargin = 24

        // Sheet pinned at y = 400; visible.maxY - margin = 1052 - 24 = 1028 -> max height = 628
        let frame = WindowFramePlanner.targetFrameForFileDialog(
            for: CGRect(x: 350, y: 400, width: 780, height: 480),
            isSheet: true,
            on: screen,
            config: config
        )
        #expect(frame.origin == CGPoint(x: 350, y: 400))
        #expect(frame.size == CGSize(width: 1100, height: 628))
    }

    @Test("File dialog can inherit Finder sizing when configured")
    func fileDialogInheritsFinderSize() {
        let screen = ScreenDescriptor(
            frame: CGRect(x: 0, y: 0, width: 1710, height: 1112),
            visibleFrame: CGRect(x: 0, y: 44, width: 1710, height: 1008)
        )
        var config = AppConfig.default
        config.sizing.mode = .fixed
        config.sizing.width = 1320
        config.sizing.height = 840
        config.fileDialogs.useSameSizeAsFinder = true

        let size = WindowFramePlanner.targetSizeForFileDialog(on: screen, config: config)
        #expect(size == CGSize(width: 1320, height: 840))
    }

    @Test("Classifies standalone open-panel, sheet open-panel, expanded save-panel, and XPC panel")
    func acceptsValidFileDialogs() {
        let standaloneOpen = FileDialogSnapshot(
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: "open-panel",
            title: "打开",
            isSizeSettable: true,
            hasFileDialogIdentifier: true,
            hasSplitGroup: true,
            hasFileBrowserView: true
        )
        #expect(FileDialogClassifier.classify(standaloneOpen) == .fileDialog(isSheet: false))

        let sheetOpen = FileDialogSnapshot(
            role: "AXSheet",
            subrole: nil,
            identifier: "open-panel",
            title: nil,
            isSizeSettable: true,
            hasFileDialogIdentifier: true,
            hasSplitGroup: true,
            hasFileBrowserView: true
        )
        #expect(FileDialogClassifier.classify(sheetOpen) == .fileDialog(isSheet: true))

        let expandedSave = FileDialogSnapshot(
            role: "AXWindow",
            subrole: "AXDialog",
            identifier: "save-panel",
            title: "存储",
            isSizeSettable: true,
            hasFileDialogIdentifier: true,
            hasSplitGroup: true,
            hasFileBrowserView: true
        )
        #expect(FileDialogClassifier.classify(expandedSave) == .fileDialog(isSheet: false))

        let xpcPanel = FileDialogSnapshot(
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: nil,
            title: nil,
            isSizeSettable: true,
            isFromPanelService: true,
            hasSplitGroup: true,
            hasFileBrowserView: true
        )
        #expect(FileDialogClassifier.classify(xpcPanel) == .fileDialog(isSheet: false))

        let remoteSheetFallback = FileDialogSnapshot(
            role: "AXSheet",
            subrole: nil,
            identifier: nil,
            title: nil,
            isSizeSettable: true,
            hasSplitGroup: true,
            hasFileBrowserView: true,
            hasFileActionButton: true
        )
        #expect(FileDialogClassifier.classify(remoteSheetFallback) == .fileDialog(isSheet: true))
    }

    @Test("Rejects collapsed save-panel, ordinary app windows, and alerts")
    func rejectsNonFileDialogs() {
        let collapsedSave = FileDialogSnapshot(
            role: "AXSheet",
            subrole: nil,
            identifier: "save-panel",
            title: "存储",
            isSizeSettable: true,
            hasFileDialogIdentifier: true,
            hasSplitGroup: false,
            hasFileBrowserView: false
        )
        #expect(!FileDialogClassifier.classify(collapsedSave).isFileDialog)

        // Ordinary app main window (e.g. VS Code / Mail / Safari) with split view + sidebar
        let appMainWindow = FileDialogSnapshot(
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: "MainWindow",
            title: "Safari",
            isSizeSettable: true,
            hasFileDialogIdentifier: false,
            hasSplitGroup: true,
            hasFileBrowserView: true,
            hasFileActionButton: true
        )
        let mainClass = FileDialogClassifier.classify(appMainWindow)
        #expect(!mainClass.isFileDialog)
        #expect(!FileDialogClassifier.isTransientlyUnready(appMainWindow, classification: mainClass))

        let alertSheet = FileDialogSnapshot(
            role: "AXSheet",
            subrole: nil,
            identifier: "NSAlert",
            title: nil,
            isSizeSettable: false,
            hasSplitGroup: false,
            hasFileBrowserView: false
        )
        #expect(!FileDialogClassifier.classify(alertSheet).isFileDialog)
    }

    @Test("Invalid fileDialogs size throws validation error")
    func invalidFileDialogSizeFails() {
        let json = """
        {
          "fileDialogs": {
            "width": 0
          }
        }
        """
        #expect(throws: ConfigError.self) {
            _ = try AppConfig.decode(from: Data(json.utf8))
        }
    }
}
