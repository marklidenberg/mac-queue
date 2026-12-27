// - mac-queue: locks on a Mac, each a FIFO queue — agents and the user never collide
//     mac-queue <lock>[=<amount>][,…] --who <name> -- <command>    the locks held together while the command runs; 75 once revoked
//     mac-queue capacity <lock> <amount>                             a lock shared by amount: how much there is
//     mac-queue status
//     mac-queue daemon                                          the menu bar app, run by its LaunchAgent

import AppKit
import CoreAudio
import IOKit
import MacQueueCore

let socketPath = "/tmp/mac-queue-\(getuid()).sock"
let usage = "mac-queue <lock>[=<amount>][,…] --who <name> -- <command> | capacity <lock> <amount> | status | daemon\n"

// - An amount as written: `30`, `0.5`

func amount(_ value: Double) -> String {
    value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : String(value)
}
let revokedExit: Int32 = 75  // EX_TEMPFAIL: the lock taken back — ask again
let grace: Double = 30  // SIGTERM, then SIGKILL after it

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

func fail(_ text: String, _ code: Int32 = 2) -> Never {
    FileHandle.standardError.write(text.data(using: .utf8)!)
    exit(code)
}

func json(_ object: [String: Any]) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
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

// - The command: spawned in a process group of its own, so a signal reaches its children too

func spawn(_ command: [String], holds: String) -> pid_t {
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP))
    posix_spawnattr_setpgroup(&attributes, 0)
    defer { posix_spawnattr_destroy(&attributes) }
    let environment = ProcessInfo.processInfo.environment.merging(["MAC_QUEUE_HOLDS": holds]) { $1 }.map { "\($0.key)=\($0.value)" }
    let argv = command.map { strdup($0) } + [nil]
    let envp = environment.map { strdup($0) } + [nil]
    defer { (argv + envp).forEach { free($0) } }
    var pid: pid_t = 0
    guard posix_spawnp(&pid, command[0], nil, &attributes, argv, envp) == 0 else { fail("mac-queue: \(command[0]): not run\n", 127) }

    // - At a terminal: the command in its foreground

    if isatty(STDIN_FILENO) == 1 && tcgetpgrp(STDIN_FILENO) == getpgrp() {
        signal(SIGTTOU, SIG_IGN)
        tcsetpgrp(STDIN_FILENO, pid)
    }
    return pid
}

func status(of wait: Int32) -> Int32 {
    wait & 0x7f == 0 ? (wait >> 8) & 0xff : 128 + (wait & 0x7f)
}

func hold(locks: [String], amounts: [String: Double], who: String, command: [String]) -> Never {
    let holds = locks.map { "\($0)=\(amount(amounts[$0]!))" }.joined(separator: ",")

    // - Nested, under a hold already: run as is where it holds them all — else refused, never waiting on itself

    if let held = ProcessInfo.processInfo.environment["MAC_QUEUE_HOLDS"] {
        let have = Request.parse(held)?.amounts ?? [:]
        guard locks.allSatisfy({ have[$0, default: 0] >= amounts[$0]! }) else { fail("mac-queue: nested under \(held), \(holds) refused — take every lock in the outer call\n") }
        let argv = command.map { strdup($0) } + [nil]
        execvp(command[0], argv)
        fail("mac-queue: \(command[0]): not run\n", 127)
    }

    // - Waited for: granted, or refused

    let fd = connectToDaemon(json(["locks": locks, "amounts": amounts, "who": who]))
    FileHandle.standardError.write("mac-queue: waiting for \(holds)…\n".data(using: .utf8)!)
    var byte: UInt8 = 0
    guard read(fd, &byte, 1) == 1 else { exit(2) }
    if byte == UInt8(ascii: "!") { fail("mac-queue: \(readAll(fd))") }

    // - Held while the command runs: a signal from outside passed on; the daemon's revoke a SIGTERM, a SIGKILL after the grace

    let pid = spawn(command, holds: holds)
    let queue = DispatchQueue(label: "mac-queue.hold")
    var revoked = false
    let signals = [SIGTERM, SIGINT, SIGHUP].map { signalNumber in
        signal(signalNumber, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: queue)
        source.setEventHandler { killpg(pid, signalNumber) }
        source.resume()
        return source
    }
    let daemon = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    daemon.setEventHandler {
        guard read(fd, &byte, 1) == 1 else { return daemon.cancel() }
        guard byte == UInt8(ascii: "R"), !revoked else { return }
        revoked = true
        FileHandle.standardError.write("mac-queue: \(holds) revoked — SIGTERM, SIGKILL in \(Int(grace)) s\n".data(using: .utf8)!)
        killpg(pid, SIGTERM)
        queue.asyncAfter(deadline: .now() + grace) { killpg(pid, SIGKILL) }
    }
    daemon.resume()
    var wait: Int32 = 0
    withExtendedLifetime(signals) { while waitpid(pid, &wait, 0) == -1 && errno == EINTR {} }
    exit(queue.sync { revoked } ? revokedExit : status(of: wait))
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
let trust = "Taken on trust: mac-queue counts each holder's amount, never limits what it uses"
let tips: [String: String] = [
    "modes": "At the Mac: screen, clipboard, network-heavy yours; sound, mic auto\nAway: all five agents'\nYours again: its holders revoked — SIGTERM, then mac-queue exits 75",
    "screen": "Auto: agents' after 30 min idle",
    "clipboard": "Auto: agents' after 30 min idle, your clipboard restored",
    "sound": "Auto: agents' except during calls",
    "mic": "Auto: agents' except during calls",
    "network-heavy": "Auto: agents' after 30 min idle\nIts capacity: the line's Mbit/s\n\(trust)",
    "compute-heavy": "Its capacity: the cores\n\(trust)",
]
let colors: [NSColor] = [.systemBlue, .systemGreen, .systemOrange, .systemPurple, .systemPink, .systemTeal, .systemYellow, .systemIndigo]

func symbol(_ name: String, _ description: String) -> NSImage {
    NSImage(systemSymbolName: name, accessibilityDescription: description)!
}

// - A lock's amount as a bar: a segment per holder, the free part empty

final class Bar: NSView {
    var parts: [Double] = []
    var total = 1.0

    override func draw(_ dirtyRect: NSRect) {
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
        NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).addClip()
        var x: CGFloat = 0
        for (index, part) in parts.enumerated() {
            let width = bounds.width * CGFloat(part / max(total, 1e-9))
            colors[index % colors.count].setFill()
            NSRect(x: x, y: 0, width: width, height: bounds.height).fill()
            x += width
        }
    }
}

// - The daemon: the locks, the socket, the menu bar

final class Daemon: NSObject, NSMenuDelegate {
    let defaults = UserDefaults(suiteName: "com.marklidenberg.mac-queue")!
    var locks = Locks(cores: ProcessInfo.processInfo.activeProcessorCount)
    var clients: [Int32: (request: Request?, source: DispatchSourceRead)] = [:]
    var clipboards: [Int: Clipboard] = [:]
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    var waiting = Smoothed()  // the menu bar's number
    var shown = ""  // the open menu's state, rebuilt once it moves
    let popover = NSPopover()  // an ⓘ's tip, at it
    var counters: [String: NSButton] = [:]  // a shared lock's `used/capacity`, by lock
    var editing: (field: NSTextField, stepper: NSStepper)?  // the capacity row's, kept in step
    var editingLock: String?  // its `used/capacity` clicked: its capacity's row open in the menu

    override init() {
        super.init()

        // - The modes, the capacities, as last left

        for (lock, mode) in defaults.dictionary(forKey: "modes") as? [String: String] ?? [:] { locks.modes[lock] = Mode(rawValue: mode) }
        locks.capacity.merge(defaults.dictionary(forKey: "capacity") as? [String: Double] ?? [:]) { $1 }

        // - The socket

        unlink(socketPath)
        let server = socket(AF_UNIX, SOCK_STREAM, 0)
        precondition(withAddress { Darwin.bind(server, $0, $1) } == 0 && Darwin.listen(server, 64) == 0, "mac-queue: \(socketPath) not bound")
        let accepting = DispatchSource.makeReadSource(fileDescriptor: server, queue: .main)
        accepting.setEventHandler { self.accept(server) }
        accepting.resume()
        clients[server] = (nil, accepting)

        // - The menu bar, the locks granted and revoked each second

        item.menu = NSMenu()
        item.menu!.delegate = self
        popover.behavior = .transient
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

        // - A request: queued, or refused for more than its lock has; a lock's capacity set; or the status

        let line = (try? JSONSerialization.jsonObject(with: Data(buffer[..<count]))) as? [String: Any] ?? [:]
        if let names = line["locks"] as? [String], let who = line["who"] as? String {
            let request = Request(id: Int(fd), locks: names, who: who, amounts: line["amounts"] as? [String: Double] ?? [:])
            guard locks.fits(request) else { return refuse(fd, request) }
            clients[fd]!.request = request
            locks.enqueue(request)
            tick()
        } else if let lock = line["capacity"] as? String, let total = line["amount"] as? Double, total > 0, total.isFinite {
            setCapacity(lock, total)
            send(fd, "\(lock): \(amount(locks.capacity(of: lock)))\n")
            shutdown(fd, SHUT_WR)
        } else {
            send(fd, status())
            shutdown(fd, SHUT_WR)
        }
    }

    func refuse(_ fd: Int32, _ request: Request) {
        let over = request.locks.filter { request.amount(of: $0) > locks.capacity(of: $0) }.map { "\($0)=\(amount(request.amount(of: $0))), it has \(amount(locks.capacity(of: $0)))" }
        send(fd, "!more than the lock has: \(over.joined(separator: "; "))\n")
        shutdown(fd, SHUT_WR)
    }

    func setCapacity(_ lock: String, _ total: Double) {
        locks.capacity[lock] = total
        defaults.set(locks.capacity, forKey: "capacity")
        counters[lock]?.title = counter(lock)
        tick()
    }

    func conditions() -> Conditions {
        Conditions(idle: idle(), call: micRunning() && locks.holders["mic", default: []].isEmpty)
    }

    func tick() {
        let conditions = conditions()
        for request in locks.oversized() {
            locks.drop(id: request.id)
            refuse(Int32(request.id), request)
        }
        for request in locks.grant(conditions) {
            if request.locks.contains("clipboard") { clipboards[request.id] = copyClipboard() }
            send(Int32(request.id), "\n")
        }
        for request in locks.revoke(conditions) { send(Int32(request.id), "R") }
        let away = locks.preset == .away
        item.button!.image = symbol(away ? "moon" : "laptopcomputer", away ? "Away" : "At the Mac")
        waiting.update(locks.waiting.count, at: ProcessInfo.processInfo.systemUptime)
        item.button!.attributedTitle = barTitle()
        if let menu = item.menu, shown != "", shown != state(), !popover.isShown, editingLock == nil { build(menu) }
    }

    // - The menu bar's text: the requests waiting, about

    func barTitle() -> NSAttributedString {
        NSAttributedString(string: waiting.shown == 0 ? "" : " ~\(waiting.shown)", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular), .baselineOffset: 1])
    }

    func held(_ lock: String, _ requests: [Request]) -> String {
        let names = requests.map { locks.shared(lock) ? "\($0.who)=\(amount($0.amount(of: lock)))" : $0.who }.joined(separator: ", ")
        return names.isEmpty ? "—" : names
    }

    func status() -> String {
        locks.shown.map { lock in
            let used = locks.shared(lock) ? "  \(counter(lock))" : ""
            return "\(lock.padding(toLength: 16, withPad: " ", startingAt: 0))\(locks.mode(lock).rawValue)\(used)  held by \(held(lock, locks.holders[lock, default: []]))  waiting \(held(lock, locks.waiting(for: lock)))"
        }.joined(separator: "\n") + "\n"
    }

    // - The menu: the presets, then each lock — its rail, its amount, its holders and its queue

    func state() -> String {
        locks.shown.map { "\($0) \(locks.mode($0)) \(locks.capacity(of: $0)) \(locks.holders[$0, default: []].map(\.id)) \(locks.waiting(for: $0).map(\.id))" }.joined(separator: ";") + "\(locks.revoked.sorted())"
    }

    func menuNeedsUpdate(_ menu: NSMenu) { build(menu) }
    func menuDidClose(_ menu: NSMenu) {
        shown = ""
        popover.close()
        editingLock = nil
    }

    func counter(_ lock: String) -> String {
        "\(amount(locks.used(lock)))/\(amount(locks.capacity(of: lock)))"
    }

    func build(_ menu: NSMenu) {
        shown = state()
        popover.close()  // its button gone with the rows
        menu.removeAllItems()
        counters = [:]

        // - The presets

        let presets = NSSegmentedControl(images: [symbol("laptopcomputer", "At the Mac"), symbol("moon", "Away")], trackingMode: .selectOne, target: self, action: #selector(choosePreset))
        for (index, preset) in Preset.allCases.enumerated() { presets.setLabel(preset.rawValue, forSegment: index) }
        presets.selectedSegment = locks.preset.flatMap(Preset.allCases.firstIndex) ?? -1
        add(menu, stretched(presets, info: "modes"))
        menu.addItem(.separator())

        // - The locks

        for lock in locks.shown {
            let holders = locks.holders[lock, default: []]
            let label = NSTextField(labelWithString: lock)
            label.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            let modes = locks.modes(of: lock)
            let rail = NSSegmentedControl(images: modes.map { symbol(symbols[$0]!, names[$0]!) }, trackingMode: .selectOne, target: self, action: #selector(chooseMode))
            rail.identifier = NSUserInterfaceItemIdentifier(lock)
            rail.segmentStyle = .capsule
            rail.controlSize = .small
            for (index, mode) in modes.enumerated() { rail.setToolTip(names[mode], forSegment: index) }
            rail.selectedSegment = modes.firstIndex(of: locks.mode(lock))!
            var controls: [NSView] = []
            if locks.shared(lock) {
                let count = NSButton(title: counter(lock), target: self, action: #selector(editCapacity))
                count.identifier = NSUserInterfaceItemIdentifier(lock)
                count.isBordered = false
                count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
                count.contentTintColor = .linkColor
                count.toolTip = "Capacity: click to set"
                counters[lock] = count
                controls.append(count)
            }
            if tips[lock] != nil { controls.append(info(lock)) }
            add(menu, row(label, controls + [rail]))
            if editingLock == lock { add(menu, capacityRow(lock)) }
            if locks.shared(lock) { add(menu, bar(holders.map { $0.amount(of: lock) }, total: locks.capacity(of: lock))) }
            for request in holders { add(menu, who: request.who, amount: locks.shared(lock) ? request.amount(of: lock) : nil, symbol: locks.revoked.contains(request.id) ? "hand.raised" : "lock") }
            for request in locks.waiting(for: lock) { add(menu, who: request.who, amount: locks.shared(lock) ? request.amount(of: lock) : nil, symbol: "clock") }
        }
    }

    func add(_ menu: NSMenu, _ view: NSView) {
        let item = NSMenuItem()
        item.view = view
        menu.addItem(item)
    }

    func add(_ menu: NSMenu, who: String, amount held: Double?, symbol name: String) {
        let item = NSMenuItem(title: held.map { "\(who) · \(amount($0))" } ?? who, action: nil, keyEquivalent: "")
        item.image = symbol(name, name)
        item.indentationLevel = 1
        item.isEnabled = false
        menu.addItem(item)
    }

    // - A row: a lock's name, then its controls at the right; the presets stretched, ⓘ after them

    let width: CGFloat = 320, margin: CGFloat = 14

    func place(_ view: NSView, in row: NSView, x: CGFloat, width: CGFloat) {
        let size = view.fittingSize
        view.frame = NSRect(x: x, y: (row.frame.height - size.height) / 2, width: width, height: size.height)
        row.addSubview(view)
    }

    func row(_ left: NSView, _ controls: [NSView]) -> NSView {
        let row = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 24))
        var x = width - margin
        for control in controls.reversed() {
            let size = control.fittingSize.width
            x -= size
            place(control, in: row, x: x, width: size)
            x -= 6
        }
        place(left, in: row, x: margin, width: x - margin)
        return row
    }

    func stretched(_ view: NSView, info name: String) -> NSView {
        let row = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 30))
        place(view, in: row, x: margin, width: width - 2 * margin - 22)
        place(info(name), in: row, x: width - margin - 16, width: 16)
        return row
    }

    func bar(_ parts: [Double], total: Double) -> NSView {
        let row = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 8))
        let bar = Bar(frame: NSRect(x: margin, y: 1, width: width - 2 * margin, height: 5))
        bar.parts = parts
        bar.total = total
        row.addSubview(bar)
        return row
    }

    func info(_ name: String) -> NSButton {
        let button = NSButton(image: symbol("info.circle", "About"), target: self, action: #selector(toggleTip))
        button.identifier = NSUserInterfaceItemIdentifier(name)
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        return button
    }

    // - A popover at a view: its content laid out by hand, its size its content's; clicked again, closed

    func present(_ content: NSView, at view: NSView, for button: NSButton) {
        let again = popover.isShown && popover.contentViewController?.representedObject as? NSButton === button
        popover.close()
        guard !again else { return }
        let controller = NSViewController()
        controller.view = NSView(frame: NSRect(x: 0, y: 0, width: content.frame.width + 24, height: content.frame.height + 20))
        content.setFrameOrigin(NSPoint(x: 12, y: 10))
        controller.view.addSubview(content)
        controller.representedObject = button
        popover.contentViewController = controller
        popover.contentSize = controller.view.frame.size
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    // - An ⓘ's tip, at it, in the menu

    @objc func toggleTip(_ button: NSButton) {
        let name = button.identifier!.rawValue
        let label = NSTextField(wrappingLabelWithString: tips[name] ?? trust)
        let size = label.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: 240, height: 10_000))
        label.frame.size = NSSize(width: ceil(size.width), height: ceil(size.height))
        present(label, at: button, for: button)
    }

    // - A lock's capacity: its row in the menu, the menu kept open — clicked again, gone

    @objc func editCapacity(_ button: NSButton) {
        let lock = button.identifier!.rawValue
        editingLock = editingLock == lock ? nil : lock
        build(item.menu!)
    }

    func capacityRow(_ lock: String) -> NSView {
        let row = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 28))
        let label = NSTextField(labelWithString: "Capacity")
        label.textColor = .secondaryLabelColor
        let field = NSTextField(string: amount(locks.capacity(of: lock)))
        field.identifier = NSUserInterfaceItemIdentifier(lock)
        field.target = self
        field.action = #selector(applyCapacity)
        let stepper = NSStepper()
        stepper.identifier = NSUserInterfaceItemIdentifier(lock)
        stepper.minValue = 1
        stepper.maxValue = 100_000
        stepper.increment = 1
        stepper.doubleValue = locks.capacity(of: lock)
        stepper.target = self
        stepper.action = #selector(step)
        editing = (field, stepper)
        place(label, in: row, x: margin + 20, width: 64)
        place(field, in: row, x: width - margin - 24 - 80, width: 80)
        place(stepper, in: row, x: width - margin - 18, width: 18)
        DispatchQueue.main.async { field.window?.makeFirstResponder(field) }  // the keys to it, once the menu shows the row
        return row
    }

    @objc func applyCapacity(_ field: NSTextField) {
        guard let total = Double(field.stringValue.replacingOccurrences(of: ",", with: ".")), total > 0, total.isFinite else { return }
        setCapacity(field.identifier!.rawValue, total)
        editingLock = nil
        build(item.menu!)
    }

    @objc func step(_ stepper: NSStepper) {
        setCapacity(stepper.identifier!.rawValue, stepper.doubleValue)
        editing?.field.stringValue = amount(stepper.doubleValue)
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
case "capacity":
    guard arguments.count == 3, let total = Double(arguments[2]), total > 0, total.isFinite else { fail(usage) }
    print(readAll(connectToDaemon(json(["capacity": arguments[1], "amount": total]))), terminator: "")
case let first? where !first.hasPrefix("-") && first != "help":
    guard let dashes = arguments.firstIndex(of: "--"), dashes + 1 < arguments.count else { fail(usage) }
    let options = Array(arguments[1..<dashes])
    guard let flag = options.firstIndex(of: "--who"), flag + 1 < options.count, !options[flag + 1].isEmpty else { fail("mac-queue: --who <name> required\n" + usage) }
    guard let (locks, amounts) = Request.parse(first) else { fail("mac-queue: \(first): <lock>[=<amount>],… — a positive number\n" + usage) }
    hold(locks: locks, amounts: amounts, who: options[flag + 1], command: Array(arguments[(dashes + 1)...]))
default:
    fail(usage)
}
