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
struct Observation {
    var terminal, page, loadedSession, destination: String?
    var candidate: Pins
    var video: Bool
    func verdict(_ routes: Routes, _ pins: Pins) -> String? {
        guard terminal == intended, loadedSession == intended,
              routes.matches(page, routes.page), routes.matches(destination, routes.provider),
              candidate == pins, video else { return nil }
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
private struct Tile: Decodable {
    let x, y: Int
    let sha256: String
}
private struct Dialog: Decodable { let bundle, title, button: String }
private struct Policy: Decodable {
    let routes: Routes
    let browser, terminalTitle, agentPrompt: String
    let returns: [String]
    let dialogs: [Dialog]
    let terminalTile, pageTile: Tile

    func validate() throws {
        try check(routes.valid() && !browser.isEmpty && terminalTitle.contains(intended))
        try check(!agentPrompt.isEmpty && !returns.contains("") && !returns.contains(agentPrompt))
        for dialog in dialogs {
            try check(!dialog.bundle.isEmpty && !dialog.title.isEmpty && !dialog.button.isEmpty)
        }
        for tile in [terminalTile, pageTile] {
            try check(tile.x >= 0 && tile.y >= 0 && exact(tile.sha256, "[a-f0-9]{64}"))
        }
    }
}

// A one-shot GUI LaunchAgent, never an SSH-side GUI process. Responses are
// addressed by fresh IDs so a previous probe cannot authorize a new run.
private struct Request: Codable {
    let id, marker: String
    let directory: String?
}
private func client(_ args: [String]) throws {
    let probe = args == ["probe"]
    try check(probe || (args.count == 2 && args[0] == "submit"))
    let marker = try text(config.appendingPathComponent("marker"))
    try check(exact(marker, "[A-Za-z0-9_-]+") && (probe || args[1] == marker))
    let request = Request(id: UUID().uuidString, marker: marker, directory: probe ? nil : fm.currentDirectoryPath)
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
private func handleDialog(_ window: AXUIElement, _ bundle: String, _ policy: Policy) throws -> Bool {
    let sheets = attr(window, "AXSheets") as? [AXUIElement] ?? []
    let target = sheets.first ?? window
    guard !sheets.isEmpty || attr(target, "AXModal") as? Bool == true ||
            ["AXDialog", "AXSystemDialog"].contains(string(target, "AXSubrole") ?? "") else { return false }
    guard sheets.count <= 1, let rule = policy.dialogs.first(where: {
        $0.bundle == bundle && $0.title == string(target, "AXTitle")
    }) else { throw Blocked.incomplete }
    let buttons = try nodes(target).filter {
        string($0, "AXRole") == "AXButton" && string($0, "AXTitle") == rule.button
    }
    try check(buttons.count == 1 && AXUIElementPerformAction(buttons[0], kAXPressAction as CFString) == .success)
    return true
}

// Only the currently focused, session-bound terminal may receive Return.
private func prompt(_ window: AXUIElement) throws -> String? {
    let areas = try nodes(window).filter { string($0, "AXRole") == "AXTextArea" }
    guard areas.count == 1, let contents = string(areas[0], "AXValue") else { return nil }
    return contents.split(whereSeparator: \.isNewline).last.map { $0.trimmingCharacters(in: .whitespaces) }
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

// Capture discrete, approved content rectangles, never a display stream.
// Even an AX race or a changed pixel withholds that frame from the encoder.
@available(macOS 14.0, *)
private final class Movie {
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    let adaptor: AVAssetWriterInputPixelBufferAdaptor
    var count = 0
    init(_ url: URL) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 160])
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                          kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 160])
        try check(writer.canAdd(input))
        writer.add(input)
        try check(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
    }
    func append(_ image: CGImage?, _ hash: String?, at time: Double) throws {
        guard let pool = adaptor.pixelBufferPool else { throw Blocked.incomplete }
        var optional: CVPixelBuffer?
        try check(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &optional) == kCVReturnSuccess)
        guard let buffer = optional else { throw Blocked.incomplete }
        try check(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer), let canvas = CGContext(data: base,
              width: 640, height: 160, bitsPerComponent: 8, bytesPerRow: stride,
              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw Blocked.incomplete }
        memset(base, 0, stride * 160)
        if let image { canvas.draw(image, in: CGRect(x: 0, y: 0, width: 640, height: 160)) }
        let actual = digest(Data(bytes: base, count: stride * 160))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        if image != nil { try check(actual == hash) }
        try check(input.isReadyForMoreMediaData && adaptor.append(buffer, withPresentationTime: CMTime(seconds: time, preferredTimescale: 600)))
    }
    func sample(_ app: NSRunningApplication, _ window: AXUIElement, tile: Tile, at time: Double) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let windows = content.windows.filter { $0.owningApplication?.processID == app.processIdentifier && $0.windowLayer == 0 }
        guard windows.count == 1, let target = windows.first, target.title == string(window, "AXTitle"),
              app.isActive, focused(app) == window else { throw Blocked.incomplete }
        let options = SCStreamConfiguration()
        options.width = 640
        options.height = 160
        options.showsCursor = false
        options.sourceRect = CGRect(x: tile.x, y: tile.y, width: 640, height: 160)
        try check(CGRect(origin: .zero, size: target.frame.size).contains(options.sourceRect))
        let filter = SCContentFilter(desktopIndependentWindow: target)
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: options)
        try check(app.isActive && focused(app) == window)
        try append(image, tile.sha256, at: time)
        try await Task.sleep(nanoseconds: 1_000_000_000)
        try append(nil, nil, at: time + 1)
        count += 1
    }
    func finish() async throws {
        try check(count >= 2)
        input.markAsFinished()
        await writer.finishWriting()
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
    func progress(_ raw: URL) throws {
        guard let data = try? String(contentsOf: raw.appendingPathComponent("steps.tsv"), encoding: .utf8) else { return }
        let lines = data.components(separatedBy: "\n").dropLast()
        for line in lines.dropFirst(consumed) {
            let fields = line.components(separatedBy: "\t")
            guard fields.count >= 3, ["ok", "FAIL"].contains(fields[0]),
                  ["prepare_token", "put_build", "run_setup_line", "check_kempt", "check_tools", "check_session"].contains(fields[1]) else { continue }
            try mark(fields[1], fields[0])
        }
        consumed = lines.count
    }
    func mark(_ step: String, _ outcome: String) throws {
        rows += "\(Int(elapsed * 1000))\t\(step)\t\(outcome)\n"
        try rows.write(to: file, atomically: true, encoding: .utf8)
    }
}

@available(macOS 14.0, *)
private func drive(_ policy: Policy, _ movie: Movie, _ timeline: Timeline, _ candidate: Pins) async throws -> Observation {
    var observation = Observation(candidate: candidate, video: false)
    var prompts = policy.returns[...]
    var sent = false
    let deadline = timeline.elapsed + 150
    while timeline.elapsed < deadline {
        try await Task.sleep(nanoseconds: 350_000_000)
        try desktopReady()
        guard let app = NSWorkspace.shared.frontmostApplication, let bundle = app.bundleIdentifier,
              let win = focused(app) else { continue }
        if sent {
            // No further input or capture once the provider transition starts.
            if bundle == policy.browser, let (url, _) = try loaded(win), policy.routes.matches(url, policy.routes.provider) {
                observation.destination = policy.routes.provider
                try timeline.mark("provider", "matched")
                return observation
            }
            continue
        }
        if try handleDialog(win, bundle, policy) {
            try timeline.mark("first-launch", "pressed")
            continue
        }
        if bundle == policy.browser {
            guard let (url, bound) = try loaded(win) else { continue }
            try check(bound && policy.routes.matches(url, policy.routes.page))
            if observation.page == nil {
                try await movie.sample(app, win, tile: policy.pageTile, at: timeline.elapsed)
                observation.page = policy.routes.page
                observation.loadedSession = intended
                try timeline.mark("session-page", "visible")
                try timeline.mark("capture", "gap")
            }
            let terminals = NSRunningApplication.runningApplications(withBundleIdentifier: "com.mitchellh.ghostty")
            guard terminals.count == 1, let terminal = terminals.first, let target = focused(terminal),
                  string(target, "AXTitle") == policy.terminalTitle else { continue }
            try check(AXUIElementPerformAction(target, kAXRaiseAction as CFString) == .success)
            continue
        }
        guard bundle == "com.mitchellh.ghostty", string(win, "AXTitle") == policy.terminalTitle,
              let current = try prompt(win) else { continue }
        if let next = prompts.first {
            try check(current == next)
            try pressReturn(app, win)
            prompts = prompts.dropFirst()
            try timeline.mark("agent-first-launch", "pressed")
            continue
        }
        try check(current == policy.agentPrompt)
        if observation.terminal == nil {
            try await movie.sample(app, win, tile: policy.terminalTile, at: timeline.elapsed)
            observation.terminal = intended
            try timeline.mark("ghostty-agent", "visible")
            try timeline.mark("capture", "gap")
        }
        if observation.page == nil {
            let browsers = NSRunningApplication.runningApplications(withBundleIdentifier: policy.browser)
            guard browsers.count == 1, let browser = browsers.first, let page = focused(browser),
                  let (url, bound) = try loaded(page), bound && policy.routes.matches(url, policy.routes.page) else { continue }
            try check(AXUIElementPerformAction(page, kAXRaiseAction as CFString) == .success)
            continue
        }
        try check(string(win, "AXTitle") == policy.terminalTitle)
        try check(try prompt(win) == policy.agentPrompt)
        try pressReturn(app, win)
        sent = true
        try timeline.mark("sign-in", "gap")
    }
    throw Blocked.incomplete
}

@available(macOS 14.0, *)
private func story(_ root: URL, _ marker: String, _ policy: Policy) async throws {
    let raw = root.appendingPathComponent("raw")
    let output = root.appendingPathComponent("finalized")
    try fm.createDirectory(at: raw, withIntermediateDirectories: false)
    try fm.createDirectory(at: output, withIntermediateDirectories: false)
    let timeline = Timeline(output.appendingPathComponent("steps.tsv"))
    let ready = output.appendingPathComponent("READY")
    let process = Process()
    do {
        try timeline.mark("candidate", "checking")
        let pins = try JSONDecoder().decode(Pins.self, from: Data(contentsOf: root.appendingPathComponent("pins.json")))
        try check(exact(pins.tool, "[a-z][a-z0-9-]*") && exact(pins.revision, "[a-f0-9]{40}") && exact(pins.starter, "[a-f0-9]{40}"))
        try check(try hashFile(root.appendingPathComponent("setup.sh")) == pins.setup)
        try check(try hashFile(root.appendingPathComponent(pins.tool + "_darwin_arm64.tar.gz")) == pins.build)
        try check(fm.isReadableFile(atPath: config.appendingPathComponent("entitlement").path))
        try desktopReady()
        try Data().write(to: raw.appendingPathComponent("authorized"))
        process.currentDirectoryURL = root
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["guest.sh", "record"]
        process.environment = ["HOME": home.path, "USER": "walk", "LOGNAME": "walk", "SHELL": "/bin/zsh",
                               "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "WALK_GUEST_RUN": root.path, "WALK_GUEST_MARKER": marker]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try timeline.mark("setup", "gap")
        try process.run()
        while process.isRunning {
            try check(timeline.elapsed < 1450)
            try await Task.sleep(nanoseconds: 500_000_000)
            try desktopReady()
            try timeline.progress(raw)
            if let app = NSWorkspace.shared.frontmostApplication, let bundle = app.bundleIdentifier,
               let window = focused(app), try handleDialog(window, bundle, policy) {
                try timeline.mark("first-launch", "pressed")
            }
        }
        try timeline.progress(raw)
        try check(process.terminationReason == .exit && process.terminationStatus == 0)
        let (actual, versions) = try observed(root, pins)
        try timeline.mark("setup-and-shared-checks", "passed")
        let file = raw.appendingPathComponent("video.mp4")
        let movie = try Movie(file)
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
        if process.isRunning { process.terminate() }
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
    try policy.validate()
    try desktopReady()
    if let path = request.directory {
        let root = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        try check(root.deletingLastPathComponent().path == home.path && exact(root.lastPathComponent, "walk-[a-f0-9]{32}"))
        try await story(root, request.marker, policy)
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
