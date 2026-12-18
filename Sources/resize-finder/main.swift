import AppKit
import Foundation
import ResizeFinderCore
import WindowAccess

private func resolveConfig(explicitPath: String?) throws -> (config: AppConfig, url: URL, source: String) {
    if let explicitPath {
        let url = URL(fileURLWithPath: (explicitPath as NSString).expandingTildeInPath)
        return (try AppConfig.load(from: url), url, url.path)
    }
    let defaultURL = AppConfig.defaultConfigURL
    if FileManager.default.fileExists(atPath: defaultURL.path) {
        return (try AppConfig.load(from: defaultURL), defaultURL, defaultURL.path)
    }
    return (.default, defaultURL, "built-in defaults (no file at \(defaultURL.path))")
}

private func runMain() -> Int32 {
    let action: CLIAction
    do { action = try CLIParser.parse(arguments: CommandLine.arguments) }
    catch { fputs("Error: \(error.localizedDescription)\n", stderr); return 1 }

    switch action {
    case .printHelp:
        print(CLIParser.usageText()); return 0
    case .printVersion:
        print(CLIParser.version); return 0
    case .printDefaultConfig:
        do { print(try AppConfig.default.encodedJSON()); return 0 }
        catch { fputs("Error encoding default config: \(error.localizedDescription)\n", stderr); return 1 }
    case .validateConfig(let configPath):
        do { print("Configuration valid (\((try resolveConfig(explicitPath: configPath)).source))."); return 0 }
        catch { fputs("Configuration invalid: \(error.localizedDescription)\n", stderr); return 1 }
    case .checkPermission(let prompt):
        let trusted = AXWindow.isTrusted(prompt: prompt)
        print("Accessibility permission: \(trusted ? "GRANTED" : "NOT GRANTED")")
        return trusted ? 0 : 2

    case .runHeadless(let configPath, let dryRun, let verboseOverride, let promptIfUntrusted):
        let loaded: (config: AppConfig, url: URL, source: String)
        do { loaded = try resolveConfig(explicitPath: configPath) }
        catch { fputs("Error loading configuration: \(error.localizedDescription)\n", stderr); return 1 }

        var config = loaded.config
        if verboseOverride { config.logging.verbose = true }
        let logger = Logger(verbose: config.logging.verbose)
        logger.info("Loaded config from \(loaded.source)")

        return MainActor.assumeIsolated {
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            let monitor = FinderWindowMonitor(config: config, dryRun: dryRun, promptIfUntrusted: promptIfUntrusted, logger: logger)
            let sources = [SIGINT, SIGTERM].map { sig -> DispatchSourceSignal in
                signal(sig, SIG_IGN)
                let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
                src.setEventHandler {
                    MainActor.assumeIsolated {
                        logger.info("Received termination signal; shutting down...")
                        monitor.stop()
                        app.terminate(nil)
                    }
                }
                src.resume()
                return src
            }
            monitor.start()
            app.run()
            sources.forEach { $0.cancel() }
            return 0
        }

    case .runApp(let configPath, let startInBackground, let verboseOverride, let promptIfUntrusted, let resetOnboarding):
        if resetOnboarding { UserDefaults.standard.removeObject(forKey: "com.resizefinder.hasCompletedOnboarding") }
        let loaded: (config: AppConfig, url: URL, source: String)
        do { loaded = try resolveConfig(explicitPath: configPath) }
        catch {
            fputs("Warning: Failed to load config (\(error.localizedDescription)); using defaults.\n", stderr)
            loaded = (.default, AppConfig.defaultConfigURL, "built-in defaults (fallback)")
        }
        var config = loaded.config
        // Resume monitoring if an older version saved the app as paused.
        config.enabled = true
        // Apply the Finder size in the app even with legacy independent dialog dimensions.
        config.fileDialogs.useSameSizeAsFinder = true
        if verboseOverride { config.logging.verbose = true }
        let logger = Logger(verbose: config.logging.verbose)
        logger.info("Starting Resize Finder app (config: \(loaded.source))")

        return MainActor.assumeIsolated {
            let app = NSApplication.shared
            let monitor = FinderWindowMonitor(config: config, dryRun: false, promptIfUntrusted: promptIfUntrusted, logger: logger)
            let state = AppState(config: config, configURL: loaded.url, monitor: monitor, logger: logger)
            let delegate = AppDelegate(state: state, startInBackground: startInBackground, logger: logger)
            app.delegate = delegate
            withExtendedLifetime(delegate) { app.run() }
            return 0
        }
    }
}

exit(runMain())
