import AppKit
import ApplicationServices
import AVFoundation
import VideoToolbox

// AVFoundation has no per-window exclusion filter. Only start this input when
// WindowServer positively identifies every visible layer as shared.
// Mutable capture state is confined to the serial session queue.
final class DisplayUIInput: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private struct Layer: Equatable {
        let id: CGWindowID
        let pid: pid_t
        let frame: CGRect
        let sharing: Int
    }

    private struct Layout: Equatable {
        let display: CGRect
        let layers: [Layer]
    }

    private let displayID: CGDirectDisplayID
    private let pid: pid_t
    private let mainID: CGWindowID
    private let queue = DispatchQueue(label: "wechat-cua.ui.av-input")
    private let delivery = DispatchQueue(label: "wechat-cua.ui.av-samples")
    private let pendingSample = DispatchSemaphore(value: 1)
    private var session: AVCaptureSession?
    private var videoOutput: AVCaptureVideoDataOutput?
    private var sessionLayout: Layout?
    private var lastLayout: Layout?
    private var waiter: CheckedContinuation<CGImage?, Never>?
    private var requestNumber: UInt64 = 0
    private var earliestHostTime = CMTime.invalid

    init(displayID: CGDirectDisplayID, pid: pid_t, mainID: CGWindowID) {
        self.displayID = displayID
        self.pid = pid
        self.mainID = mainID
    }

    private func layout() -> Layout? {
        guard CGPreflightScreenCaptureAccess(),
              let main = try? validateDisplaySession(displayID, pid: pid, id: mainID),
              let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        let display = CGDisplayBounds(displayID)
        var layers = [Layer]()
        for row in rows {
            guard let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            guard frame.intersects(display), !frame.intersection(display).isEmpty else { continue }
            guard let id = row[kCGWindowNumber as String] as? CGWindowID,
                  let owner = row[kCGWindowOwnerPID as String] as? pid_t,
                  let sharing = row[kCGWindowSharingState as String] as? Int,
                  sharing == 1 || sharing == 2 else { return nil }
            layers.append(Layer(id: id, pid: owner, frame: frame, sharing: sharing))
        }
        guard layers.contains(where: { $0.id == mainID && $0.pid == pid && $0.frame == main }) else { return nil }
        return Layout(display: display, layers: layers)
    }

    func isCaptureAllowed() -> Bool { layout() != nil }

    // Revalidate after OCR as well: its result belongs to this exact ordered set of layers.
    func lastFrameIsValid() -> Bool {
        queue.sync { lastLayout.map { layout() == $0 } ?? false }
    }

    private func closeSession() {
        let pending = waiter
        waiter = nil
        lastLayout = nil
        sessionLayout = nil
        videoOutput?.setSampleBufferDelegate(nil, queue: nil)
        videoOutput = nil
        session?.stopRunning()
        session = nil
        pending?.resume(returning: nil)
    }

    func stop() { queue.sync { closeSession() } }

    private func openSession(_ expected: Layout) -> Bool {
        guard let input = AVCaptureScreenInput(displayID: displayID) else { return false }
        input.capturesCursor = false
        input.capturesMouseClicks = false
        input.minFrameDuration = CMTime(value: 1, timescale: 4)
        let capture = AVCaptureSession()
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        guard capture.canAddInput(input) else { return false }
        capture.addInput(input)
        guard capture.canAddOutput(output), layout() == expected else { return false }
        capture.addOutput(output)
        output.setSampleBufferDelegate(self, queue: delivery)
        sessionLayout = expected
        session = capture
        videoOutput = output
        capture.startRunning()
        return capture.isRunning
    }

    func nextFrame() async throws -> CGImage? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard waiter == nil, let expected = layout() else {
                    closeSession()
                    continuation.resume(returning: nil)
                    return
                }
                // A callback already in flight can carry a sample older than this request.
                let acceptedFrom = CMClockGetTime(CMClockGetHostTimeClock())
                if sessionLayout != expected || session?.isRunning != true {
                    closeSession()
                    guard openSession(expected) else {
                        closeSession()
                        continuation.resume(returning: nil)
                        return
                    }
                }
                requestNumber &+= 1
                let request = requestNumber
                earliestHostTime = acceptedFrom
                waiter = continuation
                queue.asyncAfter(deadline: .now() + 2) { [self] in
                    if requestNumber == request && waiter != nil { closeSession() }
                }
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        // stopRunning() may wait for delegate callbacks. They never wait on the
        // session queue, and at most one sample awaits inspection there.
        guard pendingSample.wait(timeout: .now()) == .success else { return }
        queue.async { [self] in
            defer { pendingSample.signal() }
            consume(output, sample: sample)
        }
    }

    private func consume(_ output: AVCaptureOutput, sample: CMSampleBuffer) {
        guard output === videoOutput else { return }
        guard let expected = layout() else { closeSession(); return }
        if sessionLayout != expected {
            // macOS may add shared recording indicators when capture starts. Drop
            // the transitional sample and require one produced under the new layout.
            sessionLayout = expected
            lastLayout = nil
            earliestHostTime = CMClockGetTime(CMClockGetHostTimeClock())
            return
        }
        guard let pending = waiter, sample.isValid, let buffer = sample.imageBuffer,
              let clock = session?.synchronizationClock else { return }
        let sampledAt = CMSyncConvertTime(sample.presentationTimeStamp, from: clock, to: CMClockGetHostTimeClock())
        guard sampledAt.isNumeric, sampledAt >= earliestHostTime else { return }
        guard CVPixelBufferGetWidth(buffer) == Int(expected.display.width),
              CVPixelBufferGetHeight(buffer) == Int(expected.display.height) else { closeSession(); return }
        var image: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr,
              let image, layout() == expected else { closeSession(); return }
        lastLayout = expected
        waiter = nil
        pending.resume(returning: image)
    }
}
