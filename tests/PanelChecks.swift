import AppKit

// The optional UI test operates only on a child process of this executable.
@main struct PanelChecks {
    static func main() async {
        do { try await check() } catch { print(error.localizedDescription); exit(1) }
    }

    @MainActor static func check() async throws {
        let args = CommandLine.arguments
        let dir = URL(fileURLWithPath: args[1], isDirectory: true).resolvingSymlinksInPath()
        let sample = Data("panel test\n".utf8)
        let input = dir.appendingPathComponent("测试 文件.txt")
        let output = dir.appendingPathComponent("Export Folder", isDirectory: true)
        if args.count == 5 {
            present(FilePanelKind(rawValue: args[3])!, sheet: args[4] == "sheet", display: UInt32(args[2])!,
                    source: input, destination: output, data: sample)
            return
        }

        try sample.write(to: input, options: .withoutOverwriting)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        let link = dir.appendingPathComponent("dangling")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: output.appendingPathComponent("missing"))
        let valid = try FilePanelKind.open.file(input.path)
        precondition(valid == input)
        for path in [input.path, link.path, "relative", dir.path + "/no/such/file", output.path + "/.."] {
            precondition((try? FilePanelKind.save.file(path)) == nil, path)
        }
        for path in [dir.path, link.path, "relative", output.path + "/missing"] {
            precondition((try? FilePanelKind.open.file(path)) == nil, path)
        }
        precondition(FilePanelKind.save.matches("另存为...") && FilePanelKind.save.matches("Save As…"))
        precondition(FilePanelKind.open.matches("选择文件") && FilePanelKind.open.matches("Open"))
        precondition(!FilePanelKind.open.matches("另存为…") && !FilePanelKind.save.matches("选择文件"))

        guard args.count == 3 else { return }
        guard let displayID = UInt32(args[2]) else { throw DriverError("Invalid test display ID.") }
        let display = CGDisplayBounds(displayID)
        guard AXIsProcessTrusted(), CGDisplayIsActive(displayID) != 0, CGDisplayIsBuiltin(displayID) == 0,
              CGDisplayIsMain(displayID) == 0, CGDisplayIsInMirrorSet(displayID) == 0 else {
            throw DriverError("UI tests require Accessibility and a dedicated extended display.")
        }
        for kind in [FilePanelKind.open, .save] {
            for style in ["sheet", "window"] {
                let child = Process()
                child.executableURL = URL(fileURLWithPath: args[0])
                child.arguments = [dir.path, args[2], kind.rawValue, style]
                try child.run()
                defer { if child.isRunning { child.terminate() } }
                let pid = child.processIdentifier
                let host = AXUIElementCreateApplication(pid)
                let expectedRole = style == "sheet" ? "AXSheet" : "AXWindow"
                guard let id = try await waitForPanel({ () -> CGWindowID? in
                    guard let row = filePanelRows(pid, kind: kind).first, let rect = cgRect(row), display.contains(rect),
                          let panel = filePanelElement(host, frame: rect, kind: kind),
                          attr(panel, "AXRole") as? String == expectedRole else { return nil }
                    return row[kCGWindowNumber as String] as? CGWindowID
                }), let app = NSRunningApplication(processIdentifier: pid) else { throw DriverError("Missing test panel.") }
                let url = kind == .open ? input : output.appendingPathComponent("另存 \(style).txt")
                let file = try kind.file(url.path)
                let result = try await completeFilePanel(kind, app: app, windowID: id, file: file, display: display) {
                    guard child.isRunning, CGDisplayBounds(displayID) == display else { throw DriverError("Test fixture changed.") }
                }
                guard result[kind == .open ? "pickerClosed" : "effectVerified"] as? Bool == true,
                      try await waitForPanel({ child.isRunning ? nil : true }) != nil, child.terminationStatus == 0,
                      try Data(contentsOf: url) == sample else { throw DriverError("Unexpected panel result.") }
                print(kind.rawValue, style, "OK")
            }
        }
    }

    @MainActor static func present(_ kind: FilePanelKind, sheet: Bool, display: CGDirectDisplayID,
                                  source: URL, destination: URL, data: Data) {
        let app = NSApplication.shared
        let previous = NSWorkspace.shared.frontmostApplication
        app.setActivationPolicy(.regular)
        let bounds = CGDisplayBounds(display)
        let point = NSPoint(x: bounds.midX, y: CGDisplayBounds(CGMainDisplayID()).height - bounds.midY)
        let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 560),
                            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        host.setFrameTopLeftPoint(NSPoint(x: point.x - 310, y: point.y + 300))
        host.isReleasedWhenClosed = false
        let panel: NSSavePanel = kind == .open ? NSOpenPanel() : NSSavePanel()
        panel.title = kind == .open ? "选择文件" : "另存为…"
        panel.directoryURL = source.deletingLastPathComponent()
        panel.isReleasedWhenClosed = false
        if kind == .save { panel.nameFieldStringValue = "Untitled.txt" }
        let target = kind == .open ? source : destination.appendingPathComponent("另存 \(sheet ? "sheet" : "window").txt")
        let finish: (NSApplication.ModalResponse) -> Void = { result in
            defer { if app.isActive { _ = previous?.activate() } }
            let expectedDirectory = target.deletingLastPathComponent().resolvingSymlinksInPath()
            guard result == .OK, let url = panel.url, url.lastPathComponent == target.lastPathComponent,
                  url.deletingLastPathComponent().resolvingSymlinksInPath().path == expectedDirectory.path else { exit(2) }
            if kind == .open {
                guard (try? Data(contentsOf: url)) == data else { exit(3) }
            } else {
                do { try data.write(to: url, options: .withoutOverwriting) } catch { exit(4) }
            }
            app.stop(nil)
        }
        DispatchQueue.main.async {
            app.activate(ignoringOtherApps: true)
            if sheet {
                host.makeKeyAndOrderFront(nil)
                panel.beginSheetModal(for: host, completionHandler: finish)
            } else {
                let origin = NSPoint(x: point.x - 430, y: point.y + 300)
                panel.setFrameTopLeftPoint(origin)
                panel.begin(completionHandler: finish)
                panel.setFrameTopLeftPoint(origin)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { panel.cancel(nil) }
        }
        app.run()
    }
}
