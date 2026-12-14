// Only the signed guest LaunchAgent enters the desktop path below.
import Foundation

let intended = "subaud-start/start"
struct Pins: Codable, Equatable {
    let revision, starter, tool: String
    var build: String
    let setup: String
}
struct Routes: Decodable {
    let provider, page: String

    func valid() -> Bool {
        guard let auth = URLComponents(string: provider), auth.scheme == "https",
              let host = auth.host, host.contains("."), !host.hasSuffix(".localhost"), !host.hasPrefix("127."),
              let local = URLComponents(string: page), ["http", "https"].contains(local.scheme ?? ""),
              ["127.0.0.1", "localhost", "[::1]"].contains(local.host ?? ""), provider != page else { return false }
        for route in [auth, local] {
            guard route.user == nil, route.password == nil, route.query == nil, route.fragment == nil,
                  route.host?.isEmpty == false, route.path.hasPrefix("/") else { return false }
        }
        return true
    }

    // Compare the entire origin and encoded path. Never serialize browser URLs.
    func matches(_ url: String?, _ expected: String) -> Bool {
        guard valid(), let url, var parts = URLComponents(string: url),
              parts.user == nil, parts.password == nil else { return false }
        parts.query = nil
        parts.fragment = nil
        return parts.string == expected
    }
}
enum Scene: Hashable {
    case terminalOpening, pageOpening, terminal, page, setup, dialog(Int), prompt(Int)
    var label: String {
        switch self {
        case .setup: return "terminal-setup"
        case .terminalOpening: return "ghostty-opening"
        case .pageOpening: return "browser-opening"
        case .terminal: return "ghostty-agent"
        case .page: return "session-page"
        case .dialog(let index): return "dialog-\(index)"
        case .prompt(let index): return "prompt-\(index)"
        }
    }
}

// Only frames actually accepted by the encoder count. A gap ends a run;
// neither a long hold nor a few widely separated samples prove an interval.
// A held dialog's press needs setup's line seen first, and Return in the
// setup Terminal needs every held dialog pressed; Ghostty's opening counts
// only after that Return.
struct SequenceProof {
    private let required: Set<Scene>
    private let held: Set<Int>
    private var seen = Set<Scene>()
    private var actions = Set<Scene>()
    private var lineSeen = false
    private var active: Scene?
    private var first = 0.0, last = -1.0
    private var count = 0
    private(set) var valid = true
    init(dialogs: Int, prompts: Int, held: Set<Int> = []) {
        self.held = held
        required = Set((0..<dialogs).map(Scene.dialog) + (0..<prompts).map(Scene.prompt) + (held.isEmpty ? [] : [.setup]))
        if !held.allSatisfy((0..<dialogs).contains) { valid = false }
    }
    mutating func line() {
        if held.isEmpty { valid = false }
        lineSeen = true
    }
    mutating func gap() { active = nil }
    mutating func frame(_ scene: Scene, at time: Double) {
        if time <= last { valid = false }
        if scene != active || time - last > 0.5 {
            first = time
            count = 0
        }
        active = scene
        last = time
        count += 1
        let answered = held.isEmpty || actions.contains(.setup)
        if (scene == .terminalOpening && answered || scene == .pageOpening) && count >= 2 && last - first >= 0.08 {
            seen.insert(scene)
        }
        if ready(scene) {
            if scene == .terminal && seen.contains(.terminalOpening) { seen.insert(scene) }
            if scene == .page && seen.contains(.pageOpening) { seen.insert(scene) }
        }
    }
    func ready(_ scene: Scene) -> Bool {
        active == scene && count >= 4 && last - first >= 0.45
    }
    mutating func action(_ scene: Scene, at time: Double) {
        if !ready(scene) || time < last || time - last > 0.5 || !actions.insert(scene).inserted { valid = false }
        if case .dialog(let index) = scene, held.contains(index), !lineSeen { valid = false }
        if scene == .setup && (held.isEmpty || !held.allSatisfy({ actions.contains(.dialog($0)) })) { valid = false }
        last = time
        gap()
    }
    var complete: Bool {
        valid && required == actions && seen.contains(.terminal) && seen.contains(.page)
    }
}
// The delayed story: setup's line once Chrome's prompt timed out, and how
// long (seconds) a held dialog may wait for it.
let setupLine = "Finish Chrome's prompts, then press Return to open the session."
let holdLimit = 600.0
func validHold(_ seconds: Double?) -> Bool {
    guard let seconds else { return true }
    return seconds.isFinite && seconds > 0 && seconds <= holdLimit
}
enum Hold: Equatable { case wait, press, expired }
// A dialog with no hold is pressed at once. A held one waits until setup's
// line is Terminal's last line, then Return is owed in Terminal, within the
// same bound. Running out of either fails the story.
struct HoldClock {
    private var pending: [Int: (since: Double, hold: Double)] = [:]
    private var owed: (since: Double, hold: Double)?
    private var done = Set<Int>()
    private(set) var answered = false
    // A dialog not yet held or pressed; one pressed is never held again.
    func fresh(_ index: Int) -> Bool { pending[index] == nil && !done.contains(index) }
    mutating func dialog(_ index: Int, hold: Double?, now: Double, line: String?) -> Hold {
        guard let hold, !done.contains(index) else { return .press }
        let since = pending[index]?.since ?? now
        pending[index] = (since, hold)
        if line == setupLine { return .press }
        return now - since > hold ? .expired : .wait
    }
    mutating func pressed(_ index: Int, now: Double) {
        done.insert(index)
        if let held = pending.removeValue(forKey: index) { owed = (now, held.hold) }
    }
    var owing: Bool { owed != nil }
    func answer(now: Double, line: String?) -> Hold {
        guard let owed else { return .wait }
        if line == setupLine { return .press }
        return now - owed.since > owed.hold ? .expired : .wait
    }
    mutating func returned() {
        if owed != nil { owed = nil; answered = true }
    }
    func overdue(_ now: Double) -> Bool {
        pending.values.contains { now - $0.since > $0.hold } || owed.map { now - $0.since > $0.hold } == true
    }
}
// The file Terminal opens for the delayed story: setup's environment is
// built from nothing, as the hidden story's Process sets it, with no walk
// marker in it. Its exit status is left for the helper in raw/.
func setupCommand(root: String, home: String, marker: String) -> String {
    func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    return """
    #!/bin/sh
    cd \(quote(root)) || exit 1
    printf '%s\\n' "$$" > raw/terminal.pid
    printf '\\033]0;%s\\007' 'subaud setup'
    /usr/bin/env -i HOME=\(quote(home)) USER=walk LOGNAME=walk SHELL=/bin/zsh PATH=/usr/bin:/bin:/usr/sbin:/sbin \
     TERM=xterm-256color WALK_GUEST_RUN=\(quote(root)) WALK_GUEST_MARKER=\(quote(marker)) /bin/sh guest.sh record-delayed
    printf '%s\\n' "$?" > raw/terminal.part && mv raw/terminal.part raw/terminal.exit

    """
}
struct Observation {
    var terminal, page, loadedSession, destination: String?
    var candidate: Pins
    var video: Bool
    var sequence: SequenceProof
    func verdict(_ routes: Routes, _ pins: Pins) -> String? {
        guard terminal == intended, loadedSession == intended,
              routes.matches(page, routes.page), routes.matches(destination, routes.provider),
              candidate == pins, video, sequence.complete else { return nil }
        return "Sign-in reached, completion not tested."
    }
}

#if !SYNTHETIC
import AppKit
import ApplicationServices
import AVFoundation
import CryptoKit
import ScreenCaptureKit

private let fm = FileManager.default
private let home = fm.homeDirectoryForCurrentUser
private let control = home.appendingPathComponent(".walk-control")
private let config = URL(fileURLWithPath: "/usr/local/etc/walk", isDirectory: true)
private enum Blocked: Error { case incomplete }
private func check(_ ok: Bool) throws { if !ok { throw Blocked.incomplete } }
private func text(_ url: URL) throws -> String {
    try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .newlines)
}
private func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
private func hashFile(_ file: URL) throws -> String { digest(try Data(contentsOf: file)) }
private func exact(_ value: String, _ pattern: String) -> Bool {
    value.range(of: "^(?:" + pattern + ")$", options: .regularExpression) != nil
}
private struct View: Decodable {
    let x, y, width, height: Int
    let hashes: [String]
}
private struct Opening: Decodable { let title: String; let view: View }
private struct Dialog: Decodable {
    let bundle, title, button: String
    let view: View
    let hold: Double?
}
private let setupApp = "com.apple.Terminal"
private struct Policy: Decodable {
    let routes: Routes
    let browser, terminalTitle, agentPrompt: String
    let returns: [String]
    let dialogs: [Dialog]
    let promptViews: [View]
    let terminalOpening, pageOpening: Opening
    let terminalView, pageView: View
    // The delayed story's Terminal window, showing setup's line.
    let setupTerminal: Opening?

    var held: Set<Int> { Set(dialogs.indices.filter { dialogs[$0].hold != nil }) }
    func validate(delayed: Bool) throws {
        try check(routes.valid() && !browser.isEmpty && terminalTitle.contains(intended))
        try check(!agentPrompt.isEmpty && !returns.contains("") && !returns.contains(agentPrompt))
        try check(promptViews.count == returns.count && !terminalOpening.title.isEmpty && !pageOpening.title.isEmpty)
        for dialog in dialogs {
            try check(!dialog.bundle.isEmpty && !dialog.title.isEmpty && !dialog.button.isEmpty && validHold(dialog.hold))
        }
        // Only the delayed story has a Terminal line to wait for; it must hold a dialog.
        try check(delayed ? !held.isEmpty && setupTerminal?.title.isEmpty == false : held.isEmpty)
        let views = [terminalOpening.view, pageOpening.view, terminalView, pageView] + promptViews + dialogs.map(\.view) +
            (setupTerminal.map { [$0.view] } ?? [])
        var assigned = Set<String>()
        for view in views {
            try check(view.x >= 0 && view.y >= 0 && view.width > 0 && view.height > 0 && !view.hashes.isEmpty)
            for hash in view.hashes {
                try check(exact(hash, "[a-f0-9]{64}") && assigned.insert(hash).inserted)
            }
        }
    }
}

// A one-shot GUI LaunchAgent, never an SSH-side GUI process. Responses are
// addressed by fresh IDs so a previous probe cannot authorize a new run.
private struct Request: Codable {
    let id, marker: String
    let directory: String?
    let delayed: Bool
}
private func client(_ args: [String]) throws {
    let probe = args == ["probe"]
    let delayed = args.count == 3 && args[2] == "delayed"
    try check(probe || (args.count == 2 || delayed) && args[0] == "submit")
    let marker = try text(config.appendingPathComponent("marker"))
    try check(exact(marker, "[A-Za-z0-9_-]+") && (probe || args[1] == marker))
    let request = Request(id: UUID().uuidString, marker: marker, directory: probe ? nil : fm.currentDirectoryPath,
                          delayed: delayed)
    let reply = control.appendingPathComponent(request.id)
    try JSONEncoder().encode(request).write(to: control.appendingPathComponent("request"), options: .withoutOverwriting)
    let job = Process()
    job.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    job.arguments = ["kickstart", "gui/\(getuid())/tools.subaud.walk-guest"]
    try job.run()
    job.waitUntilExit()
    try check(job.terminationStatus == 0)
    let end = ProcessInfo.processInfo.systemUptime + (probe ? 8 : 1750)
    while !fm.fileExists(atPath: reply.path) {
        try check(ProcessInfo.processInfo.systemUptime < end)
        Thread.sleep(forTimeInterval: 0.1)
    }
    let answer = try text(reply)
    try fm.removeItem(at: reply)
    try check(answer == "ok")
    if probe { print(marker + " ready") }
}

private func desktopReady() throws {
    let console = CGSessionCopyCurrentDictionary() as? [String: Any]
    try check(console?[kCGSessionOnConsoleKey as String] as? Bool == true)
    try check(console?[kCGSessionUserIDKey as String] as? UInt32 == getuid())
    try check(console?["CGSSessionScreenIsLocked"] as? Bool != true)
    try check(CGDisplayIsActive(CGMainDisplayID()) != 0 && AXIsProcessTrusted() && CGPreflightScreenCaptureAccess())
}

private func attr(_ item: AXUIElement, _ name: String) -> CFTypeRef? {
    var result: CFTypeRef?
    guard AXUIElementCopyAttributeValue(item, name as CFString, &result) == .success else { return nil }
    return result
}
private func string(_ item: AXUIElement, _ name: String) -> String? { attr(item, name) as? String }
private func nodes(_ item: AXUIElement, depth: Int = 0) throws -> [AXUIElement] {
    try check(depth < 40)
    var result = [item]
    for child in attr(item, "AXChildren") as? [AXUIElement] ?? [] {
        result += try nodes(child, depth: depth + 1)
        try check(result.count <= 3000)
    }
    return result
}
private func focused(_ app: NSRunningApplication) -> AXUIElement? {
    let element = AXUIElementCreateApplication(app.processIdentifier)
    guard let win = attr(element, "AXFocusedWindow"), CFGetTypeID(win) == AXUIElementGetTypeID() else { return nil }
    return (win as! AXUIElement)
}
private func dialogButton(_ window: AXUIElement, _ bundle: String, _ policy: Policy) throws -> (Int, AXUIElement)? {
    let sheets = attr(window, "AXSheets") as? [AXUIElement] ?? []
    let target = sheets.first ?? window
    guard !sheets.isEmpty || attr(target, "AXModal") as? Bool == true ||
            ["AXDialog", "AXSystemDialog"].contains(string(target, "AXSubrole") ?? "") else { return nil }
    guard sheets.count <= 1, let index = policy.dialogs.firstIndex(where: {
        $0.bundle == bundle && $0.title == string(target, "AXTitle")
    }) else { throw Blocked.incomplete }
    let buttons = try nodes(target).filter {
        string($0, "AXRole") == "AXButton" && string($0, "AXTitle") == policy.dialogs[index].button
    }
    try check(buttons.count == 1)
    return (index, buttons[0])
}

// Only the currently focused, session-bound terminal may receive Return.
private func prompt(_ window: AXUIElement) throws -> String? {
    let areas = try nodes(window).filter { string($0, "AXRole") == "AXTextArea" }
    guard areas.count == 1, let contents = string(areas[0], "AXValue") else { return nil }
    return contents.split(whereSeparator: \.isNewline).last.map { $0.trimmingCharacters(in: .whitespaces) }
}
// Terminal's last non-blank line; read without focusing the window.
private func lastLine(_ window: AXUIElement) throws -> String? {
    let areas = try nodes(window).filter { string($0, "AXRole") == "AXTextArea" }
    guard areas.count == 1, let contents = string(areas[0], "AXValue") else { return nil }
    return contents.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty }
}
private func setupWindow(_ policy: Policy) -> (NSRunningApplication, AXUIElement)? {
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: setupApp)
    guard let title = policy.setupTerminal?.title, apps.count == 1, let app = apps.first else { return nil }
    let windows = (attr(AXUIElementCreateApplication(app.processIdentifier), "AXWindows") as? [AXUIElement] ?? [])
        .filter { string($0, "AXTitle") == title }
    return windows.count == 1 ? (app, windows[0]) : nil
}
private func pressReturn(_ app: NSRunningApplication, _ window: AXUIElement) throws {
    try check(app.isActive && focused(app) == window)
    for down in [true, false] {
        guard let key = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: down) else { throw Blocked.incomplete }
        key.postToPid(app.processIdentifier)
    }
}
private func loaded(_ window: AXUIElement) throws -> (String, Bool)? {
    let pages = try nodes(window).filter { string($0, "AXRole") == "AXWebArea" }
    guard pages.count == 1, let page = pages.first, attr(page, "AXBusy") as? Bool != true,
          attr(page, "AXLoaded") as? Bool == true, let url = attr(page, "AXURL") as? URL else { return nil }
    let labels = try nodes(page).filter { string($0, "AXRole") == "AXStaticText" }
    guard !labels.isEmpty else { return nil }
    return (url.absoluteString, labels.contains { string($0, "AXValue") == intended })
}

// A fresh, window-filtered ScreenCaptureKit frame on every safe polling tick.
// The encoder sees only approved content at its actual guest-display position.
@available(macOS 14.0, *)
private final class Movie {
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    let adaptor: AVAssetWriterInputPixelBufferAdaptor
    let bounds = CGDisplayBounds(CGMainDisplayID())
    let timeline: Timeline
    var proof: SequenceProof
    var clock = HoldClock()
    private var current: Scene?
    private var lastFrame = -1.0
    private var closed = false
    init(_ url: URL, _ timeline: Timeline, _ policy: Policy) throws {
        self.timeline = timeline
        proof = SequenceProof(dialogs: policy.dialogs.count, prompts: policy.returns.count, held: policy.held)
        let width = Int(bounds.width), height = Int(bounds.height)
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                          kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
        try check(writer.canAdd(input))
        writer.add(input)
        try check(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
    }
    private func append(_ image: CGImage?, rect: CGRect, at time: Double) throws {
        guard let pool = adaptor.pixelBufferPool else { throw Blocked.incomplete }
        var optional: CVPixelBuffer?
        try check(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &optional) == kCVReturnSuccess)
        guard let buffer = optional else { throw Blocked.incomplete }
        try check(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
        do {
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            guard let base = CVPixelBufferGetBaseAddress(buffer), let canvas = CGContext(data: base,
                  width: Int(bounds.width), height: Int(bounds.height), bitsPerComponent: 8, bytesPerRow: stride,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { throw Blocked.incomplete }
            memset(base, 0, stride * Int(bounds.height))
            if let image { canvas.draw(image, in: rect) }
        }
        try check(input.isReadyForMoreMediaData && adaptor.append(buffer, withPresentationTime: CMTime(seconds: time, preferredTimescale: 60000)))
    }
    func gap() throws {
        guard current != nil else { return }
        current = nil
        proof.gap()
        try append(nil, rect: .zero, at: min(timeline.elapsed, lastFrame + 0.15))
        try timeline.mark("capture", "gap")
    }
    func frame(_ scene: Scene, _ app: NSRunningApplication, _ window: AXUIElement, _ view: View) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let windows = content.windows.filter { $0.owningApplication?.processID == app.processIdentifier && $0.windowLayer == 0 }
        guard windows.count == 1, let target = windows.first, target.title == string(window, "AXTitle"),
              app.isActive, focused(app) == window, bounds.contains(target.frame) else { throw Blocked.incomplete }
        let options = SCStreamConfiguration()
        options.width = view.width
        options.height = view.height
        options.showsCursor = false
        options.sourceRect = CGRect(x: view.x, y: view.y, width: view.width, height: view.height)
        let local = CGRect(origin: .zero, size: target.frame.size)
        try check(local.contains(options.sourceRect) && options.sourceRect.width >= local.width * 0.75 && options.sourceRect.height >= local.height * 0.5)
        let filter = SCContentFilter(desktopIndependentWindow: target)
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: options)
        let time = timeline.elapsed
        try desktopReady()
        try check(app.isActive && focused(app) == window && CGDisplayBounds(CGMainDisplayID()) == bounds)
        guard image.width == view.width, image.height == view.height,
              let pixels = image.dataProvider?.data, view.hashes.contains(digest(pixels as Data)) else { throw Blocked.incomplete }
        if time - lastFrame > 0.5 { try gap() }
        let changed = current != scene
        let rect = options.sourceRect.offsetBy(dx: target.frame.minX, dy: target.frame.minY)
        let output = CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
        try append(image, rect: output, at: time)
        proof.frame(scene, at: time)
        current = scene
        lastFrame = time
        if changed { try timeline.mark(scene.label, "visible") }
    }
    func beforeAction(_ scene: Scene) throws {
        proof.action(scene, at: timeline.elapsed)
        try check(proof.valid)
        try gap()
    }
    func finish() async throws {
        if !closed {
            closed = true
            guard lastFrame >= 0 else { writer.cancelWriting(); throw Blocked.incomplete }
            try gap()
            input.markAsFinished()
            await writer.finishWriting()
        }
        try check(writer.status == .completed)
    }
}

private struct Identity: Encodable {
    let candidate: Pins
    let versions: [String: String]
    let result: String
}
private func observed(_ root: URL, _ pins: Pins) throws -> (Pins, [String: String]) {
    var versions: [String: String] = [:]
    for row in try text(root.appendingPathComponent("raw/versions")).components(separatedBy: "\n") {
        let fields = row.components(separatedBy: "\t")
        try check(fields.count == 2 && exact(fields[0], "[a-z][a-z0-9-]*"))
        // Export a numeric release only, never a free-form version line.
        guard let range = fields[1].range(of: #"\b[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}\b"#, options: .regularExpression)
        else { throw Blocked.incomplete }
        versions[fields[0]] = String(fields[1][range])
    }
    try check(versions[pins.tool] != nil)
    // guest.sh has checked the running binary's commit and compared its bytes
    // against the archive. Check what setup actually read, and the final checkout.
    let actual = try Pins(revision: pins.revision, starter: text(root.appendingPathComponent("raw/starter")),
                          tool: pins.tool, build: hashFile(root.appendingPathComponent(pins.tool + "_darwin_arm64.tar.gz")),
                          setup: hashFile(root.appendingPathComponent("raw/setup.sh")))
    try check(actual == pins)
    return (actual, versions)
}

private final class Timeline {
    let origin = ProcessInfo.processInfo.systemUptime
    var elapsed: Double { ProcessInfo.processInfo.systemUptime - origin }
    let file: URL
    var rows = ""
    init(_ file: URL) { self.file = file }
    // Keep the shared checks' fixed identifiers, never their free-form diagnostics.
    private var consumed = 0
    private(set) var prepared = false
    func progress(_ raw: URL) throws {
        guard let data = try? String(contentsOf: raw.appendingPathComponent("steps.tsv"), encoding: .utf8) else { return }
        let lines = data.components(separatedBy: "\n").dropLast()
        for line in lines.dropFirst(consumed) {
            let fields = line.components(separatedBy: "\t")
            guard fields.count >= 3, ["ok", "FAIL"].contains(fields[0]),
                  ["prepare_token", "put_build", "run_setup_line", "check_kempt", "check_tools", "check_session"].contains(fields[1]) else { continue }
            if fields[1] == "prepare_token" && fields[0] == "ok" { prepared = true }
            try mark(fields[1], fields[0])
        }
        consumed = lines.count
    }
    func mark(_ step: String, _ outcome: String) throws {
        rows += "\(Int(elapsed * 1000))\t\(step)\t\(outcome)\n"
        try rows.write(to: file, atomically: true, encoding: .utf8)
    }
}

// Poll from before first launch until handoff. Every tick independently
// identifies the front window and takes at most one fresh, verified frame.
@available(macOS 14.0, *)
private func visible(_ policy: Policy, _ movie: Movie, _ timeline: Timeline,
                     promptIndex: Int, allowReturn: Bool) async throws -> Scene? {
    try desktopReady()
    guard let app = NSWorkspace.shared.frontmostApplication, let bundle = app.bundleIdentifier,
          let win = focused(app) else { try movie.gap(); return nil }
    if let (index, button) = try dialogButton(win, bundle, policy) {
        let scene = Scene.dialog(index)
        let hold = policy.dialogs[index].hold
        if hold != nil && movie.clock.fresh(index) { try timeline.mark(scene.label, "held") }
        try await movie.frame(scene, app, win, policy.dialogs[index].view)
        // A held dialog stays unpressed until setup's line ends Terminal's text.
        let line = hold == nil ? nil : try setupWindow(policy).flatMap { try lastLine($0.1) }
        switch movie.clock.dialog(index, hold: hold, now: timeline.elapsed, line: line) {
        case .expired:
            try timeline.mark(scene.label, "expired")
            throw Blocked.incomplete
        case .wait:
            return nil
        case .press:
            guard movie.proof.ready(scene) else { return nil }
        }
        guard let (again, target) = try dialogButton(win, bundle, policy), again == index,
              target == button, app.isActive, focused(app) == win else { throw Blocked.incomplete }
        if hold != nil {
            movie.proof.line()
            try timeline.mark("setup-line", "visible")
        }
        try movie.beforeAction(scene)
        try check(AXUIElementPerformAction(button, kAXPressAction as CFString) == .success)
        movie.clock.pressed(index, now: timeline.elapsed)
        try timeline.mark(scene.label, "pressed")
        return nil
    }
    let title = string(win, "AXTitle")
    if movie.clock.owing, let setup = policy.setupTerminal {
        // Return is owed in setup's Terminal window, and only there.
        guard bundle == setupApp, title == setup.title else {
            try movie.gap()
            if let (terminal, window) = setupWindow(policy) {
                terminal.activate()
                try check(AXUIElementPerformAction(window, kAXRaiseAction as CFString) == .success)
            }
            return nil
        }
        switch movie.clock.answer(now: timeline.elapsed, line: try lastLine(win)) {
        case .expired:
            try timeline.mark(Scene.setup.label, "expired")
            throw Blocked.incomplete
        case .wait:
            try movie.gap()
            return nil
        case .press:
            try await movie.frame(.setup, app, win, setup.view)
            guard movie.proof.ready(.setup) else { return nil }
            try check(try lastLine(win) == setupLine && string(win, "AXTitle") == setup.title)
            try movie.beforeAction(.setup)
            try pressReturn(app, win)
            movie.clock.returned()
            try timeline.mark(Scene.setup.label, "pressed")
            return .setup
        }
    }
    if bundle == policy.browser {
        if let (url, bound) = try loaded(win) {
            try check(bound && policy.routes.matches(url, policy.routes.page))
            try await movie.frame(.page, app, win, policy.pageView)
            return movie.proof.ready(.page) ? .page : nil
        }
        let areas = try nodes(win).filter { string($0, "AXRole") == "AXWebArea" }
        if title == policy.pageOpening.title, areas.count == 1,
           let url = attr(areas[0], "AXURL") as? URL, policy.routes.matches(url.absoluteString, policy.routes.page) {
            try await movie.frame(.pageOpening, app, win, policy.pageOpening.view)
        } else { try movie.gap() }
        return nil
    }
    guard bundle == "com.mitchellh.ghostty" else { try movie.gap(); return nil }
    guard title == policy.terminalTitle, let current = try prompt(win) else {
        if title == policy.terminalOpening.title {
            try await movie.frame(.terminalOpening, app, win, policy.terminalOpening.view)
        } else { try movie.gap() }
        return nil
    }
    if promptIndex < policy.returns.count {
        let scene = Scene.prompt(promptIndex)
        try check(current == policy.returns[promptIndex])
        try await movie.frame(scene, app, win, policy.promptViews[promptIndex])
        if allowReturn && movie.proof.ready(scene) {
            try check(try prompt(win) == current)
            try check(string(win, "AXTitle") == policy.terminalTitle)
            try movie.beforeAction(scene)
            try pressReturn(app, win)
            try timeline.mark(scene.label, "pressed")
            return scene
        }
        return nil
    }
    try check(current == policy.agentPrompt)
    try await movie.frame(.terminal, app, win, policy.terminalView)
    return movie.proof.ready(.terminal) ? .terminal : nil
}

@available(macOS 14.0, *)
private func drive(_ policy: Policy, _ movie: Movie, _ timeline: Timeline, _ candidate: Pins) async throws -> Observation {
    var observation = Observation(candidate: candidate, video: false, sequence: movie.proof)
    var index = 0
    let deadline = timeline.elapsed + 150
    while timeline.elapsed < deadline {
        try await Task.sleep(nanoseconds: 90_000_000)
        let scene = try await visible(policy, movie, timeline, promptIndex: index, allowReturn: true)
        if scene == .prompt(index) { index += 1; continue }
        if scene == .page {
            observation.page = policy.routes.page
            observation.loadedSession = intended
            let terminals = NSRunningApplication.runningApplications(withBundleIdentifier: "com.mitchellh.ghostty")
            guard terminals.count == 1, let terminal = terminals.first, let target = focused(terminal),
                  string(target, "AXTitle") == policy.terminalTitle else { continue }
            try movie.gap()
            try check(AXUIElementPerformAction(target, kAXRaiseAction as CFString) == .success)
            continue
        }
        guard scene == .terminal else { continue }
        observation.terminal = intended
        if observation.page == nil {
            let browsers = NSRunningApplication.runningApplications(withBundleIdentifier: policy.browser)
            guard browsers.count == 1, let browser = browsers.first, let page = focused(browser),
                  let (url, bound) = try loaded(page), bound && policy.routes.matches(url, policy.routes.page) else { continue }
            try movie.gap()
            try check(AXUIElementPerformAction(page, kAXRaiseAction as CFString) == .success)
            continue
        }
        try movie.gap()
        observation.sequence = movie.proof
        try check(movie.proof.complete)
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == "com.mitchellh.ghostty",
              let win = focused(app), string(win, "AXTitle") == policy.terminalTitle,
              try prompt(win) == policy.agentPrompt else { throw Blocked.incomplete }
        try timeline.mark("sign-in", "gap")
        try pressReturn(app, win)
        // No capture or input during or after the provider transition.
        while timeline.elapsed < deadline {
            try await Task.sleep(nanoseconds: 350_000_000)
            try desktopReady()
            if let browser = NSWorkspace.shared.frontmostApplication, browser.bundleIdentifier == policy.browser,
               let window = focused(browser), let (url, _) = try loaded(window), policy.routes.matches(url, policy.routes.provider) {
                observation.destination = policy.routes.provider
                try timeline.mark("provider", "matched")
                return observation
            }
        }
    }
    throw Blocked.incomplete
}

// The hidden story runs setup as the helper's own child, in asciinema's
// private PTY. The delayed one has Terminal open setup.command, so setup
// has a real terminal; its exit status comes back through raw/terminal.exit.
private final class SetupRun {
    let process = Process()
    let root: URL, raw: URL
    let delayed: Bool
    init(_ root: URL, delayed: Bool) {
        self.root = root
        raw = root.appendingPathComponent("raw")
        self.delayed = delayed
    }
    private var exitFile: URL { raw.appendingPathComponent("terminal.exit") }
    func start(_ marker: String) throws {
        guard delayed else {
            process.currentDirectoryURL = root
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["guest.sh", "record"]
            process.environment = ["HOME": home.path, "USER": "walk", "LOGNAME": "walk", "SHELL": "/bin/zsh",
                                   "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "WALK_GUEST_RUN": root.path, "WALK_GUEST_MARKER": marker]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            return try process.run()
        }
        let command = root.appendingPathComponent("setup.command")
        try Data(setupCommand(root: root.path, home: home.path, marker: marker).utf8).write(to: command, options: .withoutOverwriting)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: command.path)
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-b", setupApp, command.path]
        open.standardOutput = FileHandle.nullDevice
        open.standardError = FileHandle.nullDevice
        try open.run()
        open.waitUntilExit()
        try check(open.terminationStatus == 0)
    }
    var running: Bool { delayed ? !fm.fileExists(atPath: exitFile.path) : process.isRunning }
    func passed() throws -> Bool {
        guard delayed else { return process.terminationReason == .exit && process.terminationStatus == 0 }
        return try text(exitFile) == "0"
    }
    func stop() {
        guard delayed else {
            if process.isRunning { process.terminate() }
            return
        }
        // The .command shell leads its own process group in Terminal.
        if !fm.fileExists(atPath: exitFile.path), let pid = try? text(raw.appendingPathComponent("terminal.pid")),
           let leader = Int32(pid), leader > 1 {
            kill(-leader, SIGTERM)
        }
    }
}

@available(macOS 14.0, *)
private func story(_ root: URL, _ marker: String, _ policy: Policy, delayed: Bool) async throws {
    let raw = root.appendingPathComponent("raw")
    let output = root.appendingPathComponent("finalized")
    try fm.createDirectory(at: raw, withIntermediateDirectories: false)
    try fm.createDirectory(at: output, withIntermediateDirectories: false)
    let timeline = Timeline(output.appendingPathComponent("steps.tsv"))
    let ready = output.appendingPathComponent("READY")
    let setup = SetupRun(root, delayed: delayed)
    let file = raw.appendingPathComponent("video.mp4")
    var recording: Movie?
    do {
        try timeline.mark("candidate", "checking")
        let pins = try JSONDecoder().decode(Pins.self, from: Data(contentsOf: root.appendingPathComponent("pins.json")))
        try check(exact(pins.tool, "[a-z][a-z0-9-]*") && exact(pins.revision, "[a-f0-9]{40}") && exact(pins.starter, "[a-f0-9]{40}"))
        try check(try hashFile(root.appendingPathComponent("setup.sh")) == pins.setup)
        try check(try hashFile(root.appendingPathComponent(pins.tool + "_darwin_arm64.tar.gz")) == pins.build)
        try check(fm.isReadableFile(atPath: config.appendingPathComponent("entitlement").path))
        try desktopReady()
        try Data().write(to: raw.appendingPathComponent("authorized"))
        try timeline.mark("setup", delayed ? "terminal" : "gap")
        let movie = try Movie(file, timeline, policy)
        recording = movie
        try setup.start(marker)
        while setup.running {
            try check(timeline.elapsed < 1450)
            try await Task.sleep(nanoseconds: 90_000_000)
            try timeline.progress(raw)
            if timeline.prepared {
                _ = try await visible(policy, movie, timeline, promptIndex: 0, allowReturn: false)
            }
            if movie.clock.overdue(timeline.elapsed) {
                try timeline.mark("hold", "expired")
                throw Blocked.incomplete
            }
        }
        try timeline.progress(raw)
        try check(timeline.prepared && setup.passed() && movie.clock.answered == delayed && !movie.clock.owing)
        let (actual, versions) = try observed(root, pins)
        try timeline.mark("setup-and-shared-checks", "passed")
        var observation = try await drive(policy, movie, timeline, actual)
        try await movie.finish()
        observation.video = (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0
        guard let result = observation.verdict(policy.routes, pins) else { throw Blocked.incomplete }
        let identity = Identity(candidate: actual, versions: versions, result: result)
        try JSONEncoder().encode(identity).write(to: output.appendingPathComponent("identity.json"))
        try fm.moveItem(at: file, to: output.appendingPathComponent("video.mp4"))
        try timeline.mark("handoff", result)
        try Data().write(to: ready, options: .atomic)
    } catch {
        setup.stop()
        try? fm.removeItem(at: output.appendingPathComponent("identity.json"))
        // Keep only the successfully encoded prefix of approved frames. Never
        // promote raw capture or create a success identity on this path.
        if let recording, (try? await recording.finish()) != nil {
            try? fm.moveItem(at: file, to: output.appendingPathComponent("video.mp4"))
        }
        try timeline.mark("walk", "incomplete")
        try Data().write(to: ready, options: .atomic)
        throw error
    }
}

@available(macOS 14.0, *)
private func serve() async throws {
    try check(getppid() == 1 && NSUserName() == "walk")
    let pending = control.appendingPathComponent("request")
    let request = try JSONDecoder().decode(Request.self, from: Data(contentsOf: pending))
    try fm.removeItem(at: pending)
    try check(UUID(uuidString: request.id) != nil)
    let reply = control.appendingPathComponent(request.id)
    var status = "blocked"
    defer { try? status.write(to: reply, atomically: true, encoding: .utf8) }
    try check(try text(config.appendingPathComponent("marker")) == request.marker)
    let policy = try JSONDecoder().decode(Policy.self, from: Data(contentsOf: config.appendingPathComponent("expectations.json")))
    // A probe checks the policy for the story it was written for.
    try policy.validate(delayed: request.directory == nil ? !policy.held.isEmpty : request.delayed)
    try desktopReady()
    if let path = request.directory {
        let root = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        try check(root.deletingLastPathComponent().path == home.path && exact(root.lastPathComponent, "walk-[a-f0-9]{32}"))
        try await story(root, request.marker, policy, delayed: request.delayed)
    }
    status = "ok"
}

umask(0o077)
let arguments = Array(CommandLine.arguments.dropFirst())
if arguments == ["serve"] {
    if #available(macOS 14.0, *) {
        Task {
            do { try await serve(); exit(0) } catch { exit(1) }
        }
        dispatchMain()
    }
    exit(1)
}
do { try client(arguments) } catch { exit(1) }
#endif
