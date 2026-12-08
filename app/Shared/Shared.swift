// Shared between the settings app and the helper.
// Both targets compile this file directly (no framework), so keep it dependency-free.

import Foundation

enum QDL {
    static let appName = "Quiet Display Launcher"
    static let version = "1.0.3"

    static let appBundleID = "com.arthaxllc.QuietDisplayLauncher"
    static let helperIdentifier = "com.arthaxllc.QuietDisplayLauncher.helper"
    static let helperExecutableName = "quiet-display-helper"
    static let agentLabel = "com.arthaxllc.QuietDisplayLauncher.helper"

    /// Label and folder used by the 0.x command-line release; removed on first run.
    static let legacyAgentLabel = "com.arthaxllc.displaylink-quiet-launcher"
    static let legacySupportFolder = "DisplayLinkQuietLauncher"

    static let displayLinkAppPath = "/Applications/DisplayLink Manager.app"
    static let displayLinkExecutablePath =
        "/Applications/DisplayLink Manager.app/Contents/MacOS/DisplayLinkUserAgent"
    static let displayLinkBundleID = "com.displaylink.DisplayLinkUserAgent"
    /// DisplayLink's Developer ID Team ID (public; shown on every DisplayLink Manager signature).
    static let displayLinkTeamID = "73YQY62QM3"
    static let displayLinkRequirement =
        "anchor apple generic and identifier \"com.displaylink.DisplayLinkUserAgent\" and "
        + "(certificate leaf[field.1.2.840.113635.100.6.1.9] /* exists */ or "
        + "certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and "
        + "certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ and "
        + "certificate leaf[subject.OU] = \"73YQY62QM3\")"

    static let keychainService = "com.arthaxllc.QuietDisplayLauncher.approved-apps"
    static let keychainAccount = "list-key"

    static var supportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/QuietDisplayLauncher", isDirectory: true)
    }
    static var installedHelperURL: URL { supportDirectory.appendingPathComponent(helperExecutableName) }
    static var socketURL: URL { supportDirectory.appendingPathComponent("helper.sock") }
    static var approvedListURL: URL { supportDirectory.appendingPathComponent("approved-apps.json") }
    static var logURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/QuietDisplayLauncher.log")
    }
    static var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(agentLabel).plist")
    }
    /// Copy of the agent plist used when launch at login is off (bootstrapped only for the session).
    static var sessionAgentURL: URL { supportDirectory.appendingPathComponent("\(agentLabel).plist") }
}

// MARK: - IPC protocol (one JSON object per line over a Unix domain socket)

struct HelperRequest: Codable {
    enum Command: String, Codable {
        case status
        case inspect          // path -> signing details for the approval sheet (read-only)
        case add              // path + expectedRequirement -> approve after local authentication
        case remove           // id
        case resetList        // discard a list that failed verification (local authentication)
        case launch           // id
        case restartDisplayLink
        case stopDisplayLink
        case prepareUninstall // stop children, delete the list key and file
    }
    var command: Command
    var path: String?
    var id: String?
    var expectedRequirement: String?
}

struct SigningDetails: Codable, Equatable {
    var name: String
    var path: String
    var bundleID: String
    var teamID: String
    var signingAuthority: String
    var designatedRequirement: String
    var executablePath: String
}

struct ApprovedEntry: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var path: String
    var bundleID: String
    var teamID: String
    var designatedRequirement: String
    var addedAt: Date
}

struct EntryStatus: Codable, Identifiable {
    var entry: ApprovedEntry
    var builtIn: Bool
    var signatureOK: Bool
    var problem: String?
    var runningPIDs: [Int32]
    var id: String { entry.id }
}

struct DisplayLinkStatus: Codable {
    enum State: String, Codable {
        case notInstalled, signatureInvalid, stopped, waitingForPermission, runningQuietly, runningOutside
    }
    var state: State
    var quietPID: Int32?
    var outsidePIDs: [Int32]
    var problem: String?
}

struct HelperStatus: Codable {
    var helperVersion: String
    var helperPath: String
    var helperPID: Int32
    var screenRecordingGranted: Bool
    var displayLink: DisplayLinkStatus
    var listState: String       // "ok", "empty", or a description of why it was rejected
    var listTrusted: Bool
    var entries: [EntryStatus]
    var lastRefusal: String?
    /// Permission was granted after DisplayLink started; its display may stay dark until restarted.
    var displayLinkMayNeedRestart: Bool?
}

struct HelperResponse: Codable {
    var ok: Bool
    var error: String?
    var status: HelperStatus?
    var details: SigningDetails?
}

enum QDLJSON {
    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }
    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
