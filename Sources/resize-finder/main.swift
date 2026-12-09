import AppKit
import Foundation
import ResizeFinderCore

private func loadConfig(explicitPath: String?) throws -> (config: AppConfig, sourceDescription: String) {
    if let explicitPath {
        let expanded = (explicitPath as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        let config = try AppConfig.load(from: url)
        return (config, url.path)
    }

    let defaultURL = AppConfig.defaultConfigURL
    if FileManager.default.fileExists(atPath: defaultURL.path) {
        let config = try AppConfig.load(from: defaultURL)
        return (config, defaultURL.path)
    }

    return (.default, "built-in defaults (no file at \(defaultURL.path))")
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
            let (_, source) = try loadConfig(explicitPath: configPath)
            print("Configuration valid (\(source)).")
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

    case .run(let configPath, let dryRun, let verboseOverride, let promptIfUntrusted):
        let loaded: (config: AppConfig, sourceDescription: String)
        do {
            loaded = try loadConfig(explicitPath: configPath)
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
    }
}

exit(runMain())
