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
    locks.enqueue(request(1, "user-contact"))
    locks.enqueue(request(2, "port:3000"))
    #expect(locks.grant(here) == [request(1, "user-contact"), request(2, "port:3000")])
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
    locks.enqueue(request(1, "user-contact"))
    locks.enqueue(request(2, "user-contact"))
    #expect(locks.grant(here) == [request(1, "user-contact")])
    #expect(locks.grant(here) == [])
    #expect(locks.drop(id: 1) == ["user-contact"])
    #expect(locks.grant(here) == [request(2, "user-contact")])
}

@Test func goneBeforeItsTurn() {
    var locks = Locks()
    locks.enqueue(request(1, "user-contact"))
    locks.enqueue(request(2, "user-contact"))
    locks.drop(id: 1)
    #expect(locks.grant(here) == [request(2, "user-contact")])
}

@Test func severalLocksAtOnceOrNone() {
    var locks = Locks()
    locks.enqueue(request(1, "sound"))
    #expect(locks.grant(here) == [request(1, "sound")])
    locks.enqueue(request(2, "user-contact", "sound"))
    #expect(locks.grant(here) == [])
    #expect(locks.holders["user-contact", default: []] == [])
    locks.drop(id: 1)
    #expect(locks.grant(here) == [request(2, "user-contact", "sound")])
}

@Test func oneAheadBlocksItsLocks() {
    var locks = Locks()
    locks.enqueue(request(1, "sound"))
    _ = locks.grant(here)
    locks.enqueue(request(2, "user-contact", "sound"))
    locks.enqueue(request(3, "user-contact"))
    #expect(locks.grant(here) == [])
}

@Test func amountsAddUpToTheCapacity() {
    var locks = Locks()
    locks.modes["network-heavy"] = .agents
    locks.enqueue(Request(id: 1, locks: ["network-heavy"], who: "a", amounts: ["network-heavy": 30]))
    locks.enqueue(Request(id: 2, locks: ["network-heavy"], who: "b", amounts: ["network-heavy": 20]))
    locks.enqueue(Request(id: 3, locks: ["network-heavy"], who: "c", amounts: ["network-heavy": 20]))
    locks.enqueue(Request(id: 4, locks: ["network-heavy"], who: "d", amounts: ["network-heavy": 5]))
    #expect(locks.grant(here).map(\.id) == [1, 2])
    #expect(locks.used("network-heavy") == 50)
    #expect(locks.grant(here) == [])  // d behind c, though 10 are free
    locks.drop(id: 1)
    #expect(locks.grant(here).map(\.id) == [3, 4])
}

@Test func fractionsShareALock() {
    var locks = Locks(cores: 1)
    for id in 1...3 { locks.enqueue(Request(id: id, locks: ["compute-heavy"], who: "a", amounts: ["compute-heavy": 0.5])) }
    #expect(locks.grant(here).map(\.id) == [1, 2])
}

@Test func computeHeavyHasTheCores() {
    var locks = Locks(cores: 2)
    for id in 1...3 { locks.enqueue(request(id, "compute-heavy")) }
    #expect(locks.grant(here) == [request(1, "compute-heavy"), request(2, "compute-heavy")])
    locks.drop(id: 1)
    #expect(locks.grant(here) == [request(3, "compute-heavy")])
}

@Test func moreThanTheLockHasNeverFits() {
    let locks = Locks()
    #expect(!locks.fits(Request(id: 1, locks: ["network-heavy"], who: "a", amounts: ["network-heavy": 61])))
    #expect(!locks.fits(Request(id: 2, locks: ["phone"], who: "a", amounts: ["phone": 2])))
    #expect(locks.fits(Request(id: 3, locks: ["network-heavy"], who: "a", amounts: ["network-heavy": 60])))
    #expect(!locks.fits(Request(id: 4, locks: ["network-heavy"], who: "a", amounts: ["network-heavy": 60.5])))
}

@Test func parsed() {
    #expect(Request.parse("network-heavy=30,user-contact")! == (["network-heavy", "user-contact"], ["network-heavy": 30, "user-contact": 1]))
    #expect(Request.parse("compute-heavy=0.5")! == (["compute-heavy"], ["compute-heavy": 0.5]))
    #expect(Request.parse("port:3000")! == (["port:3000"], ["port:3000": 1]))
    #expect(Request.parse("network-heavy=0") == nil)
    #expect(Request.parse("=3") == nil)
}

@Test func theHoldersRevokedWhenItCloses() {
    var locks = Locks()
    locks.enqueue(request(1, "screen"))
    _ = locks.grant(gone)
    #expect(locks.revoke(gone) == [])
    #expect(locks.revoke(here) == [request(1, "screen")])
    #expect(locks.revoke(here) == [])  // told once
    #expect(locks.holders["screen"] == [request(1, "screen")])  // held till it exits
    locks.drop(id: 1)
    #expect(locks.revoked.isEmpty)
}

@Test func networkHeavyTheUsersAtTheMac() {
    var locks = Locks()
    locks.apply(.atTheMac)
    #expect(locks.mode("network-heavy") == .me)
    #expect(locks.modes(of: "network-heavy") == Mode.allCases)
    locks.apply(.away)
    #expect(locks.mode("network-heavy") == .agents)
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

// - The number shown each second, for a count each second

func shown(_ counts: [Int]) -> [Int] {
    var smoothed = Smoothed()
    return counts.enumerated().map { second, count in
        smoothed.update(count, at: Double(second))
        return smoothed.shown
    }
}

@Test func smoothedClimbsAndFadesOneByOne() {
    let numbers = shown(Array(repeating: 6, count: 90) + Array(repeating: 0, count: 90))
    #expect(numbers[89] == 6 && numbers.last == 0)
    #expect(zip(numbers, numbers.dropFirst()).allSatisfy { abs($0 - $1) <= 1 })
}

@Test func smoothedHoldsStillUnderAJumpingCount() {
    let numbers = shown((0..<300).map { $0 % 2 == 0 ? 0 : 5 })  // 2.5 on average
    #expect(Set(numbers[100...]).count == 1)
}
