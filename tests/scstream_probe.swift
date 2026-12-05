import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

final class FrameCounter: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var frameCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .screen else { return }
        guard CMSampleBufferIsValid(sampleBuffer) else { return }
        if CMSampleBufferGetImageBuffer(sampleBuffer) != nil {
            lock.lock()
            count += 1
            lock.unlock()
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        fputs("SCStream stopped with error: \(error)\n", stderr)
    }
}

@main
struct SCStreamProbe {
    static func main() async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: false
            )
            guard let display = content.displays.first else {
                fputs("No shareable display found\n", stderr)
                exit(1)
            }

            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            config.width = 320
            config.height = 180
            config.minimumFrameInterval = CMTime(value: 1, timescale: 15)
            config.queueDepth = 3
            config.showsCursor = false

            let counter = FrameCounter()
            let queue = DispatchQueue(label: "com.arthaxllc.dlql.probe")
            let stream = SCStream(filter: filter, configuration: config, delegate: counter)
            try stream.addStreamOutput(counter, type: .screen, sampleHandlerQueue: queue)

            try await stream.startCapture()
            // Hold capture open long enough for replayd -> ControlCenter attribution lookup
            try await Task.sleep(nanoseconds: 4_000_000_000)
            try await stream.stopCapture()

            let frames = counter.frameCount
            let resultLine = "CAPTURED_FRAMES=\(frames)\n"
            if CommandLine.arguments.count > 1 {
                let outPath = CommandLine.arguments[1]
                try resultLine.write(toFile: outPath, atomically: true, encoding: .utf8)
            } else {
                print("CAPTURED_FRAMES=\(frames)")
            }
            exit(frames > 0 ? 0 : 1)
        } catch {
            fputs("SCStreamProbe error: \(error)\n", stderr)
            exit(1)
        }
    }
}
