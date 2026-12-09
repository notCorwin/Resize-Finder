import Foundation
import ResizeFinderCore

enum CLIAction {
    case runApp(
        configPath: String?,
        startInBackground: Bool,
        verboseOverride: Bool,
        promptIfUntrusted: Bool,
        resetOnboarding: Bool
    )
    case runHeadless(
        configPath: String?,
        dryRun: Bool,
        verboseOverride: Bool,
        promptIfUntrusted: Bool
    )
    case printDefaultConfig
    case validateConfig(configPath: String?)
    case checkPermission(prompt: Bool)
    case printVersion
    case printHelp
}

enum CLIError: Error, LocalizedError {
    case unknownArgument(String)
    case missingValue(String)

    var errorDescription: String? {
        switch self {
        case .unknownArgument(let arg):
            return "Unknown argument: \(arg). Use --help for usage."
        case .missingValue(let flag):
            return "Missing value for \(flag)."
        }
    }
}

enum CLIParser {
    static let version = "0.2.0"

    static func parse(arguments: [String]) throws -> CLIAction {
        var configPath: String?
        var dryRun = false
        var headless = false
        var startInBackground = false
        var resetOnboarding = false
        var verbose = false
        var promptIfUntrusted = true
        var printDefault = false
        var validateConfig = false
        var checkPermission = false
        var promptPermission = false

        var index = 1
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "-h", "--help":
                return .printHelp
            case "--version":
                return .printVersion
            case "--print-default-config":
                printDefault = true
            case "--validate-config":
                validateConfig = true
            case "--check-permission":
                checkPermission = true
            case "--prompt-permission":
                checkPermission = true
                promptPermission = true
            case "--dry-run":
                dryRun = true
                headless = true
            case "--headless":
                headless = true
            case "--background":
                startInBackground = true
            case "--reset-onboarding":
                resetOnboarding = true
            case "--no-prompt":
                promptIfUntrusted = false
            case "-v", "--verbose":
                verbose = true
            case "-c", "--config":
                guard index + 1 < arguments.count else {
                    throw CLIError.missingValue(arg)
                }
                index += 1
                configPath = arguments[index]
            default:
                // macOS LaunchServices passes -psn_* when opening an app bundle.
                if arg.hasPrefix("-psn_") {
                    break
                }
                throw CLIError.unknownArgument(arg)
            }
            index += 1
        }

        if printDefault {
            return .printDefaultConfig
        }
        if validateConfig {
            return .validateConfig(configPath: configPath)
        }
        if checkPermission {
            return .checkPermission(prompt: promptPermission)
        }
        if headless {
            return .runHeadless(
                configPath: configPath,
                dryRun: dryRun,
                verboseOverride: verbose,
                promptIfUntrusted: promptIfUntrusted
            )
        }
        return .runApp(
            configPath: configPath,
            startInBackground: startInBackground,
            verboseOverride: verbose,
            promptIfUntrusted: promptIfUntrusted,
            resetOnboarding: resetOnboarding
        )
    }

    static func usageText() -> String {
        """
        resize-finder \(version)
        Native macOS app that automatically resizes newly created Finder browser windows and runs silently in the background.

        USAGE:
          resize-finder [OPTIONS]

        OPTIONS:
          -c, --config <path>       Path to JSON config file (default: ~/.config/resize-finder/config.json)
              --background          Start the app silently in background mode without opening the window
              --reset-onboarding    Show the initial onboarding screen again on launch
              --headless            Run as a terminal background daemon without GUI
              --dry-run             Run in headless mode and log planned frames without resizing
              --no-prompt           Do not trigger the macOS Accessibility permission prompt on startup
          -v, --verbose             Enable verbose debug logging
              --print-default-config Print the default JSON configuration and exit
              --validate-config     Validate the config file and exit
              --check-permission    Check whether Accessibility permission is granted and exit (0=granted, 2=denied)
              --prompt-permission   Same as --check-permission, and ask macOS to show the Accessibility prompt
              --version             Print version and exit
          -h, --help                Show this help message and exit
        """
    }
}
