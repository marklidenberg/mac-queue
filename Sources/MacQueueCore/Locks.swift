// - The locks and their queue: who holds, who waits, whose each lock is

public enum Mode: String, CaseIterable, Sendable {
    case auto  // screen, clipboard: the agents' after `away` idle; sound, mic: the agents' but during a call
    case agents
    case me  // the user's: agents wait
}

public enum Preset: String, CaseIterable, Sendable {
    case atTheMac = "At the Mac"
    case away = "Away"

    public var modes: [String: Mode] {
        switch self {
        case .atTheMac: return ["screen": .me, "clipboard": .me, "sound": .auto, "mic": .auto]
        case .away: return ["screen": .agents, "clipboard": .agents, "sound": .agents, "mic": .agents]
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

public struct Request: Equatable, Sendable {
    public let id: Int
    public let locks: [String]
    public let who: String

    public init(id: Int, locks: [String], who: String) {
        self.id = id
        self.locks = locks
        self.who = who
    }
}

public struct Locks: Sendable {
    public static let away: Double = 30 * 60
    public static let builtin = ["screen", "clipboard", "sound", "mic", "user", "phone", "watch", "system", "heavy"]
    public static let automatic: Set<String> = ["screen", "clipboard", "sound", "mic"]

    public var slots: [String: Int]  // a lock's holders at once, 1 unless set
    public var modes: [String: Mode] = [:]
    public private(set) var holders: [String: [Request]] = [:]
    public private(set) var waiting: [Request] = []

    public init(heavy: Int = 1) {
        slots = ["heavy": max(heavy, 1)]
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
        return released
    }

    // - Each request granted in its turn: all its locks at once, open and free; one ahead still waiting on a lock blocks it

    public mutating func grant(_ conditions: Conditions) -> [Request] {
        var granted: [Request] = []
        var blocked = Set<String>()
        for request in waiting {
            let free = request.locks.allSatisfy { lock in
                !blocked.contains(lock) && open(lock, conditions) && holders[lock, default: []].count < slots[lock, default: 1]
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
}
