import AppKit
import ApplicationServices

struct PlacementError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
func attr(_ w: AXUIElement, _ key: String) -> CFTypeRef? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(w, key as CFString, &v) == .success ? v : nil
}
func frame(_ w: AXUIElement) -> CGRect? {
    var p = CGPoint.zero, s = CGSize.zero
    guard let a = attr(w,"AXPosition"), let b = attr(w,"AXSize"),
          CFGetTypeID(a) == AXValueGetTypeID(), CFGetTypeID(b) == AXValueGetTypeID(),
          AXValueGetValue(a as! AXValue,.cgPoint,&p), AXValueGetValue(b as! AXValue,.cgSize,&s) else { return nil }
    return CGRect(origin:p,size:s)
}
func near(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.minX-b.minX)<2 && abs(a.minY-b.minY)<2 && abs(a.width-b.width)<2 && abs(a.height-b.height)<2
}
func run(_ args:[String]) throws -> [String:Any] {
    let workspace = NSWorkspace.shared
    if args == ["foreground"] { return ["pid": workspace.frontmostApplication?.processIdentifier ?? 0] }
    if args.count == 2, args[0] == "work-area", let id = CGDirectDisplayID(args[1]),
       let screen = NSScreen.screens.first(where: {
           ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
       }) {
        let b = CGDisplayBounds(id), area = screen.visibleFrame
        return ["x":b.minX + area.minX - screen.frame.minX, "y":b.minY + screen.frame.maxY - area.maxY,
                "w":area.width, "h":area.height]
    }
    if args.count == 4, args[0] == "place-screen", let id = CGDirectDisplayID(args[1]),
       let x = Int32(args[2]), let y = Int32(args[3]) {
        guard CGDisplayIsActive(id) != 0, CGDisplayIsBuiltin(id) == 0, CGDisplayIsMain(id) == 0,
              CGDisplayIsInMirrorSet(id) == 0 else { throw PlacementError("Expected an independent secondary display.") }
        var config: CGDisplayConfigRef?
        let started = CGBeginDisplayConfiguration(&config)
        guard started == .success, let config else { return ["configured":false] }
        guard CGConfigureDisplayOrigin(config,id,x,y) == .success else {
            CGCancelDisplayConfiguration(config)
            return ["configured":false]
        }
        return ["configured":CGCompleteDisplayConfiguration(config,.forSession) == .success]
    }
    if args == ["topology"] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0,nil,&count) == .success else { throw PlacementError("Cannot enumerate displays.") }
        var ids = [CGDirectDisplayID](repeating:0,count:Int(count))
        guard CGGetOnlineDisplayList(count,&ids,&count) == .success else { throw PlacementError("Display topology changed.") }
        var displays: [String:Any] = [:]
        for id in ids.prefix(Int(count)) {
            let b = CGDisplayBounds(id), mode = CGDisplayCopyDisplayMode(id)
            displays[String(id)] = ["mirror":CGDisplayMirrorsDisplay(id),"main":id == CGMainDisplayID(),
                                     "active":CGDisplayIsActive(id) != 0, "builtin":CGDisplayIsBuiltin(id) != 0,
                                     "pixelWidth":mode?.pixelWidth ?? 0, "pixelHeight":mode?.pixelHeight ?? 0,
                                     "x":b.minX,"y":b.minY,"w":b.width,"h":b.height]
        }
        return displays
    }
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier:"com.tencent.xinWeChat").filter {
        !$0.isTerminated && $0.bundleURL?.standardizedFileURL.path == "/Applications/WeChat.app"
    }
    if args.count == 2, args[0] == "restore-focus", let old = pid_t(args[1]) {
        if let wechat = apps.first, old != wechat.processIdentifier, workspace.frontmostApplication?.processIdentifier == wechat.processIdentifier {
            return ["restored":NSRunningApplication(processIdentifier:old)?.activate(options:[]) == true]
        }
        return ["restored":false]
    }
    let ontoDisplay = args.first == "move-onto" && (6...7).contains(args.count)
    let moving = (args.first == "move" && (5...6).contains(args.count)) || ontoDisplay
    let locating = args.count == 3 && args[0] == "locate"
    guard args == ["main"] || moving || locating else { throw PlacementError("Invalid native operation.") }
    let titleIndex = ontoDisplay ? 6 : 5
    let chatTitle = moving && args.count > titleIndex ? args[titleIndex] : nil
    let title = chatTitle ?? "微信"
    let screenID = ontoDisplay ? CGDirectDisplayID(args[5]) : nil
    if ontoDisplay && screenID == nil { throw PlacementError("Invalid destination display.") }
    let requestedID = (moving || locating) ? CGWindowID(args[2]) : nil
    if moving || locating {
        guard requestedID != nil else { throw PlacementError("Invalid window ID.") }
        guard apps.contains(where:{ String($0.processIdentifier) == args[1] }) else { return ["closed":true] }
    }
    guard apps.count == 1, let app = apps.first else { throw PlacementError("Expected one running /Applications/WeChat.app.") }
    let pid = app.processIdentifier
    func rows() -> [(CGWindowID,CGRect)] {
        let all = CGWindowListCopyWindowInfo(.optionAll,0) as? [[String:Any]] ?? []
        return all.compactMap { row in
            guard row[kCGWindowOwnerPID as String] as? pid_t == pid, row[kCGWindowLayer as String] as? Int == 0,
                  row[kCGWindowName as String] as? String == title, let id = row[kCGWindowNumber as String] as? CGWindowID,
                  requestedID == nil || requestedID == id, let b = row[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation:b) else { return nil }
            if chatTitle == nil {
                guard r.width > 400 else { return nil }
            } else if row[kCGWindowIsOnscreen as String] as? Bool != true {
                return nil
            }
            return (id,r)
        }
    }
    let root = AXUIElementCreateApplication(pid)
    func exposed() -> Set<AXUIElement> {
        var all = attr(root,"AXWindows") as? [AXUIElement] ?? []
        for key in ["AXFocusedWindow","AXMainWindow"] {
            if let v = attr(root,key), CFGetTypeID(v) == AXUIElementGetTypeID() { all.append(v as! AXUIElement) }
        }
        return Set(all)
    }
    let candidates = rows()
    if (moving || locating), candidates.isEmpty { return ["closed":true] }
    guard candidates.count == 1, let (id,original) = candidates.first else { throw PlacementError("Could not identify one full-size 微信 main window.") }
    if locating {
        return ["pid":pid,"id":id,"x":original.minX,"y":original.minY,"w":original.width,"h":original.height]
    }
    guard AXIsProcessTrusted() else { throw PlacementError("Accessibility permission is required to move WeChat.") }
    if moving, let x = Double(args[3]), let y = Double(args[4]),
       abs(original.minX - x) < 2 && abs(original.minY - y) < 2,
       screenID.map({ CGDisplayBounds($0).contains(original) }) != false {
        return ["moved":false,"x":original.minX,"y":original.minY]
    }
    func matchWindow() -> (AXUIElement, CGRect)? {
        // Re-read bounds: opening a window or changing display topology can settle its frame.
        let refreshed = rows()
        guard refreshed.count == 1, refreshed[0].0 == id else { return nil }
        let expected = refreshed[0].1
        let matched = exposed().filter { w in
            guard attr(w, "AXTitle") as? String == title, let f = frame(w) else { return false }
            if chatTitle != nil && attr(w, "AXSubrole") as? String != "AXStandardWindow" { return false }
            return near(f, expected)
        }
        guard matched.count == 1, let w = matched.first else { return nil }
        return (w, expected)
    }
    var match = matchWindow()
    if match == nil && chatTitle == nil && !app.isTerminated {
        let open = Process()
        open.executableURL = URL(fileURLWithPath:"/usr/bin/open")
        open.arguments = ["-g","-a","/Applications/WeChat.app"]
        try open.run()
        open.waitUntilExit()
        for _ in 0..<25 {
            match = matchWindow()
            if match != nil { break }
            Thread.sleep(forTimeInterval:0.1)
        }
    }
    guard let (w, expectedFrame) = match else {
        throw PlacementError("Accessibility could not match the WeChat window to move it.")
    }
    if moving {
        guard let x = Double(args[3]), let y = Double(args[4]), x.isFinite,y.isFinite else { throw PlacementError("Invalid destination.") }
        var p = CGPoint(x:x,y:y)
        let desired = CGRect(origin:p,size:expectedFrame.size)
        if !near(expectedFrame,desired) || screenID.map({ CGDisplayBounds($0).contains(expectedFrame) }) == false {
            guard let value = AXValueCreate(.cgPoint,&p), AXUIElementSetAttributeValue(w,"AXPosition" as CFString,value) == .success else {
                throw PlacementError("WeChat rejected the window position.")
            }
            for _ in 0..<16 {
                if let actual = rows().first(where:{ $0.0 == id })?.1 {
                    // On attach macOS may adjust the origin. The complete window must land on the target.
                    if screenID.map({ CGDisplayBounds($0).contains(actual) &&
                        abs(actual.width - desired.width) < 2 && abs(actual.height - desired.height) < 2 }) ?? near(actual,desired) {
                        return ["moved":true,"x":actual.minX,"y":actual.minY]
                    }
                }
                Thread.sleep(forTimeInterval:0.08)
            }
            let actual = rows().first(where:{ $0.0 == id }).map { String(describing:$0.1) } ?? "closed"
            throw PlacementError("Window placement failed: requested \(desired), actual \(actual).")
        }
    }
    return ["pid":pid,"id":id,"x":original.minX,"y":original.minY,"w":original.width,"h":original.height]
}
do {
    let value = try run(Array(CommandLine.arguments.dropFirst()))
    print(String(decoding:try JSONSerialization.data(withJSONObject:value),as:UTF8.self))
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription+"\n").utf8)); exit(1)
}
