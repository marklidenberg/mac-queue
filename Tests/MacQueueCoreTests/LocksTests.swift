import Testing

@testable import MacQueueCore

let here = Conditions(idle: 0, call: false)
let gone = Conditions(idle: Locks.away, call: false)
let call = Conditions(idle: 0, call: true)

func request(_ id: Int, _ locks: String...) -> Request {
    Request(id: id, locks: locks, who: "agent-\(id)")
}

@Test func screenWaitsForTheUserAway() {
    var locks = Locks()
    locks.enqueue(request(1, "screen"))
    #expect(locks.grant(here) == [])
    #expect(locks.grant(gone) == [request(1, "screen")])
}

@Test func soundWaitsForTheCallToEnd() {
    var locks = Locks()
    locks.enqueue(request(1, "sound"))
    #expect(locks.grant(call) == [])
    #expect(locks.grant(here) == [request(1, "sound")])
}

@Test func agentsLocksOpenByDefault() {
    var locks = Locks()
    locks.enqueue(request(1, "user"))
    locks.enqueue(request(2, "port:3000"))
    #expect(locks.grant(here) == [request(1, "user"), request(2, "port:3000")])
}

@Test func theUsersLockClosed() {
    var locks = Locks()
    locks.modes["phone"] = .me
    locks.enqueue(request(1, "phone"))
    #expect(locks.grant(gone) == [])
    locks.modes["phone"] = .agents
    #expect(locks.grant(here) == [request(1, "phone")])
}

@Test func fifoAndRelease() {
    var locks = Locks()
    locks.enqueue(request(1, "user"))
    locks.enqueue(request(2, "user"))
    #expect(locks.grant(here) == [request(1, "user")])
    #expect(locks.grant(here) == [])
    #expect(locks.drop(id: 1) == ["user"])
    #expect(locks.grant(here) == [request(2, "user")])
}

@Test func goneBeforeItsTurn() {
    var locks = Locks()
    locks.enqueue(request(1, "user"))
    locks.enqueue(request(2, "user"))
    locks.drop(id: 1)
    #expect(locks.grant(here) == [request(2, "user")])
}

@Test func severalLocksAtOnceOrNone() {
    var locks = Locks()
    locks.enqueue(request(1, "sound"))
    #expect(locks.grant(here) == [request(1, "sound")])
    locks.enqueue(request(2, "user", "sound"))
    #expect(locks.grant(here) == [])
    #expect(locks.holders["user", default: []] == [])
    locks.drop(id: 1)
    #expect(locks.grant(here) == [request(2, "user", "sound")])
}

@Test func oneAheadBlocksItsLocks() {
    var locks = Locks()
    locks.enqueue(request(1, "sound"))
    _ = locks.grant(here)
    locks.enqueue(request(2, "user", "sound"))
    locks.enqueue(request(3, "user"))
    #expect(locks.grant(here) == [])
}

@Test func heavySlots() {
    var locks = Locks(heavy: 2)
    for id in 1...3 { locks.enqueue(request(id, "heavy")) }
    #expect(locks.grant(here) == [request(1, "heavy"), request(2, "heavy")])
    locks.drop(id: 1)
    #expect(locks.grant(here) == [request(3, "heavy")])
}

@Test func theHolderKeepsTheLockWhenItCloses() {
    var locks = Locks()
    locks.enqueue(request(1, "screen"))
    _ = locks.grant(gone)
    #expect(locks.grant(here) == [])
    #expect(locks.holders["screen"] == [request(1, "screen")])
}

@Test func presets() {
    var locks = Locks()
    #expect(locks.preset == nil)
    locks.apply(.away)
    #expect(locks.preset == .away)
    locks.enqueue(request(1, "screen", "clipboard"))
    #expect(locks.grant(here) == [request(1, "screen", "clipboard")])
    locks.apply(.atTheMac)
    #expect(locks.preset == .atTheMac)
    locks.modes["sound"] = .me
    #expect(locks.preset == nil)
}

@Test func namedLocksShownWhileUsed() {
    var locks = Locks()
    locks.enqueue(request(1, "repo:wise"))
    #expect(locks.shown.last == "repo:wise")
    locks.drop(id: 1)
    #expect(locks.shown == Locks.builtin)
}
