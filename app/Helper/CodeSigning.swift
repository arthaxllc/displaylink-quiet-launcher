import Foundation
import Security

enum SigningError: Error, CustomStringConvertible {
    case message(String)
    var description: String {
        switch self { case .message(let m): return m }
    }
}

enum CodeSigning {
    static func osStatusText(_ status: OSStatus) -> String {
        if let s = SecCopyErrorMessageString(status, nil) as String? { return "\(s) (OSStatus \(status))" }
        return "OSStatus \(status)"
    }

    static func requirement(_ text: String) throws -> SecRequirement {
        var req: SecRequirement?
        let st = SecRequirementCreateWithString(text as CFString, [], &req)
        guard st == errSecSuccess, let req else {
            throw SigningError.message("invalid code requirement: \(osStatusText(st))")
        }
        return req
    }

    /// Rejects symlinks anywhere in the final path component and requires a real directory/file.
    static func checkNoSymlink(_ path: String, directory: Bool) throws {
        var st = stat()
        guard lstat(path, &st) == 0 else {
            throw SigningError.message("not found: \(path)")
        }
        if (st.st_mode & S_IFMT) == S_IFLNK { throw SigningError.message("must not be a symlink: \(path)") }
        let isDir = (st.st_mode & S_IFMT) == S_IFDIR
        if directory != isDir {
            throw SigningError.message(directory ? "not a directory: \(path)" : "not a regular file: \(path)")
        }
        guard canonicalPath(path) == path else {
            throw SigningError.message("path goes through a symlink: \(path)")
        }
    }

    static func canonicalPath(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }

    static func staticCode(at path: String) throws -> SecStaticCode {
        var code: SecStaticCode?
        let st = SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code)
        guard st == errSecSuccess, let code else {
            throw SigningError.message("cannot read code signature: \(osStatusText(st))")
        }
        return code
    }

    static let strictFlags = SecCSFlags(rawValue:
        kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)

    /// Full static validation of a bundle (seal + nested code) against a requirement.
    static func validate(path: String, requirement text: String) throws {
        let code = try staticCode(at: path)
        let req = try requirement(text)
        var errors: Unmanaged<CFError>?
        let st = SecStaticCodeCheckValidityWithErrors(code, strictFlags, req, &errors)
        if st != errSecSuccess {
            let detail = errors?.takeRetainedValue().localizedDescription ?? osStatusText(st)
            if st == errSecCSReqFailed {
                throw SigningError.message("signature no longer matches the approved requirement")
            }
            throw SigningError.message("signature check failed: \(detail)")
        }
    }

    static func signingInfo(_ code: SecStaticCode) throws -> [String: Any] {
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation)
        let st = SecCodeCopySigningInformation(code, flags, &info)
        guard st == errSecSuccess, let dict = info as? [String: Any] else {
            throw SigningError.message("cannot read signing information: \(osStatusText(st))")
        }
        return dict
    }

    static func teamID(of code: SecStaticCode) -> String? {
        (try? signingInfo(code))?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Reads and vets an app bundle for the approved list. Rejects unsigned, ad-hoc and
    /// non-Apple-anchored signatures, and anything without a Team ID.
    static func inspectApp(at rawPath: String) throws -> SigningDetails {
        guard let path = canonicalPath(rawPath) else { throw SigningError.message("not found: \(rawPath)") }
        guard path.hasSuffix(".app") else { throw SigningError.message("choose an application (.app)") }
        try checkNoSymlink(path, directory: true)
        guard let bundle = Bundle(path: path), let exe = bundle.executableURL?.path,
              let bundleID = bundle.bundleIdentifier else {
            throw SigningError.message("not a valid application bundle")
        }
        try checkNoSymlink(exe, directory: false)

        let code = try staticCode(at: path)
        let info = try signingInfo(code)
        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        if info[kSecCodeInfoIdentifier as String] == nil {
            throw SigningError.message("the app is not code signed")
        }
        if flags & SecCodeSignatureFlags.adhoc.rawValue != 0 {
            throw SigningError.message("the app is ad-hoc signed; only apps signed with an Apple-issued certificate can be approved")
        }
        guard let team = info[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty else {
            throw SigningError.message("the app's signature has no developer Team ID")
        }
        var dr: SecRequirement?
        var st = SecCodeCopyDesignatedRequirement(code, [], &dr)
        guard st == errSecSuccess, let dr else {
            throw SigningError.message("cannot read designated requirement: \(osStatusText(st))")
        }
        var drText: CFString?
        st = SecRequirementCopyString(dr, [], &drText)
        guard st == errSecSuccess, let drString = drText as String? else {
            throw SigningError.message("cannot format designated requirement")
        }
        guard drString.contains("anchor apple") else {
            throw SigningError.message("the designated requirement is not anchored to Apple's CA")
        }
        try validate(path: path, requirement: drString)

        var authority = "unknown"
        if let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate], let leaf = certs.first,
           let summary = SecCertificateCopySubjectSummary(leaf) as String? {
            authority = summary
        }
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        return SigningDetails(name: name, path: path, bundleID: bundleID, teamID: team,
                              signingAuthority: authority, designatedRequirement: drString,
                              executablePath: exe)
    }

    /// Verifies an approved entry right before launch. Returns the executable path to run.
    static func verifyForLaunch(_ entry: ApprovedEntry) throws -> String {
        try checkNoSymlink(entry.path, directory: true)
        guard let bundle = Bundle(path: entry.path), let exe = bundle.executableURL?.path else {
            throw SigningError.message("application bundle is missing or damaged")
        }
        try checkNoSymlink(exe, directory: false)
        try validate(path: entry.path, requirement: entry.designatedRequirement)
        let code = try staticCode(at: entry.path)
        guard teamID(of: code) == entry.teamID else {
            throw SigningError.message("Team ID changed (expected \(entry.teamID))")
        }
        return exe
    }

    static func verifyDisplayLink() throws {
        try checkNoSymlink(QDL.displayLinkAppPath, directory: true)
        try checkNoSymlink(QDL.displayLinkExecutablePath, directory: false)
        try validate(path: QDL.displayLinkAppPath, requirement: QDL.displayLinkRequirement)
    }

    /// Dynamic check of a running (typically still suspended) process against a requirement.
    static func checkRunning(pid: pid_t, requirement text: String) throws {
        var code: SecCode?
        let attrs = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        var st = SecCodeCopyGuestWithAttributes(nil, attrs, [], &code)
        guard st == errSecSuccess, let code else {
            throw SigningError.message("cannot inspect launched process: \(osStatusText(st))")
        }
        let req = try requirement(text)
        st = SecCodeCheckValidity(code, [], req)
        guard st == errSecSuccess else {
            throw SigningError.message("launched process failed its signature check: \(osStatusText(st))")
        }
    }

    /// Checks a connected client by audit token against a requirement.
    static func checkClient(auditToken: Data, requirement text: String) -> Bool {
        var code: SecCode?
        let attrs = [kSecGuestAttributeAudit: auditToken as NSData] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &code) == errSecSuccess, let code,
              let req = try? requirement(text) else { return false }
        return SecCodeCheckValidity(code, [], req) == errSecSuccess
    }

    /// Team ID of the running helper itself (nil for ad-hoc development builds).
    static func ownTeamID() -> String? {
        var me: SecCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me else { return nil }
        var s: SecStaticCode?
        guard SecCodeCopyStaticCode(me, [], &s) == errSecSuccess, let s else { return nil }
        return teamID(of: s)
    }
}
