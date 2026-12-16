// Private Flow for Mac: hold Fn to dictate into any app.
// Audio goes to the same Private Flow bridge the phone uses, so it gets the
// same model and text rules, and the text is pasted into the focused app.
import AppKit
import AVFoundation
import ServiceManagement

struct Config: Codable { var endpoint: String; var token: String }

let configURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/Private Flow/config.json")
let fnKeyCode: UInt16 = 63

final class App: NSObject, NSApplicationDelegate {
    let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let enabledItem = NSMenuItem(title: "Enabled", action: #selector(toggleEnabled), keyEquivalent: "")
    let loginItem = NSMenuItem(title: "Start at Login", action: #selector(toggleLogin), keyEquivalent: "")
    let audioURL = FileManager.default.temporaryDirectory.appendingPathComponent("private-flow.wav")
    var enabled = UserDefaults.standard.object(forKey: "enabled") as? Bool ?? true
    var recorder: AVAudioRecorder?
    var startedAt = Date()
    var otherKeyPressed = false
    var busy = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        statusLine.isEnabled = false
        enabledItem.target = self
        loginItem.target = self
        for item in [statusLine, .separator(), enabledItem, loginItem, .separator()] { menu.addItem(item) }
        menu.addItem(NSMenuItem(title: "Quit Private Flow", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        status.menu = menu
        refresh("Hold Fn to dictate")

        AVCaptureDevice.requestAccess(for: .audio) { _ in }
        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(prompt) { refresh("Allow Accessibility, then relaunch") }
        NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] in self?.flagsChanged($0) }
        // Fn held with another key (Fn+arrow, Fn+Delete) is a shortcut, not dictation.
        NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] _ in self?.otherKeyPressed = true }
    }

    func flagsChanged(_ event: NSEvent) {
        guard event.keyCode == fnKeyCode else { return }
        if event.modifierFlags.contains(.function) { startRecording() } else { stopRecording() }
    }

    func startRecording() {
        guard enabled, !busy, recorder == nil else { return }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000,
                                       AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                                       AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        guard let newRecorder = try? AVAudioRecorder(url: audioURL, settings: settings), newRecorder.record() else {
            refresh("Microphone unavailable")
            return
        }
        recorder = newRecorder
        startedAt = Date()
        otherKeyPressed = false
        setIcon("mic.fill", tint: .systemRed)
    }

    func stopRecording() {
        guard let finished = recorder else { return }
        finished.stop()
        recorder = nil
        if otherKeyPressed || Date().timeIntervalSince(startedAt) < 0.3 {
            refresh(statusLine.title)
            return
        }
        transcribe()
    }

    func transcribe() {
        guard let config = try? JSONDecoder().decode(Config.self, from: Data(contentsOf: configURL)),
              let url = URL(string: config.endpoint + "/transcribe"),
              let audio = try? Data(contentsOf: audioURL) else {
            refresh("Not paired with the bridge")
            NSSound.beep()
            return
        }
        busy = true
        setIcon("ellipsis.circle")
        var request = URLRequest(url: url, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        request.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        URLSession.shared.uploadTask(with: request, from: audio) { data, _, error in
            let reply = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            DispatchQueue.main.async {
                self.busy = false
                try? FileManager.default.removeItem(at: self.audioURL)
                if let text = reply?["text"] as? String {
                    if !text.isEmpty { self.paste(text) }
                    self.refresh("Hold Fn to dictate")
                } else {
                    self.refresh((reply?["error"] as? String) ?? error?.localizedDescription ?? "The bridge didn't answer")
                    NSSound.beep()
                }
            }
        }.resume()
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

    func setIcon(_ symbol: String, tint: NSColor? = nil) {
        status.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Private Flow")
        status.button?.contentTintColor = tint
    }

    func refresh(_ message: String) {
        statusLine.title = message
        enabledItem.state = enabled ? .on : .off
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        if recorder == nil && !busy { setIcon(enabled ? "mic" : "mic.slash") }
    }

    @objc func toggleEnabled() {
        enabled.toggle()
        UserDefaults.standard.set(enabled, forKey: "enabled")
        refresh(enabled ? "Hold Fn to dictate" : "Off")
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

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
