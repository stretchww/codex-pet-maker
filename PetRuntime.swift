import AppKit
import Foundation

private struct PetConfiguration: Codable {
    let name: String
    let displayWidth: Double
    let completionMessage: String
}

private struct IntegrationState: Codable {
    let previousNotify: [String]?
    let hadNotifyLine: Bool
    let installedCommand: [String]
}

private struct RuntimeEnvironment {
    let appURL: URL
    let bundle: Bundle
    let bundleIdentifier: String
    let executableURL: URL
    let supportURL: URL
    let eventURL: URL
    let integrationURL: URL

    static func current() -> RuntimeEnvironment {
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        let appURL = executable
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let bundle = Bundle(url: appURL) ?? .main
        let identifier = bundle.bundleIdentifier ?? "local.codex.pet"
        let safeIdentifier = identifier.replacingOccurrences(of: "/", with: "-")
        let support = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/CodexPet", isDirectory: true)
            .appendingPathComponent(safeIdentifier, isDirectory: true)
        return RuntimeEnvironment(
            appURL: appURL,
            bundle: bundle,
            bundleIdentifier: identifier,
            executableURL: executable,
            supportURL: support,
            eventURL: support.appendingPathComponent("latest.json"),
            integrationURL: support.appendingPathComponent("integration.json")
        )
    }
}

private enum IntegrationError: LocalizedError {
    case codexNotInstalled
    case unsupportedNotifySyntax
    case configurationChanged
    case noBackup

    var errorDescription: String? {
        switch self {
        case .codexNotInstalled:
            return "没有找到 ~/.codex。请先安装并运行 Codex。"
        case .unsupportedNotifySyntax:
            return "现有 notify 配置格式无法安全解析，因此没有修改配置。"
        case .configurationChanged:
            return "notify 配置已被其他程序修改，因此没有自动覆盖。"
        case .noBackup:
            return "没有找到可恢复的 Codex 配置记录。"
        }
    }
}

private enum CodexIntegration {
    private static let notifyPattern = #"(?m)^notify[ \t]*=[ \t]*(\[[^\r\n]*\])[ \t]*$"#

    static func install(environment: RuntimeEnvironment) throws -> Bool {
        let codexDirectory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex", isDirectory: true)
        guard FileManager.default.fileExists(atPath: codexDirectory.path) else {
            throw IntegrationError.codexNotInstalled
        }

        let configURL = codexDirectory.appendingPathComponent("config.toml")
        let original = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        let command = [environment.executableURL.path, "--notify"]
        let notifyLine = "notify = \(formatArray(command))"
        let regex = try NSRegularExpression(pattern: notifyPattern)
        let fullRange = NSRange(original.startIndex..<original.endIndex, in: original)
        let match = regex.firstMatch(in: original, range: fullRange)

        var previous: [String]?
        var hadLine = false
        var updated: String
        if let match, let arrayRange = Range(match.range(at: 1), in: original),
           let lineRange = Range(match.range(at: 0), in: original) {
            hadLine = true
            guard let parsed = parseArray(String(original[arrayRange])) else {
                throw IntegrationError.unsupportedNotifySyntax
            }
            if parsed == command { return false }
            previous = parsed
            updated = original.replacingCharacters(in: lineRange, with: notifyLine)
        } else {
            updated = original.isEmpty ? notifyLine + "\n" : notifyLine + "\n" + original
        }

        try FileManager.default.createDirectory(at: environment.supportURL, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: configURL.path) {
            let backup = environment.supportURL.appendingPathComponent("config-before-pet.toml")
            try? FileManager.default.removeItem(at: backup)
            try FileManager.default.copyItem(at: configURL, to: backup)
        }
        let state = IntegrationState(previousNotify: previous, hadNotifyLine: hadLine, installedCommand: command)
        try JSONEncoder().encode(state).write(to: environment.integrationURL, options: .atomic)
        try updated.write(to: configURL, atomically: true, encoding: .utf8)
        return true
    }

    static func restore(environment: RuntimeEnvironment) throws {
        guard
            let data = try? Data(contentsOf: environment.integrationURL),
            let state = try? JSONDecoder().decode(IntegrationState.self, from: data)
        else { throw IntegrationError.noBackup }

        let configURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/config.toml")
        let current = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        let regex = try NSRegularExpression(pattern: notifyPattern)
        let fullRange = NSRange(current.startIndex..<current.endIndex, in: current)
        guard
            let match = regex.firstMatch(in: current, range: fullRange),
            let arrayRange = Range(match.range(at: 1), in: current),
            let installed = parseArray(String(current[arrayRange])),
            installed == state.installedCommand,
            let lineRange = Range(match.range(at: 0), in: current)
        else { throw IntegrationError.configurationChanged }

        let replacement: String
        if state.hadNotifyLine, let previous = state.previousNotify {
            replacement = "notify = \(formatArray(previous))"
        } else {
            replacement = ""
        }
        var restored = current.replacingCharacters(in: lineRange, with: replacement)
        while restored.hasPrefix("\n") { restored.removeFirst() }
        try restored.write(to: configURL, atomically: true, encoding: .utf8)
        try? FileManager.default.removeItem(at: environment.integrationURL)
    }

    static func forwardPreviousNotification(environment: RuntimeEnvironment, payload: String) {
        guard
            let data = try? Data(contentsOf: environment.integrationURL),
            let state = try? JSONDecoder().decode(IntegrationState.self, from: data),
            let previous = state.previousNotify,
            let executable = previous.first,
            executable != environment.executableURL.path
        else { return }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = Array(previous.dropFirst()) + [payload]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    private static func formatArray(_ values: [String]) -> String {
        let quoted = values.map { value -> String in
            let escaped = value
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        }
        return "[ " + quoted.joined(separator: ", ") + " ]"
    }

    private static func parseArray(_ source: String) -> [String]? {
        guard source.first == "[", source.last == "]" else { return nil }
        let pattern = #"\"((?:\\.|[^\"\\])*)\""#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(source.startIndex..<source.endIndex, in: source)
        let matches = regex.matches(in: source, range: range)
        var result: [String] = []
        for match in matches {
            guard let contentRange = Range(match.range(at: 1), in: source) else { return nil }
            let raw = String(source[contentRange])
            let json = "\"" + raw + "\""
            guard
                let data = json.data(using: .utf8),
                let value = try? JSONSerialization.jsonObject(with: data) as? String
            else { return nil }
            result.append(value)
        }
        let stripped = regex.stringByReplacingMatches(in: source, range: range, withTemplate: "")
            .replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespaces)
        return stripped.isEmpty ? result : nil
    }
}

private func runNotifier(environment: RuntimeEnvironment) {
    guard let payload = CommandLine.arguments.last, payload != "--notify" else { exit(0) }
    do {
        try FileManager.default.createDirectory(at: environment.supportURL, withIntermediateDirectories: true)
        try Data(payload.utf8).write(to: environment.eventURL, options: .atomic)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-g", environment.appURL.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        CodexIntegration.forwardPreviousNotification(environment: environment, payload: payload)
    } catch {
        fputs("codex-pet notify failed: \(error)\n", stderr)
    }
    exit(0)
}

private enum PetState {
    case idle
    case celebrating(until: Date)
}

private final class CompletionWatcher {
    private let eventURL: URL
    private var lastModificationDate: Date?
    private var timer: Timer?
    private let onCompletion: (String) -> Void

    init(eventURL: URL, onCompletion: @escaping (String) -> Void) {
        self.eventURL = eventURL
        self.onCompletion = onCompletion
    }

    func start() {
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.poll()
        }
    }

    private func poll() {
        guard
            let values = try? eventURL.resourceValues(forKeys: [.contentModificationDateKey]),
            let modified = values.contentModificationDate,
            modified != lastModificationDate
        else { return }
        let isFirstRead = lastModificationDate == nil
        lastModificationDate = modified
        if isFirstRead && Date().timeIntervalSince(modified) > 30 { return }
        guard
            let data = try? Data(contentsOf: eventURL),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            object["type"] as? String == "agent-turn-complete"
        else { return }
        onCompletion(object["last-assistant-message"] as? String ?? "")
    }
}

private final class PetView: NSView {
    private let petImage: NSImage
    private let configuration: PetConfiguration
    private var state: PetState = .idle
    private var tick = 0
    private var timer: Timer?
    private var dragStart: NSPoint?
    private var windowStart: NSPoint?
    private var latestOutput = ""
    private var bubbleText: String
    var onTest: (() -> Void)?
    var onCopyOutput: (() -> Void)?
    var onQuit: (() -> Void)?

    override var isOpaque: Bool { false }

    init(frame: NSRect, image: NSImage, configuration: PetConfiguration) {
        self.petImage = image
        self.configuration = configuration
        self.bubbleText = configuration.completionMessage
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 20.0, repeats: true) { [weak self] _ in
            self?.advance()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func celebrate(output: String = "") {
        if !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            latestOutput = output
            bubbleText = Self.summary(from: output)
        } else if latestOutput.isEmpty {
            bubbleText = configuration.completionMessage
        }
        state = .celebrating(until: Date().addingTimeInterval(10))
        tick = 0
        NSSound(named: "Glass")?.play()
        needsDisplay = true
    }

    private static func summary(from output: String) -> String {
        var text = output
        text = text.replacingOccurrences(
            of: #"\[([^\]]+)\]\([^\)]+\)"#,
            with: "$1",
            options: .regularExpression
        )
        text = text.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[`*_#>|~-]+"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "Codex 任务完成" }
        let limit = 96
        return text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    private func advance() {
        tick += 1
        if case let .celebrating(until) = state, Date() >= until {
            state = .idle
            tick = 0
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let celebrating: Bool
        switch state {
        case .idle: celebrating = false
        case .celebrating: celebrating = true
        }

        if celebrating {
            drawBubble()
            drawSparkles(context)
        }

        let ratio = petImage.size.height > 0 ? petImage.size.width / petImage.size.height : 0.75
        let baseWidth = CGFloat(configuration.displayWidth)
        let baseHeight = baseWidth / max(ratio, 0.2)
        let breathing = CGFloat(sin(Double(tick) * 0.12)) * 0.7
        let jump = celebrating ? CGFloat(abs(sin(Double(tick) * 0.28)) * 11) : 0
        let imageRect = NSRect(
            x: (bounds.width - baseWidth) / 2,
            y: 12 + jump,
            width: baseWidth,
            height: baseHeight + breathing
        )

        context.saveGState()
        if celebrating {
            let angle = CGFloat(sin(Double(tick) * 0.32)) * 0.026
            context.translateBy(x: imageRect.midX, y: imageRect.midY)
            context.rotate(by: angle)
            context.translateBy(x: -imageRect.midX, y: -imageRect.midY)
        }
        NSGraphicsContext.current?.imageInterpolation = .high
        petImage.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1)
        context.restoreGState()
    }

    private func drawBubble() {
        let rect = NSRect(x: 10, y: bounds.height - 78, width: bounds.width - 20, height: 64)
        let path = NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12)
        NSColor(calibratedWhite: 0.08, alpha: 0.68).setFill()
        path.fill()
        NSColor(calibratedRed: 0.31, green: 0.79, blue: 0.92, alpha: 0.75).setStroke()
        path.lineWidth = 1
        path.stroke()

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .left
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = 2
        NSString(string: bubbleText).draw(
            with: NSRect(x: rect.minX + 12, y: rect.minY + 10, width: rect.width - 24, height: rect.height - 20),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                .foregroundColor: NSColor.white.withAlphaComponent(0.96),
                .paragraphStyle: paragraph,
            ],
            context: nil
        )
    }

    private func drawSparkles(_ context: CGContext) {
        let phase = CGFloat((tick / 3) % 3)
        context.setFillColor(NSColor(calibratedRed: 0.22, green: 0.78, blue: 0.93, alpha: 1).cgColor)
        context.fill(CGRect(x: 20 + phase, y: 92, width: 2, height: 7))
        context.fill(CGRect(x: 17, y: 95 + phase, width: 8, height: 2))
        context.setFillColor(NSColor(calibratedRed: 1, green: 0.76, blue: 0.2, alpha: 1).cgColor)
        context.fill(CGRect(x: bounds.width - 23 - phase, y: 106, width: 2, height: 7))
        context.fill(CGRect(x: bounds.width - 26, y: 109 - phase, width: 8, height: 2))
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.chat") {
                NSWorkspace.shared.openApplication(at: url, configuration: .init())
            }
            return
        }
        dragStart = NSEvent.mouseLocation
        windowStart = window?.frame.origin
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let dragStart, let windowStart else { return }
        let current = NSEvent.mouseLocation
        window.setFrameOrigin(NSPoint(
            x: windowStart.x + current.x - dragStart.x,
            y: windowStart.y + current.y - dragStart.y
        ))
    }

    override func mouseUp(with event: NSEvent) {
        if let frame = window?.frame {
            UserDefaults.standard.set(NSStringFromRect(frame), forKey: "petWindowFrame")
        }
        dragStart = nil
        windowStart = nil
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        let test = NSMenuItem(title: "测试完成动画", action: #selector(testAnimation), keyEquivalent: "")
        test.target = self
        menu.addItem(test)
        let copy = NSMenuItem(title: "复制最近产出", action: #selector(copyOutput), keyEquivalent: "")
        copy.target = self
        copy.isEnabled = !latestOutput.isEmpty
        menu.addItem(copy)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出桌宠", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func testAnimation() { onTest?() }
    @objc private func copyOutput() { onCopyOutput?() }
    @objc private func quitApp() { onQuit?() }
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
    private let environment: RuntimeEnvironment
    private let configuration: PetConfiguration
    private let image: NSImage
    private var panel: NSPanel!
    private var petView: PetView!
    private var watcher: CompletionWatcher!
    private var statusItem: NSStatusItem!
    private var latestOutput = ""

    init(environment: RuntimeEnvironment, configuration: PetConfiguration, image: NSImage) {
        self.environment = environment
        self.configuration = configuration
        self.image = image
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        createWindow()
        createStatusItem()
        watcher = CompletionWatcher(eventURL: environment.eventURL) { [weak self] output in
            DispatchQueue.main.async { self?.celebrate(output: output) }
        }
        watcher.start()
    }

    private func createWindow() {
        let ratio = image.size.height > 0 ? image.size.width / image.size.height : 0.75
        let petHeight = CGFloat(configuration.displayWidth) / max(ratio, 0.2)
        let size = NSSize(width: max(260, CGFloat(configuration.displayWidth) + 100), height: max(250, petHeight + 120))
        let savedOrigin = UserDefaults.standard.string(forKey: "petWindowFrame").map(NSRectFromString)?.origin
        let fallback: NSPoint = {
            guard let screen = NSScreen.main else { return NSPoint(x: 60, y: 60) }
            return NSPoint(x: screen.visibleFrame.maxX - size.width - 30, y: screen.visibleFrame.minY + 28)
        }()
        panel = NSPanel(
            contentRect: NSRect(origin: savedOrigin ?? fallback, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        petView = PetView(frame: NSRect(origin: .zero, size: size), image: image, configuration: configuration)
        petView.onTest = { [weak self] in self?.celebrate() }
        petView.onCopyOutput = { [weak self] in self?.copyLatestOutput() }
        petView.onQuit = { NSApp.terminate(nil) }
        panel.contentView = petView
        panel.orderFrontRegardless()
    }

    private func createStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = configuration.name
        let menu = NSMenu()
        addMenuItem("显示桌宠", action: #selector(showPet), to: menu)
        addMenuItem("测试完成动画", action: #selector(testCompletion), to: menu)
        addMenuItem("复制最近产出", action: #selector(copyOutput), to: menu)
        menu.addItem(.separator())
        addMenuItem("连接 Codex…", action: #selector(connectCodex), to: menu)
        addMenuItem("恢复原 Codex 配置…", action: #selector(restoreCodex), to: menu)
        menu.addItem(.separator())
        addMenuItem("退出桌宠", action: #selector(quitApp), to: menu)
        statusItem.menu = menu
    }

    private func addMenuItem(_ title: String, action: Selector, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }

    private func celebrate(output: String = "") {
        if !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            latestOutput = output
        }
        panel.orderFrontRegardless()
        petView.celebrate(output: output)
    }

    private func copyLatestOutput() {
        guard !latestOutput.isEmpty else {
            NSSound.beep()
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(latestOutput, forType: .string)
    }

    private func showAlert(title: String, message: String, style: NSAlert.Style = .informational) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = style
        alert.runModal()
    }

    @objc private func showPet() { panel.orderFrontRegardless() }
    @objc private func testCompletion() { celebrate() }
    @objc private func copyOutput() { copyLatestOutput() }
    @objc private func quitApp() { NSApp.terminate(nil) }

    @objc private func connectCodex() {
        let confirm = NSAlert()
        confirm.messageText = "连接到 Codex？"
        confirm.informativeText = "这会更新 ~/.codex/config.toml 的 notify 配置，并保存原配置用于恢复。请先把桌宠放到最终位置。"
        confirm.addButton(withTitle: "连接")
        confirm.addButton(withTitle: "取消")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }
        do {
            let changed = try CodexIntegration.install(environment: environment)
            let message = changed
                ? "连接完成。请完全退出并重新打开 ChatGPT/Codex；之后任务完成时，桌宠会显示具体产出摘要。"
                : "这个桌宠已经连接到 Codex。若尚未生效，请完全退出并重新打开 ChatGPT/Codex。"
            showAlert(title: "Codex 已连接", message: message)
        } catch {
            showAlert(title: "无法连接 Codex", message: error.localizedDescription, style: .warning)
        }
    }

    @objc private func restoreCodex() {
        do {
            try CodexIntegration.restore(environment: environment)
            showAlert(title: "配置已恢复", message: "已恢复连接此桌宠之前的 notify 配置。")
        } catch {
            showAlert(title: "无法恢复配置", message: error.localizedDescription, style: .warning)
        }
    }
}

private let environment = RuntimeEnvironment.current()
if CommandLine.arguments.contains("--notify") {
    runNotifier(environment: environment)
}

let resources = environment.appURL.appendingPathComponent("Contents/Resources", isDirectory: true)
let imageURL = resources.appendingPathComponent("pet.png")
let configurationURL = resources.appendingPathComponent("pet-config.json")

if CommandLine.arguments.contains("--self-test") {
    let imageExists = FileManager.default.fileExists(atPath: imageURL.path)
    let configWorks = (try? Data(contentsOf: configurationURL))
        .flatMap { try? JSONDecoder().decode(PetConfiguration.self, from: $0) } != nil
    guard imageExists, configWorks else {
        fputs("self-test failed: missing or invalid resources\n", stderr)
        exit(1)
    }
    print("self-test passed")
    exit(0)
}

guard
    let configurationData = try? Data(contentsOf: configurationURL),
    let configuration = try? JSONDecoder().decode(PetConfiguration.self, from: configurationData),
    let image = NSImage(contentsOf: imageURL)
else {
    fputs("Codex Pet cannot load pet.png or pet-config.json\n", stderr)
    exit(1)
}

let app = NSApplication.shared
private let delegate = AppDelegate(environment: environment, configuration: configuration, image: image)
app.delegate = delegate
app.run()
