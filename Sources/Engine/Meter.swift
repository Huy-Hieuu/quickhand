import Dispatch

/// Where the time of one request went. `total` minus the others is our own work: the walk, the refs and the gate.
public struct Times: Codable, Equatable {
    /// Milliseconds.
    public var total = 0.0
    /// Waiting for answers of the app, and how many were asked for.
    public var app = 0.0, trips = 0
    /// Questions to the system: the window list, the permission, the lock.
    public var system = 0.0
    /// Making the reply text: lines, diff, ranking.
    public var text = 0.0
    /// Waiting for the app to come to rest after a step.
    public var settle = 0.0
}

/// Shared by the parts of one engine, which answers one request at a time. A reading of the clock costs far less than any call it brackets.
public final class Meter {
    public private(set) var times = Times()
    public init() {}

    func reset() { times = Times() }
    func trip<R>(_ body: () -> R) -> R { times.trips += 1; return clock(\.app, body) }

    func clock<R>(_ part: WritableKeyPath<Times, Double>, _ body: () throws -> R) rethrows -> R {
        let start = DispatchTime.now().uptimeNanoseconds
        defer { times[keyPath: part] += Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6 }
        return try body()
    }
}
