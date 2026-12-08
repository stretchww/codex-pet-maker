import AppKit
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

private enum MakerError: LocalizedError {
    case imageLoad
    case noForeground
    case render
    case missingRuntime
    case invalidName

    var errorDescription: String? {
        switch self {
        case .imageLoad: return "无法读取这张图片。"
        case .noForeground: return "没有识别到清晰的前景主体。请换一张主体更明确的图片，或使用已有透明背景的 PNG。"
        case .render: return "无法生成透明图片。"
        case .missingRuntime: return "Maker 内置的桌宠运行时缺失。"
        case .invalidName: return "请先填写桌宠名称。"
        }
    }
}

private struct ExportConfiguration: Codable {
    let name: String
    let displayWidth: Double
    let completionMessage: String
}

private enum ImageStyle: Int {
    case clearPhoto = 0
    case softPixel = 1
}

private enum ImageProcessor {
    static func process(url: URL, style: ImageStyle) throws -> Data {
        guard let nsImage = NSImage(contentsOf: url) else { throw MakerError.imageLoad }
        var rect = NSRect(origin: .zero, size: nsImage.size)
        guard let source = nsImage.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            throw MakerError.imageLoad
        }
        let foreground = try hasUsefulTransparency(source) ? source : extractForeground(source)
        return try makeAsset(foreground, style: style)
    }

    private static func hasUsefulTransparency(_ image: CGImage) -> Bool {
        guard let pixels = rgbaPixels(image) else { return false }
        var transparent = 0
        var visible = 0
        for index in stride(from: 3, to: pixels.count, by: 4) {
            if pixels[index] < 245 { transparent += 1 }
            if pixels[index] > 20 { visible += 1 }
        }
        let total = max(1, image.width * image.height)
        return Double(transparent) / Double(total) > 0.005 && Double(visible) / Double(total) > 0.02
    }

    private static func extractForeground(_ source: CGImage) throws -> CGImage {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: source)
        try handler.perform([request])
        guard let observation = request.results?.first else { throw MakerError.noForeground }

        var bestMask: CVPixelBuffer?
        var bestArea = 0
        for index in observation.allInstances {
            let mask = try observation.generateScaledMaskForImage(
                forInstances: IndexSet(integer: index),
                from: handler
            )
            let area = alphaPixelCount(mask)
            if area > bestArea {
                bestArea = area
                bestMask = mask
            }
        }
        guard let mask = bestMask, bestArea > 0 else { throw MakerError.noForeground }

        let sourceCI = CIImage(cgImage: source)
        let maskCI = CIImage(cvPixelBuffer: mask)
        let clearCI = CIImage(color: .clear).cropped(to: sourceCI.extent)
        guard let filter = CIFilter(name: "CIBlendWithMask") else { throw MakerError.render }
        filter.setValue(sourceCI, forKey: kCIInputImageKey)
        filter.setValue(clearCI, forKey: kCIInputBackgroundImageKey)
        filter.setValue(maskCI, forKey: kCIInputMaskImageKey)
        guard
            let output = filter.outputImage,
            let result = CIContext(options: [.useSoftwareRenderer: false]).createCGImage(output, from: sourceCI.extent)
        else { throw MakerError.render }
        return result
    }

    private static func alphaPixelCount(_ buffer: CVPixelBuffer) -> Int {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return 0 }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var count = 0
        for y in 0..<height {
            let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width where row[x] > 24 { count += 1 }
        }
        return count
    }

    private static func rgbaPixels(_ image: CGImage) -> [UInt8]? {
        let bytesPerRow = image.width * 4
        var pixels = [UInt8](repeating: 0, count: image.height * bytesPerRow)
        guard let context = CGContext(
            data: &pixels,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return pixels
    }

    private static func alphaBounds(_ image: CGImage) -> CGRect? {
        guard let pixels = rgbaPixels(image) else { return nil }
        let bytesPerRow = image.width * 4
        var minX = image.width
        var minY = image.height
        var maxX = -1
        var maxY = -1
        for y in 0..<image.height {
            for x in 0..<image.width where pixels[y * bytesPerRow + x * 4 + 3] > 10 {
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    private static func makeAsset(_ source: CGImage, style: ImageStyle) throws -> Data {
        guard let bounds = alphaBounds(source) else { throw MakerError.noForeground }
        let padding = max(8, Int(max(bounds.width, bounds.height) * 0.035))
        let x = max(0, Int(bounds.minX) - padding)
        let y = max(0, Int(bounds.minY) - padding)
        let maxWidth = source.width - x
        let maxHeight = source.height - y
        let crop = CGRect(
            x: x,
            y: y,
            width: min(maxWidth, Int(bounds.width) + padding * 2),
            height: min(maxHeight, Int(bounds.height) + padding * 2)
        )
        guard let cropped = source.cropping(to: crop) else { throw MakerError.render }

        let targetHeight = style == .clearPhoto ? 640 : 224
        let targetWidth = max(1, Int((CGFloat(cropped.width) / CGFloat(cropped.height) * CGFloat(targetHeight)).rounded()))
        let bytesPerRow = targetWidth * 4
        var pixels = [UInt8](repeating: 0, count: targetHeight * bytesPerRow)
        guard let context = CGContext(
            data: &pixels,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw MakerError.render }
        context.interpolationQuality = style == .clearPhoto ? .high : .medium
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))

        if style == .softPixel {
            let levels = 24
            let step = 255.0 / Double(levels - 1)
            for index in stride(from: 0, to: pixels.count, by: 4) {
                let alpha = Int(pixels[index + 3])
                if alpha < 8 {
                    pixels[index] = 0
                    pixels[index + 1] = 0
                    pixels[index + 2] = 0
                    pixels[index + 3] = 0
                    continue
                }
                for channel in 0..<3 {
                    let straight = min(255.0, Double(pixels[index + channel]) * 255.0 / Double(alpha))
                    let quantized = (straight / step).rounded() * step
                    pixels[index + channel] = UInt8(max(0, min(255, Int(quantized * Double(alpha) / 255.0))))
                }
            }
        }

        guard let result = context.makeImage() else { throw MakerError.render }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw MakerError.render
        }
        CGImageDestinationAddImage(destination, result, nil)
        guard CGImageDestinationFinalize(destination) else { throw MakerError.render }
        return data as Data
    }
}

private final class MakerBackgroundView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let colors = [
            NSColor(calibratedRed: 0.035, green: 0.065, blue: 0.075, alpha: 1),
            NSColor(calibratedRed: 0.07, green: 0.12, blue: 0.12, alpha: 1),
        ]
        NSGradient(colors: colors)?.draw(in: bounds, angle: -32)
        NSColor(calibratedWhite: 1, alpha: 0.035).setStroke()
        let path = NSBezierPath()
        path.lineWidth = 1
        stride(from: -bounds.height, through: bounds.width, by: 28).forEach { offset in
            path.move(to: NSPoint(x: offset, y: 0))
            path.line(to: NSPoint(x: offset + bounds.height, y: bounds.height))
        }
        path.stroke()
    }
}

private final class PreviewView: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    var onDrop: ((URL) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
        wantsLayer = true
        layer?.cornerRadius = 24
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(calibratedWhite: 1, alpha: 0.16).cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedWhite: 0.02, alpha: 0.55).setFill()
        bounds.fill()
        let tile: CGFloat = 18
        for y in stride(from: 0, to: bounds.height, by: tile) {
            for x in stride(from: 0, to: bounds.width, by: tile) {
                let even = (Int(x / tile) + Int(y / tile)) % 2 == 0
                NSColor(calibratedWhite: even ? 1 : 0.75, alpha: 0.055).setFill()
                NSRect(x: x, y: y, width: tile, height: tile).fill()
            }
        }

        if let image {
            let maxRect = bounds.insetBy(dx: 50, dy: 42)
            let ratio = min(maxRect.width / image.size.width, maxRect.height / image.size.height)
            let size = NSSize(width: image.size.width * ratio, height: image.size.height * ratio)
            let rect = NSRect(
                x: bounds.midX - size.width / 2,
                y: bounds.midY - size.height / 2,
                width: size.width,
                height: size.height
            )
            NSGraphicsContext.current?.imageInterpolation = .high
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        } else {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            NSString(string: "把喜欢的图片拖到这里\nPNG · JPG · HEIC").draw(
                in: NSRect(x: 35, y: bounds.midY - 30, width: bounds.width - 70, height: 60),
                withAttributes: [
                    .font: NSFont.systemFont(ofSize: 18, weight: .semibold),
                    .foregroundColor: NSColor.white.withAlphaComponent(0.72),
                    .paragraphStyle: paragraph,
                ]
            )
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard
            let value = sender.draggingPasteboard.string(forType: .fileURL),
            let url = URL(string: value)
        else { return false }
        onDrop?(url)
        return true
    }
}

private final class MakerViewController: NSViewController {
    private let preview = PreviewView()
    private let nameField = NSTextField(string: "我的桌宠")
    private let messageField = NSTextField(string: "Codex 任务完成")
    private let stylePopup = NSPopUpButton()
    private let sizeSlider = NSSlider(value: 96, minValue: 64, maxValue: 144, target: nil, action: nil)
    private let sizeValue = NSTextField(labelWithString: "96 pt")
    private let statusLabel = NSTextField(labelWithString: "选择一张图片开始")
    private let exportButton = NSButton(title: "导出桌宠 App", target: nil, action: nil)
    private var sourceURL: URL?
    private var processedData: Data?

    override func loadView() {
        view = MakerBackgroundView(frame: NSRect(x: 0, y: 0, width: 960, height: 660))
        buildInterface()
    }

    private func buildInterface() {
        let title = makeLabel("CODEX PET MAKER", size: 30, weight: .heavy, color: .white)
        let subtitle = makeLabel("一张图片，在本机变成会响应 Codex 的 macOS 桌宠。", size: 14, weight: .regular, color: NSColor.white.withAlphaComponent(0.62))
        let localBadge = makeLabel("LOCAL ONLY", size: 11, weight: .bold, color: NSColor(calibratedRed: 0.38, green: 0.93, blue: 0.72, alpha: 1))
        localBadge.wantsLayer = true
        localBadge.layer?.backgroundColor = NSColor(calibratedRed: 0.1, green: 0.32, blue: 0.25, alpha: 0.6).cgColor
        localBadge.layer?.cornerRadius = 8
        localBadge.alignment = .center

        [title, subtitle, localBadge, preview].forEach { add($0) }
        title.frame = NSRect(x: 42, y: 592, width: 390, height: 40)
        subtitle.frame = NSRect(x: 44, y: 565, width: 520, height: 22)
        localBadge.frame = NSRect(x: 810, y: 598, width: 106, height: 25)
        preview.frame = NSRect(x: 42, y: 64, width: 500, height: 470)
        preview.onDrop = { [weak self] url in self?.loadImage(url) }

        let panel = NSVisualEffectView(frame: NSRect(x: 570, y: 64, width: 346, height: 470))
        panel.material = .hudWindow
        panel.blendingMode = .withinWindow
        panel.state = .active
        panel.wantsLayer = true
        panel.layer?.cornerRadius = 24
        panel.layer?.masksToBounds = true
        add(panel)

        let chooseButton = NSButton(title: "选择图片…", target: self, action: #selector(chooseImage))
        chooseButton.bezelStyle = .rounded
        chooseButton.controlSize = .large
        panel.addSubview(chooseButton)
        chooseButton.frame = NSRect(x: 24, y: 397, width: 298, height: 38)

        layoutLabel("桌宠名称", y: 350, in: panel)
        styleTextField(nameField)
        panel.addSubview(nameField)
        nameField.frame = NSRect(x: 24, y: 316, width: 298, height: 28)

        layoutLabel("显示风格", y: 278, in: panel)
        stylePopup.addItems(withTitles: ["清晰照片", "轻像素"])
        stylePopup.target = self
        stylePopup.action = #selector(styleChanged)
        panel.addSubview(stylePopup)
        stylePopup.frame = NSRect(x: 21, y: 244, width: 304, height: 30)

        layoutLabel("桌宠大小", y: 207, in: panel)
        panel.addSubview(sizeSlider)
        panel.addSubview(sizeValue)
        sizeSlider.target = self
        sizeSlider.action = #selector(sizeChanged)
        sizeSlider.frame = NSRect(x: 24, y: 177, width: 230, height: 24)
        sizeValue.frame = NSRect(x: 263, y: 180, width: 58, height: 20)
        sizeValue.alignment = .right
        sizeValue.textColor = NSColor.white.withAlphaComponent(0.72)

        layoutLabel("完成提示文案", y: 142, in: panel)
        styleTextField(messageField)
        panel.addSubview(messageField)
        messageField.frame = NSRect(x: 24, y: 108, width: 298, height: 28)

        statusLabel.textColor = NSColor.white.withAlphaComponent(0.58)
        statusLabel.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        statusLabel.maximumNumberOfLines = 2
        panel.addSubview(statusLabel)
        statusLabel.frame = NSRect(x: 24, y: 64, width: 298, height: 34)

        exportButton.target = self
        exportButton.action = #selector(exportApp)
        exportButton.bezelStyle = .rounded
        exportButton.controlSize = .large
        exportButton.isEnabled = false
        panel.addSubview(exportButton)
        exportButton.frame = NSRect(x: 24, y: 20, width: 298, height: 38)
    }

    private func add(_ child: NSView) {
        child.translatesAutoresizingMaskIntoConstraints = true
        view.addSubview(child)
    }

    private func makeLabel(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: size, weight: weight)
        label.textColor = color
        return label
    }

    private func layoutLabel(_ text: String, y: CGFloat, in parent: NSView) {
        let label = makeLabel(text, size: 12, weight: .semibold, color: NSColor.white.withAlphaComponent(0.68))
        parent.addSubview(label)
        label.frame = NSRect(x: 24, y: y, width: 200, height: 19)
    }

    private func styleTextField(_ field: NSTextField) {
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.font = NSFont.systemFont(ofSize: 13, weight: .medium)
    }

    @objc private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .gif]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loadImage(url)
    }

    @objc private func styleChanged() {
        guard let sourceURL else { return }
        process(sourceURL)
    }

    @objc private func sizeChanged() {
        sizeValue.stringValue = "\(Int(sizeSlider.doubleValue)) pt"
    }

    private func loadImage(_ url: URL) {
        sourceURL = url
        if nameField.stringValue == "我的桌宠" {
            let base = url.deletingPathExtension().lastPathComponent
            if !base.isEmpty { nameField.stringValue = base }
        }
        process(url)
    }

    private func process(_ url: URL) {
        processedData = nil
        exportButton.isEnabled = false
        statusLabel.stringValue = "正在本地识别主体和透明背景…"
        let style = ImageStyle(rawValue: stylePopup.indexOfSelectedItem) ?? .clearPhoto
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let data = try ImageProcessor.process(url: url, style: style)
                guard let image = NSImage(data: data) else { throw MakerError.render }
                DispatchQueue.main.async {
                    self?.processedData = data
                    self?.preview.image = image
                    self?.statusLabel.stringValue = "透明主体已就绪，图片未离开这台 Mac。"
                    self?.exportButton.isEnabled = true
                }
            } catch {
                DispatchQueue.main.async {
                    self?.preview.image = nil
                    self?.statusLabel.stringValue = error.localizedDescription
                    self?.showError(error)
                }
            }
        }
    }

    @objc private func exportApp() {
        guard let processedData else { return }
        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { showError(MakerError.invalidName); return }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType.applicationBundle]
        panel.nameFieldStringValue = name.hasSuffix(".app") ? name : name + ".app"
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        do {
            try AppExporter.export(
                to: destination,
                imageData: processedData,
                configuration: ExportConfiguration(
                    name: name,
                    displayWidth: sizeSlider.doubleValue,
                    completionMessage: messageField.stringValue.isEmpty ? "Codex 任务完成" : messageField.stringValue
                )
            )
            statusLabel.stringValue = "已导出：\(destination.lastPathComponent)"
            NSWorkspace.shared.activateFileViewerSelecting([destination])
            let alert = NSAlert()
            alert.messageText = "桌宠 App 已生成"
            alert.informativeText = "双击运行后，可从菜单栏测试动画并选择“连接 Codex”。公开分发前仍建议使用 Apple Developer ID 签名与公证。"
            alert.addButton(withTitle: "运行桌宠")
            alert.addButton(withTitle: "稍后")
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.open(destination)
            }
        } catch {
            showError(error)
        }
    }

    private func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "操作未完成"
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.runModal()
    }
}

private enum AppExporter {
    static func export(to destination: URL, imageData: Data, configuration: ExportConfiguration) throws {
        guard let runtime = Bundle.main.resourceURL?.appendingPathComponent("TemplateRuntime"),
              FileManager.default.fileExists(atPath: runtime.path) else {
            throw MakerError.missingRuntime
        }

        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        let contents = destination.appendingPathComponent("Contents", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        try fileManager.createDirectory(at: macOS, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: resources, withIntermediateDirectories: true)

        let executable = macOS.appendingPathComponent("CodexPet")
        try fileManager.copyItem(at: runtime, to: executable)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try imageData.write(to: resources.appendingPathComponent("pet.png"), options: .atomic)
        try JSONEncoder().encode(configuration).write(
            to: resources.appendingPathComponent("pet-config.json"),
            options: .atomic
        )

        let slug = configuration.name.lowercased()
            .unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) ? String($0) : "-" }
            .joined()
            .replacingOccurrences(of: "--", with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let suffix = UUID().uuidString.prefix(8).lowercased()
        let identifier = "local.codexpet.\(slug.isEmpty ? "pet" : slug).\(suffix)"
        let info: [String: Any] = [
            "CFBundleDevelopmentRegion": "zh_CN",
            "CFBundleDisplayName": configuration.name,
            "CFBundleExecutable": "CodexPet",
            "CFBundleIdentifier": identifier,
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": configuration.name,
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0.0",
            "CFBundleVersion": "1",
            "LSMinimumSystemVersion": "14.0",
            "LSUIElement": true,
            "NSHighResolutionCapable": true,
        ]
        try (info as NSDictionary).write(to: contents.appendingPathComponent("Info.plist"))

        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--deep", "--sign", "-", destination.path]
        let errorPipe = Pipe()
        sign.standardError = errorPipe
        try sign.run()
        sign.waitUntilExit()
        if sign.terminationStatus != 0 {
            let data = errorPipe.fileHandleForReading.readDataToEndOfFile()
            throw NSError(
                domain: "CodexPetMaker",
                code: Int(sign.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: String(data: data, encoding: .utf8) ?? "代码签名失败"]
            )
        }
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow!

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = MakerViewController()
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 660),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Codex Pet Maker"
        window.contentViewController = controller
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

if let smokeIndex = CommandLine.arguments.firstIndex(of: "--smoke-export"),
   CommandLine.arguments.count > smokeIndex + 2 {
    let source = URL(fileURLWithPath: CommandLine.arguments[smokeIndex + 1])
    let destination = URL(fileURLWithPath: CommandLine.arguments[smokeIndex + 2])
    do {
        let imageData = try ImageProcessor.process(url: source, style: .clearPhoto)
        try AppExporter.export(
            to: destination,
            imageData: imageData,
            configuration: ExportConfiguration(
                name: "Smoke Test Pet",
                displayWidth: 96,
                completionMessage: "Codex task complete"
            )
        )
        print(destination.path)
        exit(0)
    } catch {
        fputs("smoke export failed: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

if CommandLine.arguments.contains("--self-test") {
    guard let runtime = Bundle.main.resourceURL?.appendingPathComponent("TemplateRuntime"),
          FileManager.default.fileExists(atPath: runtime.path) else {
        fputs("self-test failed: missing TemplateRuntime\n", stderr)
        exit(1)
    }
    print("self-test passed")
    exit(0)
}

let app = NSApplication.shared
private let delegate = AppDelegate()
app.delegate = delegate
app.run()
