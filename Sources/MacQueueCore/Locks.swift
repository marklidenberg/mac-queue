// - The locks and their queue: who holds, who waits, whose each lock is

import Foundation

public enum Mode: String, CaseIterable, Sendable {
    case auto  // screen, clipboard, network-heavy: the agents' after `away` idle; sound, mic: the agents' but during a call
    case agents
    case me  // the user's: agents wait, its holders revoked
}

public enum Preset: String, CaseIterable, Sendable {
    case atTheMac = "At the Mac"
    case away = "Away"

    public var modes: [String: Mode] {
        switch self {
        case .atTheMac: return ["screen": .me, "clipboard": .me, "sound": .auto, "mic": .auto, "network-heavy": .me]
        case .away: return ["screen": .agents, "clipboard": .agents, "sound": .agents, "mic": .agents, "network-heavy": .agents]
        }
    }
}

// - The world the auto mode reads

public struct Conditions: Sendable {
    public var idle: Double  // seconds since the user's last input
    public var call: Bool  // the mic busy, not by an agent

    public init(idle: Double, call: Bool) {
        self.idle = idle
        self.call = call
    }
}

// - A request: its locks, the amount it takes of each — 1 unless said

public struct Request: Equatable, Sendable {
    public let id: Int
    public let locks: [String]
    public let who: String
    public let amounts: [String: Double]

    public init(id: Int, locks: [String], who: String, amounts: [String: Double] = [:]) {
        self.id = id
        self.locks = locks
        self.who = who
        self.amounts = amounts
    }

    public func amount(of lock: String) -> Double {
        amounts[lock] ?? 1
    }

    // - `<lock>[=<amount>],…`: the locks, the amount of each

    public static func parse(_ text: String) -> (locks: [String], amounts: [String: Double])? {
        var amounts: [String: Double] = [:]
        for part in text.split(separator: ",") {
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard !pair[0].isEmpty else { return nil }
            if pair.count == 2 {
                guard let n = Double(pair[1]), n > 0, n.isFinite else { return nil }
                amounts[pair[0]] = max(amounts[pair[0]] ?? 0, n)
            } else {
                amounts[pair[0]] = max(amounts[pair[0]] ?? 0, 1)
            }
        }
        return amounts.isEmpty ? nil : (amounts.keys.sorted(), amounts)
    }
}

public struct Locks: Sendable {
    public static let away: Double = 30 * 60
    public static let builtin = ["screen", "clipboard", "sound", "mic", "network-heavy", "user-contact", "phone", "watch", "system-settings", "compute-heavy"]
    static let epsilon = 1e-9
    public static let automatic: Set<String> = ["screen", "clipboard", "sound", "mic", "network-heavy"]

    public var capacity: [String: Double]  // a lock's amount, continuous: 1 unless set
    public var modes: [String: Mode] = [:]
    public private(set) var holders: [String: [Request]] = [:]
    public private(set) var waiting: [Request] = []
    public private(set) var revoked: Set<Int> = []

    public init(cores: Int = 1) {
        capacity = ["network-heavy": 60, "compute-heavy": Double(max(cores, 1))]
    }

    public func capacity(of lock: String) -> Double {
        capacity[lock] ?? 1
    }

    public func used(_ lock: String) -> Double {
        holders[lock, default: []].reduce(0) { $0 + $1.amount(of: lock) }
    }

    // - Shared by amount: a lock with its capacity set

    public func shared(_ lock: String) -> Bool {
        capacity[lock] != nil
    }

    public func mode(_ lock: String) -> Mode {
        modes[lock] ?? (Locks.automatic.contains(lock) ? .auto : .agents)
    }

    public func modes(of lock: String) -> [Mode] {
        Locks.automatic.contains(lock) ? Mode.allCases : [.agents, .me]
    }

    public var preset: Preset? {
        Preset.allCases.first { $0.modes.allSatisfy { mode($0.key) == $0.value } }
    }

    public mutating func apply(_ preset: Preset) {
        modes.merge(preset.modes) { $1 }
    }

    // - Whether agents may take the lock now

    public func open(_ lock: String, _ conditions: Conditions) -> Bool {
        switch mode(lock) {
        case .agents: return true
        case .me: return false
        case .auto: return lock == "sound" || lock == "mic" ? !conditions.call : conditions.idle >= Locks.away
        }
    }

    // - Every lock shown: the builtin ones, then the named ones held or waited for

    public var shown: [String] {
        let named = (holders.filter { !$0.value.isEmpty }.keys + waiting.flatMap(\.locks)).filter { !Locks.builtin.contains($0) }
        return Locks.builtin + Array(Set(named)).sorted()
    }

    public func waiting(for lock: String) -> [Request] {
        waiting.filter { $0.locks.contains(lock) }
    }

    // - Never to be granted: more than the lock has

    public func fits(_ request: Request) -> Bool {
        request.locks.allSatisfy { request.amount(of: $0) <= capacity(of: $0) + Locks.epsilon }
    }

    public mutating func enqueue(_ request: Request) {
        waiting.append(request)
    }

    // - Released, or gone before its turn: the released returned

    @discardableResult
    public mutating func drop(id: Int) -> [String] {
        var released: [String] = []
        for (lock, held) in holders where held.contains(where: { $0.id == id }) {
            holders[lock] = held.filter { $0.id != id }
            released.append(lock)
        }
        waiting.removeAll { $0.id == id }
        revoked.remove(id)
        return released
    }

    // - Each request granted in its turn: all its locks at once, open and with its amount free; one ahead still waiting on a lock blocks it

    public mutating func grant(_ conditions: Conditions) -> [Request] {
        var granted: [Request] = []
        var blocked = Set<String>()
        for request in waiting {
            let free = request.locks.allSatisfy { lock in
                !blocked.contains(lock) && open(lock, conditions) && used(lock) + request.amount(of: lock) <= capacity(of: lock) + Locks.epsilon
            }
            if free {
                for lock in request.locks { holders[lock, default: []].append(request) }
                granted.append(request)
            } else {
                blocked.formUnion(request.locks)
            }
        }
        waiting.removeAll { request in granted.contains { $0.id == request.id } }
        return granted
    }

    // - The holders of a lock closed, each told once: they stop and ask again

    public mutating func revoke(_ conditions: Conditions) -> [Request] {
        var told: [Request] = []
        for (lock, held) in holders where !open(lock, conditions) {
            for request in held where !revoked.contains(request.id) {
                revoked.insert(request.id)
                told.append(request)
            }
        }
        return told.sorted { $0.id < $1.id }
    }

    // - Waiting for more than a lock has: its capacity lowered under them

    public func oversized() -> [Request] {
        waiting.filter { !fits($0) }
    }
}

// - A count smoothed: its average over the last `window` seconds or so, whole — moved only once clearly off, so it never flickers between two

public struct Smoothed: Sendable {
    static let window: Double = 15
    public private(set) var shown = 0
    var average = 0.0
    var last: (count: Int, at: Double)?

    public init() {}

    public mutating func update(_ count: Int, at now: Double) {
        if let last { average += (Double(last.count) - average) * (1 - exp((last.at - now) / Smoothed.window)) }
        last = (count, now)
        if abs(average - Double(shown)) > 0.7 { shown = Int(average.rounded()) }
    }
}
