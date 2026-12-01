import Darwin
import Foundation

// MARK: - Environment Probing Abstraction (100% Mockable for Offline Unit Tests)

protocol ACPEnvironmentProbing: Sendable {
    var homeDirectory: String { get }
    var pathEnvironment: String { get }
    func isExecutableFile(atPath path: String) -> Bool
    func resolveSymlink(atPath path: String) -> String
    func runVersionCommand(executablePath: String, args: [String], timeout: Duration) async -> String?
}

struct SystemACPEnvironmentProbe: ACPEnvironmentProbing {
    var homeDirectory: String {
        NSHomeDirectory()
    }

    var pathEnvironment: String {
        ProcessInfo.processInfo.environment["PATH"] ?? ""
    }

    func isExecutableFile(atPath path: String) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else {
            return false
        }
        return FileManager.default.isExecutableFile(atPath: path)
    }

    func resolveSymlink(atPath path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    func runVersionCommand(executablePath: String, args: [String], timeout: Duration) async -> String? {
        await ACPProcessRunner.runQuickOutput(
            executablePath: executablePath,
            arguments: args,
            timeout: timeout
        )
    }
}

// MARK: - Discovery Result

struct ACPDiscoveredAgent: Equatable, Sendable, Identifiable {
    var id: ACPProviderID { providerID }

    let providerID: ACPProviderID
    let executablePath: String?
    let resolvedPath: String?
    let versionString: String?
    let parsedVersion: ACPSemanticVersion?
    let meetsMinimumVersion: Bool
    let upgradeHint: String?
    let isShadowedByPATH: Bool
    let shadowedPATHBinary: String?

    var isInstalled: Bool {
        executablePath != nil
    }

    var isUsable: Bool {
        isInstalled && meetsMinimumVersion
    }

    /// Privacy-safe display path with `$HOME` redacted to `~`.
    func displayPath(homeDirectory: String = NSHomeDirectory()) -> String? {
        executablePath.map { ACPErrorSanitizer.redactHomePath($0, homeDirectory: homeDirectory) }
    }

    func shadowedDisplayPath(homeDirectory: String = NSHomeDirectory()) -> String? {
        shadowedPATHBinary.map { ACPErrorSanitizer.redactHomePath($0, homeDirectory: homeDirectory) }
    }

    /// Builds a compliant `ACPAgentDescriptor` when installed.
    func descriptor(modelID: String? = nil) -> ACPAgentDescriptor? {
        guard let executablePath else { return nil }
        return ACPAgentDescriptor(
            id: providerID,
            executablePath: executablePath,
            args: providerID.canonicalArgs(modelID: modelID),
            detectedVersion: parsedVersion
        )
    }
}

// MARK: - ACP Discovery Engine

/// Discovers locally installed AI CLIs strictly by native installation paths first
/// (before `$PATH` / `nvm` / `pnpm`), detects PATH version shadowing, and enforces `agy >= 1.5.1`.
/// SECURITY: Never reads, inspects, or copies `~/.gemini` or any local OAuth token files.
struct ACPDiscovery: Sendable {
    let probe: any ACPEnvironmentProbing
    let versionTimeout: Duration

    init(
        probe: any ACPEnvironmentProbing = SystemACPEnvironmentProbe(),
        versionTimeout: Duration = .seconds(4)
    ) {
        self.probe = probe
        self.versionTimeout = versionTimeout
    }

    /// Returns ordered candidate directories:
    /// `~/.local/bin` -> `~/.opencode/bin` -> `/opt/homebrew/bin` -> `/usr/local/bin`
    /// -> `~/.bun/bin` -> `~/.cargo/bin` -> `~/Library/pnpm` -> `$PATH` (deduplicated).
    /// Filters out unsafe `$PATH` directories: relative entries (`.` / `./bin`), NUL-containing paths,
    /// shared temp roots (`/tmp`, `/private/tmp`, `/var/tmp`, `/private/var/tmp`), and existing
    /// world-writable (`S_IWOTH`) directories. Preserves user-private `0700` temp folders and mock paths.
    static func isSafeSearchDirectory(_ rawPath: String) -> Bool {
        guard !rawPath.isEmpty, rawPath.hasPrefix("/"), !rawPath.contains("\0") else {
            return false
        }
        let normalized = rawPath.hasSuffix("/") && rawPath.count > 1 ? String(rawPath.dropLast()) : rawPath
        let forbiddenPrefixes = ["/tmp", "/private/tmp", "/var/tmp", "/private/var/tmp"]
        for prefix in forbiddenPrefixes {
            if normalized == prefix || normalized.hasPrefix(prefix + "/") {
                return false
            }
        }
        var statBuf = stat()
        if stat(normalized, &statBuf) == 0 {
            if (statBuf.st_mode & S_IWOTH) != 0 {
                return false
            }
        }
        return true
    }

    func orderedSearchDirectories() -> [String] {
        let nativeDirs = ACPProcessRunner.nativeSearchDirectories(homeDirectory: probe.homeDirectory)
        let pathDirs = probe.pathEnvironment
            .split(separator: ":")
            .map(String.init)
            .filter { Self.isSafeSearchDirectory($0) }

        var seen = Set<String>()
        var result: [String] = []
        for dir in nativeDirs + pathDirs {
            let normalized = dir.hasSuffix("/") && dir.count > 1 ? String(dir.dropLast()) : dir
            if seen.insert(normalized).inserted {
                result.append(normalized)
            }
        }
        return result
    }

    func discover(_ providerID: ACPProviderID) async -> ACPDiscoveredAgent {
        let binaryName = providerID.binaryName
        let candidateDirs = orderedSearchDirectories()

        var preferredPath: String?
        for dir in candidateDirs {
            let candidate = "\(dir)/\(binaryName)"
            if probe.isExecutableFile(atPath: candidate) {
                preferredPath = candidate
                break
            }
        }

        // Detect PATH shadowing: compare first executable in safe `$PATH` entries against preferred native binary.
        var firstInPATH: String?
        for rawDir in probe.pathEnvironment.split(separator: ":") {
            let rawString = String(rawDir)
            guard Self.isSafeSearchDirectory(rawString) else { continue }
            let dir = rawString.hasSuffix("/") && rawString.count > 1
                ? String(rawString.dropLast())
                : rawString
            let candidate = "\(dir)/\(binaryName)"
            if probe.isExecutableFile(atPath: candidate) {
                firstInPATH = candidate
                break
            }
        }

        guard let executablePath = preferredPath else {
            return ACPDiscoveredAgent(
                providerID: providerID,
                executablePath: nil,
                resolvedPath: nil,
                versionString: nil,
                parsedVersion: nil,
                meetsMinimumVersion: false,
                upgradeHint: nil,
                isShadowedByPATH: false,
                shadowedPATHBinary: nil
            )
        }

        let resolvedPreferred = probe.resolveSymlink(atPath: executablePath)
        let isShadowed: Bool
        let shadowedPath: String?
        if let firstInPATH {
            let resolvedPATH = probe.resolveSymlink(atPath: firstInPATH)
            if resolvedPATH != resolvedPreferred {
                isShadowed = true
                shadowedPath = firstInPATH
            } else {
                isShadowed = false
                shadowedPath = nil
            }
        } else {
            isShadowed = false
            shadowedPath = nil
        }

        let rawVersion = await probe.runVersionCommand(
            executablePath: executablePath,
            args: ["--version"],
            timeout: versionTimeout
        )
        let cleanVersion = rawVersion.map {
            ACPErrorSanitizer.sanitize($0, homeDirectory: probe.homeDirectory, maxLength: 120)
        }
        let parsedVersion = cleanVersion.flatMap { ACPSemanticVersion.parse(from: $0) }

        let meetsMinimum: Bool
        let upgradeHint: String?
        if let minRequired = providerID.minimumVersion {
            if let parsedVersion, parsedVersion >= minRequired {
                meetsMinimum = true
                upgradeHint = nil
            } else {
                meetsMinimum = false
                upgradeHint = String(
                    localized: "当前 \(providerID.binaryName) 版本低于 \(minRequired.description)，请运行 `\(providerID.binaryName) update` 升级。"
                )
            }
        } else {
            meetsMinimum = true
            upgradeHint = nil
        }

        return ACPDiscoveredAgent(
            providerID: providerID,
            executablePath: executablePath,
            resolvedPath: resolvedPreferred,
            versionString: parsedVersion?.description ?? cleanVersion,
            parsedVersion: parsedVersion,
            meetsMinimumVersion: meetsMinimum,
            upgradeHint: upgradeHint,
            isShadowedByPATH: isShadowed,
            shadowedPATHBinary: shadowedPath
        )
    }

    func discoverAll() async -> [ACPDiscoveredAgent] {
        await withTaskGroup(of: (Int, ACPDiscoveredAgent).self) { group in
            for (index, providerID) in ACPProviderID.allCases.enumerated() {
                group.addTask {
                    let discovered = await self.discover(providerID)
                    return (index, discovered)
                }
            }
            var indexed: [(Int, ACPDiscoveredAgent)] = []
            for await item in group {
                indexed.append(item)
            }
            return indexed.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }
}
