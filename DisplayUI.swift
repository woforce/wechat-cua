import AppKit
import CryptoKit

private struct WindowLayer: Equatable {
    let id: CGWindowID
    let pid: pid_t
    let frame: CGRect
    let sharing: Int
    let layer: Int
}

private func displayLayers(_ display: CGRect) throws -> [WindowLayer] {
    guard let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else {
        throw WindowCaptureError("Could not enumerate windows on the dedicated display.")
    }
    return try rows.compactMap { row in
        guard let bounds = row[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds) else { throw WindowCaptureError("Missing window geometry.") }
        guard frame.intersects(display), !frame.intersection(display).isEmpty else { return nil }
        guard let id = row[kCGWindowNumber as String] as? CGWindowID, let pid = row[kCGWindowOwnerPID as String] as? pid_t,
              let layer = row[kCGWindowLayer as String] as? Int else { throw WindowCaptureError("Missing window identity.") }
        return WindowLayer(id: id, pid: pid, frame: frame, sharing: row[kCGWindowSharingState as String] as? Int ?? -1, layer: layer)
    }
}

// Include roles, labels, and coordinates in the revision. Small OCR confidence and box
// variations across adjacent frames should not wake a client that is waiting for UI changes.
private func revision(_ windows: [[String: Any]], sessionName: String) throws -> String {
    var normalized = windows
    for i in normalized.indices {
        normalized[i].removeValue(forKey: "backend")
        normalized[i].removeValue(forKey: "scrollRegions")
        for key in ["texts", "controls", "buttonCandidates"] {
            guard let items = normalized[i][key] as? [[String: Any]] else { continue }
            normalized[i][key] = try items.map { entry -> String in
                var item = entry
                item.removeValue(forKey: "confidence")
                if let box = item["box"] as? [String: CGFloat] {
                    item["box"] = box.mapValues { Int(($0 * 500).rounded()) }
                }
                return String(decoding: try JSONSerialization.data(withJSONObject: item, options: .sortedKeys), as: UTF8.self)
            }.sorted()
        }
    }
    let data = try JSONSerialization.data(withJSONObject: [sessionName, normalized] as [Any], options: .sortedKeys)
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private func uiSnapshot(display: CGRect, pid: pid_t, mainID: CGWindowID, input: DisplayUIInput) async throws -> [[String: Any]]? {
    let layers = try displayLayers(display)
    var video: CGImage?
    var triedVideo = false, usedVideo = false
    var results: [[String: Any]] = []
    for (index, window) in layers.enumerated() where window.pid == pid {
        let local = window.frame.offsetBy(dx: -display.minX, dy: -display.minY)
        var entry: [String: Any] = ["windowID": window.id, "bounds": [
            "x": local.minX, "y": local.minY, "width": local.width, "height": local.height]]
        defer { results.append(entry) }
        guard window.sharing == 1 || window.sharing == 2 else {
            let status = window.sharing == 0 ? "windowNotShared" : "sharingUnknown"
            entry["status"] = status
            entry["pixelStatus"] = status
            if window.id == mainID && display.contains(window.frame) {
                entry.merge(readWindowAccessibility(pid: pid, windowID: window.id, frame: window.frame, includeText: true)) { _, new in new }
                entry["backend"] = "accessibility"
                entry["buttonCandidates"] = []
                entry["scrollRegions"] = []
            }
            continue
        }
        guard display.contains(window.frame) else { entry["status"] = "partiallyOnDisplay"; continue }
        let above = layers.prefix(index).filter { $0.frame.intersects(window.frame) }
        if above.contains(where: { $0.pid == pid && $0.frame.contains(window.frame) }) {
            entry["status"] = "covered"; continue
        }
        var image: CGImage?
        // A display crop must belong to this window. Use an isolated OS-filtered image
        // for overlaps (including menus) or when display capture is unavailable.
        if above.isEmpty && !layers.contains(where: { $0.pid != pid && $0.layer >= 0 && $0.frame.intersects(window.frame) }) {
            if !triedVideo {
                triedVideo = true
                video = try await input.nextFrame()
            }
            if let video, input.lastFrameIsValid() {
                image = video.cropping(to: local)
                if image != nil { entry["backend"] = "AVFoundation"; usedVideo = true }
            }
        }
        if image == nil,
           let (filtered, frame, metadata) = try? await captureWindowImage(pid: pid, id: window.id),
           frame == window.frame, let sharing = metadata["sharingState"] as? Int, sharing == 1 || sharing == 2 {
            image = filtered
            entry["backend"] = "ScreenCaptureKit.window"
        }
        guard let image else { entry["status"] = "captureUnavailable"; continue }
        var recognized = try recognizeWindowUI(image, pid: pid, windowID: window.id, frame: window.frame)
        if above.contains(where: { $0.pid == pid }) {
            recognized["scrollRegions"] = []
        } else if window.id == mainID, (recognized["scrollRegions"] as? [[String: Any]])?.isEmpty == true,
                  let texts = recognized["texts"] as? [[String: Any]] {
            recognized["scrollRegions"] = chatPageRegions(texts, frame: window.frame, windowID: window.id)
        }
        entry.merge(recognized) { _, new in new }
        entry["status"] = "analyzed"
    }
    guard try displayLayers(display) == layers, !usedVideo || input.lastFrameIsValid() else { return nil }
    return results
}

func observeDisplayUI(_ displayID: CGDirectDisplayID, pid: pid_t, mainID: CGWindowID,
                      sessionName: String, after: String?) async throws -> [String: Any] {
    let input = DisplayUIInput(displayID: displayID, pid: pid, mainID: mainID)
    defer { input.stop() }
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(5))
    repeat {
        _ = try validateDisplaySession(displayID, pid: pid, id: mainID, name: sessionName)
        let display = CGDisplayBounds(displayID)
        if let windows = try await uiSnapshot(display: display, pid: pid, mainID: mainID, input: input) {
            _ = try validateDisplaySession(displayID, pid: pid, id: mainID, name: sessionName)
            let current = try revision(windows, sessionName: sessionName)
            var result: [String: Any] = ["revision": current, "displayID": displayID, "mainWindowID": mainID,
                                         "width": display.width, "height": display.height]
            if current != after {
                result["changed"] = true; result["windows"] = windows
                return result
            }
            if clock.now.advanced(by: .milliseconds(300)) >= deadline {
                result["changed"] = false
                return result
            }
        } else if clock.now >= deadline {
            throw WindowCaptureError("Window layout changed during analysis; request a fresh snapshot.")
        }
        try await Task.sleep(for: .milliseconds(300))
    } while true
}
