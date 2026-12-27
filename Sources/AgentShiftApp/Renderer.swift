#if DEBUG
import AppKit
import AgentShiftCore
import ScreenCaptureKit
import SwiftUI

/// Draws every screen to PNG files, for checking the design on a Mac whose screen is locked.
/// AGENTSHIFT_RENDER=/some/folder. Reads this Mac but never changes anything.
@MainActor
enum Renderer {
    /// Where the views marked with `probe` are now.
    static var frames: [String: CGRect] = [:]

    static func run(to folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let real = NSApp.windows.first { $0.canBecomeMain }
        real?.order(.below, relativeTo: 0)
        let model = AppModel.shared
        model.pasteboard = NSPasteboard(name: .init("app.agentshift.test"))
        await model.refresh()
        try? await Task.sleep(for: .seconds(1))
        await model.refresh()
        await model.checkSetup()
        if model.slowdowns == nil { await model.readHistory() }
        try? await Task.sleep(for: .milliseconds(900))
        if let real {
            await save(real, folder.appending(path: "window.png"))
            model.page = .cleanup
            try? await Task.sleep(for: .milliseconds(800))
            if let view = real.contentView, let area = scrollView(in: view) { area.contentView.scroll(to: CGPoint(x: 0, y: area.contentView.bounds.minY + 230)); area.reflectScrolledClipView(area.contentView) }
            try? await Task.sleep(for: .milliseconds(500))
            await save(real, folder.appending(path: "window-scrolled.png"))
        }
        NSApp.windows.forEach { $0.orderOut(nil) }
        if ProcessInfo.processInfo.environment["AGENTSHIFT_CLICKS"] != nil {
            await clicks(model, folder)
            NSApp.terminate(nil)
            return
        }
        // A sample session lists apps that are really open, so take them out of the open ones.
        let sample = Set(model.session?.closed.filter { $0.bundleID.hasPrefix("sample.") }.map(\.path) ?? [])
        model.leaveOut(sample)
        let size = CGSize(width: 640, height: 820), only = ProcessInfo.processInfo.environment["AGENTSHIFT_ONLY"]?.split(separator: ",").map(String.init)
        func picture(_ name: String, _ view: some View, _ size: CGSize, scroll: CGFloat = 0) async {
            guard only?.contains(where: { name.contains($0) }) ?? true else { return }
            let look: NSAppearance.Name = name.hasPrefix("dark") ? .darkAqua : .aqua
            await draw(view.environment(model), size, look, folder.appending(path: name + ".png"), scroll: scroll)
        }
        for mode in ["light", "dark"] {
            for page in Page.allCases {
                model.page = page
                await picture("\(mode)-\(page.rawValue)", MainView(), size)
                await picture("\(mode)-\(page.rawValue)-scrolled", MainView(), size, scroll: 230)
            }
            for page in [Page.cleanup, .slowdowns, .setup] {
                model.page = page
                await picture("\(mode)-\(page.rawValue)-tall", MainView(), CGSize(width: 640, height: 1400))
            }
            let items = model.report?.items ?? [], examples = [items.first { $0.category == .projects && $0.blocked == nil }, items.first { $0.title.hasPrefix("Playwright") }]
            for (i, item) in examples.compactMap({ $0 }).enumerated() { await picture("\(mode)-explained-\(i)", ScrollView { CleanupPage(opened: item.id).pageBody(onShift: true) }, CGSize(width: 640, height: 1400)) }
            for id in ["1password", "t3storage", "connectors", "updates"] { await picture("\(mode)-guide-\(id)", ScrollView { SetupPage(opened: id).pageBody(onShift: true) }, CGSize(width: 640, height: 1400)) }
            model.keyStep = .approve(code: "7A1B-2C3D", page: URL(string: "https://github.com/login/device")!)
            await picture("\(mode)-key-code", ScrollView { SetupPage().pageBody(onShift: true) }, CGSize(width: 640, height: 1100))
            model.keyStep = nil
            await picture("\(mode)-menu", MenuPanel(), CGSize(width: 330, height: 0))
            model.message = .init(title: "Some apps stayed open", text: "Figma didn’t quit. An app may be asking you to save something.")
            await picture("\(mode)-menu-problem", MenuPanel(), CGSize(width: 330, height: 0))
            model.message = nil
            for page in Page.allCases {
                model.page = page
                await picture("\(mode)-narrow-\(page.rawValue)", MainView(), CGSize(width: 560, height: 560))
            }
            model.page = .shift
            model.strained(["The processor is 92% busy, mostly with Google Chrome.", "Memory is nearly full."])
            await picture("\(mode)-strained", MainView(), size)
            model.strained([])
            model.page = .cleanup
            model.cleaned(18_800_000_000)
            await picture("\(mode)-cleaned", MainView(), size)
            model.cleaned(nil)
            model.page = .shift
            AppTile.startsHovered = (model.isOnShift ? model.stillClosed.first?.name : model.toClose.first?.app.name) ?? model.toKeep.first { !$0.advice.locked }?.app.name
            await picture("\(mode)-badge", MainView(), size)
            AppTile.startsHovered = nil
            await picture("\(mode)-activity", ActivityList(), CGSize(width: 380, height: 440))
            model.empty(true)
            for page in [Page.cleanup, .setup, .slowdowns] {
                model.page = page
                await picture("\(mode)-empty-\(page.rawValue)", MainView(), size)
            }
            model.empty(false)
        }
        for (name, view) in [("general", AnyView(GeneralSettings())), ("automatic", AnyView(AutomaticSettings())), ("cleanup", AnyView(CleanupSettings())), ("connect", AnyView(ConnectSettings()))] {
            await picture("settings-\(name)", view.frame(width: 560), CGSize(width: 560, height: 480))
        }
        NSApp.terminate(nil)
    }

    private static func window(_ view: some View, _ size: CGSize, _ appearance: NSAppearance.Name? = nil) -> (NSWindow, NSViewController) {
        let host = NSHostingController(rootView: view.environment(\.controlActiveState, .key).environment(\.appearsActive, true))
        host.sceneBridgingOptions = [.toolbars]
        let window = ActiveWindow(contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // The real window hides the bar itself over yellow. A window made by hand has to be told.
        window.titlebarAppearsTransparent = AppModel.shared.showsShift
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        if let appearance { window.appearance = NSAppearance(named: appearance) }
        window.contentViewController = host
        window.setContentSize(size)
        // Behind everything else, so it never gets in the way of whoever is using the Mac.
        window.order(.below, relativeTo: 0)
        return (window, host)
    }

    private static func draw(_ view: some View, _ size: CGSize, _ appearance: NSAppearance.Name, _ url: URL, scroll: CGFloat = 0) async {
        var size = size
        if size.height == 0 { size.height = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: size.width, height: 2000)).height }
        let (window, host) = window(view, size, appearance)
        try? await Task.sleep(for: .milliseconds(1100))
        if scroll > 0, let area = scrollView(in: host.view) {
            area.contentView.scroll(to: CGPoint(x: 0, y: area.contentView.bounds.minY + scroll))
            area.reflectScrolledClipView(area.contentView)
            try? await Task.sleep(for: .milliseconds(500))
        }
        await save(window, url)
        window.orderOut(nil)
    }

    private static func scrollView(in view: NSView) -> NSScrollView? { view as? NSScrollView ?? view.subviews.lazy.compactMap(scrollView).first }

    /// Clicks the real controls and prints what happened.
    private static func clicks(_ model: AppModel, _ folder: URL) async {
        let size = CGSize(width: 640, height: 820)
        model.page = .shift
        let (window, _) = window(MainView().environment(model).environment(\.isClickTest, true), size)
        try? await Task.sleep(for: .seconds(1))
        /// Picks a tab in the real toolbar.
        func tab(_ page: Page) async {
            func find(_ view: NSView) -> NSSegmentedControl? { view as? NSSegmentedControl ?? view.subviews.lazy.compactMap(find).first }
            guard let bar = window.standardWindowButton(.closeButton)?.superview?.superview, let tabs = find(bar), let i = Page.allCases.firstIndex(of: page) else { print("FAILED: no tabs"); return }
            tabs.selectedSegment = i
            tabs.sendAction(tabs.action, to: tabs.target)
            try? await Task.sleep(for: .milliseconds(500))
            print("tab \(page.rawValue): \(model.page == page ? "ok" : "FAILED, on \(model.page.rawValue)")")
        }
        func click(_ x: CGFloat, _ y: CGFloat) async {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: window.frame.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { window.sendEvent(e) }
                try? await Task.sleep(for: .milliseconds(80))
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
        for page in [Page.cleanup, .setup, .slowdowns, .shift] { await tab(page) }
        func press(_ id: String) async {
            guard let f = frames[id] else { print("FAILED: \(id) isn’t on screen"); return }
            await click(f.midX, f.midY)
            try? await Task.sleep(for: .milliseconds(300))
        }
        // "pages" and "shift" can run at the same time, each with its own support folder. Anything else does both.
        let part = ProcessInfo.processInfo.environment["AGENTSHIFT_CLICKS"]
        if part != "shift" {
        // Looking closer must never pick, clean or change anything. "Clean" and the fixes themselves aren't clicked.
        await tab(.cleanup)
        window.setContentSize(CGSize(width: 640, height: 1400))
        try? await Task.sleep(for: .milliseconds(600))
        for item in [model.report?.items.first { $0.verdict == .safe }, model.report?.items.first { $0.verdict == .soon }].compactMap({ $0 }) {
            let before = model.selected
            await press("row:\(item.id)")
            print("explain \(item.title): \(frames["facts:\(item.id)"] != nil && model.selected == before ? "ok" : "FAILED")")
            await save(window, folder.appending(path: "explain-\(item.verdict).png"))
            await press("tick:\(item.id)")
            print("tick it: \(model.selected == before.symmetricDifference([item.id]) ? "ok" : "FAILED")")
            await press("tick:\(item.id)")
            await press("row:\(item.id)")
            print("close it: \(frames["facts:\(item.id)"] == nil && model.selected == before ? "ok" : "FAILED")")
        }
        await tab(.setup)
        window.setContentSize(CGSize(width: 640, height: 1400))
        try? await Task.sleep(for: .milliseconds(600))
        let undo = model.undo, toFix = model.toFix.map(\.id)
        for check in model.automaticFixes {
            await press("changes:\(check.id)")
            print("what changes, \(check.id): \(frames["facts:\(check.id)"] != nil && !model.isFixing && model.undo == undo ? "ok" : "FAILED")")
        }
        await save(window, folder.appending(path: "changes-open.png"))
        if let guide = model.toFix.first(where: { !$0.isAutomatic }) {
            await press("steps:\(guide.id)")
            await save(window, folder.appending(path: "steps-open.png"))
            print("one open at a time: \(model.automaticFixes.allSatisfy { frames["facts:\($0.id)"] == nil } ? "ok" : "FAILED")")
            await press("steps:\(guide.id)")
        }
        // Ignore shows only under the pointer, so the page is opened again as if every row had it.
        SetupRow.startsHovered = true
        await tab(.shift)
        await tab(.setup)
        try? await Task.sleep(for: .milliseconds(600))
        await save(window, folder.appending(path: "ignore-hover.png"))
        if let first = toFix.first {
            await press("ignore:\(first)")
            print("ignore \(first): \(model.ignored.map(\.id) == [first] && model.toFix.map(\.id) == Array(toFix.dropFirst()) ? "ok" : "FAILED, ignored \(model.ignored.map(\.id))")")
            SetupRow.startsHovered = false
            await press("ignored")
            try? await Task.sleep(for: .seconds(1))
            await save(window, folder.appending(path: "ignored-open.png"))
            await press("unignore:\(first)")
            print("stop ignoring: \(model.ignored.isEmpty && model.toFix.map(\.id) == toFix ? "ok" : "FAILED")")
            for check in model.ignored { model.ignore(check, false) }
        }
        window.setContentSize(CGSize(width: 640, height: 1400))
        await tab(.slowdowns)
        for _ in 0..<60 where model.isReadingHistory { try? await Task.sleep(for: .milliseconds(250)) }
        try? await Task.sleep(for: .milliseconds(600))
        func copied(_ id: String, _ wanted: String) async {
            model.pasteboard.clearContents()
            await press(id)
            print("\(id): \(model.pasteboard.string(forType: .string)?.contains(wanted) == true ? "ok" : "FAILED, got \(model.pasteboard.string(forType: .string) ?? "nothing")")")
        }
        await copied("copy:all", "agentshift_slowdowns")
        /// The highest one, so it isn't below the window or under the buttons at the bottom.
        func highest(_ kind: String) -> String? { frames.filter { $0.key.hasPrefix(kind) && $0.key != "copy:all" }.min { $0.value.minY < $1.value.minY }?.key }
        if let id = highest("copy:") { await copied(id, "Show me") }
        if let id = highest("step:") { await copied(id, "faster in") }
        await save(window, folder.appending(path: "slowdowns-copied.png"))
        window.setContentSize(size)
        }
        guard part != "pages" else { return }
        await tab(.shift)
        func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) async {
            if let e = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: window.frame.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { window.sendEvent(e) }
            try? await Task.sleep(for: .milliseconds(30))
        }
        func settle(_ what: String, _ wanted: Bool) async {
            print("\(what), flips at once: \(model.showsShift == wanted ? "ok" : "FAILED")")
            for _ in 0..<40 where model.isSwitching { try? await Task.sleep(for: .milliseconds(250)) }
            try? await Task.sleep(for: .milliseconds(700))
            await save(window, folder.appending(path: "after-\(what).png"))
            print("  on shift: \(model.isOnShift), closed: \(model.stillClosed.map(\.name)), message: \(model.message?.title ?? "none")")
        }
        if let app = model.toClose.first { await press("app:\(app.app.name)") }
        print("click an app to keep it: \(model.toClose.isEmpty ? "ok" : "FAILED")")
        // Only ever closes the dummies. Anything else in the list stops the test here.
        for probe in model.toKeep where probe.app.bundleID.hasPrefix("app.agentshift.probe") { model.setChoice(.close, for: probe) }
        try? await Task.sleep(for: .milliseconds(500))
        guard !model.toClose.isEmpty, model.toClose.allSatisfy({ $0.app.bundleID.hasPrefix("app.agentshift.probe") }) else { print("STOPPED: would close \(model.toClose.map(\.app.name))"); return }
        guard let you = frames["switch:you"], let agents = frames["switch:agents"] else { print("FAILED: no switch"); return }
        await click(you.midX, you.midY)
        print("click the side it is already on, stays: \(model.showsShift ? "FAILED" : "ok")")
        await save(window, folder.appending(path: "before-click.png"))
        let wanted = model.toClose.reduce(0) { $0 + $1.app.memory }
        let climbing = Task {
            var seen: [Int64] = []
            while !Task.isCancelled {
                if model.isSwitching, model.showsFreed, seen.last != model.freed.memory {
                    seen.append(model.freed.memory)
                    try? await Task.sleep(for: .milliseconds(450))
                    await save(window, folder.appending(path: "climbing-\(seen.count).png"))
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return seen
        }
        await click(agents.midX, agents.midY)
        await settle("click", true)
        climbing.cancel()
        print("quitting asks first: \(model.quitWarning()?.informativeText ?? "FAILED")")
        let steps = await climbing.value, end = model.freed
        print("freed climbs: \(steps == steps.sorted() && steps.count > 1 ? "ok" : "FAILED"), \(steps.map(Format.memory)), then \(Format.memory(end.memory)) of \(Format.memory(wanted)) and \(end.processor ?? 0)% of the processor")
        await event(.leftMouseDown, agents.midX, agents.midY)
        for i in 1...12 {
            await event(.leftMouseDragged, agents.midX - CGFloat(i) * agents.width / 14, agents.midY)
            if i == 6 { try? await Task.sleep(for: .milliseconds(250)); await save(window, folder.appending(path: "mid-drag.png")) }
        }
        await event(.leftMouseUp, agents.midX - agents.width * 12 / 14, agents.midY)
        await settle("drag back", false)
    }

    /// A photo of the window as macOS shows it, because the app itself can't draw glass.
    private static func save(_ window: NSWindow, _ url: URL) async {
        guard let content = try? await SCShareableContent.currentProcess, let found = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else { print("No photo of \(url.lastPathComponent)"); return }
        let config = SCStreamConfiguration()
        config.width = Int(window.frame.width * 2)
        config.height = Int(window.frame.height * 2)
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: found), configuration: config) else { print("No photo of \(url.lastPathComponent)"); return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
    }

    /// Draws the way the front window does, even while the screen is locked.
    private final class ActiveWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        @objc var hasKeyAppearance: Bool { true }
        @objc var hasMainAppearance: Bool { true }
    }
}
#endif
