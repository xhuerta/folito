import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import ReaderCore

final class MockURLProtocol: URLProtocol {
    struct Captured { var method: String; var url: URL; var headers: [String: String]; var body: Data? }
    nonisolated(unsafe) static var handler: ((Captured) throws -> (Int, Data))?
    nonisolated(unsafe) static var captured: [Captured] = []
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var d = Data(); var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buf, maxLength: 4096); if n <= 0 { break }; d.append(buf, count: n) }
            body = d
        }
        var headers: [String: String] = [:]
        for (k, v) in request.allHTTPHeaderFields ?? [:] { headers[k.lowercased()] = v }
        let cap = Captured(method: request.httpMethod ?? "", url: request.url!, headers: headers, body: body)
        Self.lock.lock(); Self.captured.append(cap); let h = Self.handler; Self.lock.unlock()
        do {
            let (status, data) = try h!(cap)
            let resp = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

final class KOSyncClientTests: XCTestCase {
    func makeClient(url: String = "https://sync.example.com", user: String = "alice", pass: String = "secret") -> KOSyncClient {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockURLProtocol.self]
        MockURLProtocol.captured = []
        return KOSyncClient(credentials: KOSyncCredentials(serverURL: URL(string: url)!, username: user, password: pass),
                            session: URLSession(configuration: cfg))
    }
    func json(_ s: String) -> Data { Data(s.utf8) }
    // md5("secret")
    let secretMD5 = "5ebe2294ecd0e0f08eab7690d2a6ee69"

    func testMD5Key() { XCTAssertEqual(KOSyncClient.authKey(forPassword: "secret"), secretMD5) }

    func testWatchCredentialsCarryTheAuthKeyNotThePassword() async throws {
        typealias Key = KOSyncConnectorFactory.Key
        let factory = KOSyncConnectorFactory()
        let stored = try await factory.signIn(fields: [Key.server: "sync.example.com", Key.user: "alice",
                                                       Key.password: "secret"], session: .shared)
        let watch = factory.watchCredentials(from: stored)
        XCTAssertEqual(watch.values, [Key.server: "https://sync.example.com", Key.user: "alice", Key.authKey: secretMD5])
        XCTAssertNil(watch[Key.password])
        XCTAssertFalse(watch.jsonString().contains("\"secret\""))
        // Idempotent, and the watch's copy builds the same client credentials as the iPhone's.
        XCTAssertEqual(factory.watchCredentials(from: watch), watch)
        XCTAssertEqual(KOSyncConnectorFactory.kosyncCredentials(from: watch),
                       KOSyncConnectorFactory.kosyncCredentials(from: stored))
        XCTAssertEqual(KOSyncConnectorFactory.kosyncCredentials(from: watch)?.authKey, secretMD5)
        XCTAssertNil(KOSyncConnectorFactory.kosyncCredentials(from: SyncCredentials([Key.server: "s", Key.user: "alice"])))
    }

    func testSettingsWireVersion() {
        XCTAssertTrue(SyncSettingsWire.isSupported([:]))
        XCTAssertTrue(SyncSettingsWire.isSupported([SyncSettingsWire.versionKey: SyncSettingsWire.version]))
        XCTAssertFalse(SyncSettingsWire.isSupported([SyncSettingsWire.versionKey: SyncSettingsWire.version + 1]))
    }

    func testAuthorizeRequest() async throws {
        let c = makeClient()
        MockURLProtocol.handler = { _ in (200, self.json(#"{"authorized":"OK"}"#)) }
        try await c.authorize()
        let r = MockURLProtocol.captured[0]
        XCTAssertEqual(r.method, "GET")
        XCTAssertEqual(r.url.absoluteString, "https://sync.example.com/users/auth")
        XCTAssertEqual(r.headers["x-auth-user"], "alice")
        XCTAssertEqual(r.headers["x-auth-key"], secretMD5)
        XCTAssertEqual(r.headers["accept"], "application/vnd.koreader.v1+json")
    }

    func testAuthorizeUnauthorizedAndHTML() async throws {
        let c = makeClient()
        MockURLProtocol.handler = { _ in (401, self.json(#"{"message":"Unauthorized"}"#)) }
        do { try await c.authorize(); XCTFail() } catch { XCTAssertEqual(error as? KOSyncError, .unauthorized) }
        MockURLProtocol.handler = { _ in (200, self.json("<html></html>")) }
        do { try await c.authorize(); XCTFail() } catch { XCTAssertEqual(error as? KOSyncError, .invalidResponse) }
    }

    func testCreateUser() async throws {
        let c = makeClient()
        MockURLProtocol.handler = { _ in (201, self.json(#"{"username":"alice"}"#)) }
        try await c.createUser()
        let r = MockURLProtocol.captured[0]
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.url.path, "/users/create")
        XCTAssertEqual(r.headers["content-type"], "application/json")
        XCTAssertEqual(r.headers["accept"], "application/vnd.koreader.v1+json")
        let body = try JSONSerialization.jsonObject(with: r.body!) as! [String: String]
        XCTAssertEqual(body, ["username": "alice", "password": secretMD5])
        MockURLProtocol.handler = { _ in (402, self.json(#"{"message":"Username is already registered."}"#)) }
        do { try await c.createUser(); XCTFail() } catch { XCTAssertEqual(error as? KOSyncError, .userExists) }
        MockURLProtocol.handler = { _ in (403, Data()) }
        do { try await c.createUser(); XCTFail() } catch { XCTAssertEqual(error as? KOSyncError, .server(status: 403)) }
    }

    func testPushProgress() async throws {
        let c = makeClient()
        MockURLProtocol.handler = { _ in (200, self.json(#"{"document":"abc","timestamp":1700000000}"#)) }
        try await c.pushProgress(KOSyncProgress(document: "abc123", progress: "/body/DocFragment[2]/body/p[1]/text().0",
                                                percentage: 0.25, device: "Folito", device_id: "DEV1", timestamp: 5))
        let r = MockURLProtocol.captured[0]
        XCTAssertEqual(r.method, "PUT")
        XCTAssertEqual(r.url.path, "/syncs/progress")
        XCTAssertEqual(r.headers["x-auth-key"], secretMD5)
        XCTAssertEqual(r.headers["content-type"], "application/json")
        let o = try JSONSerialization.jsonObject(with: r.body!) as! [String: Any]
        XCTAssertEqual(Set(o.keys), ["document", "progress", "percentage", "device", "device_id"])
        XCTAssertEqual(o["document"] as? String, "abc123")
        XCTAssertEqual(o["percentage"] as? Double, 0.25)
        XCTAssertEqual(o["device_id"] as? String, "DEV1")
    }

    func testPushErrors() async {
        let c = makeClient()
        let p = KOSyncProgress(document: "d", progress: "x", percentage: 0.1, device_id: "i")
        for (status, expected) in [(401, KOSyncError.unauthorized), (403, .server(status: 403)), (502, .server(status: 502))] {
            MockURLProtocol.handler = { _ in (status, Data()) }
            do { try await c.pushProgress(p); XCTFail() } catch { XCTAssertEqual(error as? KOSyncError, expected) }
        }
    }

    func testFetchProgress() async throws {
        let c = makeClient()
        MockURLProtocol.handler = { _ in (200, self.json(#"{"document":"abc123","progress":"p","percentage":0.5,"device":"KOReader","device_id":"K1","timestamp":1700000000}"#)) }
        let p = try await c.fetchProgress(document: "abc123")
        let r = MockURLProtocol.captured[0]
        XCTAssertEqual(r.method, "GET")
        XCTAssertEqual(r.url.path, "/syncs/progress/abc123")
        XCTAssertNil(r.body)
        XCTAssertEqual(p, KOSyncProgress(document: "abc123", progress: "p", percentage: 0.5, device: "KOReader", device_id: "K1", timestamp: 1700000000))
    }

    func testFetchEmptyAndNotFoundAreNil() async throws {
        let c = makeClient()
        for (status, body) in [(200, "{}"), (200, ""), (404, #"{"message":"x"}"#)] {
            MockURLProtocol.handler = { _ in (status, self.json(body)) }
            let p = try await c.fetchProgress(document: "abc")
            XCTAssertNil(p)
        }
        MockURLProtocol.handler = { _ in (401, Data()) }
        do { _ = try await c.fetchProgress(document: "abc"); XCTFail() } catch { XCTAssertEqual(error as? KOSyncError, .unauthorized) }
    }

    func testFetchWithoutDocumentFieldUsesRequested() async throws {
        let c = makeClient()
        MockURLProtocol.handler = { _ in (200, self.json(#"{"progress":"p","percentage":0.3,"device":"d","device_id":"i"}"#)) }
        let p = try await c.fetchProgress(document: "abc")
        XCTAssertEqual(p?.document, "abc")
        XCTAssertNil(p?.timestamp)
    }

    func testBasePathAndTrailingSlash() async throws {
        for base in ["https://h.example.com/kosync/", "https://h.example.com/kosync"] {
            let c = makeClient(url: base)
            MockURLProtocol.handler = { _ in (200, self.json("{}")) }
            try await c.authorize()
            XCTAssertEqual(MockURLProtocol.captured[0].url.absoluteString, "https://h.example.com/kosync/users/auth")
        }
    }

    func testOfflineMapping() async {
        let c = makeClient()
        for code in [URLError.notConnectedToInternet, .timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost] {
            MockURLProtocol.handler = { _ in throw URLError(code) }
            do { try await c.authorize(); XCTFail() } catch { XCTAssertEqual(error as? KOSyncError, .offline, "\(code)") }
        }
    }

    func testDefaultServer() {
        XCTAssertEqual(KOSyncCredentials(username: "a", password: "b").serverURL.absoluteString, "https://sync.koreader.rocks")
    }

    // Optional: KOSYNC_TEST_URL=http://localhost:8081 (registration enabled)
    func testIntegration() async throws {
        guard let url = ProcessInfo.processInfo.environment["KOSYNC_TEST_URL"] else { throw XCTSkip("KOSYNC_TEST_URL not set") }
        let user = "u\(Int.random(in: 100000...999999))"
        let c = KOSyncClient(credentials: KOSyncCredentials(serverURL: URL(string: url)!, username: user, password: "pw"))
        do { try await c.authorize(); XCTFail() } catch { XCTAssertEqual(error as? KOSyncError, .unauthorized) }
        try await c.createUser()
        do { try await c.createUser(); XCTFail() } catch { XCTAssertEqual(error as? KOSyncError, .userExists) }
        try await c.authorize()
        let doc = "0123456789abcdef0123456789abcdef"
        let none = try await c.fetchProgress(document: doc)
        XCTAssertNil(none)
        try await c.pushProgress(KOSyncProgress(document: doc, progress: "/body/p", percentage: 0.42, device: "WR", device_id: "D"))
        let got = try await c.fetchProgress(document: doc)
        XCTAssertEqual(got?.percentage ?? 0, 0.42, accuracy: 1e-9)
        XCTAssertEqual(got?.device_id, "D")
        XCTAssertNotNil(got?.timestamp)
    }
}

final class KOSyncPolicyTests: XCTestCase {
    func remote(_ pct: Double, _ dev: String = "other") -> KOSyncProgress {
        KOSyncProgress(document: "d", progress: "p", percentage: pct, device_id: dev)
    }
    func testPolicy() {
        let p = DefaultSyncConflictPolicy()
        XCTAssertEqual(p.decide(localPercentage: 0.1, remote: nil, ownDeviceID: "me"), .keepLocal)
        XCTAssertEqual(p.decide(localPercentage: 0.1, remote: remote(0.3), ownDeviceID: "me"), .offerRemote(remote(0.3)))
        XCTAssertEqual(p.decide(localPercentage: 0.1, remote: remote(0.3, "me"), ownDeviceID: "me"), .keepLocal)
        XCTAssertEqual(p.decide(localPercentage: 0.3, remote: remote(0.1), ownDeviceID: "me"), .keepLocal)
        XCTAssertEqual(p.decide(localPercentage: 0.5, remote: remote(0.5), ownDeviceID: "me"), .keepLocal)
        XCTAssertEqual(p.decide(localPercentage: 0.5, remote: remote(0.504), ownDeviceID: "me"), .keepLocal)
        XCTAssertEqual(p.decide(localPercentage: 0.5, remote: remote(0.506), ownDeviceID: "me"), .offerRemote(remote(0.506)))
    }
}

// MARK: - SyncQueue

final class FakeClock: SyncClock, @unchecked Sendable {
    private let lock = NSLock()
    private var t = Date(timeIntervalSince1970: 1_000_000)
    private(set) var sleeps: [TimeInterval] = []
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return t }
    func sleep(seconds: TimeInterval) async throws {
        lock.lock(); sleeps.append(seconds); t = t.addingTimeInterval(seconds); lock.unlock()
        await Task.yield()
    }
    func advance(_ s: TimeInterval) { lock.lock(); t = t.addingTimeInterval(s); lock.unlock() }
}

/// Virtual clock for timer tests (issue #228). Unlike `FakeClock`, whose `sleep` returns at once, `sleep` here
/// suspends until the test moves time past its deadline with `advance(_:)`, and throws `CancellationError` when
/// the sleeping task is cancelled, like `Task.sleep` in `SystemSyncClock`. No timer can fire on its own, so the
/// outcome does not depend on how fast the machine is.
final class ManualClock: SyncClock, @unchecked Sendable {
    private struct Sleeper {
        let id: UUID
        let deadline: Date
        let continuation: CheckedContinuation<Void, Error>
    }

    private let lock = NSLock()
    private var t = Date(timeIntervalSince1970: 1_000_000)
    private var sleepers: [Sleeper] = []
    private var requested: [TimeInterval] = []

    func now() -> Date { lock.lock(); defer { lock.unlock() }; return t }

    /// Every duration passed to `sleep`, including sleeps that were cancelled.
    var sleeps: [TimeInterval] { lock.lock(); defer { lock.unlock() }; return requested }

    /// Deadlines of the timers currently sleeping, relative to `now()`.
    var pendingDelays: [TimeInterval] {
        lock.lock(); defer { lock.unlock() }
        return sleepers.map { $0.deadline.timeIntervalSince(t) }.sorted()
    }

    func sleep(seconds: TimeInterval) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                register(id: id, seconds: seconds, continuation: continuation)
            }
        } onCancel: {
            take(id: id)?.resume(throwing: CancellationError())
        }
    }

    /// Moves time forward and wakes every timer whose deadline has passed.
    func advance(_ seconds: TimeInterval) {
        lock.lock()
        t = t.addingTimeInterval(seconds)
        let due = sleepers.filter { $0.deadline <= t }
        sleepers.removeAll { $0.deadline <= t }
        lock.unlock()
        due.forEach { $0.continuation.resume() }
    }

    /// Waits (up to 10 s of wall-clock time, which only bounds a failing run) until `count` timers sleep.
    func waitForSleepers(_ count: Int, file: StaticString = #filePath, line: UInt = #line) async {
        await waitUntil("\(count) timer(s) sleeping on the clock", file: file, line: line) {
            self.pendingDelays.count == count
        }
    }

    private func register(id: UUID, seconds: TimeInterval, continuation: CheckedContinuation<Void, Error>) {
        lock.lock()
        requested.append(seconds)
        // Checked under the lock: a cancel that lands after this check finds the sleeper in `take`.
        if Task.isCancelled { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
        if seconds <= 0 { lock.unlock(); continuation.resume(); return }
        sleepers.append(Sleeper(id: id, deadline: t.addingTimeInterval(seconds), continuation: continuation))
        lock.unlock()
    }

    private func take(id: UUID) -> CheckedContinuation<Void, Error>? {
        lock.lock(); defer { lock.unlock() }
        guard let index = sleepers.firstIndex(where: { $0.id == id }) else { return nil }
        return sleepers.remove(at: index).continuation
    }
}

/// Polls `condition` until it holds. The 10 s wall-clock limit only decides how long a broken run waits before
/// failing; with `ManualClock` it never changes what a passing run observes.
func waitUntil(_ what: String, file: StaticString = #filePath, line: UInt = #line,
               _ condition: @Sendable () async -> Bool) async {
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
        if await condition() { return }
        await Task.yield()
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
    XCTFail("timed out waiting for \(what)", file: file, line: line)
}

final class FakeClient: KOSyncClientProtocol, @unchecked Sendable {
    private let lock = NSLock()
    var failures: [Error] = []
    private(set) var pushed: [KOSyncProgress] = []
    func authorize() async throws {}
    func createUser() async throws {}
    func fetchProgress(document: String) async throws -> KOSyncProgress? { nil }
    func pushProgress(_ progress: KOSyncProgress) async throws {
        lock.lock(); defer { lock.unlock() }
        if !failures.isEmpty { throw failures.removeFirst() }
        pushed.append(progress)
    }
}

final class SyncQueueTests: XCTestCase {
    func prog(_ doc: String, _ pct: Double) -> KOSyncProgress {
        KOSyncProgress(document: doc, progress: "p\(pct)", percentage: pct, device_id: "me")
    }

    func testKeepsLatestPerDocument() async {
        let client = FakeClient()
        let q = SyncQueue(connector: KOSyncConnector(client: client), clock: FakeClock())
        await q.enqueue(prog("a", 0.1)); await q.enqueue(prog("a", 0.2)); await q.enqueue(prog("b", 0.3))
        let r = await q.flush()
        XCTAssertEqual(r.sent, ["a", "b"])
        XCTAssertEqual(client.pushed.map(\.percentage), [0.2, 0.3])
        let pending = await q.pending
        XCTAssertTrue(pending.isEmpty)
    }

    func testBackoffAndRetry() async {
        let client = FakeClient(); let clock = FakeClock()
        client.failures = [KOSyncError.offline, KOSyncError.offline]
        let q = SyncQueue(connector: KOSyncConnector(client: client), clock: clock)
        await q.enqueue(prog("a", 0.1))
        var r = await q.flush()
        XCTAssertEqual(r.retained, ["a"])
        r = await q.flush() // not due yet
        XCTAssertEqual(r.retained, ["a"]); XCTAssertTrue(client.pushed.isEmpty)
        clock.advance(2)
        r = await q.flush()
        XCTAssertEqual(r.retained, ["a"])
        let attempts = await q.pending.first?.attempts
        XCTAssertEqual(attempts, 2)
        clock.advance(4)
        r = await q.flush()
        XCTAssertEqual(r.sent, ["a"])
    }

    func testBackoffCurve() async {
        var cfg = SyncQueue.Config(); cfg.baseBackoff = 2; cfg.maxBackoff = 10
        let q = SyncQueue(connector: KOSyncConnector(client: FakeClient()), clock: FakeClock(), config: cfg)
        let v = [await q.backoff(forAttempt: 1), await q.backoff(forAttempt: 2), await q.backoff(forAttempt: 3), await q.backoff(forAttempt: 9)]
        XCTAssertEqual(v, [2, 4, 8, 10])
    }

    func testUnauthorizedRetainsPermanentDrops() async {
        let client = FakeClient()
        let q = SyncQueue(connector: KOSyncConnector(client: client), clock: FakeClock())
        await q.enqueue(prog("a", 0.1))
        client.failures = [KOSyncError.unauthorized]
        var r = await q.flush(force: true)
        XCTAssertTrue(r.unauthorized); XCTAssertEqual(r.retained, ["a"])
        client.failures = [KOSyncError.server(status: 403)]
        r = await q.flush(force: true)
        XCTAssertEqual(r.dropped, ["a"])
        let pending = await q.pending
        XCTAssertTrue(pending.isEmpty)
    }

    func testPersistenceRoundTrip() async throws {
        let q1 = SyncQueue(connector: KOSyncConnector(client: FakeClient()), clock: FakeClock())
        await q1.enqueue(prog("a", 0.4))
        let data = try await q1.snapshot()
        let client = FakeClient()
        let q2 = SyncQueue(connector: KOSyncConnector(client: client), clock: FakeClock(), restoring: data)
        let r = await q2.flush(force: true)
        XCTAssertEqual(r.sent, ["a"]); XCTAssertEqual(client.pushed.first?.percentage, 0.4)
    }

    /// Issue #228: with `FakeClock` the 5 s debounce elapsed instantly, so on a slow runner the first timer
    /// uploaded 0.1 before the second `schedule` arrived. `ManualClock` only lets time pass when the test says so.
    func testScheduleDebouncesAndRetriesInBackground() async throws {
        let client = FakeClient(); let clock = ManualClock()
        client.failures = [KOSyncError.offline]
        let q = SyncQueue(connector: KOSyncConnector(client: client), clock: clock)
        await q.schedule(prog("a", 0.1))
        await q.schedule(prog("a", 0.2))
        await clock.waitForSleepers(1) // only the second debounce timer; the first was cancelled
        XCTAssertEqual(clock.pendingDelays, [5])
        XCTAssertTrue(client.pushed.isEmpty)

        clock.advance(5) // debounce fires: the push fails offline and a 2 s backoff starts
        await clock.waitForSleepers(1)
        XCTAssertEqual(clock.pendingDelays, [2])
        XCTAssertTrue(client.pushed.isEmpty)
        let attempts = await q.pending.first?.attempts
        XCTAssertEqual(attempts, 1)

        clock.advance(2) // retry succeeds
        await waitUntil("the queue to drain") { await q.pending.isEmpty }
        XCTAssertEqual(client.pushed.map(\.percentage), [0.2])
        XCTAssertEqual(clock.sleeps.first, 5)
        XCTAssertTrue(clock.pendingDelays.isEmpty)
    }

    func testRescheduleRestartsTheDebounce() async {
        let client = FakeClient(); let clock = ManualClock()
        let q = SyncQueue(connector: KOSyncConnector(client: client), clock: clock)
        await q.schedule(prog("a", 0.1))
        await clock.waitForSleepers(1)
        clock.advance(3)
        await q.schedule(prog("a", 0.2)) // 3 s into the first window: restarts it
        await clock.waitForSleepers(1)
        XCTAssertEqual(clock.pendingDelays, [5])
        clock.advance(3) // 6 s after the first call, 3 s after the second: nothing is sent yet
        XCTAssertEqual(clock.pendingDelays, [2])
        XCTAssertTrue(client.pushed.isEmpty)
        clock.advance(2)
        await waitUntil("the queue to drain") { await q.pending.isEmpty }
        XCTAssertEqual(client.pushed.map(\.percentage), [0.2])
    }
}
