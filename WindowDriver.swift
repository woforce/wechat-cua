import AppKit
import ApplicationServices

private struct DriverError: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
}

private let keyCodes: [String: CGKeyCode] = [
    "return": 36, "enter": 36, "escape": 53, "esc": 53, "tab": 48, "backspace": 51, "delete": 117,
    "up": 126, "down": 125, "left": 123, "right": 124, "home": 115, "end": 119,
    "pageup": 116, "pagedown": 121, "cmd+a": 0, "cmd+f": 3, "cmd+w": 13
]
private let usage = "windows | observe ID | display-frame DISPLAY_ID PID WINDOW_ID | display-ui DISPLAY_ID PID WINDOW_ID SESSION_NAME [REVISION] | ocr ID | watch ID SECONDS | read-message CHAT_ID MENU_ID | click ID X Y | context-menu ID X Y | focus-composer ID TITLE X Y | scroll ID X Y DELTA | text ID TEXT | key ID KEY | open-contacts | attach-file ID TITLE PATH X Y DISPLAY_ID MAIN_ID SESSION_NAME | save-panel ID PATH"
private func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
}
private func element(_ e: AXUIElement, _ name: String) -> AXUIElement? {
    guard let v = attr(e, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    return (v as! AXUIElement)
}
private func cgRect(_ row: [String: Any]) -> CGRect? {
    guard let bounds = row[kCGWindowBounds as String] as? NSDictionary else { return nil }
    return CGRect(dictionaryRepresentation: bounds)
}
private func closeEnough(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.minX-b.minX) <= 1 && abs(a.minY-b.minY) <= 1 && abs(a.width-b.width) <= 1 && abs(a.height-b.height) <= 1
}
private struct Target {
    let pid: pid_t
    let id: CGWindowID
    let title: String
    let frame: CGRect

    init(pid: pid_t, id: CGWindowID, contextMenu: Bool = false) async throws {
        let observation = try await captureWindow(pid: pid, id: id)
        guard let w = observation["window"] as? [String: Any], w["id"] as? CGWindowID == id,
              w["pid"] as? pid_t == pid, let t = w["title"] as? String,
              let x = w["x"] as? CGFloat, let y = w["y"] as? CGFloat,
              let width = w["width"] as? CGFloat, let height = w["height"] as? CGFloat,
              width >= 1, height >= 1 else { throw DriverError("Missing window identity or geometry.") }
        if observation["blankFrame"] as? Bool != false {
            guard contextMenu, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw DriverError("Window capture was blank; no input submitted.")
            }
        }
        self.pid = pid; self.id = id; title = t
        frame = CGRect(x: x,y: y,width: width,height: height)
    }

    func validate(keyboard: Bool) throws {
        let rows = (CGWindowListCopyWindowInfo(.optionAll, 0) as? [[String: Any]] ?? [])
            .filter { $0[kCGWindowOwnerPID as String] as? pid_t == pid }
        let matching = rows.filter { row in
            guard let r = cgRect(row) else { return false }
            return (row[kCGWindowName as String] as? String ?? "") == title && closeEnough(r,frame)
        }
        guard matching.contains(where: { $0[kCGWindowNumber as String] as? CGWindowID == id }) else {
            throw DriverError("WeChat window disappeared or changed since capture.")
        }
        guard keyboard else { return }
        let app = AXUIElementCreateApplication(pid)
        guard matching.count == 1, let w = element(app,"AXFocusedWindow"), attr(w,"AXTitle") as? String == title,
              let p = attr(w,"AXPosition"), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = attr(w,"AXSize"), CFGetTypeID(s) == AXValueGetTypeID() else {
            throw DriverError("Cannot uniquely match the requested window to WeChat’s AXFocusedWindow.")
        }
        var pos = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue,.cgPoint,&pos), AXValueGetValue(s as! AXValue,.cgSize,&size),
              closeEnough(CGRect(origin:pos,size:size),frame) else { throw DriverError("Window does not match WeChat’s internal keyboard focus.") }
    }
}

private func pointerInput(_ target: Target, x: Double, y: Double, scroll: Int32? = nil, button: CGMouseButton = .left) throws {
    let frame = target.frame
    let dx = min(frame.width - 0.5, max(0.5, frame.width*x))
    let dy = min(frame.height - 0.5, max(0.5, frame.height*y))
    // Tested on macOS 27. Qt needs the window-relative position as well as the global one.
    typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void
    guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27,
          let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation"),
          let windowField = CGEventField(rawValue: 51) else {
        throw DriverError("Window-local pointer delivery is unavailable on this macOS release.")
    }
    let setWindowLocation = unsafeBitCast(symbol, to: SetWindowLocation.self)
    let local = CGPoint(x: dx, y: dy)
    let global = CGPoint(x: frame.minX + dx, y: frame.minY + dy)
    let source = CGEventSource(stateID: .privateState)
    func route(_ event: CGEvent) {
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(target.id))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(target.id))
        event.setIntegerValueField(windowField, value: Int64(target.id))
        setWindowLocation(event, local)
        event.flags = []
    }
    if let scroll {
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1,
                                  wheel1: -scroll, wheel2: 0, wheel3: 0) else { throw DriverError("Could not construct scroll event.") }
        event.location = global
        route(event)
        try target.validate(keyboard: false)
        event.postToPid(target.pid)
        return
    }
    let number = Int64.random(in: 1000...65000)
    let down: CGEventType = button == .right ? .rightMouseDown : .leftMouseDown
    let up: CGEventType = button == .right ? .rightMouseUp : .leftMouseUp
    let events = try [down, up].map { type -> CGEvent in
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: global,
                                  mouseButton: button) else { throw DriverError("Could not construct window mouse event.") }
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.setIntegerValueField(.mouseEventNumber, value: number)
        event.setDoubleValueField(.mouseEventPressure, value: type == down ? 1 : 0)
        route(event)
        return event
    }
    try target.validate(keyboard: false)
    events[0].postToPid(target.pid)
    Thread.sleep(forTimeInterval: 0.045)
    events[1].postToPid(target.pid)
}

private struct Popup {
    let id: CGWindowID
    let frame: CGRect
    let visible: Bool
    let readable: Bool

    static func list(_ pid: pid_t) -> [Popup] {
        let rows = CGWindowListCopyWindowInfo(.optionAll, 0) as? [[String: Any]] ?? []
        return rows.compactMap { row in
            guard row[kCGWindowOwnerPID as String] as? pid_t == pid,
                  row[kCGWindowLayer as String] as? Int == 21,
                  let id = row[kCGWindowNumber as String] as? CGWindowID, let frame = cgRect(row) else { return nil }
            return Popup(id:id, frame:frame, visible:row[kCGWindowIsOnscreen as String] as? Bool == true,
                         readable:(row[kCGWindowSharingState as String] as? Int ?? 0) > 0)
        }
    }
}

private func contextMenu(_ target: Target, x: Double, y: Double) async throws -> [String: Any] {
    let point = CGPoint(x:target.frame.minX + target.frame.width*x, y:target.frame.minY + target.frame.height*y)
    var anchor = point
    // At a screen edge macOS clamps menus to the work area above the Dock and below the menu bar.
    for screen in NSScreen.screens {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
        let display = CGDisplayBounds(number.uint32Value)
        guard display.contains(point) else { continue }
        let usable = screen.visibleFrame
        let left = display.minX + usable.minX - screen.frame.minX
        let top = display.minY + screen.frame.maxY - usable.maxY
        anchor = CGPoint(x:min(max(point.x,left), left + usable.width), y:min(max(point.y,top), top + usable.height))
        break
    }
    func near(_ p: Popup) -> Bool {
        let hit = p.frame.insetBy(dx:-12,dy:-12)
        return hit.contains(point) || hit.contains(anchor)
    }
    let before = Popup.list(target.pid)
    guard !before.contains(where: { $0.visible }) else { throw DriverError("A WeChat popup is already visible. Close it before requesting another.") }
    var hashes: [CGWindowID:String] = [:]
    for old in before where old.readable && near(old) {
        if let capture = try? await captureWindow(pid:target.pid,id:old.id) { hashes[old.id] = capture["sha256"] as? String }
    }
    guard !Popup.list(target.pid).contains(where: { $0.visible }) else { throw DriverError("A WeChat popup appeared before the request.") }
    try pointerInput(target,x:x,y:y,button:.right)
    let deadline = ProcessInfo.processInfo.systemUptime + 1.6
    repeat {
        let candidates = Popup.list(target.pid).filter { $0.readable && near($0) }
        var changed: [Popup] = []
        for pop in candidates {
            let old = before.first { $0.id == pop.id }
            let changedWindow = old == nil || pop.visible || old?.frame != pop.frame || old?.readable == false
            guard changedWindow || hashes[pop.id] != nil else { continue }
            guard let snapshot = try? await captureWindow(pid:target.pid,id:pop.id),
                  snapshot["blankFrame"] as? Bool == false, let hash = snapshot["sha256"] as? String else { continue }
            if changedWindow || hash != hashes[pop.id] { changed.append(pop) }
        }
        if changed.count > 1 { throw DriverError("Several new menus match the requested point.") }
        if let popup = changed.first, let lines = try? await ocrWindow(pid:target.pid,id:popup.id) {
            let items = lines.compactMap { line -> [String:Any]? in
                guard let label = line["text"] as? String, !label.isEmpty, let b = line["box"] as? [String:CGFloat],
                      let x = b["x"], let y = b["y"], let w = b["width"], let h = b["height"] else { return nil }
                return ["text":label,"x":x+w/2,"y":y+h/2,"box":b]
            }
            if !items.isEmpty && Popup.list(target.pid).contains(where:{ $0.id == popup.id && $0.frame == popup.frame && $0.visible == popup.visible && $0.readable }) {
                return ["submitted":true,"effectVerified":true,"window_id":popup.id,"items":items]
            }
        }
        try await Task.sleep(nanoseconds:100_000_000)
    } while ProcessInfo.processInfo.systemUptime < deadline
    throw DriverError("Right-click submitted, but no new readable menu at that point was verified.")
}

private func detachChat(pid: pid_t, mainID: CGWindowID, menuID: CGWindowID,
                        displayID: CGDirectDisplayID, sessionName: String) async throws -> [String: Any] {
    let mainFrame = try validateDisplaySession(displayID, pid: pid, id: mainID, name: sessionName)
    let menu = try await Target(pid: pid, id: menuID)
    let ax = AXUIElementCreateApplication(pid)
    func visibleWindows() -> [[String: Any]] {
        let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return rows.filter { $0[kCGWindowOwnerPID as String] as? pid_t == pid &&
            $0[kCGWindowLayer as String] as? Int == 0 }
    }
    func focusedWindow(in rows: [[String: Any]]) -> [String: Any]? {
        guard let window = element(ax, "AXFocusedWindow"), attr(window, "AXSubrole") as? String == "AXStandardWindow",
              let title = attr(window, "AXTitle") as? String, !title.isEmpty,
              let position = attr(window, "AXPosition"), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = attr(window, "AXSize"), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { return nil }
        let frame = CGRect(origin: origin, size: dimensions)
        let matches = rows.filter { row in
            guard row[kCGWindowName as String] as? String == title, let bounds = cgRect(row) else { return false }
            return closeEnough(frame, bounds)
        }
        return matches.count == 1 ? matches[0] : nil
    }
    let rows = try await ocrWindow(pid: pid, id: menuID).filter { $0["text"] as? String == "独立窗口显示" }
    let before = visibleWindows()
    guard rows.count == 1, let box = rows[0]["box"] as? [String: CGFloat],
          let x = box["x"], let y = box["y"], let width = box["width"], let height = box["height"],
          mainFrame.intersects(menu.frame),
          Popup.list(pid).contains(where: { $0.id == menu.id && $0.frame == menu.frame && $0.readable }) else {
        throw DriverError("The main window's menu did not contain a unique 独立窗口显示 action.")
    }
    let previousFocus = focusedWindow(in: before)?[kCGWindowNumber as String] as? CGWindowID
    _ = try validateDisplaySession(displayID, pid: pid, id: mainID, name: sessionName)
    try pointerInput(menu, x: x + width / 2, y: y + height / 2)
    for _ in 0..<25 {
        try await Task.sleep(for: .milliseconds(100))
        guard !Popup.list(pid).contains(where: { $0.id == menuID && $0.visible }),
              let row = focusedWindow(in: visibleWindows()),
              let id = row[kCGWindowNumber as String] as? CGWindowID, id != mainID, id != previousFocus,
              let title = row[kCGWindowName as String] as? String, let frame = cgRect(row) else { continue }
        return ["id": id, "pid": pid, "title": title, "x": frame.minX, "y": frame.minY,
                "w": frame.width, "h": frame.height]
    }
    throw DriverError("The menu action was submitted, but no separate chat window was verified. Check the open windows before retrying.")
}

private func focusComposer(_ target: Target, title: String, x: Double, y: Double) async throws {
    guard !title.isEmpty, target.title == title, !["微信", "设置", "微信发起群聊"].contains(title) else {
        throw DriverError("Select the independently titled chat window for the expected recipient.")
    }
    let popup = try await contextMenu(target, x:x, y:y)
    guard let id = popup["window_id"] as? CGWindowID, let items = popup["items"] as? [[String:Any]],
          items.contains(where: { $0["text"] as? String == "边写边译" }),
          Popup.list(target.pid).filter({ $0.visible }).map(\.id) == [id] else {
        throw DriverError("The menu did not identify this point as the chat editor. No left click submitted.")
    }
    // Qt's editor menu identifies the control at the point even when the window's pixels are blank.
    for down in [true, false] {
        guard let event = CGEvent(keyboardEventSource:nil, virtualKey:53, keyDown:down) else {
            throw DriverError("Could not dismiss the editor menu.")
        }
        event.flags = []
        event.postToPid(target.pid)
    }
    let deadline = ProcessInfo.processInfo.systemUptime + 0.8
    while Popup.list(target.pid).contains(where: { $0.visible }), ProcessInfo.processInfo.systemUptime < deadline {
        try await Task.sleep(nanoseconds:50_000_000)
    }
    let remaining = Popup.list(target.pid).filter { $0.visible }
    if remaining.count == 1, let menu = remaining.first, menu.id == id, target.frame.height > 100 {
        // Some Qt menus ignore process-targeted Escape. A single click in the named
        // window's upper title bar dismisses them without choosing a menu command.
        let barPoint = CGPoint(x:target.frame.minX + 0.52*target.frame.width, y:target.frame.minY + 9)
        if !menu.frame.insetBy(dx:-12,dy:-12).contains(barPoint) {
            try pointerInput(target, x:0.52, y:9/target.frame.height)
            try await Task.sleep(nanoseconds:150_000_000)
        }
    }
    guard !Popup.list(target.pid).contains(where: { $0.visible }) else {
        throw DriverError("The menu stayed open. Dismiss it with WeChat-bound Escape before retrying.")
    }
    try pointerInput(target, x:x, y:y)
}

private func readMessage(pid: pid_t, chatID: CGWindowID, menuID: CGWindowID) async throws -> [String: Any] {
    let readerTitle = "消息阅读"
    func normalWindows() -> [[String: Any]] {
        let rows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
        return rows.filter { $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0 }
    }
    func readers() -> [CGWindowID: Bool] {
        var result: [CGWindowID: Bool] = [:]
        for row in normalWindows() where row[kCGWindowName as String] as? String == readerTitle {
            if let id = row[kCGWindowNumber as String] as? CGWindowID {
                result[id] = row[kCGWindowIsOnscreen as String] as? Bool ?? false
            }
        }
        return result
    }
    func chatRow() -> [String: Any]? { normalWindows().first { $0[kCGWindowNumber as String] as? CGWindowID == chatID } }
    guard let chat = chatRow(), let chatFrame = cgRect(chat), let chatTitle = chat[kCGWindowName as String] as? String,
          !chatTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          !["WeChat","Weixin","微信",readerTitle].contains(chatTitle) else {
        throw DriverError("Select a message in a separately titled WeChat chat window.")
    }
    let menu = try await Target(pid:pid, id:menuID)
    func sourceAndMenuMatch() -> Bool {
        let popups = Popup.list(pid).filter(\.visible)
        return popups.count == 1 && popups[0].id == menu.id && popups[0].frame == menu.frame &&
            !menu.frame.intersection(chatFrame).isEmpty &&
            chatRow().map { $0[kCGWindowName as String] as? String == chatTitle && cgRect($0) == chatFrame } == true
    }
    guard sourceAndMenuMatch() else { throw DriverError("The current WeChat popup does not match the supplied chat and menu.") }
    let before = readers()
    let ax = AXUIElementCreateApplication(pid)
    if before.values.contains(true) || element(ax,"AXFocusedWindow").flatMap({ attr($0,"AXTitle") as? String }) == readerTitle {
        throw DriverError("A message reader is already open. Close it before opening a different message.")
    }
    // A closed Qt reader may stay in WindowServer's off-screen inventory with its old pixels.
    var priorHashes: [CGWindowID:String] = [:]
    for id in before.keys {
        if let frame = try? await captureWindow(pid:pid, id:id) { priorHashes[id] = frame["sha256"] as? String }
    }
    let rows = try await ocrWindow(pid:pid, id:menuID).filter { $0["text"] as? String == "放大阅读" }
    guard rows.count == 1, let box = rows[0]["box"] as? [String:CGFloat], let x = box["x"], let y = box["y"],
          let width = box["width"], let height = box["height"], width > 0, height > 0,
          x >= 0, y >= 0, x + width <= 1, y + height <= 1, sourceAndMenuMatch(), readers() == before else {
        throw DriverError("The popup changed or did not contain a unique 放大阅读 action.")
    }
    try pointerInput(menu, x:x + width / 2, y:y + height / 2)
    let deadline = ProcessInfo.processInfo.systemUptime + 2
    repeat {
        try await Task.sleep(nanoseconds:100_000_000)
        guard !Popup.list(pid).contains(where: { $0.id == menuID && $0.visible }) else { continue }
        let current = readers()
        var candidates: [CGWindowID] = []
        for id in current.keys {
            if before[id] == nil { candidates.append(id); continue }
            if let previous = priorHashes[id], let frame = try? await captureWindow(pid:pid, id:id),
               frame["blankFrame"] as? Bool == false, let hash = frame["sha256"] as? String, hash != previous {
                candidates.append(id)
            }
        }
        guard candidates.count <= 1 else { throw DriverError("Several message readers changed. The selected message is ambiguous.") }
        // WindowServer may publish the new ID before the opening animation fixes its bounds.
        if let id = candidates.first, let lines = try? await ocrWindow(pid:pid, id:id),
           lines.contains(where: { ($0["text"] as? String)?.isEmpty == false && $0["text"] as? String != readerTitle }) {
            guard readers()[id] != nil else { throw DriverError("The message reader closed during text recognition.") }
            return ["submitted":true, "effectVerified":true, "reader_window_id":id, "lines":lines]
        }
    } while ProcessInfo.processInfo.systemUptime < deadline
    throw DriverError("The menu action was submitted, but a new or updated 消息阅读 window could not be verified.")
}

private func sendKey(_ target: Target, code: CGKeyCode, flags: CGEventFlags = [], units: [UInt16]? = nil) throws {
    let events = try [true,false].map { down -> CGEvent in
        guard let event = CGEvent(keyboardEventSource:nil, virtualKey:code, keyDown:down) else { throw DriverError("Could not construct keyboard event.") }
        event.flags = flags
        if let units { event.keyboardSetUnicodeString(stringLength:units.count, unicodeString:units) }
        return event
    }
    try target.validate(keyboard:true)
    for event in events { event.postToPid(target.pid) }
}

private func text(_ value: String, to target: Target) throws {
    guard !value.isEmpty, !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }) else {
        throw DriverError("text requires nonempty single-line text without control characters.")
    }
    // Bound each event's UTF-16 payload and keep surrogate pairs together.
    var chunk: [UInt16] = []
    for scalar in value.unicodeScalars {
        let units = String(scalar).utf16
        if chunk.count + units.count > 16 {
            try sendKey(target,code:0,units:chunk)
            chunk.removeAll(keepingCapacity:true)
        }
        chunk.append(contentsOf:units)
    }
    try sendKey(target,code:0,units:chunk)
}

private func attachFile(_ path: String, to target: Target, title: String, x: Double, y: Double,
                        app: NSRunningApplication, displayID: CGDirectDisplayID, mainID: CGWindowID,
                        sessionName: String) async throws -> [String: Any] {
    _ = try validateDisplaySession(displayID, pid: target.pid, id: mainID, name: sessionName)
    let display = CGDisplayBounds(displayID)
    guard target.title == title, !["微信", "设置", "微信发起群聊", "消息阅读", "选择文件"].contains(title),
          display.contains(target.frame) else {
        throw DriverError("Open the named separate chat on the dedicated display before attaching a file.")
    }
    guard path.hasPrefix("/") else { throw DriverError("Use the absolute path of one local file.") }
    let file = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
    let properties = try file.resourceValues(forKeys: [.isRegularFileKey, .isReadableKey, .fileSizeKey])
    guard properties.isRegularFile == true, properties.isReadable == true, let bytes = properties.fileSize else {
        throw DriverError("Select a readable regular file.")
    }
    func pickerRows() -> [[String: Any]] {
        let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return rows.filter {
            $0[kCGWindowOwnerPID as String] as? pid_t == target.pid && $0[kCGWindowLayer as String] as? Int == 0 &&
                $0[kCGWindowName as String] as? String == "选择文件"
        }
    }
    func waitFor<T>(_ check: () -> T?) async throws -> T? {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        repeat {
            if let result = check() { return result }
            try await Task.sleep(for: .milliseconds(90))
        } while clock.now < deadline
        return nil
    }
    guard pickerRows().isEmpty, !Popup.list(target.pid).contains(where: { $0.visible }) else {
        throw DriverError("Close the open WeChat picker or menu before attaching a file.")
    }
    let previousApp = NSWorkspace.shared.frontmostApplication
    defer {
        if let previousApp, previousApp.processIdentifier != target.pid, app.isActive {
            _ = previousApp.activate()
        }
    }
    try pointerInput(target, x: x, y: y)
    guard let pickerID = try await waitFor({
        let rows = pickerRows()
        guard rows.count == 1, let pickerFrame = cgRect(rows[0]), display.contains(pickerFrame) else { return nil as CGWindowID? }
        return rows[0][kCGWindowNumber as String] as? CGWindowID
    }) else { throw DriverError("Could not find one file picker on the dedicated display.") }

    // A background Open Panel can lack a focused AX window. Activate only after the picker opens.
    if previousApp?.processIdentifier != target.pid {
        guard app.activate() else { throw DriverError("Could not activate the WeChat file picker.") }
    }
    let helperID = "com.apple.appkit.xpc.openAndSavePanelService"
    let helperPrefix = "/System/Library/Frameworks/AppKit.framework/"
    func focused(_ root: AXUIElement, id: String) -> AXUIElement? {
        guard let window = element(root, "AXFocusedWindow"), attr(window, "AXIdentifier") as? String == id else { return nil }
        return window
    }
    func accessibilityFrame(_ w: AXUIElement) -> CGRect? {
        guard let p = attr(w, "AXPosition"), let s = attr(w, "AXSize"),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &origin),
              AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }
    func panel(_ root: AXUIElement) -> AXUIElement? {
        guard let row = pickerRows().first(where: { $0[kCGWindowNumber as String] as? CGWindowID == pickerID }),
              let bounds = cgRect(row), display.contains(bounds), let w = focused(root, id: "OpenPanel"),
              let frame = accessibilityFrame(w), closeEnough(bounds, frame) else { return nil }
        return w
    }
    guard let (helper, root) = try await waitFor({
        let matches = NSRunningApplication.runningApplications(withBundleIdentifier: helperID).compactMap { service -> (pid_t, AXUIElement)? in
            guard let executable = service.executableURL?.path, executable.hasPrefix(helperPrefix),
                  service.executableURL?.lastPathComponent == helperID else { return nil }
            let ax = AXUIElementCreateApplication(service.processIdentifier)
            AXUIElementSetMessagingTimeout(ax, 0.65)
            return panel(ax) == nil ? nil : (service.processIdentifier, ax)
        }
        return matches.count == 1 ? matches[0] : nil
    }) else { throw DriverError("Could not match the WeChat picker to its macOS file chooser.") }

    func pickerKey(_ key: CGKeyCode, flags: CGEventFlags = []) throws {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .privateState), virtualKey: key,
                                      keyDown: down) else { throw DriverError("Could not create a file chooser key event.") }
            event.flags = flags
            event.postToPid(helper)
        }
    }
    try pickerKey(5, flags: [.maskCommand, .maskShift])
    guard let field = try await waitFor({
        guard let dialog = focused(root, id: "GoToWindow"), let frame = accessibilityFrame(dialog),
              display.contains(frame), let field = element(root, "AXFocusedUIElement"),
              attr(field, "AXIdentifier") as? String == "PathTextField" else { return nil as AXUIElement? }
        return field
    }), AXUIElementSetAttributeValue(field, "AXValue" as CFString, file.path as CFString) == .success,
       attr(field, "AXValue") as? String == file.path, focused(root, id: "GoToWindow") != nil else {
        throw DriverError("Could not enter the path in the verified Go to Folder field.")
    }
    try pickerKey(36)
    func selectedOpenButton() -> AXUIElement? {
        guard let w = panel(root), let list = element(root, "AXFocusedUIElement"),
              let selected = attr(list, "AXSelectedChildren") as? [AXUIElement],
              let button = element(w, "AXDefaultButton"), attr(button, "AXIdentifier") as? String == "OKButton",
              attr(button, "AXEnabled") as? Bool == true else { return nil }
        let cells = selected.flatMap { [$0] + (attr($0, "AXChildren") as? [AXUIElement] ?? []) }
        let urls = cells.compactMap { (attr($0, "AXURL") as? NSURL)?.filePathURL?.resolvingSymlinksInPath() }
        return Set(urls) == [file] ? button : nil
    }
    guard try await waitFor(selectedOpenButton) != nil else {
        throw DriverError("The picker did not select the exact requested file.")
    }
    _ = try validateDisplaySession(displayID, pid: target.pid, id: mainID, name: sessionName)
    try target.validate(keyboard: false)
    guard CGDisplayBounds(displayID) == display, let open = selectedOpenButton(),
          AXUIElementPerformAction(open, "AXPress" as CFString) == .success else {
        throw DriverError("Could not submit the selected file. Check the chat and picker before retrying.")
    }
    let closed: Bool? = try await waitFor {
        pickerRows().contains { $0[kCGWindowNumber as String] as? CGWindowID == pickerID } ? nil : true
    }
    return ["fileName": file.lastPathComponent, "sizeBytes": bytes, "displayID": displayID,
            "pickerClosed": closed == true, "submitted": true]
}


private func savePanel(pid: pid_t, windowID: CGWindowID, path: String) async throws -> [String: Any] {
    guard path.hasPrefix("/") else { throw DriverError("Use the absolute path of the new file.") }
    let destination = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
    let directory = destination.deletingLastPathComponent()
    let fileName = destination.lastPathComponent
    guard !fileName.isEmpty, fileName != ".", fileName != "..", !fileName.contains("/") else {
        throw DriverError("The destination must name a new file.")
    }
    guard FileManager.default.fileExists(atPath: directory.path),
          FileManager.default.isReadableFile(atPath: directory.path),
          FileManager.default.isWritableFile(atPath: directory.path) else {
        throw DriverError("The destination directory must already exist and be writable.")
    }
    guard !FileManager.default.fileExists(atPath: destination.path) else {
        throw DriverError("The destination file already exists. Choose a new filename.")
    }

    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 1.0)
    func windows() -> [AXUIElement] { (attr(app, kAXWindowsAttribute as String) as? [AXUIElement]) ?? [] }
    func accessibilityFrame(_ w: AXUIElement) -> CGRect? {
        guard let p = attr(w, kAXPositionAttribute as String), let s = attr(w, kAXSizeAttribute as String),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &origin),
              AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }
    func find(_ root: AXUIElement, id: String) -> AXUIElement? {
        if (attr(root, kAXIdentifierAttribute as String) as? String) == id { return root }
        for child in (attr(root, kAXChildrenAttribute as String) as? [AXUIElement] ?? []) {
            if let found = find(child, id: id) { return found }
        }
        return nil
    }
    func waitFor<T>(_ check: () -> T?) async throws -> T? {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        repeat {
            if let result = check() { return result }
            try await Task.sleep(for: .milliseconds(90))
        } while clock.now < deadline
        return nil
    }

    let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    guard let row = rows.first(where: { ($0[kCGWindowNumber as String] as? CGWindowID) == windowID }),
          row[kCGWindowOwnerPID as String] as? pid_t == pid,
          let frame = cgRect(row),
          let title = row[kCGWindowName as String] as? String,
          title.hasPrefix("另存为") || title.lowercased().hasPrefix("save"),
          let panel = windows().first(where: {
              (attr($0, kAXIdentifierAttribute as String) as? String) == "save-panel" &&
              closeEnough(frame, accessibilityFrame($0) ?? .zero)
          }) else {
        throw DriverError("The specified window is not a visible WeChat Save panel.")
    }

    var helperPIDs = Set<pid_t>()
    func collectPIDs(_ root: AXUIElement) {
        var value: pid_t = 0
        if AXUIElementGetPid(root, &value) == .success, value != pid { helperPIDs.insert(value) }
        for child in (attr(root, kAXChildrenAttribute as String) as? [AXUIElement] ?? []) { collectPIDs(child) }
    }
    collectPIDs(panel)
    guard helperPIDs.count == 1, let helperPID = helperPIDs.first else {
        throw DriverError("Could not identify the macOS Save panel service.")
    }

    _ = NSRunningApplication(processIdentifier: pid)?.activate()
    AXUIElementSetAttributeValue(app, kAXFocusedWindowAttribute as CFString, panel)
    AXUIElementSetAttributeValue(panel, kAXMainAttribute as CFString, true as CFBoolean)
    AXUIElementSetAttributeValue(panel, kAXFocusedAttribute as CFString, true as CFBoolean)

    func postKey(_ code: CGKeyCode, flags: CGEventFlags = []) throws {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .privateState), virtualKey: code, keyDown: down) else {
                throw DriverError("Could not create a Save panel key event.")
            }
            event.flags = flags
            event.postToPid(helperPID)
        }
    }

    try postKey(5, flags: [.maskCommand, .maskShift])
    guard let pathField = try await waitFor({ find(app, id: "PathTextField") }) else {
        throw DriverError("The Save panel did not open its Go to Folder field.")
    }
    guard AXUIElementSetAttributeValue(pathField, kAXValueAttribute as CFString, directory.path as CFString) == .success,
          (attr(pathField, kAXValueAttribute as String) as? String) == directory.path else {
        throw DriverError("Could not enter the destination directory in the Save panel.")
    }
    try postKey(36)
    guard try await waitFor({ find(app, id: "GoToWindow") == nil }) != nil else {
        throw DriverError("The Go to Folder sheet did not close after entering the directory.")
    }
    guard let nameField = try await waitFor({ find(app, id: "saveAsNameTextField") }) else {
        throw DriverError("The Save panel did not expose its filename field.")
    }
    guard AXUIElementSetAttributeValue(nameField, kAXValueAttribute as CFString, fileName as CFString) == .success,
          (attr(nameField, kAXValueAttribute as String) as? String) == fileName else {
        throw DriverError("Could not enter the destination filename in the Save panel.")
    }
    guard let saveButton = find(app, id: "OKButton"),
          (attr(saveButton, kAXEnabledAttribute as String) as? Bool) == true,
          AXUIElementPerformAction(saveButton, kAXPressAction as CFString) == .success else {
        throw DriverError("Could not submit the Save panel.")
    }
    let closed = try await waitFor {
        let current = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return current.contains { ($0[kCGWindowNumber as String] as? CGWindowID) == windowID } ? nil : true
    }
    let created = (try await waitFor {
        FileManager.default.fileExists(atPath: destination.path) ? true : nil
    }) ?? false
    let size = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? Int) ?? nil
    return ["submitted": true, "effectVerified": closed == true, "fileCreated": created,
            "fileName": fileName, "path": destination.path, "sizeBytes": size as Any? ?? NSNull()]
}

private func openContacts(_ pid: pid_t) async throws -> [String: Any] {
    let app = AXUIElementCreateApplication(pid)
    let title = "微信发起群聊"
    let fallback = "This action opens the group chat selector. Use the main window's Search field for a direct chat."
    func rows() -> [[String: Any]] {
        let all = CGWindowListCopyWindowInfo(.optionAll, 0) as? [[String: Any]] ?? []
        return all.filter { $0[kCGWindowOwnerPID as String] as? pid_t == pid &&
            $0[kCGWindowLayer as String] as? Int == 101 && $0[kCGWindowName as String] as? String == title }
    }
    func confirmed(_ candidates: [[String: Any]], priorIDs: Set<CGWindowID>) async -> CGWindowID? {
        // A closed picker can retain a WindowServer ID. An old, off-screen row alone is inconclusive.
        guard candidates.count == 1, let row = candidates.first,
              let id = row[kCGWindowNumber as String] as? CGWindowID else { return nil }
        if let w = element(app,"AXFocusedWindow"), attr(w,"AXTitle") as? String == title { return id }
        guard row[kCGWindowIsOnscreen as String] as? Bool == true || !priorIDs.contains(id),
              let lines = try? await ocrWindow(pid:pid,id:id) else { return nil }
        let labels = Set(lines.compactMap { $0["text"] as? String })
        return labels.contains("发起群聊") && (labels.contains("取消") || labels.contains("完成")) ? id : nil
    }
    let initial = rows()
    let priorIDs = Set(initial.compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
    if let id = await confirmed(initial, priorIDs: priorIDs) {
        return ["submitted":false, "effectVerified":true, "alreadyOpen":true, "window_id":id]
    }
    func children(_ e: AXUIElement) -> [AXUIElement] { attr(e,"AXChildren") as? [AXUIElement] ?? [] }
    guard let bar = element(app,"AXMenuBar"),
          let file = children(bar).first(where:{ attr($0,"AXTitle") as? String == "文件" }),
          let menu = children(file).first(where:{ attr($0,"AXRole") as? String == "AXMenu" }),
          let item = children(menu).first(where:{ attr($0,"AXTitle") as? String == "发起会话" }),
          attr(item,"AXEnabled") as? Bool == true,
          AXUIElementPerformAction(item,kAXPressAction as CFString) == .success else {
        throw DriverError("The WeChat menu did not accept the action. " + fallback)
    }
    let deadline = ProcessInfo.processInfo.systemUptime + 1.2
    repeat {
        if let id = await confirmed(rows(), priorIDs: priorIDs) {
            return ["submitted":true, "effectVerified":true, "alreadyOpen":false, "window_id":id]
        }
        try await Task.sleep(nanoseconds:100_000_000)
    } while ProcessInfo.processInfo.systemUptime < deadline
    throw DriverError("Menu action submitted; the selector did not appear or could not be verified. " + fallback)
}

@main struct WindowDriver {
    static func main() async {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            if args == ["--help"] || args == ["help"] { print(usage + "\nKeys: " + keyCodes.keys.sorted().joined(separator:", ")); return }
            let value = try await run(args)
            let data = try JSONSerialization.data(withJSONObject:value,options:[.sortedKeys])
            FileHandle.standardOutput.write(data + Data([10]))
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }

    static func run(_ args: [String]) async throws -> Any {
        guard let op = args.first else { throw DriverError(usage) }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier:"com.tencent.xinWeChat").filter {
            !$0.isTerminated && $0.bundleURL?.standardizedFileURL.path == "/Applications/WeChat.app"
        }
        guard apps.count == 1, let app = apps.first else { throw DriverError("Expected one running /Applications/WeChat.app.") }
        let pid = app.processIdentifier
        if args == ["windows"] { return try await listWindows(pid:pid) }
        if op == "display-ui" {
            guard (5...6).contains(args.count), let display = CGDirectDisplayID(args[1]), display > 0,
                  pid_t(args[2]) == pid, let window = CGWindowID(args[3]), window > 0 else { throw DriverError(usage) }
            return try await observeDisplayUI(display, pid: pid, mainID: window, sessionName: args[4],
                                              after: args.count == 6 ? args[5] : nil)
        }
        if op == "display-frame" {
            guard args.count == 4, let display = CGDirectDisplayID(args[1]), display > 0,
                  pid_t(args[2]) == pid, let window = CGWindowID(args[3]), window > 0 else {
                throw DriverError("Expected display-frame DISPLAY_ID CURRENT_WECHAT_PID WINDOW_ID.")
            }
            return try await captureDisplayFrame(displayID: display, pid: pid, id: window)
        }
        if op == "save-panel" {
            guard args.count == 3, let id = CGWindowID(args[1]), id > 0 else { throw DriverError(usage) }
            guard AXIsProcessTrusted() else { throw DriverError("Accessibility permission is required.") }
            return try await savePanel(pid: pid, windowID: id, path: args[2])
        }
        let before = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let pointer = CGEvent(source:nil)?.location
        if op == "detach-chat" {
            guard args.count == 5, let mainID = CGWindowID(args[1]), let menuID = CGWindowID(args[2]),
                  let displayID = CGDirectDisplayID(args[3]),
                  AXIsProcessTrusted() else { throw DriverError("Expected a main window and a readable chat menu.") }
            let window = try await detachChat(pid: pid, mainID: mainID, menuID: menuID, displayID: displayID,
                                             sessionName: args[4])
            return ["window": window, "cursorPositionChanged": pointer != CGEvent(source: nil)?.location]
        }
        var outcome: [String:Any] = ["submitted": true, "effectVerified": false]
        if args == ["open-contacts"] {
            guard AXIsProcessTrusted() else { throw DriverError("Accessibility permission is required.") }
            outcome = try await openContacts(pid)
        } else {
            guard args.count >= 2, let id = CGWindowID(args[1]), id > 0 else { throw DriverError(usage) }
            switch (op,args.count) {
            case ("observe",2): return try await captureWindow(pid:pid,id:id)
            case ("ocr",2): return try await ocrWindow(pid:pid,id:id)
            case ("read-message",3):
                guard let menuID = CGWindowID(args[2]), menuID > 0, menuID != id else { throw DriverError(usage) }
                guard AXIsProcessTrusted() else { throw DriverError("Accessibility permission is required.") }
                return try await readMessage(pid:pid, chatID:id, menuID:menuID)
            case ("watch",3):
                guard let seconds = Int(args[2]), (1...15).contains(seconds) else { throw DriverError("watch duration must be 1–15 seconds.") }
                return try await watchWindow(pid:pid,id:id,seconds:seconds)
            case ("click",4),("context-menu",4),("focus-composer",5),("scroll",5),("text",3),("key",3),("focus-search",4),("attach-file",9): break
            default: throw DriverError(usage)
            }
            guard AXIsProcessTrusted() else { throw DriverError("Accessibility permission is required.") }
            let target = try await Target(pid:pid,id:id,contextMenu:op == "context-menu" || op == "focus-composer")
            if op == "attach-file" {
                guard let x = Double(args[4]), (0...1).contains(x), let y = Double(args[5]), (0...1).contains(y) else {
                    throw DriverError("x and y must be normalized coordinates of the file icon.")
                }
                guard let displayID = CGDirectDisplayID(args[6]), let mainID = CGWindowID(args[7]) else { throw DriverError(usage) }
                outcome = try await attachFile(args[3], to: target, title: args[2], x: x, y: y, app: app,
                                               displayID: displayID, mainID: mainID, sessionName: args[8])
            } else if op == "focus-composer" {
                guard let x = Double(args[3]), (0...1).contains(x), let y = Double(args[4]), (0...1).contains(y) else {
                    throw DriverError("x and y must be normalized window coordinates.")
                }
                try await focusComposer(target, title:args[2], x:x, y:y)
            } else if op == "click" || op == "scroll" || op == "context-menu" {
                guard let x = Double(args[2]), (0...1).contains(x), let y = Double(args[3]), (0...1).contains(y) else { throw DriverError("x and y must be fractions in [0,1] from the top-left.") }
                var delta: Int32?
                if op == "scroll" {
                    guard let pixels = Int32(args[4]), (-1200...1200).contains(pixels), pixels != 0 else {
                        throw DriverError("Scroll delta must be a nonzero integer from -1200 to 1200. Positive scrolls down.")
                    }
                    delta = pixels
                }
                if op == "context-menu" {
                    outcome = try await contextMenu(target,x:x,y:y)
                } else {
                    try pointerInput(target, x:x, y:y, scroll:delta)
                }
            } else if op == "text" { try text(args[2],to:target) }
            else {
                let key = args[2].lowercased()
                if key == "cmd+w", target.title != "消息阅读" { throw DriverError("Cmd+W is available for the message reader.") }
                guard let code = keyCodes[key] else { throw DriverError("Supported keys: " + keyCodes.keys.sorted().joined(separator:", ")) }
                var activatedForSearch = false
                defer {
                    if activatedForSearch, let before, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                        _ = NSRunningApplication(processIdentifier: before)?.activate()
                    }
                }
                if op == "focus-search" {
                    guard key == "cmd+f", let display = CGDirectDisplayID(args[3]) else { throw DriverError(usage) }
                    _ = try validateDisplaySession(display, pid: pid, id: target.id)
                    if before != pid {
                        guard app.activate() else { throw DriverError("Could not activate WeChat for Search.") }
                        activatedForSearch = true
                        for _ in 0..<10 {
                            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { break }
                            try await Task.sleep(for: .milliseconds(50))
                        }
                        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                            throw DriverError("WeChat did not become active for Search.")
                        }
                    }
                }
                try sendKey(target,code:code,flags:key.hasPrefix("cmd+") ? .maskCommand : [])
                activatedForSearch = false
            }
        }
        try await Task.sleep(nanoseconds:150_000_000)
        let after = NSWorkspace.shared.frontmostApplication?.processIdentifier
        outcome["foregroundBefore"] = before as Any? ?? NSNull()
        outcome["foregroundAfter"] = after as Any? ?? NSNull()
        outcome["cursorPositionChanged"] = pointer != CGEvent(source:nil)?.location
        return outcome
    }
}
