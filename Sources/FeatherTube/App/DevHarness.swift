#if DEBUG || DEV_HARNESS
import AppKit
import CoreGraphics
import AVFoundation
import MediaPlayer
import QuartzCore
import TubeCore

/// Debug and `scripts/yt dev` builds only; `scripts/yt check` proves none of it reaches the shipping binary. With `--dev-fifo=PATH`,
/// drives this process's own windows from a FIFO, so visual checks need no Screen Recording or Accessibility grant and never take over
/// the screen. One command per line; replies are appended to `PATH.out` (`scripts/yt dev c` does both). Window points have a top-left origin.
///
/// Looking:  shot PATH [TITLE|#]  window image; # is the newest window (a popover or sheet)
///           burst DIR COUNT MS [COMMAND]  images every MS while COMMAND runs
///           windows   target [TITLE]  send window commands to another window   tab N  a Settings pane
///           size W H   appearance dark|light|auto   mini front|back|off  (none: miniaturize)
///           looks active  every window draws as if it were in front, until the app quits: pictures as people see them, without the screen
/// Events:   click X Y [COUNT]   move X Y   scroll DY   key CHARS|return|esc|tab|space|delete|left|right|up|down [cmd,shift,opt,ctrl]
///           menu X Y [TITLE]  the items a right click would show, presenting nothing; TITLE runs one (only local ones: a card's menu can write to the account)
///           frontmost on|off  hover as if the app were in front   warp X Y  the real pointer, which takes the screen
/// Pages:    page ROUTE   route   back   forward   search WORDS   playlist ID [TITLE]   channel ID   channeltab TAB [ORDER]   refresh
///           select [ID]   playcard ID   cardframe   queue|palette [off]   settings [TAB]   fakeError [TEXT]
///           signin [again|off|google|page PATH]
///           description more|less   comments [open|sort N|replies ROW|more ROW]   netlog  what was asked of the network
/// Player:   state  (everything worth asserting, title last)   open ID   seek S   toggle   stop   fs   controls [hide|hold]   enqueue ID
///           audio on|off   captions [select ID|off]   quality [HEIGHT]   seekable   floating open|close|return|hover|corner|tuck|untuck|dodge
///           hover ID   hoverend ID   previewstate   motionids [N]   lookahead ID   playhover ID  (scripts/bench-motion.py)
/// Timing:   frames SECONDS [LABEL]   scrollbench SECONDS SPEED   redraws [reset]   cards  (that the page being timed is a drawn feed)
/// `--sample-account`: a signed-in library with nobody's account behind it, for looking at and timing made-up data.
struct SampleAccount: LibraryAccount {
    var signedIn: Bool? { true }
    var key: String? { "sample" }
    var fingerprint: String? { "sample" }
    func setWatchLater(videoID: String, saved: Bool) async throws { throw AppFailure(message: "The sample account can’t be changed.") }
    func changeSubscription(channelID: String, subscribe: Bool) async throws { throw AppFailure(message: "The sample account can’t be changed.") }
}

@MainActor
enum DevHarness {
    static var dispatchedInput: NSEvent?
    /// Lets hover behaviour run in a background development window (`frontmost on`), so it can be measured without focus.
    static var pretendFrontmost = false
    static let hoverNotification = Notification.Name("FeatherTube.devHover")
    /// `description more|less`: the watch page's description unfolded or folded, as its Show more / Show less would.
    static let descriptionNotification = Notification.Name("FeatherTube.devDescription")
    static let channelTabNotification = Notification.Name("FeatherTube.devChannelTab")
    /// `comments open|sort N|replies ROW|more ROW`: what the comment section's own controls do; `comments` alone describes it.
    static let commentsNotification = Notification.Name("FeatherTube.devComments")
    static var hoverStartedAt: TimeInterval?
    static var commands: [String: ([String]) -> String] = [:]
    /// While the full-screen window is up, `controls` drives its controls instead of the inline stage's.
    static var fullScreenControls: (([String]) -> String)?
    static var bodies = 0
    /// Body evaluations by view since the last `redraws reset` (the measure of what a library change redraws). Counted views
    /// call `drew`; cards and rows add up across every instance.
    static var redraws: [String: Int] = [:]
    static func drew(_ view: String) { redraws[view, default: 0] += 1 }
    private static var fifoPath = ""
    /// `target TITLE` sends the window commands below to that window instead of the main one; `target` alone goes back.
    private static var targetTitle: String?
    static func cpuSeconds() -> Double {
        var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }
    private static func largestScrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        var best = view as? NSScrollView
        func height(_ scroll: NSScrollView?) -> CGFloat { scroll?.documentView?.frame.height ?? 0 }
        func visible(_ scroll: NSScrollView) -> Bool { !scroll.isHiddenOrHasHiddenAncestor && scroll.alphaValue > 0 && scroll.frame.width > 300 }
        for child in view.subviews {
            if let found = largestScrollView(in: child), visible(found), height(found) > height(best) { best = found }
        }
        return best
    }
    private typealias WindowImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    private static let windowImage: WindowImage? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        return unsafeBitCast(symbol, to: WindowImage.self)
    }()

    static func start() {
        guard let value = CommandLine.arguments.first(where: { $0.hasPrefix("--dev-fifo=") }) else { return }
        let path = String(value.dropFirst("--dev-fifo=".count))
        fifoPath = path
        unlink(path); mkfifo(path, 0o600)
        Thread.detachNewThread {
            while true {
                guard let handle = fopen(path, "r") else { return }
                var buffer = [CChar](repeating: 0, count: 4096)
                while fgets(&buffer, 4096, handle) != nil {
                    let line = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            let reply = run(line)
                            DevHarness.reply("\(line) => \(reply)")
                        }
                    }
                }
                fclose(handle)
            }
        }
    }

    static func reply(_ line: String) {
        if let out = fopen(fifoPath + ".out", "a") { fputs(line + "\n", out); fclose(out) }
    }

    private static var mainWindow: NSWindow? {
        if targetTitle == "#", let window = NSApp.windows.filter(\.isVisible).last { return window }
        if let targetTitle, let window = NSApp.windows.first(where: { $0.isVisible && $0.title.contains(targetTitle) }) { return window }
        return MainWindow.window ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
    }

    private static func runDuringBurst(_ command: String) {
        guard !command.isEmpty else { return }
        let answer = run(command)
        reply("burst ran \(command) => \(answer)")
    }

    private static func run(_ line: String) -> String {
        let parts = line.split(separator: " ").map(String.init)
        guard let name = parts.first else { return "empty" }
        let args = Array(parts.dropFirst())
        if let custom = commands[name] { return custom(args) }
        if name == "windows" {
            return "\(NSApp.windows.count) total: " + NSApp.windows.map { "\($0.title)|\($0.identifier?.rawValue ?? "")|\(Int($0.frame.width))x\(Int($0.frame.height))|visible=\($0.isVisible)|key=\($0.isKeyWindow)" }.joined(separator: "; ")
        }
        if name == "target" { targetTitle = args.isEmpty ? nil : args.joined(separator: " "); return mainWindow?.title ?? "no window" }
        if name == "tab" {
            // tab N: a Settings pane by toolbar position; clicks don't reach a background window's toolbar.
            guard let toolbar = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("Settings") == true })?.toolbar else { return "no settings window" }
            let items = toolbar.items.filter { $0.action != nil }
            guard let index = args.first.flatMap(Int.init), items.indices.contains(index) else { return "\(items.count) tabs" }
            NSApp.sendAction(items[index].action!, to: items[index].target, from: items[index]); return "ok"
        }
        guard let window = mainWindow else { return "no window" }
        func point(_ x: String, _ y: String) -> NSPoint {
            let top = Double(y) ?? 0
            return NSPoint(x: Double(x) ?? 0, y: window.frame.height - top)
        }
        switch name {
        case "looks":
            // AppKit asks these before it draws a control or a material; there's no public way to say yes for a window behind others.
            let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
            for name in ["_hasActiveAppearance", "_hasActiveAppearanceIgnoringKeyFocus", "_hasActiveControls", "_hasKeyAppearance", "_hasMainAppearance", "hasKeyAppearance", "hasMainAppearance"] {
                class_getInstanceMethod(NSWindow.self, NSSelectorFromString(name)).map { _ = method_setImplementation($0, imp_implementationWithBlock(yes)) }
            }
            for name in ["acquireKeyAppearance", "acquireMainAppearance"].map(NSSelectorFromString) where window.responds(to: name) { window.perform(name) }
            func redraw(_ view: NSView) { view.needsDisplay = true; view.subviews.forEach(redraw) }
            window.contentView?.superview.map(redraw)
            return "ok"
        case "frontmost":
            pretendFrontmost = args.first == "on"
            // Work that waits for activation (look-ahead) starts as it would on coming forward.
            if pretendFrontmost { NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp) }
            return "ok \(pretendFrontmost)"
        case "shot":
            guard args.count >= 1 else { return "path?" }
            // shot PATH # captures the newest visible window: a popover or sheet, which have no title.
            let target = args.count > 1 && args[1] == "#" ? NSApp.windows.filter(\.isVisible).last ?? window : args.count > 1 ? NSApp.windows.first { $0.title.contains(args[1...].joined(separator: " ")) && $0.isVisible } ?? window : window
            // kCGWindowListOptionIncludingWindow = 8; imageOptions: boundsIgnoreFraming 1 | bestResolution 8
            // A status item's window can have no window-server number yet; UInt32 of it would trap.
            guard target.windowNumber > 0, let image = windowImage?(.null, 8, UInt32(target.windowNumber), 1 | 8)?.takeRetainedValue() else { return "capture failed" }
            let rep = NSBitmapImageRep(cgImage: image)
            guard let data = rep.representation(using: .png, properties: [:]) else { return "encode failed" }
            do { try data.write(to: URL(fileURLWithPath: args[0])); return "ok \(image.width)x\(image.height)" } catch { return error.localizedDescription }
        case "burst":
            // burst DIR COUNT INTERVAL_MS [COMMAND...]: window images to DIR/NNN.png, with the command run just after the first.
            guard args.count >= 3, let count = Int(args[1]), let interval = Double(args[2]), let image = windowImage else { return "dir count ms [command]?" }
            let command = args.dropFirst(3).joined(separator: " ")
            WindowBurst.run(window: UInt32(window.windowNumber), directory: args[0], count: count, interval: interval / 1000, capture: { number in
                image(.null, 8, number, 1 | 8)?.takeRetainedValue()
            }, began: { runDuringBurst(command) }, finish: { reply("burst => \($0)") })
            return "started"
        case "click":
            guard args.count >= 2 else { return "x y?" }
            let location = point(args[0], args[1]), count = args.count > 2 ? Int(args[2]) ?? 1 : 1
            for clicks in 1...count {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseDown ? 1 : 0) {
                        dispatchedInput = event
                        defer { dispatchedInput = nil }
                        window.sendEvent(event)
                    }
                }
            }
            return "ok"
        case "menu":
            // menu X Y: what a right click there would show, asked of the views under it with `menu(for:)`. Nothing is presented, so
            // this can't enter menu tracking and block the main thread, and nothing in the menu runs. Not the same as a real right click.
            guard args.count >= 2, let frame = window.contentView?.superview,
                  let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point(args[0], args[1]), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
                  var view = frame.hitTest(frame.convert(event.locationInWindow, from: nil)) else { return "no view there" }
            func describe(_ menu: NSMenu) -> String {
                menu.update()
                return menu.items.map { item in
                    if item.isSeparatorItem { return "—" }
                    let state = (item.isEnabled ? "" : " (disabled)") + (item.state == .on ? " (on)" : "")
                    return item.title + state + (item.submenu.map { " [" + describe($0) + "]" } ?? "")
                }.joined(separator: " | ")
            }
            var depth = 0, asked = String(describing: type(of: view)).prefix(50)
            while true {
                if let menu = view.menu(for: event) {
                    // menu X Y TITLE… also runs that item. Only for local ones: a card's menu can write to the account.
                    let title = args.dropFirst(2).joined(separator: " ")
                    if !title.isEmpty, let index = menu.items.firstIndex(where: { $0.title == title }) { menu.performActionForItem(at: index); return "ran \(title)" }
                    return "from \(type(of: view)) at depth \(depth), hit \(asked): " + describe(menu)
                }
                guard let up = view.superview else { return "no menu; hit \(asked), \(depth) views asked" }
                view = up; depth += 1
            }
        case "move":
            guard args.count >= 2, let event = NSEvent.mouseEvent(with: .mouseMoved, location: point(args[0], args[1]), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return "x y?" }
            window.sendEvent(event)
            // Tracking areas hear only the real pointer, so a grid that is what's under this point is told itself.
            let views = sequence(first: window.contentView?.hitTest(event.locationInWindow)) { $0?.superview }.prefix { $0 != nil }
            guard let grid = views.lazy.compactMap({ $0 as? GridView }).first else { return "ok" }
            grid.mouseMoved(with: event); return "ok card=\(grid.pointer?.hovered ?? "-")"
        case "key":
            guard let keys = args.first else { return "key?" }
            let named: [String: (UInt16, String)] = ["return": (36, "\r"), "esc": (53, "\u{1B}"), "tab": (48, "\t"), "space": (49, " "), "delete": (51, "\u{7F}"),
                                                     "left": (123, String(UnicodeScalar(NSLeftArrowFunctionKey)!)), "right": (124, String(UnicodeScalar(NSRightArrowFunctionKey)!)),
                                                     "down": (125, String(UnicodeScalar(NSDownArrowFunctionKey)!)), "up": (126, String(UnicodeScalar(NSUpArrowFunctionKey)!))]
            var flags: NSEvent.ModifierFlags = []
            for flag in (args.count > 1 ? args[1] : "").split(separator: ",") {
                switch flag { case "cmd": flags.insert(.command); case "shift": flags.insert(.shift); case "opt": flags.insert(.option); case "ctrl": flags.insert(.control); default: break }
            }
            let (code, characters) = named[keys] ?? (0, keys)
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters.lowercased(), isARepeat: false, keyCode: code) {
                    // An event sent here skips local monitors, so the palette's (ahead of the menus) is asked first, as it would be.
                    if type == .keyDown, PaletteKeys.active?.handle(event) == true { continue }
                    if type == .keyDown, flags.contains(.command), NSApp.mainMenu?.performKeyEquivalent(with: event) == true { continue }
                    NSApp.sendEvent(event)
                }
            }
            return "ok"
        case "scroll":
            guard let delta = args.first.flatMap(Int32.init), let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0) else { return "dy?" }
            cg.location = CGPoint(x: window.frame.midX, y: NSScreen.screens[0].frame.height - window.frame.midY)
            if let event = NSEvent(cgEvent: cg) { window.sendEvent(event) }
            return "ok"
        case "frames":
            // frames SECONDS [LABEL]: main-thread frame pacing from the display link while other commands run.
            guard let view = window.contentView else { return "no view" }
            FrameWatch.run(view, seconds: args.first.flatMap(Double.init) ?? 3) { report in
                reply("frames \(args.dropFirst().first ?? "") => \(report)")
            }
            return "started"
        case "cards":
            var grids: [GridView] = []
            func collect(_ view: NSView) { if let grid = view as? GridView, !grid.isHiddenOrHasHiddenAncestor { grids.append(grid) }; view.subviews.forEach(collect) }
            window.contentView.map(collect)
            guard let grid = grids.max(by: { $0.videos.count < $1.videos.count }) else { return "no grid" }
            let cells = grid.cells.values
            return "videos=\(grid.videos.count) mounted=\(cells.count) worded=\(cells.count { $0.drawn != nil }) pictured=\(cells.count { $0.picture.contents != nil })"
        case "scrollbench":
            // scrollbench SECONDS SPEED: scrolls the page's largest scroll view frame by frame, then reports frame pacing and CPU.
            guard let scroll = largestScrollView(in: window.contentView) else { return "no scroll view" }
            ScrollBenchmark.run(scroll, seconds: args.first.flatMap(Double.init) ?? 6, speed: args.dropFirst().first.flatMap(Double.init) ?? 1800) { report in
                reply("scrollbench => \(report)")
            }
            return "started"
        case "size":
            guard args.count >= 2 else { return "w h?" }
            window.setContentSize(NSSize(width: Double(args[0]) ?? 1200, height: Double(args[1]) ?? 800)); return "ok"
        case "appearance":
            NSApp.appearance = args.first == "dark" ? NSAppearance(named: .darkAqua) : args.first == "light" ? NSAppearance(named: .aqua) : nil
            return "ok"
        default:
            return "unknown command"
        }
    }
}

/// Captures a window at short intervals from a background thread, so the main thread only pays for the window server's
/// copy; images are held and encoded at the end. `times.txt` records completion times
/// in milliseconds, and `capture-windows.txt` brackets each capture on the same clock.
/// `input-ms.txt` records the first playback input timestamp when a burst observes one.
enum WindowBurst {
    nonisolated(unsafe) private static var running = false
    @MainActor private static var inputCaptureStart: TimeInterval?
    @MainActor private static var capturedInputMS: Double?

    @MainActor
    static func recordPlaybackInput(_ timestamp: TimeInterval) {
        guard let inputCaptureStart, capturedInputMS == nil,
              timestamp >= inputCaptureStart else { return }
        capturedInputMS = (timestamp - inputCaptureStart) * 1000
    }

    @MainActor
    static func run(window: UInt32, directory: String, count: Int, interval: Double, capture: @escaping @Sendable (UInt32) -> CGImage?,
                    began: @escaping @MainActor () -> Void, finish: @escaping @MainActor (String) -> Void) {
        guard !running else { return finish("already running") }
        running = true
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let thread = Thread {
            var images: [(started: Double, completed: Double, image: CGImage)] = []
            let start = ProcessInfo.processInfo.systemUptime
            for index in 0..<count {
                let due = start + Double(index) * interval, wait = due - ProcessInfo.processInfo.systemUptime
                if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                let captureStart = (ProcessInfo.processInfo.systemUptime - start) * 1000
                if let image = capture(window) {
                    images.append((captureStart, (ProcessInfo.processInfo.systemUptime - start) * 1000, image))
                }
                if index == 0 {
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            let commandOffset = (ProcessInfo.processInfo.systemUptime - start) * 1000
                            inputCaptureStart = start
                            capturedInputMS = nil
                            began()
                            try? String(format: "%.3f\n", commandOffset).write(toFile: directory + "/command-ms.txt",
                                                                               atomically: true, encoding: .utf8)
                        }
                    }
                }
            }
            var times = ""
            var captureWindows = ""
            for (index, shot) in images.enumerated() {
                let scale = 1400.0 / Double(max(1, shot.image.width))
                let image = scale < 1 ? shrink(shot.image, by: scale) : shot.image
                guard let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { continue }
                try? data.write(to: URL(fileURLWithPath: directory).appendingPathComponent(String(format: "%03d.jpg", index)))
                times += String(format: "%03d %.0f\n", index, shot.completed)
                captureWindows += String(format: "%03d %.3f %.3f\n", index, shot.started, shot.completed)
            }
            try? times.write(toFile: directory + "/times.txt", atomically: true, encoding: .utf8)
            try? captureWindows.write(toFile: directory + "/capture-windows.txt", atomically: true, encoding: .utf8)
            let last = images.last?.completed ?? 0, taken = images.count
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let capturedInputMS {
                        try? String(format: "%.3f\n", capturedInputMS).write(toFile: directory + "/input-ms.txt",
                                                                             atomically: true, encoding: .utf8)
                    } else {
                        try? FileManager.default.removeItem(atPath: directory + "/input-ms.txt")
                    }
                    inputCaptureStart = nil
                    capturedInputMS = nil
                    running = false
                    finish(String(format: "%d images over %.0f ms in %@", taken, last, directory))
                }
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }
    private static func shrink(_ image: CGImage, by scale: Double) -> CGImage {
        let width = Int(Double(image.width) * scale), height = Int(Double(image.height) * scale)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return image }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }
}

/// Records how evenly the display link reached the main thread: a long interval is a hitch in anything SwiftUI drives.
@MainActor
final class FrameWatch: NSObject {
    private static var current: [FrameWatch] = []
    private let seconds: Double, finish: (String) -> Void
    private var link: CADisplayLink?, last: CFTimeInterval = 0, start: CFTimeInterval = 0, intervals: [Double] = [], cpuStart = 0.0
    private init(seconds: Double, finish: @escaping (String) -> Void) { self.seconds = seconds; self.finish = finish }
    static func run(_ view: NSView, seconds: Double, finish: @escaping (String) -> Void) {
        let watch = FrameWatch(seconds: seconds, finish: finish)
        current.append(watch)
        watch.cpuStart = DevHarness.cpuSeconds()
        watch.link = view.displayLink(target: watch, selector: #selector(tick(_:)))
        watch.link?.add(to: .main, forMode: .common)
    }
    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        if start == 0 { start = now; last = now; return }
        intervals.append(now - last); last = now
        guard now - start >= seconds else { return }
        link.invalidate()
        let sorted = intervals.sorted(), expected = link.duration
        let hitches = intervals.filter { $0 > expected * 1.5 }.count
        finish(String(format: "%d frames, frame %.1f ms, p99 %.1f ms, worst %.1f ms, hitches %d, longest three %.0f %.0f %.0f ms, cpu %.0f%%", intervals.count, expected * 1000, sorted[sorted.count * 99 / 100] * 1000, (sorted.last ?? 0) * 1000, hitches,
                      sorted[max(0, sorted.count - 1)] * 1000, sorted[max(0, sorted.count - 2)] * 1000, sorted[max(0, sorted.count - 3)] * 1000, (DevHarness.cpuSeconds() - cpuStart) / (now - start) * 100))
        var at = 0.0, slow: [String] = []
        for interval in intervals { at += interval; if interval > 0.018 { slow.append(String(format: "%.2fs:%.0f", at, interval * 1000)) } }
        finish("slow frames " + slow.joined(separator: " "))
        Self.current.removeAll { $0 === self }
    }
}

/// Drives a scroll view from the display link and records how evenly frames landed.
@MainActor
final class ScrollBenchmark: NSObject {
    private static var current: ScrollBenchmark?
    private let scroll: NSScrollView, seconds: Double, speed: Double, finish: (String) -> Void
    private var link: CADisplayLink?, last: CFTimeInterval = 0, start: CFTimeInterval = 0, cpuStart = 0.0, intervals: [Double] = [], direction = 1.0, target = 0.0, bodiesStart = 0
    private init(_ scroll: NSScrollView, seconds: Double, speed: Double, finish: @escaping (String) -> Void) {
        self.scroll = scroll; self.seconds = seconds; self.speed = speed; self.finish = finish
    }
    static func run(_ scroll: NSScrollView, seconds: Double, speed: Double, finish: @escaping (String) -> Void) {
        let bench = ScrollBenchmark(scroll, seconds: seconds, speed: speed, finish: finish)
        current = bench
        bench.cpuStart = DevHarness.cpuSeconds(); bench.bodiesStart = DevHarness.bodies
        bench.target = scroll.contentView.bounds.origin.y
        bench.link = scroll.displayLink(target: bench, selector: #selector(tick(_:)))
        bench.link?.add(to: .main, forMode: .common)
    }
    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        if start == 0 { start = now; last = now; return }
        intervals.append(now - last)
        let step = (now - last) * speed * direction
        last = now
        let maxY = max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height)
        target += step
        if target >= maxY || target <= 0 { direction = -direction; target = min(maxY, max(0, target)) }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: target))
        scroll.reflectScrolledClipView(scroll.contentView)
        guard now - start >= seconds else { return }
        link.invalidate()
        let sorted = intervals.sorted(), expected = link.duration
        let hitches = intervals.filter { $0 > expected * 1.5 }.count
        finish(String(format: "%d frames in %.1f s, %.1f fps, median %.1f ms, p99 %.1f ms, worst %.1f ms, hitches %d (%.1f%%), cpu %.0f%%, bodies %d, height %.0f",
                      intervals.count, now - start, Double(intervals.count) / (now - start), sorted[sorted.count / 2] * 1000, sorted[sorted.count * 99 / 100] * 1000, (sorted.last ?? 0) * 1000,
                      hitches, Double(hitches) / Double(max(1, intervals.count)) * 100, (DevHarness.cpuSeconds() - cpuStart) / (now - start) * 100, DevHarness.bodies - bodiesStart, scroll.documentView?.frame.height ?? 0))
        Self.current = nil
    }
}

extension DevHarness {
    /// The main window, whichever window `target` points the others at.
    private static var appWindow: NSWindow? { MainWindow.window }

    /// The commands that reach into the app's own state. Called once, at launch.
    static func installCommands(_ app: AppModel) {
        commands["netlog"] = { _ in FeedDiagnostics.summary() }
        commands["refresh"] = { _ in app.library.refreshCurrent(); return "ok" }
        // `redraws [reset]`: the counted views' body evaluations since the last reset, then whether a page request is still running.
        commands["redraws"] = { args in
            if args.first == "reset" { redraws = [:]; return "ok" }
            return redraws.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ") + " | busy=\(app.library.devBusy)"
        }
        let library = app.library, playback = app.playback
        // `page ROUTE`: an old page name or key (`latest`, `watchLater`, `UC…`, `playlist:PL…`) as before, or any
        // route's text form (`channel:UC…?tab=live`, `search?q=words&uploaded=week`, `watch:ID?t=42`) or YouTube link, opened with its details.
        DevHarness.commands["page"] = { args in
            let text = args.joined(separator: " ")
            guard !text.isEmpty else { app.navigator.selectPage(.latest); return "ok" }
            // An old page key goes as it always did, as the sidebar goes (a channel by its ID alone).
            if let page = Route(pageKey: text) { app.navigator.selectPage(page); return "ok" }
            guard let route = Route(text) ?? Route(youTubeLink: text) else { return "unknown route \(text)" }
            app.open(route)
            return "ok"
        }
        // `route`: where the window is, as a route's text form, and what Back and Forward hold.
        DevHarness.commands["route"] = { _ in
            "route=\(app.library.selection) search=\(app.library.searchQuery.isEmpty ? "-" : app.library.searchQuery) back=\(app.navigator.history.back.map(\.route.description).joined(separator: ",")) forward=\(app.navigator.history.forward.map(\.route.description).joined(separator: ","))"
        }
        DevHarness.commands["back"] = { _ in app.goBack(); return "ok selection=\(app.library.selectedPage) back=\(app.navigator.history.back.count) forward=\(app.navigator.history.forward.count)" }
        DevHarness.commands["forward"] = { _ in app.goForward(); return "ok selection=\(app.library.selectedPage) back=\(app.navigator.history.back.count) forward=\(app.navigator.history.forward.count)" }
        DevHarness.commands["channel"] = { args in app.navigator.browseChannel(Channel(id: args.first ?? "", title: "")); return "ok" }
        DevHarness.commands["warp"] = { args in
            guard args.count == 2, let x = Double(args[0]), let y = Double(args[1]), let window = appWindow, let screen = NSScreen.screens.first else { return "x y?" }
            let point = CGPoint(x: window.frame.minX + x, y: screen.frame.height - window.frame.maxY + y)
            CGWarpMouseCursorPosition(point)
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
            return "ok key=\(window.isKeyWindow)"
        }
        DevHarness.commands["mini"] = { args in
            guard let window = appWindow else { return "no window" }
            if args.first == "front" { window.orderFrontRegardless() } else if args.first == "back" { window.orderBack(nil) } else if args.first == "off" { window.deminiaturize(nil) } else { window.miniaturize(nil) }
            return "ok occlusion=\(window.occlusionState.contains(.visible)) mini=\(window.isMiniaturized)"
        }
        DevHarness.commands["search"] = { args in app.library.search(query: args.joined(separator: " ")); return "ok" }
        DevHarness.commands["open"] = { args in playback.open(args.first ?? ""); return "ok" }
        DevHarness.commands["hover"] = { args in
            DevHarness.hoverStartedAt = ProcessInfo.processInfo.systemUptime
            NotificationCenter.default.post(name: DevHarness.hoverNotification, object: (args.first ?? "", true)); return "ok"
        }
        DevHarness.commands["hoverend"] = { args in
            NotificationCenter.default.post(name: DevHarness.hoverNotification, object: (args.first ?? "", false)); return "ok"
        }
        DevHarness.commands["previewstate"] = { _ in
            let preview = app.hoverPreview, player = preview.player
            let since = DevHarness.hoverStartedAt.map { ProcessInfo.processInfo.systemUptime - $0 } ?? -1
            return String(format: "owner=%@ shown=\(preview.revealed) player=%@ t=%.2f rate=%.1f since_hover=%.2f last_end=%@", preview.owner == nil ? "none" : "set",
                          player == nil ? "none" : "set", player?.currentTime().seconds ?? -1, player?.rate ?? 0, since, preview.lastEnd)
        }
        DevHarness.commands["seek"] = { args in playback.seek(to: Double(args.first ?? "") ?? 0); return "ok" }
        DevHarness.commands["toggle"] = { _ in playback.togglePlayback(); return "wants=\(playback.wantsToPlay)" }
        DevHarness.commands["audio"] = { args in
            playback.setAudioOnly(args.first == "on")
            return "wanted=\(playback.audioOnly)"
        }
        // `captions [select ID|off]`: what's showing, after choosing a track.
        DevHarness.commands["captions"] = { args in
            let captions = playback.captions
            if args.first == "select" { captions.select(args.dropFirst().first.flatMap { $0 == "off" ? nil : $0 }) }
            return "selected=\(captions.selected ?? "-") tracks=\(captions.tracks.map(\.id)) audio=\(playback.audioChoices.map(\.label)) playingAudio=\(playback.playingAudioID ?? "-") text=\((captions.text ?? "-").replacingOccurrences(of: "\n", with: " ")) onItem=\(playback.player.currentItem?.currentMediaSelection.debugDescription.contains("legible") == true)"
        }
        DevHarness.commands["quality"] = { args in
            if let height = args.first.flatMap(Int.init) { playback.setQuality(height == 0 ? nil : height) }
            return "override=\(playback.qualityOverride ?? 0) tiers=\(playback.qualityTiers) playing=\(playback.playingTier ?? 0) variants=\(playback.adaptiveVariantCount) premiumTiers=\(playback.premiumTiers.sorted()) playingPremium=\(playback.playingPremium) premium=\(playback.premiumSummary ?? "-") held=\(playback.frameHeld) switching=\(playback.switchingQuality)"
        }
        // A video already listed somewhere keeps its length and date; anything else goes in as a bare ID.
        DevHarness.commands["enqueue"] = { args in
            let id = args.first ?? ""
            let known = app.loadedVideos.first { $0.id == id } ?? app.library.videos.first { $0.id == id }
            app.edits.enqueue([known ?? FeedVideo(id: id, title: id, channelID: "", channelTitle: "", duration: nil, timestamp: nil)])
            return "\(app.playbackLibrary.queue.count)"
        }
        DevHarness.commands["channeltab"] = { args in
            NotificationCenter.default.post(name: DevHarness.channelTabNotification, object: args.isEmpty ? "videos" : args.joined(separator: " "))
            let library = app.library, id = library.selectedPage
            @MainActor func count(_ list: Page) -> Int { list.read == nil ? -1 : list.videos.count }
            let sorted = ChannelSort.allCases.dropFirst().map { "\($0.rawValue)=\(count(library.channelPages.uploads(of: id, by: $0)))" }
            return "ok streams=\(count(library.channelPages.streams(of: id))) playlists=\(library.channelPages.playlists.values[id]?.count ?? -1) about=\(library.channelPages.about.values[id] != nil)"
                + " \(sorted.joined(separator: " ")) banner=\(library.header(forChannelID: id)?.bannerAspect != nil)"
                + " loading=\(library.channelPages.streams(of: id).refreshing || library.channelPages.playlists.loading.contains(id) || library.channelPages.about.loading.contains(id) || ChannelSort.allCases.contains { library.channelPages.uploads(of: id, by: $0).refreshing })"
        }
        // `seekable`: the item's seekable and loaded ranges, duration and playhead (a live stream's window).
        DevHarness.commands["seekable"] = { _ in
            guard let item = playback.player.currentItem else { return "no item" }
            func text(_ ranges: [NSValue]) -> String { ranges.map { let r = $0.timeRangeValue; return String(format: "%.1f+%.1f", r.start.seconds, r.duration.seconds) }.joined(separator: ",") }
            return String(format: "seekable=%@ loaded=%@ duration=%.1f time=%.1f date=%@", text(item.seekableTimeRanges), text(item.loadedTimeRanges),
                          item.duration.seconds, item.currentTime().seconds, item.currentDate().map { "\($0)" } ?? "-")
        }
        DevHarness.commands["description"] = { args in
            NotificationCenter.default.post(name: DevHarness.descriptionNotification, object: args.first != "less")
            return "ok"
        }
        #if DEV_HARNESS
        DevHarness.commands["comments"] = { args in
            if !args.isEmpty { NotificationCenter.default.post(name: DevHarness.commentsNotification, object: args) }
            return CommentsModel.shown?.devSummary ?? "no comments model"
        }
        #endif
        DevHarness.commands["fs"] = { _ in playback.toggleFullScreen(); return "ok" }
        // `settings [playback|channels|data|account]`: the Settings window on that tab, as the app menu's Settings… opens it.
        DevHarness.commands["settings"] = { args in
            if let tab = args.first.flatMap(SettingsView.Tab.init(rawValue:)) { UserDefaults.standard.set(tab.rawValue, forKey: SettingsView.tabKey) }
            guard let menu = NSApp.mainMenu?.items.first?.submenu, let index = menu.items.firstIndex(where: { $0.keyEquivalent == "," }) else { return "no Settings item" }
            menu.performActionForItem(at: index)
            return "ok"
        }
        DevHarness.commands["state"] = { _ in
            let player = playback.player, item = player.currentItem, id = playback.currentVideo?.id ?? ""
            let tracks = item?.tracks.compactMap { $0.assetTrack?.mediaType.rawValue } ?? []
            return "phase=\(playback.phase) t=\(String(format: "%.2f", player.currentTime().seconds)) item=\(item?.duration.seconds ?? -1) rate=\(player.rate) first=\(playback.hasFirstFrame) attached=\(playback.surfaces.layerAttached) showing=\(playback.showingPlayer) fs=\(playback.fullScreenMode) windowShown=\(playback.playerWindowVisible) occluded=\(appWindow.map { !$0.occlusionState.contains(.visible) } ?? true) size=\(item?.presentationSize ?? .zero) tracks=\(tracks) audioOnly=\(playback.audioOnlyInstalled) sleep=\(player.preventsDisplaySleepDuringVideoPlayback) helpers=\(Resolver.outstandingHelpers) watched=\(app.playbackLibrary.isWatched(id)) notice=\(playback.skippedSponsor ? playback.skippedLabel : "-") queue=\(app.playbackLibrary.queue.count) next=\(app.playbackLibrary.nextVideo?.id ?? "-") responder=\(appWindow?.firstResponder.map { String(describing: type(of: $0)) } ?? "none") err=\(playback.error ?? "-") resumed=\(playback.resumedAt.map { String(Int($0)) } ?? "-")\(playback.resumedFromAccount ? "(account)" : "") rate=\(playback.playbackRate) title=\(playback.currentVideo?.title ?? "-")"
        }
        // For scripts/bench-players.py: what AVPlayer counted for this item so far, and the size it plays at.
        DevHarness.commands["playbackstats"] = { _ in
            let player = playback.player, size = player.currentItem?.presentationSize ?? .zero
            Task {
                let events = await player.currentItem?.accessLogEvents() ?? []
                let dropped = events.reduce(0) { $0 + max(0, $1.numberOfDroppedVideoFrames) }
                reply("playbackstats => dropped=\(dropped) width=\(Int(size.width)) height=\(Int(size.height)) t=\(player.currentTime().seconds) rate=\(player.rate)")
            }
            return "started"
        }
        // Open what a pointer or a keystroke would, without taking focus.
        DevHarness.commands["select"] = { args in app.keyboardActive = args.first != nil; app.keyboardSelection = args.first; return "ok" }
        DevHarness.commands["queue"] = { args in app.showingQueue = args.first != "off"; return "ok" }
        // `menus Playback`: a menu's items as macOS has them, with their keys, checkmarks and whether they're enabled.
        DevHarness.commands["menus"] = { args in
            guard let menu = NSApp.mainMenu?.items.first(where: { $0.title == args.first })?.submenu else { return "no such menu" }
            menu.delegate?.menuNeedsUpdate?(menu); menu.delegate?.menuWillOpen?(menu); menu.update()   // as opening it does
            return menu.items.filter { !$0.isSeparatorItem }.map { item in
                let shift = item.keyEquivalentModifierMask.contains(.shift) ? "shift-" : "", option = item.keyEquivalentModifierMask.contains(.option) ? "opt-" : ""
                return "\(item.state == .on ? "✓" : "")\(item.title)\(item.keyEquivalent.isEmpty ? "" : " [\(option)\(shift)\(item.keyEquivalent)]")\(item.isEnabled ? "" : " (off)")"
            }.joined(separator: " | ")
        }
        // `signin [again|off|google|page PATH]`: the sign-in's steps. `google` loads Google's real page, which `page` draws to a file even behind other windows.
        DevHarness.commands["signin"] = { args in
            let flow = app.session.signIn
            switch args.first {
            case "off": flow.dismiss()
            case "google": flow.signInWithGoogle()
            case "page":
                guard let page = flow.google, let path = args.dropFirst().first else { return "no page" }
                page.view.takeSnapshot(with: nil) { image, _ in
                    let data = image?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
                    try? data?.write(to: URL(filePath: path))
                }
                return "\(page.places.map(\.rawValue).joined(separator: ", ")) at \(page.host), \(page.view.window?.firstResponder === page.view ? "has" : "without") the keys"
            case "again": app.session.openSignIn()
            default: flow.begin()
            }
            return "\(flow.step)".prefix(120) + ""
        }
        // `palette [off]`: open or close it.
        DevHarness.commands["palette"] = { args in
            app.showingPalette = args.first != "off"; return "ok"
        }
        DevHarness.commands["playlist"] = { args in app.navigator.openPlaylist(Playlist(id: args.first ?? "", title: args.dropFirst().joined(separator: " "))); return "ok" }
        DevHarness.commands["fakeError"] = { args in library.devSetPageError(args.isEmpty ? nil : args.joined(separator: " ")); return "ok" }
        // Where the real card is, while hovered or selected: resting cards have no menu, only the one laid over them.
        DevHarness.commands["cardframe"] = { _ in
            [app.hoveredCard, app.keyboardSelection].compactMap { $0 }.compactMap { id in
                app.hero.cardFrame?(id).map { "\(id) \(Int($0.midX)) \(Int($0.midY))" }
            }.joined(separator: ", ")
        }
        // What Return on a selected card does, hero and all; `select ID` first gives the hero its source frame.
        DevHarness.commands["playcard"] = { args in
            guard let video = app.loadedVideos.first(where: { $0.id == args.first }) else { return "not loaded" }
            let hero = app.hero.cardFrame?(video.id) != nil
            app.play(video); return "ok hero=\(hero)"
        }
        // scripts/bench-motion.py: Latest's playable videos (not live, members-only or unknown length), each with c when its
        // stream is cached and u when it isn't; `stop` closes the player, as if nothing had been opened.
        DevHarness.commands["motionids"] = { args in
            let videos = app.library.videos.filter { $0.live != true && $0.membersOnly != true && ($0.duration ?? 0) > 90 }
            return videos.prefix(Int(args.first ?? "") ?? 40).map { video in
                let key = Resolver.playbackCacheKey(video.url, height: playback.maxHeight, av1: playback.allowsAV1(video.url))
                return video.id + (Resolver.cachedPlayback(key) == nil ? ":u" : ":c")
            }.joined(separator: " ")
        }
        DevHarness.commands["stop"] = { _ in playback.stop(); return "ok" }
        // Resolves as look-ahead does: the stream only, outside the hover budget of six a minute.
        DevHarness.commands["lookahead"] = { args in
            let url = FeedVideo(id: args.first ?? "", title: "", channelID: "", channelTitle: "", duration: nil, timestamp: nil).url
            Task { _ = try? await PlaybackPrefetch.resolveSubscription(url, height: playback.maxHeight, av1: playback.allowsAV1(url)) }
            return "ok"
        }
        // What a click on a hovered card does once its preview plays: the preview hands its position (and picture) to the
        // watch page, and the card then ends its hover work.
        DevHarness.commands["playhover"] = { args in
            guard let video = app.loadedVideos.first(where: { $0.id == args.first }) else { return "not loaded" }
            let owner = app.hoverPreview.owner, revealed = app.hoverPreview.revealed, hero = app.hero.cardFrame?(video.id) != nil
            app.play(video, previewOwner: owner, fromFeedCard: true)
            if let owner { app.hoverPreview.stop(owner: owner) }
            return "ok owner=\(owner != nil) revealed=\(revealed) hero=\(hero)"
        }
    }
}
#endif
