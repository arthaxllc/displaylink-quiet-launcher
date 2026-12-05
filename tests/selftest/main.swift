// Non-interactive self-test for the helper's security logic. Never shows UI.
// Uses its own keychain service name and a temporary list file.
import Foundation
import Security

var failures = 0
func check(_ cond: Bool, _ name: String) {
    print("\(cond ? "PASS" : "FAIL"): \(name)")
    if !cond { failures += 1 }
}
func isRejected(_ r: ApprovedListStore.LoadResult) -> Bool { if case .rejected = r { return true }; return false }
func entries(_ r: ApprovedListStore.LoadResult) -> [ApprovedEntry]? { if case .trusted(let e) = r { return e }; return nil }

let args = CommandLine.arguments
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("qdl-selftest-\(getpid())")
try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tmp) }
let listURL = tmp.appendingPathComponent("approved-apps.json")
let service = "com.arthaxllc.QuietDisplayLauncher.selftest.\(getpid())"

check(ApprovedListStore.canDisableKeychainUI, "keychain UI can be disabled in the helper")

// --- List store
var store = ApprovedListStore(fileURL: listURL, service: service)
check(entries(store.load())?.isEmpty == true, "fresh store loads as an empty trusted list")
let e1 = ApprovedEntry(id: "1", name: "Test", path: "/Applications/Test.app", bundleID: "com.example.test",
                       teamID: "ABCDE12345", designatedRequirement: "anchor apple generic", addedAt: Date(timeIntervalSince1970: 1_700_000_000))
try! store.save([e1])
check(entries(store.load()) == [e1], "saved list round-trips")
store = ApprovedListStore(fileURL: listURL, service: service)   // simulate a helper restart
check(entries(store.load()) == [e1], "list verifies after restart (key read from keychain)")

let gen1 = try! Data(contentsOf: listURL)
// Tamper: rewrite payload with an extra entry but keep the old MAC.
var json = try! JSONSerialization.jsonObject(with: gen1) as! [String: Any]
var payload = try! JSONSerialization.jsonObject(with: Data(base64Encoded: json["payload"] as! String)!) as! [String: Any]
var list = payload["entries"] as! [[String: Any]]
var evil = list[0]; evil["id"] = "2"; evil["path"] = "/tmp/Evil.app"; list.append(evil)
payload["entries"] = list
json["payload"] = try! JSONSerialization.data(withJSONObject: payload).base64EncodedString()
try! JSONSerialization.data(withJSONObject: json).write(to: listURL)
check(isRejected(store.load()), "edited list file (entry added without the key) is rejected")
// A plain dropped-in list with no MAC at all.
try! Data(#"{"format":1,"payload":"e30=","mac":""}"#.utf8).write(to: listURL)
check(isRejected(store.load()), "dropped-in list without a valid MAC is rejected")

// Rollback: restore gen1 after saving gen2.
try! gen1.write(to: listURL)
check(entries(store.load()) == [e1], "original file verifies again")
try! store.save([])
try! gen1.write(to: listURL)
check(isRejected(store.load()), "replaying an older signed list is rejected (generation check)")

// Key removed while helper runs.
try! store.save([e1])
let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
SecItemDelete(q as CFDictionary)
check(isRejected(store.load()), "keychain key removed while running -> rejected")
let fresh = ApprovedListStore(fileURL: listURL, service: service)
check(isRejected(fresh.load()), "list file present but key missing -> rejected")
fresh.reset()
check(entries(fresh.load())?.isEmpty == true, "reset gives an empty trusted list")
fresh.deleteKey()

// --- Code signing
func rejects(_ path: String, _ name: String) {
    do { _ = try CodeSigning.inspectApp(at: path); check(false, name) }
    catch { check(true, "\(name) (\(error))") }
}
if args.count > 1 {
    // args: <dev-id-signed.app> <adhoc.app> <unsigned.app>
    let signed = args[1], adhoc = args[2], unsigned = args[3]
    let d = try? CodeSigning.inspectApp(at: signed)
    check(d != nil && d!.teamID.count == 10, "Team-signed app is accepted (team \(d?.teamID ?? "-"))")
    rejects(adhoc, "ad-hoc signed app is rejected")
    rejects(unsigned, "unsigned app is rejected")
    if let d {
        let entry = ApprovedEntry(id: "x", name: d.name, path: d.path, bundleID: d.bundleID, teamID: d.teamID,
                                  designatedRequirement: d.designatedRequirement, addedAt: Date())
        check((try? CodeSigning.verifyForLaunch(entry)) != nil, "approved app verifies before launch")
        var other = entry; other.path = adhoc
        check((try? CodeSigning.verifyForLaunch(other)) == nil, "re-signed copy fails the stored requirement")
        // Modify a sealed file inside a copy of the signed app.
        let mod = tmp.appendingPathComponent("Modified.app")
        try! FileManager.default.copyItem(atPath: signed, toPath: mod.path)
        try! Data("tampered".utf8).write(to: mod.appendingPathComponent("Contents/Info.plist"), options: .atomic)
        var m = entry; m.path = CodeSigning.canonicalPath(mod.path)!
        check((try? CodeSigning.verifyForLaunch(m)) == nil, "modified app bundle fails validation")
        let link = tmp.appendingPathComponent("Link.app")
        try! FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: signed)
        var l = entry; l.path = link.path
        check((try? CodeSigning.verifyForLaunch(l)) == nil, "symlinked app path is refused")
    }
}
if FileManager.default.fileExists(atPath: QDL.displayLinkAppPath) {
    check((try? CodeSigning.verifyDisplayLink()) != nil, "installed DisplayLink Manager passes its pinned requirement")
}
print(failures == 0 ? "ALL PASS" : "\(failures) FAILURE(S)")
exit(failures == 0 ? 0 : 1)
