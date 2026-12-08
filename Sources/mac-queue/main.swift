// - mac-queue: locks on a Mac, each a FIFO queue — agents and the user never collide
//     mac-queue <lock>[,<lock>…] --who <name> -- <command>    the locks held together while the command runs
//     mac-queue status
//     mac-queue daemon                                          the menu bar app, run by its LaunchAgent

import AppKit
import CoreAudio
import IOKit
import MacQueueCore

let socketPath = "/tmp/mac-queue-\(getuid()).sock"
let usage = "mac-queue <lock>[,<lock>…] --who <name> -- <command> | status | daemon\n"

// - The socket's address

func address() -> sockaddr_un {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { socketPath.utf8CString.withUnsafeBytes($0.copyMemory) }
    return address
}

func withAddress<T>(_ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
    var address = address()
    return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
}

func send(_ fd: Int32, _ text: String) {
    _ = text.withCString { write(fd, $0, strlen($0)) }
}

func fail(_ text: String) -> Never {
    FileHandle.standardError.write(text.data(using: .utf8)!)
    exit(2)
}

// - The client: a line to the daemon, then its answer

func connectToDaemon(_ line: String) -> Int32 {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard withAddress({ connect(fd, $0, $1) }) == 0 else { fail("mac-queue: no daemon at \(socketPath) — `mac-queue daemon`, its LaunchAgent\n") }
    send(fd, line + "\n")
    return fd
}

func readAll(_ fd: Int32) -> String {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while case let count = read(fd, &buffer, buffer.count), count > 0 { data.append(buffer, count: count) }
    return String(decoding: data, as: UTF8.self)
}

func hold(locks: [String], who: String, command: [String]) -> Never {
    // - Waited for

    let fd = connectToDaemon(String(decoding: try! JSONSerialization.data(withJSONObject: ["locks": locks, "who": who]), as: UTF8.self))
    FileHandle.standardError.write("mac-queue: waiting for \(locks.joined(separator: ", "))…\n".data(using: .utf8)!)
    var byte: UInt8 = 0
    guard read(fd, &byte, 1) == 1 else { exit(2) }

    // - Held while the command runs

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = command
    try! process.run()
    let signals = [SIGTERM, SIGINT, SIGHUP].map { signalNumber in
        signal(signalNumber, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .global())
        source.setEventHandler { process.terminate() }  // the command stopped with the hold
        source.resume()
        return source
    }
    withExtendedLifetime(signals) { process.waitUntilExit() }
    exit(process.terminationStatus)
}

// - The world the auto mode reads

func idle() -> Double {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
    defer { IOObjectRelease(service) }
    let value = IORegistryEntryCreateCFProperty(service, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber
    return (value?.doubleValue ?? 0) / 1e9
}

func micRunning() -> Bool {
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var device = AudioObjectID(0)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr else { return false }
    address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
    var running: UInt32 = 0
    size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr && running != 0
}

// - The clipboard: the user's, kept while an agent holds it

typealias Clipboard = [[NSPasteboard.PasteboardType: Data]]

func copyClipboard() -> Clipboard {
    (NSPasteboard.general.pasteboardItems ?? []).map { item in
        Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type, $0) } })
    }
}

func restoreClipboard(_ clipboard: Clipboard) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.writeObjects(clipboard.map { types in
        let item = NSPasteboardItem()
        for (type, data) in types { item.setData(data, forType: type) }
        return item
    })
}

// - The menu's words and symbols

let symbols: [Mode: String] = [.auto: "a.circle", .agents: "sparkle", .me: "person"]
let names: [Mode: String] = [.auto: "Auto", .agents: "Agents", .me: "Me"]
let tips: [String: String] = [
    "modes": "At the Mac: screen, clipboard yours; sound, mic auto\nAway: all four agents'",
    "screen": "Auto: agents' after 30 min idle",
    "clipboard": "Auto: agents' after 30 min idle, your clipboard restored",
    "sound": "Auto: agents' except during calls",
    "mic": "Auto: agents' except during calls",
]

func symbol(_ name: String, _ description: String) -> NSImage {
    NSImage(systemSymbolName: name, accessibilityDescription: description)!
}

// - The daemon: the locks, the socket, the menu bar

final class Daemon: NSObject, NSMenuDelegate {
    let defaults = UserDefaults(suiteName: "com.marklidenberg.mac-queue")!
    var locks = Locks(heavy: Int(ProcessInfo.processInfo.activeProcessorCount) / 2)
    var clients: [Int32: (request: Request?, source: DispatchSourceRead)] = [:]
    var clipboards: [Int: Clipboard] = [:]
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    var shown = ""  // the open menu's state, rebuilt once it moves
    let popover = NSPopover()  // an ⓘ's tip, open beside the menu

    override init() {
        super.init()

        // - The modes, as last left

        for (lock, mode) in defaults.dictionary(forKey: "modes") as? [String: String] ?? [:] { locks.modes[lock] = Mode(rawValue: mode) }

        // - The socket

        unlink(socketPath)
        let server = socket(AF_UNIX, SOCK_STREAM, 0)
        precondition(withAddress { Darwin.bind(server, $0, $1) } == 0 && Darwin.listen(server, 64) == 0, "mac-queue: \(socketPath) not bound")
        let accepting = DispatchSource.makeReadSource(fileDescriptor: server, queue: .main)
        accepting.setEventHandler { self.accept(server) }
        accepting.resume()
        clients[server] = (nil, accepting)

        // - The menu bar, the locks granted each second

        item.menu = NSMenu()
        item.menu!.delegate = self
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in self.tick() }
        tick()
    }

    func accept(_ server: Int32) {
        let fd = Darwin.accept(server, nil, nil)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { self.receive(fd) }
        clients[fd] = (nil, source)
        source.resume()
    }

    func receive(_ fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = read(fd, &buffer, buffer.count)

        // - Gone: released, or out of the queue; the user's clipboard back

        guard count > 0 else {
            clients[fd]!.source.cancel()
            close(fd)
            if let request = clients.removeValue(forKey: fd)?.request, locks.drop(id: request.id).contains("clipboard"), let clipboard = clipboards.removeValue(forKey: request.id) {
                restoreClipboard(clipboard)
            }
            tick()
            return
        }

        // - A request: queued, or the status

        let line = (try? JSONSerialization.jsonObject(with: Data(buffer[..<count]))) as? [String: Any] ?? [:]
        if let names = line["locks"] as? [String], let who = line["who"] as? String {
            let request = Request(id: Int(fd), locks: names, who: who)
            clients[fd]!.request = request
            locks.enqueue(request)
            tick()
        } else {
            send(fd, status())
            shutdown(fd, SHUT_WR)
        }
    }

    func conditions() -> Conditions {
        Conditions(idle: idle(), call: micRunning() && locks.holders["mic", default: []].isEmpty)
    }

    func tick() {
        for request in locks.grant(conditions()) {
            if request.locks.contains("clipboard") { clipboards[request.id] = copyClipboard() }
            send(Int32(request.id), "\n")
        }
        let away = locks.preset == .away
        item.button!.image = symbol(away ? "moon" : "laptopcomputer", away ? "Away" : "At the Mac")
        if let menu = item.menu, shown != "", shown != state() { build(menu) }
    }

    func status() -> String {
        locks.shown.map { lock in
            let held = locks.holders[lock, default: []].map(\.who).joined(separator: ", ")
            let waiting = locks.waiting(for: lock).map(\.who).joined(separator: ", ")
            return "\(lock.padding(toLength: 12, withPad: " ", startingAt: 0))\(locks.mode(lock).rawValue)  held by \(held.isEmpty ? "—" : held)  waiting \(waiting.isEmpty ? "—" : waiting)"
        }.joined(separator: "\n") + "\n"
    }

    // - The menu: the presets, then each lock — its rail, its holders and its queue

    func state() -> String {
        locks.shown.map { "\($0) \(locks.mode($0)) \(locks.holders[$0, default: []].map(\.id)) \(locks.waiting(for: $0).map(\.id))" }.joined(separator: ";")
    }

    func menuNeedsUpdate(_ menu: NSMenu) { build(menu) }
    func menuDidClose(_ menu: NSMenu) {
        shown = ""
        popover.close()
    }

    func build(_ menu: NSMenu) {
        shown = state()
        popover.close()  // its ⓘ gone with the rows
        menu.removeAllItems()

        // - The presets

        let presets = NSSegmentedControl(images: [symbol("laptopcomputer", "At the Mac"), symbol("moon", "Away")], trackingMode: .selectOne, target: self, action: #selector(choosePreset))
        for (index, preset) in Preset.allCases.enumerated() { presets.setLabel(preset.rawValue, forSegment: index) }
        presets.selectedSegment = locks.preset.flatMap(Preset.allCases.firstIndex) ?? -1
        add(menu, row(nil, presets, info: "modes", height: 30))
        menu.addItem(.separator())

        // - The locks

        for lock in locks.shown {
            let label = NSTextField(labelWithString: lock)
            label.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            label.textColor = locks.holders[lock, default: []].isEmpty ? .tertiaryLabelColor : .labelColor
            let modes = locks.modes(of: lock)
            let rail = NSSegmentedControl(images: modes.map { symbol(symbols[$0]!, names[$0]!) }, trackingMode: .selectOne, target: self, action: #selector(chooseMode))
            rail.identifier = NSUserInterfaceItemIdentifier(lock)
            rail.segmentStyle = .capsule
            rail.controlSize = .small
            for (index, mode) in modes.enumerated() { rail.setToolTip(names[mode], forSegment: index) }
            rail.selectedSegment = modes.firstIndex(of: locks.mode(lock))!
            add(menu, row(label, rail, info: Locks.automatic.contains(lock) ? lock : nil, height: 24))
            for request in locks.holders[lock, default: []] { add(menu, who: request.who, symbol: "lock") }
            for request in locks.waiting(for: lock) { add(menu, who: request.who, symbol: "clock") }
        }
    }

    func add(_ menu: NSMenu, _ view: NSView) {
        let item = NSMenuItem()
        item.view = view
        menu.addItem(item)
    }

    func add(_ menu: NSMenu, who: String, symbol name: String) {
        let item = NSMenuItem(title: who, action: nil, keyEquivalent: "")
        item.image = symbol(name, name)
        item.indentationLevel = 1
        item.isEnabled = false
        menu.addItem(item)
    }

    // - A row: the presets stretched, ⓘ after them; or a lock's name, then ⓘ and its rail at the right

    func row(_ left: NSView?, _ right: NSView, info: String?, height: CGFloat) -> NSView {
        let width: CGFloat = 320, margin: CGFloat = 14
        let row = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        func place(_ view: NSView, _ x: CGFloat, _ width: CGFloat) {
            let size = view.fittingSize
            view.frame = NSRect(x: x, y: (height - size.height) / 2, width: width, height: size.height)
            row.addSubview(view)
        }
        let button = info.map { info in
            let button = NSButton(image: symbol("info.circle", "About"), target: self, action: #selector(toggleTip))
            button.identifier = NSUserInterfaceItemIdentifier(info)
            button.isBordered = false
            button.contentTintColor = .secondaryLabelColor
            return button
        }
        if let left {
            let size = right.fittingSize.width
            place(right, width - margin - size, size)
            if let button { place(button, width - margin - size - 22, 16) }
            place(left, margin, width - 2 * margin - size - 28)
        } else {
            place(right, margin, width - 2 * margin - (button == nil ? 0 : 22))
            if let button { place(button, width - margin - 16, 16) }
        }
        return row
    }

    // - An ⓘ clicked: its tip in the popover beside its row; clicked again, closed

    @objc func toggleTip(_ button: NSButton) {
        let again = popover.isShown && popover.contentViewController?.representedObject as? NSButton === button
        popover.close()
        guard !again else { return }
        let label = NSTextField(wrappingLabelWithString: tips[button.identifier!.rawValue]!)
        label.preferredMaxLayoutWidth = 240
        let size = label.fittingSize
        label.frame = NSRect(x: 12, y: 10, width: size.width, height: size.height)
        let content = NSViewController()
        content.view = NSView(frame: NSRect(x: 0, y: 0, width: size.width + 24, height: size.height + 20))
        content.view.addSubview(label)
        content.representedObject = button
        popover.contentViewController = content
        popover.show(relativeTo: button.superview!.bounds, of: button.superview!, preferredEdge: .maxX)  // beside the menu, at its row, as a submenu
    }

    @objc func choosePreset(_ control: NSSegmentedControl) {
        locks.apply(Preset.allCases[control.selectedSegment])
        changed()
    }

    @objc func chooseMode(_ control: NSSegmentedControl) {
        let lock = control.identifier!.rawValue
        locks.modes[lock] = locks.modes(of: lock)[control.selectedSegment]
        changed()
    }

    func changed() {
        defaults.set(locks.modes.mapValues(\.rawValue), forKey: "modes")
        if let menu = item.menu { build(menu) }
        tick()
    }
}

// - The command line

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "daemon":
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(Daemon()) { app.run() }
case "status":
    print(readAll(connectToDaemon("{}")), terminator: "")
case let first? where !first.hasPrefix("-") && first != "help":
    guard let dashes = arguments.firstIndex(of: "--"), dashes + 1 < arguments.count else { fail(usage) }
    let options = Array(arguments[1..<dashes])
    guard let flag = options.firstIndex(of: "--who"), flag + 1 < options.count, !options[flag + 1].isEmpty else { fail("mac-queue: --who <name> required\n" + usage) }
    let locks = first.split(separator: ",").map(String.init)
    hold(locks: Array(Set(locks)).sorted(), who: options[flag + 1], command: Array(arguments[(dashes + 1)...]))
default:
    fail(usage)
}
