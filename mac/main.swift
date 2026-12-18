// Private Flow for Mac: hold a key (Fn by default) to dictate into any app.
// Audio goes to the same Private Flow bridge the phone uses, so it gets the
// same model and text rules, and the text is pasted into the focused app.
import AppKit
import AVFoundation
import CoreAudio
import CoreImage.CIFilterBuiltins
import ServiceManagement

struct Config: Codable { var endpoint: String; var token: String }

let home = FileManager.default.homeDirectoryForCurrentUser
let configURL = home.appendingPathComponent("Library/Application Support/Private Flow/config.json")
// The bridge's state folder on this Mac: its text settings and replacements live here,
// so one list serves the phone and the Mac. Read by the bridge on every recording.
let bridgeFolder = ProcessInfo.processInfo.environment["XDG_DATA_HOME"].map { URL(fileURLWithPath: $0) }
    .map { $0.appendingPathComponent("private-flow") } ?? home.appendingPathComponent(".local/share/private-flow")
let settingsURL = bridgeFolder.appendingPathComponent("settings.json")
let replacementsURL = bridgeFolder.appendingPathComponent("replacements.json")
// The dictation key: one modifier key, or several held together, chosen in Settings.
// Left and right keys count separately. The masks are the device-dependent bits
// of the modifier flags (IOLLEvent.h); Fn has none and uses .function.
let modifierKeys: [(code: UInt16, name: String, mask: UInt)] = [
    (63, "Fn", 0), (59, "Left Control", 0x01), (62, "Right Control", 0x2000),
    (58, "Left Option", 0x20), (61, "Right Option", 0x40), (55, "Left Command", 0x08),
    (54, "Right Command", 0x10), (56, "Left Shift", 0x02), (60, "Right Shift", 0x04)]

func heldKeys(_ flags: NSEvent.ModifierFlags) -> Set<UInt16> {
    Set(modifierKeys.filter { $0.mask == 0 ? flags.contains(.function) : flags.rawValue & $0.mask != 0 }.map(\.code))
}

func dictationKeys() -> Set<UInt16> {
    let saved = (defaults.array(forKey: "dictationKeys") as? [Int] ?? []).map { UInt16($0) }
    return saved.isEmpty ? [63] : Set(saved)
}

func keyName(_ keys: Set<UInt16>) -> String {
    modifierKeys.filter { keys.contains($0.code) }.map(\.name).joined(separator: " + ")
}

func holdMessage() -> String { "Hold \(keyName(dictationKeys())) to dictate" }
let silenceLevel: Float = -48  // dBFS; a recording never louder than this has no speech in it
let defaults = UserDefaults.standard

func preference(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }

func readJSON(_ url: URL) -> [String: Any] {
    (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
}

func writePrivateJSON(_ object: Any, to url: URL) throws {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    try data.write(to: url, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
}

enum IconState { case idle, recording, transcribing, disabled }

// Two icon sets, picked under Icon in the menu. Each glyph is drawn black, so it can be
// used as a template image that follows the menu bar's colours.
enum IconStyle: String, CaseIterable {
    case micLock, padlock
    var title: String { self == .micLock ? "Mic Lock" : "Padlock" }
    static var current: IconStyle { IconStyle(rawValue: defaults.string(forKey: "iconStyle") ?? "") ?? .micLock }
}

// A padlock with a microphone (or, while transcribing, three dots) cut out of its body.
// Drawn by hand for a short shackle and a tall body.
func padlockGlyph(_ s: CGFloat, dots: Bool) -> NSImage {
    NSImage(size: NSSize(width: s, height: s), flipped: false) { _ in
        NSColor.black.set()
        NSBezierPath(roundedRect: NSRect(x: s * 0.14, y: s * 0.05, width: s * 0.72, height: s * 0.58), xRadius: s * 0.13, yRadius: s * 0.13).fill()
        let shackle = NSBezierPath()
        shackle.lineWidth = s * 0.095
        shackle.move(to: NSPoint(x: s * 0.31, y: s * 0.60))
        shackle.line(to: NSPoint(x: s * 0.31, y: s * 0.72))
        shackle.appendArc(withCenter: NSPoint(x: s * 0.5, y: s * 0.72), radius: s * 0.19, startAngle: 180, endAngle: 0, clockwise: true)
        shackle.line(to: NSPoint(x: s * 0.69, y: s * 0.60))
        shackle.stroke()
        let inner = NSImage(systemSymbolName: dots ? "ellipsis" : "mic.fill", accessibilityDescription: nil)!
            .withSymbolConfiguration(.init(pointSize: s * 0.36, weight: .bold))!
        inner.draw(in: NSRect(x: (s - inner.size.width) / 2, y: s * 0.34 - inner.size.height / 2, width: inner.size.width, height: inner.size.height),
                   from: .zero, operation: .destinationOut, fraction: 1)
        return true
    }
}

// A padlock silhouette whose shackle is the microphone's head, with the microphone
// drawn as lines cut out of it. Coordinates are from the original 1080-point SVG.
func micLockGlyph(_ s: CGFloat) -> NSImage {
    NSImage(size: NSSize(width: s, height: s), flipped: true) { _ in
        let minX: CGFloat = 247.777, minY: CGFloat = 261.959, w: CGFloat = 508.234, h: CGFloat = 625.027
        let k = s * 0.94 / h, ox = (s - w * k) / 2, oy = (s - h * k) / 2
        func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: ox + (x - minX) * k, y: oy + (y - minY) * k) }
        let body = NSBezierPath()
        body.move(to: p(344.195, 419.657))
        body.curve(to: p(501.894, 261.959), controlPoint1: p(344.195, 332.563), controlPoint2: p(414.799, 261.959))
        body.curve(to: p(659.592, 419.657), controlPoint1: p(588.988, 261.959), controlPoint2: p(659.592, 332.563))
        body.line(to: p(659.592, 480.809))
        body.curve(to: p(756.011, 584.953), controlPoint1: p(713.525, 484.909), controlPoint2: p(756.011, 529.97))
        body.line(to: p(756.011, 782.539))
        body.curve(to: p(651.563, 886.986), controlPoint1: p(756.011, 840.223), controlPoint2: p(709.248, 886.986))
        body.line(to: p(352.224, 886.986))
        body.curve(to: p(247.777, 782.539), controlPoint1: p(294.54, 886.986), controlPoint2: p(247.777, 840.223))
        body.line(to: p(247.777, 584.953))
        body.curve(to: p(344.195, 480.809), controlPoint1: p(247.777, 529.97), controlPoint2: p(290.262, 484.909))
        body.close()
        NSColor.black.set()
        body.fill()
        let mic = NSBezierPath()
        mic.lineWidth = 34 * k
        mic.lineCapStyle = .round
        mic.move(to: p(422.039, 419.433))
        mic.curve(to: p(501.894, 335.598), controlPoint1: p(422.039, 373.132), controlPoint2: p(457.791, 335.598))
        mic.curve(to: p(581.749, 419.433), controlPoint1: p(545.997, 335.598), controlPoint2: p(581.749, 373.132))
        mic.line(to: p(581.749, 554.135))
        mic.curve(to: p(501.894, 637.971), controlPoint1: p(581.749, 600.436), controlPoint2: p(545.997, 637.971))
        mic.curve(to: p(422.039, 554.135), controlPoint1: p(457.791, 637.971), controlPoint2: p(422.039, 600.436))
        mic.close()
        mic.move(to: p(501.892, 719.259)); mic.line(to: p(501.892, 809.063))
        mic.move(to: p(401.641, 809.063)); mic.line(to: p(602.143, 809.063))
        mic.move(to: p(662.981, 546.56))
        mic.curve(to: p(655.139, 622.071), controlPoint1: p(662.981, 573.283), controlPoint2: p(664.733, 596.267))
        mic.curve(to: p(349.585, 624.526), controlPoint1: p(607.526, 750.128), controlPoint2: p(399.699, 751.257))
        mic.curve(to: p(340.802, 546.56), controlPoint1: p(338.972, 597.686), controlPoint2: p(340.802, 574.441))
        NSGraphicsContext.current!.compositingOperation = .destinationOut
        mic.stroke()
        return true
    }
}

// Every state uses the same canvas, so the menu bar doesn't shift when the box appears.
// Recording and transcribing draw a red or green box into the image, because the menu
// bar ignores tint colours; the glyph is then white.
func menuBarIcon(_ state: IconState, style: IconStyle = .current) -> NSImage {
    let canvas = NSSize(width: 26, height: 20), s: CGFloat = 17
    let box: NSColor? = state == .recording ? .systemRed : state == .transcribing ? .systemGreen : nil
    let glyph = style == .micLock ? micLockGlyph(s) : padlockGlyph(s, dots: state == .transcribing)
    let image = NSImage(size: canvas, flipped: false) { rect in
        if let box {
            box.set()
            NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
        }
        let place = NSRect(x: (canvas.width - s) / 2, y: (canvas.height - s) / 2, width: s, height: s)
        let colored = box == nil ? glyph : NSImage(size: glyph.size, flipped: false) { square in
            glyph.draw(in: square)
            NSColor.white.set()
            square.fill(using: .sourceAtop)
            return true
        }
        colored.draw(in: place, from: .zero, operation: .sourceOver, fraction: state == .disabled ? 0.35 : 1)
        return true
    }
    image.isTemplate = box == nil
    image.accessibilityDescription = "Private Flow"
    return image
}

// The app's Finder icon: the mic lock in white on a purple rounded square. build.sh
// runs the app with --write-icon to make the .icns from this.
func appIcon(_ size: CGFloat) -> NSImage {
    NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
        let tile = NSRect(x: size * 0.1, y: size * 0.1, width: size * 0.8, height: size * 0.8)
        NSGradient(starting: NSColor(srgbRed: 0.52, green: 0.40, blue: 0.96, alpha: 1),
                   ending: NSColor(srgbRed: 0.33, green: 0.20, blue: 0.80, alpha: 1))!
            .draw(in: NSBezierPath(roundedRect: tile, xRadius: size * 0.18, yRadius: size * 0.18), angle: -90)
        let glyph = micLockGlyph(size * 0.56)
        let white = NSImage(size: glyph.size, flipped: false) { square in
            glyph.draw(in: square)
            NSColor.white.set()
            square.fill(using: .sourceAtop)
            return true
        }
        white.draw(in: NSRect(x: size * 0.22, y: size * 0.22, width: size * 0.56, height: size * 0.56))
        return true
    }
}

func microphones() -> [AVCaptureDevice] {
    AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
}

func chosenMicrophone() -> AVCaptureDevice? {
    if let id = defaults.string(forKey: "microphone"), let device = AVCaptureDevice(uniqueID: id) { return device }
    return automaticMicrophone()
}

// The system default, unless that's a Bluetooth device (a speaker or headset that
// macOS switched to on connecting): then the built-in microphone, if there is one.
func automaticMicrophone() -> AVCaptureDevice? {
    let systemDefault = AVCaptureDevice.default(for: .audio)
    let transport = { (device: AVCaptureDevice) in UInt32(bitPattern: device.transportType) }
    guard let device = systemDefault,
          [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE].contains(transport(device)) else { return systemDefault }
    return microphones().first { transport($0) == kAudioDeviceTransportTypeBuiltIn } ?? systemDefault
}

// 16-kHz mono 16-bit PCM from the chosen microphone, with its loudness as it comes in.
final class Recorder: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    let output = AVCaptureAudioDataOutput()
    let queue = DispatchQueue(label: "dev.privateflow.audio")
    var pcm = Data()
    var loudest: Float = -160
    var onLevel: ((Float) -> Void)?

    override init() {
        super.init()
        output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
                                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
                                AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
        output.setSampleBufferDelegate(self, queue: queue)
        session.addOutput(output)
    }

    // Connects the microphone without turning it on. Done ahead of time, the first
    // recording starts in about 0.15 s instead of up to 0.75 s.
    func use(_ device: AVCaptureDevice) -> Bool {
        if (session.inputs.first as? AVCaptureDeviceInput)?.device.uniqueID == device.uniqueID { return true }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.inputs.forEach { session.removeInput($0) }
        guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return false }
        session.addInput(input)
        return true
    }

    // Blocks while the microphone starts, so call it off the main thread.
    func start(_ device: AVCaptureDevice) -> Bool {
        guard use(device) else { return false }
        queue.sync { pcm = Data(); loudest = -160 }
        session.startRunning()
        return session.isRunning
    }

    func stop() -> (pcm: Data, loudest: Float) {
        session.stopRunning()
        return queue.sync { (pcm, loudest) }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let block = CMSampleBufferGetDataBuffer(buffer) else { return }
        var chunk = Data(count: CMBlockBufferGetDataLength(block))
        chunk.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
        pcm.append(chunk)
        let level = chunk.withUnsafeBytes { raw -> Float in
            let samples = raw.bindMemory(to: Int16.self)
            guard !samples.isEmpty else { return -160 }
            var sum: Float = 0
            for sample in samples { let value = Float(sample) / 32768; sum += value * value }
            return 10 * log10(max(sum / Float(samples.count), 1e-16))
        }
        loudest = max(loudest, level)
        onLevel?(level)
    }
}

func wav(_ pcm: Data) -> Data {
    var data = Data()
    func text(_ value: String) { data.append(value.data(using: .ascii)!) }
    func u32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    func u16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    text("RIFF"); u32(36 + UInt32(pcm.count)); text("WAVEfmt ")
    u32(16); u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16)
    text("data"); u32(UInt32(pcm.count)); data.append(pcm)
    return data
}

// Bars showing the last few loudness readings.
// The text on either side of the cursor in the focused field, read through
// Accessibility. A nil side couldn't be read (Terminal, some Electron apps), and
// password fields are never read. The bridge uses it to decide the final period
// and the first capital; the app uses it for the spaces around the pasted text.
struct CursorContext { var before: String?; var after: String? }

func cursorContext() -> CursorContext {
    let system = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(system, 0.25)
    var focused: CFTypeRef?
    guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
          let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return CursorContext() }
    let field = focused as! AXUIElement
    var role: CFTypeRef?, subrole: CFTypeRef?, rangeValue: CFTypeRef?, value: CFTypeRef?
    AXUIElementCopyAttributeValue(field, kAXRoleAttribute as CFString, &role)
    AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &subrole)
    guard [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role as? String ?? ""),
          subrole as? String != kAXSecureTextFieldSubrole else { return CursorContext() }
    var range = CFRange()
    guard AXUIElementCopyAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
          let rangeValue, CFGetTypeID(rangeValue) == AXValueGetTypeID(),
          AXValueGetValue(rangeValue as! AXValue, .cfRange, &range),
          AXUIElementCopyAttributeValue(field, kAXValueAttribute as CFString, &value) == .success,
          let text = (value as? String).map({ $0 as NSString }),
          range.location >= 0, range.length >= 0, range.location + range.length <= text.length else { return CursorContext() }
    let end = range.location + range.length
    let start = max(0, range.location - 80)
    return CursorContext(before: text.substring(with: NSRange(location: start, length: range.location - start)),
                         after: text.substring(with: NSRange(location: end, length: min(80, text.length - end))))
}

// The X-Cursor-Context header: "before=…&after=…", leaving out a side that couldn't be read.
func contextHeader(_ context: CursorContext) -> String {
    let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    let sides = [("before", context.before), ("after", context.after)].compactMap { name, text in
        text?.addingPercentEncoding(withAllowedCharacters: plain).map { "\(name)=\($0)" }
    }
    return sides.isEmpty ? "unknown=1" : sides.joined(separator: "&")
}

// A space before the text when it would run into a word, and one after unless a
// space or punctuation already follows.
func spaced(_ text: String, _ context: CursorContext) -> String {
    var result = text
    if let last = context.before?.last, !last.isWhitespace, !"([{\"'“‘/".contains(last),
       let first = result.first, !",.;:!?)]}".contains(first) {
        result = " " + result
    }
    if result.hasSuffix("\n") { return result }
    if let next = context.after?.first, next.isWhitespace || ",.;:!?)]}".contains(next) { return result }
    return result + " "
}

final class LevelView: NSView {
    var levels = [Float](repeating: -160, count: 14)
    func push(_ level: Float) { levels.removeFirst(); levels.append(level); needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        let width = bounds.width / CGFloat(levels.count)
        NSColor.labelColor.setFill()
        for (index, level) in levels.enumerated() {
            let fraction = CGFloat(min(max((level + 60) / 45, 0.08), 1))
            let height = bounds.height * fraction
            let bar = NSRect(x: CGFloat(index) * width + 1, y: (bounds.height - height) / 2, width: width - 2, height: height)
            NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}

// A small pill near the bottom of the screen while recording and transcribing.
final class Overlay {
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 150, height: 36),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    let dot = NSImageView(image: NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)!)
    let meter = LevelView()
    let label = NSTextField(labelWithString: "Transcribing…")

    init() {
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let background = NSVisualEffectView(frame: panel.contentRect(forFrameRect: panel.frame))
        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 18
        background.layer?.masksToBounds = true
        dot.contentTintColor = .systemRed
        dot.symbolConfiguration = .init(pointSize: 10, weight: .regular)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        let row = NSStackView(views: [dot, meter, label])
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(row)
        NSLayoutConstraint.activate([
            row.centerXAnchor.constraint(equalTo: background.centerXAnchor),
            row.centerYAnchor.constraint(equalTo: background.centerYAnchor),
            meter.widthAnchor.constraint(equalToConstant: 84),
            meter.heightAnchor.constraint(equalToConstant: 18),
        ])
        panel.contentView = background
    }

    func show(recording: Bool) {
        dot.isHidden = !recording
        meter.isHidden = !recording
        label.isHidden = recording
        if recording { meter.levels = meter.levels.map { _ in -160 }; meter.needsDisplay = true }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let area = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: area.midX - panel.frame.width / 2, y: area.minY + 48))
        }
        panel.orderFrontRegardless()
    }

    func hide() { panel.orderOut(nil) }
}

// Text settings shared with the bridge, plus this Mac's own recording options.
final class SettingsWindow: NSObject, NSWindowDelegate {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 700),
                          styleMask: [.titled, .closable], backing: .buffered, defer: true)
    let words = NSTextView.scrollableTextView()
    let replacements = NSTextView.scrollableTextView()
    let fillers = NSButton(checkboxWithTitle: "Remove filler words (um, uh)", target: nil, action: nil)
    let punctuation = NSButton(checkboxWithTitle: "Spoken punctuation (\"period\", \"comma\", \"new line\")", target: nil, action: nil)
    let emoji = NSButton(checkboxWithTitle: "Spoken emoji (\"fire emoji\" → 🔥)", target: nil, action: nil)
    let skipSilence = NSButton(checkboxWithTitle: "Skip recordings with no speech", target: nil, action: nil)
    let overlay = NSButton(checkboxWithTitle: "Show recording overlay", target: nil, action: nil)
    let sounds = NSButton(checkboxWithTitle: "Play a sound when recording starts and stops", target: nil, action: nil)
    let message = NSTextField(labelWithString: "")
    let keyField = NSTextField(labelWithString: "")
    let changeKeyButton = NSButton(title: "Change…", target: nil, action: nil)
    var chosenKeys: Set<UInt16> = []
    var recordedKeys: Set<UInt16> = []
    var keyMonitor: Any?
    var onSave: () -> Void = {}

    override init() {
        super.init()
        window.title = "Private Flow Settings"
        window.isReleasedWhenClosed = false
        window.delegate = self
        for view in [words, replacements] {
            let text = view.documentView as! NSTextView
            text.font = .systemFont(ofSize: 13)
            text.isRichText = false
            text.isAutomaticQuoteSubstitutionEnabled = false
            text.isAutomaticDashSubstitutionEnabled = false
            text.isAutomaticSpellingCorrectionEnabled = false
            text.isAutomaticTextReplacementEnabled = false
            view.borderType = .bezelBorder
        }
        let save = NSButton(title: "Save", target: self, action: #selector(saveSettings))
        save.keyEquivalent = "\r"
        let cancel = NSButton(title: "Close", target: self, action: #selector(closeWindow))
        message.textColor = .secondaryLabelColor
        keyField.font = .boldSystemFont(ofSize: 13)
        changeKeyButton.target = self
        changeKeyButton.action = #selector(changeKey)
        let keyRow = NSStackView(views: [NSTextField(labelWithString: "Dictation key:"), keyField, changeKeyButton])
        let buttons = NSStackView(views: [message, NSView(), cancel, save])
        let stack = NSStackView(views: [
            heading("Custom words"),
            note("One per line. Names, brands and acronyms are spelled your way."),
            words,
            heading("Replacements"),
            note("One per line: spoken phrase = text, e.g. smiley face = 🙂"),
            replacements,
            heading("Text (phone and Mac)"), fillers, punctuation, emoji,
            heading("This Mac"), keyRow,
            note("Hold it to dictate. One key, or several together, such as Right Option or Control + Option.\nKeys you seldom use in shortcuts work best."),
            skipSilence, overlay, sounds,
            buttons,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.setCustomSpacing(16, after: replacements)
        stack.setCustomSpacing(16, after: emoji)
        stack.setCustomSpacing(16, after: sounds)
        for view in [words, replacements, buttons] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }
        words.heightAnchor.constraint(equalToConstant: 170).isActive = true
        replacements.heightAnchor.constraint(equalToConstant: 120).isActive = true
        window.contentView = stack
    }

    func heading(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .boldSystemFont(ofSize: 13)
        return field
    }

    func note(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 11)
        field.textColor = .secondaryLabelColor
        return field
    }

    func text(_ view: NSScrollView) -> NSTextView { view.documentView as! NSTextView }

    func show() {
        let settings = readJSON(settingsURL)
        text(words).string = ((settings["words"] as? [String]) ?? []).joined(separator: "\n")
        text(replacements).string = readJSON(replacementsURL).compactMap { key, value in
            (value as? String).map { "\(key) = \($0)" }
        }.sorted().joined(separator: "\n")
        fillers.state = (settings["remove_fillers"] as? Bool ?? true) ? .on : .off
        punctuation.state = (settings["spoken_punctuation"] as? Bool ?? true) ? .on : .off
        emoji.state = (settings["spoken_emoji"] as? Bool ?? true) ? .on : .off
        skipSilence.state = preference("skipSilence", true) ? .on : .off
        overlay.state = preference("overlay", true) ? .on : .off
        sounds.state = preference("sounds", false) ? .on : .off
        stopRecordingKey()
        chosenKeys = dictationKeys()
        keyField.stringValue = keyName(chosenKeys)
        message.stringValue = ""
        if !window.isVisible { window.center() }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func lines(_ view: NSScrollView) -> [String] {
        text(view).string.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    @objc func saveSettings() {
        var settings = readJSON(settingsURL)  // keeps keys this window doesn't show
        settings["words"] = lines(words)
        settings["remove_fillers"] = fillers.state == .on
        settings["spoken_punctuation"] = punctuation.state == .on
        settings["spoken_emoji"] = emoji.state == .on
        var pairs: [String: String] = [:]
        for line in lines(replacements) {
            guard let equals = line.firstIndex(of: "=") else {
                message.stringValue = "Replacement needs an = sign: \(line)"
                return
            }
            let phrase = line[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if !phrase.isEmpty { pairs[phrase] = value }
        }
        do {
            try FileManager.default.createDirectory(at: bridgeFolder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try writePrivateJSON(settings, to: settingsURL)
            try writePrivateJSON(pairs, to: replacementsURL)
        } catch {
            message.stringValue = "Couldn't save: \(error.localizedDescription)"
            return
        }
        defaults.set(skipSilence.state == .on, forKey: "skipSilence")
        defaults.set(overlay.state == .on, forKey: "overlay")
        defaults.set(sounds.state == .on, forKey: "sounds")
        defaults.set(chosenKeys.map { Int($0) }.sorted(), forKey: "dictationKeys")
        onSave()
        window.close()  // on a problem it returned above, leaving the window open with the message
    }

    @objc func closeWindow() { window.close() }

    func windowWillClose(_ notification: Notification) { stopRecordingKey() }

    // Records the dictation key: everything held down until all of it is let go.
    // Only modifier keys count, since any other key would also type.
    @objc func changeKey() {
        if keyMonitor != nil {
            stopRecordingKey()
            return
        }
        recordedKeys = []
        keyField.stringValue = "Press the key or keys, then let go…"
        changeKeyButton.title = "Cancel"
        message.stringValue = ""
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 { self.stopRecordingKey() }  // Esc
                else { self.message.stringValue = "Use Fn, Control, Option, Command or Shift, alone or together." }
                return nil
            }
            let held = heldKeys(event.modifierFlags)
            self.recordedKeys.formUnion(held)
            if held.isEmpty && !self.recordedKeys.isEmpty {
                self.chosenKeys = self.recordedKeys
                self.stopRecordingKey()
            }
            return nil
        }
    }

    func stopRecordingKey() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        keyField.stringValue = keyName(chosenKeys)
        changeKeyButton.title = "Change…"
    }
}

// Pairs a phone: issues the same single-use code as the bridge's `pair` command, by
// writing the bridge's pairing.json, and shows it as a QR code for the phone app to scan.
final class PairWindow: NSObject {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 460),
                          styleMask: [.titled, .closable], backing: .buffered, defer: true)
    let qr = NSImageView()
    let manual = NSTextField(wrappingLabelWithString: "")

    override init() {
        super.init()
        window.title = "Pair a Phone"
        window.isReleasedWhenClosed = false
        qr.imageScaling = .scaleProportionallyUpOrDown
        qr.widthAnchor.constraint(equalToConstant: 260).isActive = true
        qr.heightAnchor.constraint(equalToConstant: 260).isActive = true
        let steps = NSTextField(wrappingLabelWithString: "Open Private Flow on your phone and tap Scan QR code. The phone needs Tailscale on, signed into your account.")
        manual.font = .systemFont(ofSize: 11)
        manual.textColor = .secondaryLabelColor
        manual.isSelectable = true
        let fresh = NSButton(title: "New Code", target: self, action: #selector(issue))
        let done = NSButton(title: "Done", target: self, action: #selector(close))
        done.keyEquivalent = "\r"
        let buttons = NSStackView(views: [NSView(), fresh, done])
        let stack = NSStackView(views: [qr, steps, manual, buttons])
        stack.orientation = .vertical
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        for view in [steps, manual, buttons] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }
        window.contentView = stack
    }

    func show() {
        guard issue() else { return }
        if !window.isVisible { window.center() }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @discardableResult @objc func issue() -> Bool {
        guard let endpoint = try? String(contentsOf: bridgeFolder.appendingPathComponent("endpoint"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines), !endpoint.isEmpty else {
            let alert = NSAlert()
            alert.messageText = "The bridge isn't running on this Mac"
            alert.informativeText = "Start it with ./mac/install.sh, then try again."
            alert.runModal()
            return false
        }
        var bytes = [UInt8](repeating: 0, count: 4)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return false }
        let code = bytes.map { String(format: "%02x", $0) }.joined()
        do {
            try writePrivateJSON(["code": code, "expires": Date().timeIntervalSince1970 + 900],
                                 to: bridgeFolder.appendingPathComponent("pairing.json"))
        } catch {
            manual.stringValue = "Couldn't write a pairing code: \(error.localizedDescription)"
            return false
        }
        // The same link as the bridge's `pair` command (Python's urlencode).
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let link = "privateflow://pair?url=\(endpoint.addingPercentEncoding(withAllowedCharacters: plain) ?? "")&code=\(code)"
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(link.utf8)
        filter.correctionLevel = "M"
        if let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)) {
            let rep = NSCIImageRep(ciImage: output)
            let image = NSImage(size: rep.size)
            image.addRepresentation(rep)
            qr.image = image
        }
        manual.stringValue = "Or enter it by hand: address \(endpoint), code \(code). Single use; expires in 15 minutes."
        return true
    }

    @objc func close() { window.close() }
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let recentItem = NSMenuItem(title: "Recent", action: nil, keyEquivalent: "")
    let microphoneItem = NSMenuItem(title: "Microphone", action: nil, keyEquivalent: "")
    let iconItem = NSMenuItem(title: "Icon", action: nil, keyEquivalent: "")
    let enabledItem = NSMenuItem(title: "Enabled", action: #selector(toggleEnabled), keyEquivalent: "")
    let loginItem = NSMenuItem(title: "Start at Login", action: #selector(toggleLogin), keyEquivalent: "")
    let recorder = Recorder()
    let control = DispatchQueue(label: "dev.privateflow.control")  // starts and stops the microphone in order
    let overlay = Overlay()
    let settings = SettingsWindow()
    let pairing = PairWindow()
    var enabled = preference("enabled", true)
    var recording = false
    var startedAt = Date()
    var otherKeyPressed = false
    var busy = false
    var history: [String] = []  // this session's transcripts, newest first; never written to disk

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        menu.delegate = self
        statusLine.isEnabled = false
        recentItem.submenu = NSMenu()
        microphoneItem.submenu = NSMenu()
        iconItem.submenu = NSMenu()
        for style in IconStyle.allCases {
            let item = NSMenuItem(title: style.title, action: #selector(chooseIcon(_:)), keyEquivalent: "")
            item.representedObject = style.rawValue
            item.image = menuBarIcon(.idle, style: style)
            item.target = self
            iconItem.submenu!.addItem(item)
        }
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        let pairItem = NSMenuItem(title: "Pair a Phone…", action: #selector(showPairing), keyEquivalent: "")
        for item in [enabledItem, loginItem, pairItem, settingsItem] { item.target = self }
        for item in [statusLine, .separator(), recentItem, microphoneItem, iconItem, .separator(),
                     enabledItem, loginItem, pairItem, settingsItem, .separator()] { menu.addItem(item) }
        menu.addItem(NSMenuItem(title: "Quit Private Flow", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        status.menu = menu
        NSApp.mainMenu = editMenu()
        refresh(holdMessage())
        settings.onSave = { [weak self] in self?.refresh(self?.enabled == true ? holdMessage() : "Off") }

        recorder.onLevel = { [weak self] level in DispatchQueue.main.async { self?.overlay.meter.push(level) } }
        AVCaptureDevice.requestAccess(for: .audio) { granted in if granted { self.prepareMicrophone() } }
        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(prompt) { refresh("Allow Accessibility, then relaunch") }
        NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] in self?.flagsChanged($0) }
        // The dictation key held with another key (Fn+arrow, Fn+Delete) is a shortcut, not dictation.
        NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] _ in self?.otherKeyPressed = true }
    }

    // Without a main menu, Cut, Copy and Paste don't work in the Settings window.
    func editMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let main = NSMenu()
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        editItem.submenu = edit
        main.addItem(editItem)
        return main
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === status.menu else { return }
        for item in iconItem.submenu!.items { item.state = item.representedObject as? String == IconStyle.current.rawValue ? .on : .off }
        let recent = recentItem.submenu!
        recent.removeAllItems()
        if history.isEmpty { recent.addItem(withTitle: "Nothing yet", action: nil, keyEquivalent: "").isEnabled = false }
        for text in history {
            let line = text.replacingOccurrences(of: "\n", with: " ")
            let item = NSMenuItem(title: line.count > 60 ? String(line.prefix(60)) + "…" : line,
                                  action: #selector(copyTranscript(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = text
            item.toolTip = "Click to copy"
            recent.addItem(item)
        }

        let current = chosenMicrophone()
        microphoneItem.title = "Microphone: \(current?.localizedName ?? "none")"
        let list = microphoneItem.submenu!
        list.removeAllItems()
        let automatic = NSMenuItem(title: "Automatic (\(automaticMicrophone()?.localizedName ?? "none"))",
                                   action: #selector(chooseMicrophone(_:)), keyEquivalent: "")
        automatic.toolTip = "The system default, but the built-in microphone instead of a Bluetooth one"
        automatic.state = defaults.string(forKey: "microphone") == nil ? .on : .off
        list.addItem(automatic)
        list.addItem(.separator())
        for device in microphones() {
            let item = NSMenuItem(title: device.localizedName, action: #selector(chooseMicrophone(_:)), keyEquivalent: "")
            item.representedObject = device.uniqueID
            item.state = defaults.string(forKey: "microphone") == device.uniqueID ? .on : .off
            list.addItem(item)
        }
        for item in list.items { item.target = self }
    }

    @objc func copyTranscript(_ sender: NSMenuItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(sender.representedObject as? String ?? "", forType: .string)
    }

    @objc func chooseIcon(_ sender: NSMenuItem) {
        defaults.set(sender.representedObject as? String, forKey: "iconStyle")
        refresh(statusLine.title)
    }

    @objc func chooseMicrophone(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { defaults.set(id, forKey: "microphone") }
        else { defaults.removeObject(forKey: "microphone") }
        prepareMicrophone()
    }

    func prepareMicrophone() {
        control.async { if let device = chosenMicrophone() { _ = self.recorder.use(device) } }
    }

    @objc func showSettings() { settings.show() }
    @objc func showPairing() { pairing.show() }

    // Starts when exactly the dictation keys are held and stops when one is let go.
    // Another modifier joining in makes it a shortcut, which is thrown away.
    func flagsChanged(_ event: NSEvent) {
        let held = heldKeys(event.modifierFlags), keys = dictationKeys()
        if !recording {
            if held == keys { startRecording() }
        } else if !keys.isSubset(of: held) {
            stopRecording()
        } else if held != keys {
            otherKeyPressed = true
        }
    }

    func startRecording() {
        guard enabled, !busy, !recording else { return }
        guard let device = chosenMicrophone() else {
            refresh("No microphone found")
            return
        }
        recording = true
        startedAt = Date()
        otherKeyPressed = false
        setIcon(.recording)
        if preference("sounds", false) { NSSound(named: "Tink")?.play() }
        if preference("overlay", true) { overlay.show(recording: true) }
        control.async {
            guard !self.recorder.start(device) else { return }
            DispatchQueue.main.async {
                self.recording = false
                self.overlay.hide()
                self.refresh("Microphone unavailable")
            }
        }
    }

    func stopRecording() {
        guard recording else { return }
        recording = false
        if preference("sounds", false) { NSSound(named: "Pop")?.play() }
        let tooShort = otherKeyPressed || Date().timeIntervalSince(startedAt) < 0.3
        let context = cursorContext()
        control.async {
            let result = self.recorder.stop()
            DispatchQueue.main.async {
                if tooShort || result.pcm.isEmpty {
                    self.overlay.hide()
                    self.refresh(self.statusLine.title)
                } else if preference("skipSilence", true) && result.loudest < silenceLevel {
                    self.overlay.hide()
                    self.refresh("Skipped: no speech heard")
                } else {
                    self.transcribe(wav(result.pcm), context)
                }
            }
        }
    }

    func transcribe(_ audio: Data, _ context: CursorContext) {
        guard let config = try? JSONDecoder().decode(Config.self, from: Data(contentsOf: configURL)),
              let url = URL(string: config.endpoint + "/transcribe") else {
            finish("Not paired with the bridge", failed: true)
            return
        }
        busy = true
        setIcon(.transcribing)
        if preference("overlay", true) { overlay.show(recording: false) }
        var request = URLRequest(url: url, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        request.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        request.setValue(contextHeader(context), forHTTPHeaderField: "X-Cursor-Context")
        URLSession.shared.uploadTask(with: request, from: audio) { data, _, error in
            let reply = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            DispatchQueue.main.async {
                self.busy = false
                if let text = reply?["text"] as? String {
                    if !text.isEmpty {
                        self.paste(spaced(text, context))
                        self.history.insert(text, at: 0)
                        self.history = Array(self.history.prefix(10))
                    }
                    self.finish(holdMessage(), failed: false)
                } else {
                    self.finish((reply?["error"] as? String) ?? error?.localizedDescription ?? "The bridge didn't answer", failed: true)
                }
            }
        }.resume()
    }

    func finish(_ message: String, failed: Bool) {
        overlay.hide()
        refresh(message)
        if failed { NSSound.beep() }
    }

    // Paste through the clipboard, then put back what was on it.
    func paste(_ text: String) {
        let board = NSPasteboard.general
        let saved = (board.pasteboardItems ?? []).map { item -> NSPasteboardItem in
            let copy = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        }
        board.clearContents()
        board.setString(text, forType: .string)
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: down)  // V
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            board.clearContents()
            if !saved.isEmpty { board.writeObjects(saved) }
        }
    }

    // The padlock follows the menu bar's colours. Recording and transcribing draw their
    // red and green boxes into the image itself: macOS ignores tints in the menu bar.
    func setIcon(_ state: IconState) {
        status.button?.image = menuBarIcon(state)
    }

    func refresh(_ message: String) {
        statusLine.title = message
        enabledItem.state = enabled ? .on : .off
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        if !recording && !busy { setIcon(enabled ? .idle : .disabled) }
    }

    @objc func toggleEnabled() {
        enabled.toggle()
        defaults.set(enabled, forKey: "enabled")
        refresh(enabled ? holdMessage() : "Off")
    }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
            refresh(statusLine.title)
        } catch {
            refresh("Couldn't change Start at Login: \(error.localizedDescription)")
        }
    }
}

// `PrivateFlow --write-icon <folder.iconset>` writes the app icon's PNGs for iconutil.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--write-icon" {
    let folder = URL(fileURLWithPath: CommandLine.arguments[2])
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let pixels = points * scale
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            appIcon(CGFloat(pixels)).draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
            NSGraphicsContext.restoreGraphicsState()
            let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
            try rep.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
        }
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
