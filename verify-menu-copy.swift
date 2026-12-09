#!/usr/bin/swift
import AppKit
import ApplicationServices

// Run only while the clipboard is idle. AppKit has no atomic compare-and-clear operation.
private func stop(_ reason: String) -> Never {
    FileHandle.standardError.write(Data((reason + "\n").utf8))
    exit(1)
}

private struct Window: Equatable {
    let id: CGWindowID
    let title: String
    let layer: Int
    let visible: Bool
    let frame: CGRect

    init?(_ row: [String: Any]) {
        guard let id = row[kCGWindowNumber as String] as? CGWindowID,
              let layer = row[kCGWindowLayer as String] as? Int,
              let bounds = row[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds), !frame.isEmpty else { return nil }
        self.id = id
        self.title = row[kCGWindowName as String] as? String ?? ""
        self.layer = layer
        self.visible = row[kCGWindowIsOnscreen as String] as? Bool ?? false
        self.frame = frame
    }
}

private func wechatWindows(_ pid: pid_t) -> [Window] {
    let rows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
    return rows.filter { $0[kCGWindowOwnerPID as String] as? pid_t == pid }.compactMap(Window.init)
}

private func identify(_ pid: pid_t, chatID: CGWindowID, menuID: CGWindowID) -> [Window]? {
    let windows = wechatWindows(pid)
    let menus = windows.filter { $0.visible && $0.layer == 21 }
    guard let chat = windows.first(where: { $0.id == chatID && $0.layer == 0 }),
          !chat.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          !["微信", "WeChat", "Weixin"].contains(chat.title),
          menus.count == 1, let menu = menus.first, menu.id == menuID,
          !chat.frame.intersection(menu.frame).isEmpty else { return nil }
    return [chat, menu]
}

private func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
}

private func axElement(_ element: AXUIElement, _ key: String) -> AXUIElement? {
    guard let v = attribute(element, key), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    return (v as! AXUIElement)
}

private func isFocusedChat(_ ax: AXUIElement, pid: pid_t, id: CGWindowID, title: String) -> Bool {
    guard let win = axElement(ax, "AXFocusedWindow"), attribute(win, "AXTitle") as? String == title,
          let pos = attribute(win, "AXPosition"), CFGetTypeID(pos) == AXValueGetTypeID(),
          let size = attribute(win, "AXSize"), CFGetTypeID(size) == AXValueGetTypeID() else { return false }
    var origin = CGPoint.zero, extent = CGSize.zero
    guard AXValueGetValue(pos as! AXValue, .cgPoint, &origin),
          AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return false }
    let matches = wechatWindows(pid).filter {
        $0.layer == 0 && $0.title == title &&
        abs($0.frame.minX - origin.x) <= 1 && abs($0.frame.minY - origin.y) <= 1 &&
        abs($0.frame.width - extent.width) <= 1 && abs($0.frame.height - extent.height) <= 1
    }
    return matches.count == 1 && matches[0].id == id
}

private func enabledCopyItem(_ root: AXUIElement) -> AXUIElement? {
    guard let bar = axElement(root, "AXMenuBar"),
          let menus = attribute(bar, "AXChildren") as? [AXUIElement] else { return nil }
    let edit = menus.filter { ["编辑", "Edit"].contains(attribute($0, "AXTitle") as? String ?? "") }
    guard edit.count == 1, let submenus = attribute(edit[0], "AXChildren") as? [AXUIElement],
          submenus.count == 1, let items = attribute(submenus[0], "AXChildren") as? [AXUIElement] else { return nil }
    let copy = items.filter { ["拷贝", "复制", "Copy"].contains(attribute($0, "AXTitle") as? String ?? "") }
    guard copy.count == 1, attribute(copy[0], "AXEnabled") as? Bool == true else { return nil }
    return copy[0]
}

private let driver = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    .deletingLastPathComponent().appendingPathComponent("window-driver")

private func invoke(_ arguments: [String]) -> Any? {
    let process = Process()
    let output = Pipe()
    process.executableURL = driver
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return nil }
    let bytes = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { return nil }
    return try? JSONSerialization.jsonObject(with: bytes)
}

private func menuRect(_ lines: [[String: Any]], oneOf labels: Set<String>) -> CGRect? {
    let found = lines.filter { labels.contains($0["text"] as? String ?? "") }
    guard found.count == 1, let box = found[0]["box"] as? [String: CGFloat],
          let x = box["x"], let y = box["y"], let w = box["width"], let h = box["height"],
          x >= 0, y >= 0, w > 0, h > 0, x + w <= 1, y + h <= 1 else { return nil }
    return CGRect(x: x, y: y, width: w, height: h)
}

private func verifyCopiedText(_ board: NSPasteboard, before: Int, expected: String) -> String? {
    let deadline = ProcessInfo.processInfo.systemUptime + 1
    while board.changeCount == before && ProcessInfo.processInfo.systemUptime < deadline {
        Thread.sleep(forTimeInterval: 0.025)
    }
    let copied = board.changeCount
    guard copied != before else { return "noClipboardChange" }
    guard copied == before &+ 1 else { return "concurrentCopyLeftUntouched" }
    guard let actual = board.string(forType: .string),
          actual.utf8.elementsEqual(expected.utf8) else { return "copiedTextMismatchLeftUntouched" }
    guard board.changeCount == copied else { return "concurrentCopyLeftUntouched" }
    let cleared = board.clearContents()
    guard cleared == copied &+ 1, board.changeCount == cleared, board.types?.isEmpty == true
    else { return "clipboardRestorationUnverified" }
    return nil
}

var args = Array(CommandLine.arguments.dropFirst())
let draft = args.first == "--draft"
if draft { args.removeFirst() }
guard args.count == 3, let chatID = CGWindowID(args[0]), chatID > 0,
      !args[1].isEmpty, !args[2].isEmpty else {
    stop("usage: verify-menu-copy.swift CHAT_ID MENU_ID EXPECTED_TEXT | --draft CHAT_ID EXPECTED_TITLE EXPECTED_TEXT")
}
let board = NSPasteboard.general
if #available(macOS 15.4, *), board.accessBehavior == .alwaysDeny { stop("clipboardUnavailable") }
let before = board.changeCount
guard board.types?.isEmpty == true else { stop("clipboardInUseOrUnavailable") }
let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.tencent.xinWeChat")
    .filter { !$0.isTerminated && $0.bundleURL?.standardizedFileURL.path == "/Applications/WeChat.app" }
guard apps.count == 1, let app = apps.first else { stop("wrongProcess") }
func requireIdleClipboard() {
    guard board.types?.isEmpty == true, board.changeCount == before else { stop("clipboardChanged") }
}
if draft {
    let ax = AXUIElementCreateApplication(app.processIdentifier)
    guard let copy = enabledCopyItem(ax) else { stop("copyUnavailable") }
    guard !app.isTerminated, isFocusedChat(ax, pid: app.processIdentifier, id: chatID, title: args[1])
    else { stop("wrongFocusedWindow") }
    requireIdleClipboard()
    guard AXUIElementPerformAction(copy, kAXPressAction as CFString) == .success else { stop("copyActionUnverified") }
} else {
    guard let menuID = CGWindowID(args[1]), menuID > 0, menuID != chatID,
          let selection = identify(app.processIdentifier, chatID: chatID, menuID: menuID)
    else { stop("targetPopupNotVerified") }
    guard let lines = invoke(["ocr", args[1]]) as? [[String: Any]],
          let copy = menuRect(lines, oneOf: ["复制", "拷贝"]), let recall = menuRect(lines, oneOf: ["撤回"]),
          copy.maxY < recall.minY || recall.maxY < copy.minY else { stop("outboundMenuNotRecognized") }
    guard !app.isTerminated, identify(app.processIdentifier, chatID: chatID, menuID: menuID) == selection
    else { stop("targetPopupChanged") }
    requireIdleClipboard()
    guard let result = invoke(["click", args[1], String(Double(copy.midX)), String(Double(copy.midY))])
            as? [String: Any], result["submitted"] as? Bool == true else { stop("menuClickUnverified") }
}

if let failure = verifyCopiedText(board, before: before, expected: args[2]) { stop(failure) }
let indicator = draft ? "selectedTextMatched" : "outgoingTextMatched"
let result = [indicator: true, "clipboardRestoredEmpty": true]
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: result) + Data([10]))
