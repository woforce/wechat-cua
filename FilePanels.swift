import AppKit
import ApplicationServices

enum FilePanelKind: String {
    case open = "open-panel"
    case save = "save-panel"

    var serviceID: String { self == .open ? "OpenPanel" : "SavePanel" }

    func matches(_ title: String) -> Bool {
        let name = title.trimmingCharacters(in: CharacterSet(charactersIn: ".… ")).lowercased()
        switch self {
        case .open:
            return ["选择文件", "选择图片", "选择照片", "打开", "选取", "open", "choose", "choose file", "select file"].contains(name)
        case .save:
            return ["另存为", "存储为", "存储", "保存", "导出", "save", "save as", "export"].contains(name)
        }
    }

    func file(_ path: String) throws -> URL {
        guard path.hasPrefix("/"), !path.hasSuffix("/"), !path.hasSuffix("/."), !path.hasSuffix("/..") else {
            throw DriverError("Use the absolute path of a file.")
        }
        let url = URL(fileURLWithPath: path)
        if self == .open {
            let file = url.resolvingSymlinksInPath()
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isReadableKey])
            guard values.isRegularFile == true, values.isReadable == true else { throw DriverError("Select a readable regular file.") }
            return file
        }
        let dir = url.deletingLastPathComponent().resolvingSymlinksInPath()
        let dest = dir.appendingPathComponent(url.lastPathComponent)
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue, fm.isWritableFile(atPath: dir.path) else {
            throw DriverError("The destination directory must already exist and be writable.")
        }
        guard !fm.fileExists(atPath: dest.path), (try? fm.destinationOfSymbolicLink(atPath: dest.path)) == nil else {
            throw DriverError("The destination file already exists. Choose a new filename.")
        }
        return dest
    }
}

func waitForPanel<T>(_ check: () -> T?) async throws -> T? {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(3))
    repeat {
        if let result = check() { return result }
        try await Task.sleep(for: .milliseconds(90))
    } while clock.now < deadline
    return nil
}

private func frameOf(_ e: AXUIElement) -> CGRect? {
    axFrame(attr(e, "AXPosition"), attr(e, "AXSize"))
}

private func childrenOf(_ e: AXUIElement) -> [AXUIElement] {
    attr(e, "AXChildren") as? [AXUIElement] ?? []
}

// A sheet has its own WindowServer number and bounds, even when it has no AXTitle.
func filePanelElement(_ app: AXUIElement, frame: CGRect, kind: FilePanelKind) -> AXUIElement? {
    let windows = attr(app, "AXWindows") as? [AXUIElement] ?? []
    var candidates = Set(windows)
    for w in windows {
        let sheets = attr(w, "AXSheets") as? [AXUIElement] ?? []
        candidates.formUnion(sheets + childrenOf(w).filter { attr($0, "AXRole") as? String == "AXSheet" })
    }
    let matches = candidates.filter {
        guard let rect = frameOf($0), closeEnough(rect, frame) else { return false }
        let id = attr($0, "AXIdentifier") as? String ?? ""
        return id == kind.rawValue || id == kind.serviceID ||
            (id.isEmpty && attr($0, "AXRole") as? String == "AXSheet")
    }
    return matches.count == 1 ? matches.first : nil
}

func filePanelRows(_ pid: pid_t, kind: FilePanelKind) -> [[String: Any]] {
    let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
    return rows.filter {
        $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0 &&
            kind.matches($0[kCGWindowName as String] as? String ?? "")
    }
}

// Stay in the verified panel. File lists can contain thousands of unrelated AX cells.
private func panelControl(_ root: AXUIElement, matching: (AXUIElement) -> Bool) -> AXUIElement? {
    var stack = [root], seen = Set<AXUIElement>()
    while let e = stack.popLast(), seen.count < 300 {
        guard seen.insert(e).inserted else { continue }
        let role = attr(e, "AXRole") as? String ?? ""
        if e != root && ["AXSheet", "AXWindow", "AXTable", "AXList", "AXOutline", "AXBrowser"].contains(role) { continue }
        if matching(e) { return e }
        stack += childrenOf(e)
    }
    return nil
}

private func panelControl(_ root: AXUIElement, id: String) -> AXUIElement? {
    panelControl(root) { attr($0, "AXIdentifier") as? String == id }
}

private func panelKey(_ code: CGKeyCode, _ pid: pid_t, flags: CGEventFlags = []) throws {
    for down in [true, false] {
        guard let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .privateState), virtualKey: code, keyDown: down) else {
            throw DriverError("Could not create a file panel key event.")
        }
        event.flags = flags
        event.postToPid(pid)
    }
}

func completeFilePanel(_ kind: FilePanelKind, app: NSRunningApplication, windowID: CGWindowID,
                       file: URL, display: CGRect, validate: () throws -> Void) async throws -> [String: Any] {
    let pid = app.processIdentifier
    let host = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(host, 0.65)
    func visibleFrame() -> CGRect? {
        let rows = filePanelRows(pid, kind: kind)
        guard let row = rows.first(where: { $0[kCGWindowNumber as String] as? CGWindowID == windowID }),
              let rect = cgRect(row), display.contains(rect),
              rows.filter({ closeEnough(cgRect($0) ?? .zero, rect) }).count == 1 else { return nil }
        return rect
    }
    try validate()
    // Sheet animation can move the panel between the WindowServer and AX queries.
    var lastFrame: CGRect?
    guard let (frame, panel) = try await waitForPanel({ () -> (CGRect, AXUIElement)? in
        guard let rect = visibleFrame() else { lastFrame = nil; return nil }
        defer { lastFrame = rect }
        guard rect == lastFrame, let panel = filePanelElement(host, frame: rect, kind: kind) else { return nil }
        return (rect, panel)
    }) else {
        throw DriverError("Cannot uniquely match this WeChat \(kind.rawValue) window or sheet on the dedicated display.")
    }
    func samePanel() -> Bool {
        guard let rect = visibleFrame(), let bounds = frameOf(panel) else { return false }
        return closeEnough(rect, bounds) && closeEnough(rect, frame)
    }
    let previous = NSWorkspace.shared.frontmostApplication
    defer {
        if let previous, previous.processIdentifier != pid, app.isActive { _ = previous.activate() }
    }

    // The host exposes the sheet, while AppKit's panel service owns Go to Folder.
    let helperID = "com.apple.appkit.xpc.openAndSavePanelService"
    func servicePanel(_ root: AXUIElement) -> AXUIElement? {
        guard let w = element(root, "AXFocusedWindow"), attr(w, "AXIdentifier") as? String == kind.serviceID,
              let bounds = frameOf(w), closeEnough(bounds, frame) else { return nil }
        return w
    }
    // Bind to the helper reached through this host panel, even if another app has an
    // identically positioned chooser. The panel wrapper itself may belong to WeChat.
    func service() -> pid_t? {
        var owners = Set<pid_t>()
        _ = panelControl(panel) { node in
            var owner: pid_t = 0
            if AXUIElementGetPid(node, &owner) == .success, owner != pid { owners.insert(owner) }
            return owners.count > 1
        }
        guard owners.count == 1, let helper = owners.first, let service = NSRunningApplication(processIdentifier: helper),
              service.bundleIdentifier == helperID, let url = service.executableURL, url.lastPathComponent == helperID,
              url.path.hasPrefix("/System/Library/Frameworks/AppKit.framework/") else { return nil }
        return helper
    }
    guard let helper = try await waitForPanel(service) else {
        throw DriverError("Could not identify this panel's macOS file chooser service.")
    }
    let root = AXUIElementCreateApplication(helper)
    AXUIElementSetMessagingTimeout(root, 0.65)
    if servicePanel(root) == nil && !app.isActive {
        guard samePanel(), app.activate() else { throw DriverError("Could not activate the WeChat file panel.") }
    }
    guard try await waitForPanel({ servicePanel(root) }) != nil, samePanel() else {
        throw DriverError("Could not match the panel to a focused macOS file chooser.")
    }
    func goToField() -> AXUIElement? {
        guard let dialog = element(root, "AXFocusedWindow"), attr(dialog, "AXIdentifier") as? String == "GoToWindow",
              let rect = frameOf(dialog), display.contains(rect), rect.intersects(frame),
              let field = element(root, "AXFocusedUIElement"), attr(field, "AXIdentifier") as? String == "PathTextField" else { return nil }
        return field
    }
    let directory = file.deletingLastPathComponent()
    let path = kind == .open ? file.path : directory.path
    try validate()
    guard samePanel(), servicePanel(root) != nil else { throw DriverError("The file panel lost focus.") }
    try panelKey(5, helper, flags: [.maskCommand, .maskShift])
    guard let field = try await waitForPanel(goToField), samePanel(),
          AXUIElementSetAttributeValue(field, "AXValue" as CFString, path as CFString) == .success else {
        throw DriverError("Could not enter the path in this panel's Go to Folder field.")
    }
    try validate()
    guard samePanel(), goToField() == field, attr(field, "AXValue") as? String == path else {
        throw DriverError("Go to Folder lost focus or the path changed.")
    }
    try panelKey(36, helper)
    guard try await waitForPanel({ servicePanel(root) }) != nil, samePanel() else {
        throw DriverError("Go to Folder did not return to the requested file panel.")
    }

    let name = file.lastPathComponent
    let nameField: AXUIElement?
    if kind == .save {
        nameField = try await waitForPanel({ panelControl(panel, id: "saveAsNameTextField") })
        guard let nameField,
              AXUIElementSetAttributeValue(nameField, "AXValue" as CFString, name as CFString) == .success,
              attr(nameField, "AXValue") as? String == name else {
            throw DriverError("Could not verify the destination filename in the Save panel.")
        }
    } else {
        nameField = nil
    }
    func verifiedButton() -> AXUIElement? {
        guard let w = servicePanel(root) else { return nil }
        if kind == .open {
            guard let list = element(root, "AXFocusedUIElement"),
                  let selected = attr(list, "AXSelectedChildren") as? [AXUIElement], selected.count == 1 else { return nil }
            let cells = selected + childrenOf(selected[0])
            let urls = cells.compactMap { (attr($0, "AXURL") as? NSURL)?.filePathURL?.resolvingSymlinksInPath() }
            guard Set(urls) == [file] else { return nil }
        } else {
            guard let nameField, attr(nameField, "AXValue") as? String == name else { return nil }
            if let location = panelControl(panel, id: "where popup") {
                if let url = attr(location, "AXURL") as? URL {
                    guard url.resolvingSymlinksInPath().path == directory.path else { return nil }
                } else {
                    guard let folder = attr(location, "AXValue") as? String,
                          folder == directory.lastPathComponent || folder == FileManager.default.displayName(atPath: directory.path)
                    else { return nil }
                }
            }
        }
        guard let button = element(w, "AXDefaultButton") ?? panelControl(panel, id: "OKButton"),
              attr(button, "AXIdentifier") as? String == "OKButton", attr(button, "AXEnabled") as? Bool == true else { return nil }
        return button
    }
    guard try await waitForPanel(verifiedButton) != nil else {
        throw DriverError("The file panel did not confirm the requested file. Nothing was submitted.")
    }
    try validate()
    guard try kind.file(file.path) == file, samePanel(), let button = verifiedButton() else {
        throw DriverError("The file or panel changed before confirmation.")
    }
    // A disappearing sheet can end the AX call before its reply. Never press twice.
    let pressed = AXUIElementPerformAction(button, "AXPress" as CFString)
    let closed = try await waitForPanel { () -> Bool? in
        guard let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, 0) as? [[String: Any]] else { return nil }
        return rows.contains { $0[kCGWindowNumber as String] as? CGWindowID == windowID } ? nil : true
    } ?? false
    var result: [String: Any] = ["submitted": pressed == .success, "fileName": name]
    if kind == .open {
        result["pickerClosed"] = closed
    } else {
        let created = try await waitForPanel {
            (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true ? true : nil
        } ?? false
        result["fileCreated"] = created
        result["effectVerified"] = closed && created
        result["path"] = file.path
        if closed && created { result["submitted"] = true }
    }
    result["sizeBytes"] = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) as Any? ?? NSNull()
    if pressed != .success { result["axError"] = pressed.rawValue }
    return result
}
