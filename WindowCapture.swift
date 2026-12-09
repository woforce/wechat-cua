import AppKit
import CoreGraphics
import CryptoKit
import ImageIO
import os
import ScreenCaptureKit
import UniformTypeIdentifiers
import VideoToolbox

struct WindowCaptureError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private let captureBundleID = "com.tencent.xinWeChat"

private func captureApplication(_ pid: pid_t) throws -> NSRunningApplication {
    guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
          app.bundleIdentifier == captureBundleID,
          app.bundleURL?.standardizedFileURL.path == "/Applications/WeChat.app" else {
        throw WindowCaptureError("The PID does not identify the running /Applications/WeChat.app.")
    }
    return app
}

private func captureInventory(_ pid: pid_t) async throws -> [SCWindow] {
    guard CGPreflightScreenCaptureAccess() else {
        throw WindowCaptureError("Screen recording permission is missing for the capture host.")
    }
    let inventory = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
    return inventory.windows.filter {
        $0.owningApplication?.processID == pid && $0.owningApplication?.bundleIdentifier == captureBundleID
    }
}

private func windowRows(_ pid: pid_t, id: CGWindowID? = nil) -> [[String: Any]] {
    let option: CGWindowListOption = id == nil ? .optionAll : .optionIncludingWindow
    let all = CGWindowListCopyWindowInfo(option, id ?? kCGNullWindowID) as? [[String: Any]] ?? []
    return all.filter { $0[kCGWindowOwnerPID as String] as? pid_t == pid }
}

private func captureMetadata(_ row: [String: Any], listed: Bool) -> [String: Any]? {
    guard let id = row[kCGWindowNumber as String] as? CGWindowID,
          let pid = row[kCGWindowOwnerPID as String] as? pid_t,
          let bounds = row[kCGWindowBounds as String] as? NSDictionary,
          let rect = CGRect(dictionaryRepresentation: bounds) else { return nil }
    return [
        "id": id, "pid": pid, "title": row[kCGWindowName as String] as? String ?? "",
        "layer": row[kCGWindowLayer as String] ?? NSNull(),
        "onScreen": row[kCGWindowIsOnscreen as String] as? Bool ?? false,
        "sharingState": row[kCGWindowSharingState as String] ?? NSNull(),
        "x": rect.minX, "y": rect.minY, "width": rect.width, "height": rect.height,
        "listedByScreenCaptureKit": listed
    ]
}

func listWindows(pid: pid_t) async throws -> [[String: Any]] {
    let app = try captureApplication(pid)
    let shareable = Set(try await captureInventory(pid).map(\.windowID))
    guard !app.isTerminated else { throw WindowCaptureError("WeChat exited during window discovery.") }
    return windowRows(pid).compactMap { row in
        guard let id = row[kCGWindowNumber as String] as? CGWindowID else { return nil }
        return captureMetadata(row, listed: shareable.contains(id))
    }
}

// Sample the window interior, away from title-bar buttons and rounded corners. This is a
// content heuristic for input callers, not a statement about the window's sharing policy.
private func captureStatistics(_ image: CGImage, sharingState: Int?) throws -> (white: Bool, blank: Bool, status: String, details: [String: Any]) {
    let border = min(8, image.width / 10)
    let header = min(36, image.height / 6)
    let crop = CGRect(x: border, y: header, width: image.width - 2 * border, height: image.height - 2 * header)
    guard let interior = image.cropping(to: crop) else { throw WindowCaptureError("Cannot sample the captured image.") }
    let w = min(interior.width, 192), h = min(interior.height, 192)
    var rgba = [UInt8](repeating: 0, count: w * h * 4)
    try rgba.withUnsafeMutableBytes { buffer in
        guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw WindowCaptureError("Cannot create a pixel sampling context.") }
        ctx.interpolationQuality = .medium
        ctx.draw(interior, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    var whiteCount = 0, clearCount = 0
    var bins: [UInt32: Int] = [:]
    for i in stride(from: 0, to: rgba.count, by: 4) {
        let r = rgba[i], g = rgba[i + 1], b = rgba[i + 2], a = rgba[i + 3]
        if a >= 250 && min(r, min(g, b)) >= 248 { whiteCount += 1 }
        if a <= 4 { clearCount += 1 }
        let key = UInt32(r >> 2) << 18 | UInt32(g >> 2) << 12 | UInt32(b >> 2) << 6 | UInt32(a >> 2)
        bins[key, default: 0] += 1
    }
    let count = Double(w * h)
    let white = Double(whiteCount) / count, clear = Double(clearCount) / count
    let dominant = Double(bins.values.max() ?? 0) / count
    let blank = white >= 0.998 || clear >= 0.998 || dominant >= 0.999
    let status: String
    if sharingState == 0 && clear >= 0.998 {
        status = "windowNotShared"
    } else {
        status = blank ? "blank" : "image"
    }
    return (white >= 0.998, blank, status, [
        "nearWhiteFraction": white, "transparentFraction": clear, "dominantColorFraction": dominant,
        "sampledInteriorPixels": w * h
    ])
}

private func awaitWindowImage(
    timeoutMessage: String = "ScreenCaptureKit did not return a screenshot within four seconds.",
    _ start: (@escaping @Sendable (CGImage?, Error?) -> Void) -> Void
) async throws -> CGImage {
    try await withCheckedThrowingContinuation { continuation in
        let pending = OSAllocatedUnfairLock(initialState: Optional(continuation))
        let finish: @Sendable (Result<CGImage, Error>) -> Void = { result in
            let winner = pending.withLock { slot in
                let first = slot
                slot = nil
                return first
            }
            winner?.resume(with: result)
        }
        // Independent ownership also covers OS releases that drop the callback altogether.
        DispatchQueue.global().asyncAfter(deadline: .now() + 4) {
            finish(.failure(WindowCaptureError(timeoutMessage)))
        }
        start { image, error in
            if let image { finish(.success(image)) }
            else { finish(.failure(error ?? WindowCaptureError("ScreenCaptureKit returned no image."))) }
        }
    }
}

func captureWindowImage(pid: pid_t, id: CGWindowID) async throws -> (CGImage, CGRect, [String: Any]) {
    let app = try captureApplication(pid)
    guard let window = try await captureInventory(pid).first(where: { $0.windowID == id }) else {
        throw WindowCaptureError("ScreenCaptureKit did not list this window for the requested WeChat process.")
    }
    let rect = window.frame
    guard rect.width > 0, rect.height > 0, !rect.isInfinite else { throw WindowCaptureError("Empty window bounds.") }
    let filter = SCContentFilter(desktopIndependentWindow: window)
    let config = SCStreamConfiguration()
    config.width = max(1, Int(rect.width.rounded()))
    config.height = max(1, Int(rect.height.rounded()))
    config.ignoreShadowsSingleWindow = true
    if #available(macOS 14.2, *) { config.includeChildWindows = false }
    config.showsCursor = false
    // Keep the native request objects alive until the callback wins or its deadline expires.
    defer { withExtendedLifetime((window, filter, config)) {} }
    let image = try await awaitWindowImage { callback in
        SCScreenshotManager.captureImage(contentFilter: filter, configuration: config, completionHandler: callback)
    }
    guard !app.isTerminated, let row = windowRows(pid, id: id).first,
          let bounds = row[kCGWindowBounds as String] as? NSDictionary,
          CGRect(dictionaryRepresentation: bounds) == rect,
          let metadata = captureMetadata(row, listed: true) else {
        throw WindowCaptureError("The WeChat window disappeared or changed geometry during capture.")
    }
    return (image, rect, metadata)
}

private func pngData(_ image: CGImage) throws -> Data {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
    else { throw WindowCaptureError("Cannot create a PNG encoder.") }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw WindowCaptureError("PNG encoding failed.") }
    return data as Data
}

func captureWindow(pid: pid_t, id: CGWindowID) async throws -> [String: Any] {
    let (image, rect, metadata) = try await captureWindowImage(pid: pid, id: id)
    let stats = try captureStatistics(image, sharingState: metadata["sharingState"] as? Int)
    let png = try pngData(image)
    return [
        "png": png.base64EncodedString(), "width": image.width, "height": image.height, "window": metadata,
        "windowPointsPerPixelX": rect.width / CGFloat(image.width),
        "windowPointsPerPixelY": rect.height / CGFloat(image.height),
        "whiteFrame": stats.white, "blankFrame": stats.blank, "captureStatus": stats.status, "diagnostics": stats.details,
        "sha256": SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
    ]
}

private final class DisplayVideoOutput: NSObject, SCStreamOutput {
    let finish: @Sendable (CGImage?, Error?) -> Void
    private var received = false

    init(_ finish: @escaping @Sendable (CGImage?, Error?) -> Void) { self.finish = finish }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !received, type == .screen, sample.isValid, let buffer = sample.imageBuffer,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              attachments.first?[.status] as? Int == SCFrameStatus.complete.rawValue else { return }
        received = true
        var image: CGImage?
        let result = VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
        if result == noErr, let image { finish(image, nil) }
        else { finish(nil, WindowCaptureError("Cannot convert the display video sample (\(result)).")) }
    }
}

private func firstDisplayFrame(_ display: SCDisplay) async throws -> CGImage {
    // This filter selects the complete dedicated output, including its desktop and menus.
    let filter = SCContentFilter(display: display, excludingWindows: [])
    let config = SCStreamConfiguration()
    // One video pixel per desktop point, including on HiDPI virtual displays.
    config.width = Int(display.frame.width.rounded())
    config.height = Int(display.frame.height.rounded())
    config.showsCursor = false
    let stream = SCStream(filter: filter, configuration: config, delegate: nil)
    var output: DisplayVideoOutput?
    defer { withExtendedLifetime(output) {} }
    let image: CGImage
    do {
        image = try await awaitWindowImage(timeoutMessage: "No complete virtual display video frame arrived within four seconds.") { finish in
            let receiver = DisplayVideoOutput(finish)
            output = receiver
            do {
                try stream.addStreamOutput(receiver, type: .screen, sampleHandlerQueue: DispatchQueue(label: "wechat-cua.display-frame"))
                stream.startCapture { error in
                    if let error { finish(nil, error) }
                }
            } catch { finish(nil, error) }
        }
    } catch {
        try? await stream.stopCapture()
        throw error
    }
    try await stream.stopCapture()
    return image
}

func validateDisplaySession(_ displayID: CGDirectDisplayID, pid: pid_t, id: CGWindowID, name: String? = nil) throws -> CGRect {
    _ = try captureApplication(pid)
    let journal = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/wechat-cua/display-session.json")
    guard let data = try? Data(contentsOf: journal),
          let session = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          name == nil || session["name"] as? String == name,
          session["phase"] as? String == "on", session["displayID"] as? String == String(displayID),
          let owner = session["window"] as? [String: Any],
          owner["pid"] as? pid_t == pid, owner["id"] as? CGWindowID == id else {
        throw WindowCaptureError("The requested display and window do not match the active WeChat display session.")
    }
    guard CGDisplayIsActive(displayID) != 0, CGDisplayIsOnline(displayID) != 0,
          CGDisplayIsBuiltin(displayID) == 0, CGDisplayIsInMirrorSet(displayID) == 0,
          displayID != CGMainDisplayID(),
          let row = windowRows(pid, id: id).first, row[kCGWindowIsOnscreen as String] as? Bool == true,
          row[kCGWindowLayer as String] as? Int == 0, row[kCGWindowName as String] as? String == "微信",
          let bounds = row[kCGWindowBounds as String] as? NSDictionary,
          let rect = CGRect(dictionaryRepresentation: bounds), rect.width > 400, rect.height > 0,
          CGDisplayBounds(displayID).contains(rect) else {
        throw WindowCaptureError("The WeChat main window must be on the dedicated extended display to capture it.")
    }
    return rect
}

func captureDisplayFrame(displayID: CGDirectDisplayID, pid: pid_t, id: CGWindowID) async throws -> [String: Any] {
    let app = try captureApplication(pid)
    let window = try validateDisplaySession(displayID, pid: pid, id: id)
    guard CGPreflightScreenCaptureAccess() else { throw WindowCaptureError("Screen recording permission is missing for the capture host.") }
    let inventory = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    guard let display = inventory.displays.first(where: { $0.displayID == displayID }),
          display.frame.contains(window) else {
        throw WindowCaptureError("ScreenCaptureKit did not list the dedicated display.")
    }
    let image = try await firstDisplayFrame(display)
    // A successful desktop frame can contain only wallpaper underneath an unshared window.
    // Probe the main window in isolation so an overlapping menu cannot pass as chat content.
    var mainStatus = "unavailable"
    if let (probe, frame, metadata) = try? await captureWindowImage(pid: pid, id: id), frame == window {
        mainStatus = try captureStatistics(probe, sharingState: metadata["sharingState"] as? Int).status
    }
    guard !app.isTerminated, try validateDisplaySession(displayID, pid: pid, id: id) == window,
          CGDisplayBounds(displayID) == display.frame else {
        throw WindowCaptureError("The display or WeChat window changed during the capture.")
    }
    let sx = CGFloat(image.width) / display.frame.width, sy = CGFloat(image.height) / display.frame.height
    let bounds: [String: CGFloat] = ["x": (window.minX - display.frame.minX) * sx,
                                     "y": (window.minY - display.frame.minY) * sy,
                                     "width": window.width * sx, "height": window.height * sy]
    return [
        "backend": "ScreenCaptureKit.SCStream", "displayID": displayID, "windowID": id,
        "width": image.width, "height": image.height, "mainWindowBounds": bounds,
        "mainWindowCaptureStatus": mainStatus, "captureStatus": "complete",
        "png": try pngData(image).base64EncodedString()
    ]
}

func ocrWindow(pid: pid_t, id: CGWindowID) async throws -> [[String: Any]] {
    let (image, _, _) = try await captureWindowImage(pid: pid, id: id)
    return try recognizeTextLines(image)
}

func watchWindow(pid: pid_t, id: CGWindowID, seconds: Int) async throws -> [String: Any] {
    guard (1...15).contains(seconds) else { throw WindowCaptureError("Watch duration must be 1–15 seconds.") }
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(seconds))
    var frame = try await captureWindow(pid: pid, id: id)
    let baseline = frame["sha256"] as? String
    var samples = 1
    // Leave time for the last capture rather than scheduling an extra request at the deadline.
    while clock.now.advanced(by: .milliseconds(400)) < deadline {
        try await Task.sleep(for: .milliseconds(350))
        frame = try await captureWindow(pid: pid, id: id)
        samples += 1
        if frame["sha256"] as? String != baseline {
            frame["changed"] = true
            frame["samples"] = samples
            return frame
        }
    }
    guard samples >= 2 else { throw WindowCaptureError("The baseline capture used the watch interval.") }
    try await clock.sleep(until: deadline, tolerance: .zero)
    frame.removeValue(forKey: "png")
    frame["changed"] = false
    frame["samples"] = samples
    return frame
}
