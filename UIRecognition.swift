import ApplicationServices
import Vision

private func boxFields(_ rect: CGRect) -> [String: CGFloat] {
    ["x": rect.minX, "y": rect.minY, "width": rect.width, "height": rect.height]
}

private func topLeft(_ visionBox: CGRect) -> CGRect {
    CGRect(x: visionBox.minX, y: 1 - visionBox.maxY, width: visionBox.width, height: visionBox.height)
}

func recognizeTextLines(_ image: CGImage) throws -> [[String: Any]] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
    try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
    return (request.results ?? []).compactMap { observation in
        guard let text = observation.topCandidates(1).first else { return nil }
        return ["text": text.string, "confidence": text.confidence, "box": boxFields(topLeft(observation.boundingBox))]
    }
}

private func rectField(_ dictionary: [String: Any]) -> CGRect? {
    guard let box = dictionary["box"] as? [String: CGFloat],
          let x = box["x"], let y = box["y"], let w = box["width"], let h = box["height"] else { return nil }
    return CGRect(x: x, y: y, width: w, height: h)
}

private func buttonCandidates(_ image: CGImage, texts: [[String: Any]], controls: [[String: Any]]) -> [[String: Any]] {
    guard !texts.isEmpty else { return [] }
    let request = VNDetectRectanglesRequest()
    request.maximumObservations = 48
    request.minimumAspectRatio = 0.08
    request.minimumSize = 0.012
    request.quadratureTolerance = 8
    guard (try? VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])) != nil else { return [] }
    let boxes = (request.results ?? []).map { topLeft($0.boundingBox) }.filter {
        let aspect = $0.width * CGFloat(image.width) / ($0.height * CGFloat(image.height))
        return (1.1...12).contains(aspect)
    }.sorted { $0.width * $0.height < $1.width * $1.height }
    let labels = texts.compactMap { line -> (String, CGRect)? in
        guard let text = line["text"] as? String, let box = rectField(line) else { return nil }
        return (text, box)
    }
    return labels.compactMap { text, label in
        guard text.count <= 24, !controls.contains(where: { rectField($0)?.contains(CGPoint(x: label.midX, y: label.midY)) == true }) else { return nil }
        guard let button = boxes.first(where: { rect in
            rect.contains(label) && rect.height >= 1.25 * label.height && rect.height <= 4.2 * label.height
                && rect.width >= 1.08 * label.width
                && abs(rect.midX - label.midX) < rect.width * 0.2 && abs(rect.midY - label.midY) < rect.height * 0.22
                && labels.filter { rect.contains(CGPoint(x: $0.1.midX, y: $0.1.midY)) }.count == 1
        }) else { return nil }
        return ["role": "buttonCandidate", "label": text, "source": "visionRectangleAndText", "box": boxFields(button)]
    }
}

private func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
}

private func axFrame(_ p: Any?, _ s: Any?) -> CGRect? {
    guard let p, let s, CFGetTypeID(p as CFTypeRef) == AXValueGetTypeID(), CFGetTypeID(s as CFTypeRef) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero, size = CGSize.zero
    guard AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
    return CGRect(origin: point, size: size)
}

private func approximatelyEqual(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1 && abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
}

private let controlRoles: Set<String> = [
    "AXButton", "AXCheckBox", "AXRadioButton", "AXMenuButton", "AXMenuItem", "AXPopUpButton",
    "AXTextField", "AXTextArea", "AXComboBox", "AXLink", "AXSlider", "AXDisclosureTriangle",
    "AXSwitch", "AXIncrementor", "AXTab"
]

private let textRoles: Set<String> = ["AXStaticText", "AXHeading", "AXRow", "AXCell", "AXLink", "AXTextField", "AXTextArea"]

private func isProtectedAXRole(_ role: String, _ subrole: String?) -> Bool {
    role == "AXSecureTextField" || subrole == "AXSecureTextField"
}

private func pageRegion(_ area: String, source: String, box: CGRect, frame: CGRect, windowID: CGWindowID) -> [String: Any]? {
    let viewportHeight = box.height * frame.height
    guard viewportHeight >= 64 else { return nil }
    // Leave visible content from the previous page so the agent can check for gaps.
    let distance = min(1200, Int((viewportHeight - max(48, viewportHeight * 0.15)).rounded(.down)))
    func arguments(_ delta: Int) -> [String: Any] {
        ["window_id": windowID, "x": box.midX, "y": box.midY, "delta": delta]
    }
    return ["area": area, "source": source, "box": boxFields(box),
            "pageUp": arguments(-distance), "pageDown": arguments(distance)]
}

func chatPageRegions(_ texts: [[String: Any]], frame: CGRect, windowID: CGWindowID) -> [[String: Any]] {
    let labels = texts.compactMap { line -> (text: String, box: CGRect)? in
        guard let text = line["text"] as? String, let box = rectField(line) else { return nil }
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), box)
    }
    let searchVisible = labels.contains {
        $0.box.minX < 0.2 && $0.box.minY < 0.075 &&
            ["搜索", "搜尋", "Search"].contains(where: $0.text.hasSuffix)
    }
    guard searchVisible else { return [] }
    let hasComposer = labels.contains {
        $0.box.minX > 0.75 && $0.box.minY > 0.85 && ["发送", "發送", "Send"].contains($0.text)
    }
    let timestamps = labels.filter {
        (0.15...0.4).contains($0.box.minX) && $0.box.minY >= 0.07 &&
            $0.text.range(of: #"[0-9]{1,2}:[0-9]{2}"#, options: .regularExpression) != nil
    }
    guard hasComposer || timestamps.count >= 2 else { return [] }
    let divider = min(0.42, max(0.27, (timestamps.map { $0.box.maxX }.max() ?? 0.26) + 0.014))
    // This is the visible chat layout. The bottom of the right pane contains the composer.
    var boxes = [("chatList", CGRect(x: 0.06, y: 0.075, width: divider - 0.06, height: 0.85))]
    if hasComposer {
        boxes.append(("chatHistory", CGRect(x: divider + 0.015, y: 0.08, width: 0.96 - divider, height: 0.66)))
    }
    return boxes.compactMap { area, box in
        pageRegion(area, source: "chatLayoutEstimate", box: box, frame: frame, windowID: windowID)
    }
}

// This query reads only what the application publishes to accessibility. It needs no image.
func readWindowAccessibility(pid: pid_t, windowID: CGWindowID, frame: CGRect, includeText: Bool) -> [String: Any] {
    var texts = [[String: Any]](), controls = [[String: Any]](), scrollRegions = [[String: Any]]()
    func result(_ status: String) -> [String: Any] {
        ["texts": texts, "controls": controls, "scrollRegions": scrollRegions, "accessibilityStatus": status]
    }
    guard AXIsProcessTrusted() else { return result("permissionUnavailable") }
    let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, 0) as? [[String: Any]] ?? []
    let aligned = rows.filter { row in
        guard row[kCGWindowOwnerPID as String] as? pid_t == pid, let bounds = row[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds) else { return false }
        return approximatelyEqual(rect, frame)
    }
    guard let target = aligned.first(where: { $0[kCGWindowNumber as String] as? CGWindowID == windowID }) else {
        return result("windowUnavailable")
    }
    let title = target[kCGWindowName as String] as? String ?? ""
    guard aligned.filter({ ($0[kCGWindowName as String] as? String ?? "") == title }).count == 1 else { return result("ambiguousWindow") }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.2)
    let windows = attribute(app, "AXWindows") as? [AXUIElement] ?? []
    let matches = windows.filter { window in
        guard (attribute(window, "AXTitle") as? String ?? "") == title,
              let rect = axFrame(attribute(window, "AXPosition"), attribute(window, "AXSize")) else { return false }
        return approximatelyEqual(rect, frame)
    }
    guard matches.count == 1, let window = matches.first else { return result("windowUnavailable") }
    let fields = ["AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXPlaceholderValue",
                  "AXPosition", "AXSize", "AXEnabled", "AXVisibleChildren", "AXChildren",
                  "AXVisibleRows", "AXHidden", "AXProtectedContent"] as CFArray
    var stack = [(window, frame)], seen = Set<AXUIElement>()
    let deadline = ProcessInfo.processInfo.systemUptime + 0.6
    while let (element, viewport) = stack.popLast() {
        guard seen.count < 800, ProcessInfo.processInfo.systemUptime < deadline else { return result("partial") }
        guard seen.insert(element).inserted else { continue }
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, fields, [], &values) == .success,
              let values = values as? [Any], values.count == 13, let role = values[0] as? String else { continue }
        let subrole = values[1] as? String
        guard values[11] as? Bool != true, values[12] as? Bool != true, !isProtectedAXRole(role, subrole) else { continue }
        if element != window && (role == "AXWindow" || role == "AXSheet") { continue }
        let rect = axFrame(values[5], values[6])
        let visible = rect.map { viewport.intersection($0) }
        let childViewport = role == "AXScrollArea" ? visible ?? viewport : viewport
        if !childViewport.isEmpty {
            let children = (values[8] as? [AXUIElement]) ?? (values[9] as? [AXUIElement]) ?? []
            let visibleRows = values[10] as? [AXUIElement] ?? []
            stack.append(contentsOf: (children + visibleRows).reversed().map { ($0, childViewport) })
        }
        guard element != window, let visible, !visible.isEmpty else { continue }
        let normalized = CGRect(x: (visible.minX - frame.minX) / frame.width, y: (visible.minY - frame.minY) / frame.height,
                                width: visible.width / frame.width, height: visible.height / frame.height)
        let box = boxFields(normalized)
        let name = values[2] as? String
        let detail = values[3] as? String
        if role == "AXScrollArea",
           var region = pageRegion("scrollArea", source: "accessibility", box: normalized, frame: frame, windowID: windowID) {
            if let label = name ?? detail, !label.isEmpty { region["label"] = label }
            scrollRegions.append(region)
        }
        if controlRoles.contains(role) {
            let label = [name, detail, values[4] as? String, subrole].compactMap { $0 }.first { !$0.isEmpty } ?? ""
            var entry: [String: Any] = ["role": role, "label": label, "source": "accessibility", "box": box]
            if let enabled = values[7] as? Bool { entry["enabled"] = enabled }
            if let subrole, !subrole.isEmpty { entry["subrole"] = subrole }
            controls.append(entry)
        }
        guard includeText else { continue }
        var candidates: [(String, String?)] = []
        if textRoles.contains(role) {
            // Read AXValue only after checking the element and its ancestors for secure roles.
            candidates = [("AXValue", attribute(element, "AXValue") as? String), ("AXTitle", name), ("AXDescription", detail)]
        } else if role == "AXGroup" {
            candidates = [("AXTitle", name)]
        }
        if let (key, text) = candidates.first(where: { $0.1?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }),
           let text {
            texts.append(["text": text, "role": role, "attribute": key, "source": "accessibility", "box": box])
        }
    }
    return result("available")
}

// Boxes are relative to the supplied window image, with the origin at its top-left.
func recognizeWindowUI(_ image: CGImage, pid: pid_t, windowID: CGWindowID, frame: CGRect) throws -> [String: Any] {
    let texts = try recognizeTextLines(image).map { $0.merging(["source": "visionOCR"]) { old, _ in old } }
    var result = readWindowAccessibility(pid: pid, windowID: windowID, frame: frame, includeText: false)
    result["texts"] = texts
    result["buttonCandidates"] = buttonCandidates(image, texts: texts, controls: result["controls"] as? [[String: Any]] ?? [])
    return result
}
