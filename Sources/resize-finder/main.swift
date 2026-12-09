import AppKit
import Foundation
import ResizeFinderCore

private func resolveConfig(explicitPath: String?) throws -> (config: AppConfig, url: URL, sourceDescription: String) {
    if let explicitPath {
        let expanded = (explicitPath as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        let config = try AppConfig.load(from: url)
        return (config, url, url.path)
    }

    let defaultURL = AppConfig.defaultConfigURL
    if FileManager.default.fileExists(atPath: defaultURL.path) {
        let config = try AppConfig.load(from: defaultURL)
        return (config, defaultURL, defaultURL.path)
    }

    return (.default, defaultURL, "built-in defaults (no file at \(defaultURL.path))")
}

private func runMain() -> Int32 {
    let action: CLIAction
    do {
        action = try CLIParser.parse(arguments: CommandLine.arguments)
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr)
        return 1
    }

    switch action {
    case .printHelp:
        print(CLIParser.usageText())
        return 0

    case .printVersion:
        print(CLIParser.version)
        return 0

    case .printDefaultConfig:
        do {
            print(try AppConfig.default.encodedJSON())
            return 0
        } catch {
            fputs("Error encoding default config: \(error.localizedDescription)\n", stderr)
            return 1
        }

    case .validateConfig(let configPath):
        do {
            let loaded = try resolveConfig(explicitPath: configPath)
            print("Configuration valid (\(loaded.sourceDescription)).")
            return 0
        } catch {
            fputs("Configuration invalid: \(error.localizedDescription)\n", stderr)
            return 1
        }

    case .checkPermission(let prompt):
        let trusted = AXHelper.isTrusted(prompt: prompt)
        if trusted {
            print("Accessibility permission: GRANTED")
            return 0
        } else {
            print("Accessibility permission: NOT GRANTED")
            return 2
        }

    case .runHeadless(let configPath, let dryRun, let verboseOverride, let promptIfUntrusted):
        let loaded: (config: AppConfig, url: URL, sourceDescription: String)
        do {
            loaded = try resolveConfig(explicitPath: configPath)
        } catch {
            fputs("Error loading configuration: \(error.localizedDescription)\n", stderr)
            return 1
        }

        var config = loaded.config
        if verboseOverride {
            config.logging.verbose = true
        }

        let logger = Logger(verbose: config.logging.verbose)
        logger.info("Loaded config from \(loaded.sourceDescription)")

        return MainActor.assumeIsolated {
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)

            let monitor = FinderWindowMonitor(
                config: config,
                dryRun: dryRun,
                promptIfUntrusted: promptIfUntrusted,
                logger: logger
            )

            signal(SIGINT, SIG_IGN)
            signal(SIGTERM, SIG_IGN)

            let sigintSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
            let sigtermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)

            let shutdownHandler: @Sendable () -> Void = {
                MainActor.assumeIsolated {
                    logger.info("Received termination signal; shutting down...")
                    monitor.stop()
                    app.terminate(nil)
                }
            }

            sigintSource.setEventHandler(handler: shutdownHandler)
            sigtermSource.setEventHandler(handler: shutdownHandler)
            sigintSource.resume()
            sigtermSource.resume()

            monitor.start()
            app.run()

            sigintSource.cancel()
            sigtermSource.cancel()
            return 0
        }

    case .runApp(let configPath, let startInBackground, let verboseOverride, let promptIfUntrusted, let resetOnboarding):
        if resetOnboarding {
            UserDefaults.standard.removeObject(forKey: "com.resizefinder.hasCompletedOnboarding")
        }

        let loaded: (config: AppConfig, url: URL, sourceDescription: String)
        do {
            loaded = try resolveConfig(explicitPath: configPath)
        } catch {
            // In GUI mode, fall back cleanly to defaults if user's config file is corrupted.
            fputs("Warning: Failed to load config (\(error.localizedDescription)); using defaults.\n", stderr)
            loaded = (.default, AppConfig.defaultConfigURL, "built-in defaults (fallback)")
        }

        var config = loaded.config
        if verboseOverride {
            config.logging.verbose = true
        }

        let logger = Logger(verbose: config.logging.verbose)
        logger.info("Starting Resize Finder app (config: \(loaded.sourceDescription))")

        return MainActor.assumeIsolated {
            let app = NSApplication.shared
            let monitor = FinderWindowMonitor(
                config: config,
                dryRun: false,
                promptIfUntrusted: promptIfUntrusted,
                logger: logger
            )
            let state = AppState(
                config: config,
                configURL: loaded.url,
                monitor: monitor,
                logger: logger
            )
            let delegate = AppDelegate(
                state: state,
                startInBackground: startInBackground,
                logger: logger
            )
            app.delegate = delegate
            withExtendedLifetime(delegate) {
                app.run()
            }
            return 0
        }
    }
}

exit(runMain())
