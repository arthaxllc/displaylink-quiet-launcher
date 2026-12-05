// QDL Capture Probe: a tiny test app that captures the main display with ScreenCaptureKit for a
// few seconds and writes the frame count to ~/Library/Logs/QDLCaptureProbe.log. Used to check
// which captures show the purple Screen Sharing indicator. Not shipped in the release.
import AppKit
import ScreenCaptureKit

final class Probe: NSObject, SCStreamOutput {
    var frames = 0
    var stream: SCStream?
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .screen { frames += 1 }
    }
}

let seconds = Double(ProcessInfo.processInfo.environment["QDL_PROBE_SECONDS"] ?? "") ?? 20
let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/QDLCaptureProbe.log")
func note(_ s: String) {
    let line = "\(Date()) pid \(getpid()) ppid \(getppid()): \(s)\n"
    if let h = try? FileHandle(forWritingTo: logURL) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
    else { try? line.write(to: logURL, atomically: true, encoding: .utf8) }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let probe = Probe()
Task {
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { note("no display"); exit(3) }
        let cfg = SCStreamConfiguration()
        cfg.width = 320; cfg.height = 200
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 10)
        let s = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: cfg, delegate: nil)
        try s.addStreamOutput(probe, type: .screen, sampleHandlerQueue: .main)
        try await s.startCapture()
        probe.stream = s
        note("capturing for \(seconds)s")
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        try await s.stopCapture()
        note("CAPTURED_FRAMES=\(probe.frames)")
        exit(0)
    } catch {
        note("capture failed: \(error)")
        exit(2)
    }
}
app.run()
