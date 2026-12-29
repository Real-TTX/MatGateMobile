import XCTest
@testable import MatDatabase
@testable import MatRemoteCore

final class DatabaseSessionTests: XCTestCase {
    private let refused = DatabaseError(.signIn, "refused")

    private func target(user: String = "demo", password: String = "test-pw", rule: DatabaseTarget.CertificateRule = .ask) -> DatabaseTarget {
        DatabaseTarget(kind: .postgres, host: "db.test", userName: user, password: password, certificateRule: rule)
    }

    private func certificate(_ sha256: String, trusted: Bool = false) -> CertificateInfo {
        CertificateInfo(host: "db.test", port: 5432, sha256: sha256, subject: "db", issuer: "db", systemTrusted: trusted, der: [])
    }

    private func error(_ body: () async throws -> Void) async -> DatabaseError? {
        do { try await body(); return nil } catch { return error as? DatabaseError }
    }

    /// A body that waits until it is stopped.
    private static let forever: @Sendable () async throws -> Void = { try await Task.sleep(nanoseconds: 60_000_000_000) }

    // MARK: signing in

    func testTheStoredLoginIsUsedWithoutAsking() async throws {
        let session = DatabaseSession(target()), host = FakeDatabaseHost()
        try await session.connect(host: host) {
            let user = try await session.signIn { $0.userName + "/" + $0.password }
            XCTAssertEqual(user, "demo/test-pw")
        }
        XCTAssertEqual(host.loginRequests, [])
    }

    func testAMissingPasswordIsAskedAndKept() async throws {
        for (typed, name) in [("", "demo"), ("somebody", "somebody")] {
            let session = DatabaseSession(target(password: ""))
            let host = FakeDatabaseHost(logins: [Credentials(userName: typed, password: "typed")])
            try await session.connect(host: host) { _ = try await session.signIn { $0 } }
            let again = try await session.run { try await session.signIn { $0 } }
            XCTAssertEqual(again.userName, name, "a name corrected with the password counts")
            XCTAssertEqual(again.password, "typed")
            XCTAssertEqual(host.loginRequests, [CredentialRequest(need: [.password], userName: "demo")])
        }
    }

    /// The domain decides who signs in: one the person cleared is gone, and can be typed again.
    func testAClearedDomainIsGone() async throws {
        let target = DatabaseTarget(kind: .sqlServer, host: "db.test", userName: "anna", password: "test-pw", domain: "BUERO")
        let session = DatabaseSession(target), refused = refused
        let host = FakeDatabaseHost(logins: [Credentials(userName: "sa", password: "x"), Credentials(userName: "sa", password: "y")])
        try await session.connect(host: host) {
            let login = try await session.signIn { login in
                if login.password != "y" { throw refused }
                return login
            }
            XCTAssertEqual(login, Credentials(userName: "sa", password: "y"))
        }
        XCTAssertEqual(host.loginRequests.map(\.domain), ["BUERO", ""])
        XCTAssertTrue(host.loginRequests.allSatisfy { $0.need.contains(.domain) }, "the field stays")
    }

    func testARefusedLoginIsAskedThreeTimes() async {
        let session = DatabaseSession(target()), refused = refused
        let host = FakeDatabaseHost(logins: Array(repeating: Credentials(userName: "demo", password: "wrong"), count: 9))
        let error = await error { try await session.connect(host: host) { try await session.signIn { _ in throw refused } } }
        XCTAssertEqual(error, refused)
        XCTAssertEqual(host.loginRequests.count, 3)
        XCTAssertTrue(host.loginRequests.allSatisfy { $0.failed && $0.need == [.username, .password] })
    }

    func testARefusalNoPasswordHelpsAgainstIsNotAskedAgain() async {
        let session = DatabaseSession(target()), host = FakeDatabaseHost(logins: [Credentials(userName: "a", password: "b")])
        let locked = DatabaseError(.signIn, "locked", reason: .accountLocked)
        let error = await error { try await session.connect(host: host) { try await session.signIn { _ in throw locked } } }
        XCTAssertEqual(error, locked)
        XCTAssertEqual(host.loginRequests, [])
    }

    func testCancellingTheSignInAndAnEmptyName() async {
        for answer in [nil, Credentials(userName: "", password: "x")] {
            let session = DatabaseSession(target(user: "")), host = FakeDatabaseHost(logins: [answer])
            let error = await error { try await session.connect(host: host) { _ = try await session.signIn { $0 } } }
            XCTAssertEqual(error?.kind, .cancelled)
        }
    }

    // MARK: encryption

    func testACertificateIsAskedOnceAndRemembered() async throws {
        let session = DatabaseSession(target()), host = FakeDatabaseHost(trusts: .trustOnce)
        let (own, other, known) = (certificate("aa"), certificate("bb"), certificate("cc", trusted: true))
        try await session.connect(host: host) {
            for info in [own, own, known, other] {
                let yes = await session.check(info)
                XCTAssertTrue(yes)
            }
        }
        XCTAssertEqual(host.certificates.map(\.sha256), ["aa", "bb"])
        session.secured(own)
        XCTAssertEqual(session.security, DatabaseSecurity(isEncrypted: true, certificateCheck: .person, certificate: own))
        session.secured(known)
        XCTAssertEqual(session.security.certificateCheck, .system)
    }

    func testSeveralConnectionsAskOneQuestion() async throws {
        let session = DatabaseSession(target()), host = SlowHost(seconds: 0.2, answer: .trustOnce), certificate = certificate("aa")
        try await session.connect(host: host) {
            async let first = session.check(certificate)
            async let second = session.check(certificate)
            try await Task.sleep(nanoseconds: 50_000_000)
            let open = try await session.openQuestion()
            let answers = await [first, second]
            XCTAssertEqual(open, true)
            XCTAssertEqual(answers, [true, true])
            let none = try await session.openQuestion()
            XCTAssertNil(none)
        }
        XCTAssertEqual(host.questions, 1)
    }

    func testARejectedCertificateIsNotTrustedLater() async throws {
        let session = DatabaseSession(target()), host = FakeDatabaseHost(trusts: .reject), info = certificate("aa")
        try await session.connect(host: host) {
            for _ in 0..<2 {
                let yes = await session.check(info)
                XCTAssertFalse(yes)
            }
        }
        XCTAssertEqual(host.certificates.count, 2)
        let nobody = DatabaseSession(target())
        let yes = await nobody.check(info)
        XCTAssertFalse(yes, "nobody to ask")
    }

    func testAnIgnoredCertificateSaysSo() async {
        let session = DatabaseSession(target(rule: .ignore)), info = certificate("aa")
        let yes = await session.check(info)
        XCTAssertTrue(yes)
        session.secured(info)
        XCTAssertEqual(session.security.certificateCheck, .notChecked)
    }

    func testUnencryptedIsAskedPerExposure() async throws {
        let session = DatabaseSession(target()), host = FakeDatabaseHost(unencrypted: true)
        try await session.connect(host: host) {
            for exposure in [UnencryptedRequest.Exposure.data, .data, .password, .data, .password] { try await session.allowUnencrypted(exposure) }
        }
        XCTAssertEqual(host.unencryptedRequests.map(\.exposure), [.data, .password])
        XCTAssertFalse(session.security.isEncrypted)
    }

    func testUnencryptedIsNeverSilent() async {
        let no = DatabaseSession(target()), person = FakeDatabaseHost(unencrypted: false)
        let refused = await error { try await no.connect(host: person) { try await no.allowUnencrypted(.data) } }
        XCTAssertEqual(refused?.kind, .unencrypted)

        // Encrypted once, the way back is closed – also for a person who would say yes.
        let session = DatabaseSession(target()), willing = FakeDatabaseHost(unencrypted: true), info = certificate("aa")
        let gone = await error {
            try await session.connect(host: willing) {
                session.secured(info)
                try await session.allowUnencrypted(.data)
            }
        }
        XCTAssertEqual(gone?.reason, .encryptionGone)
        XCTAssertEqual(willing.unencryptedRequests, [])
    }

    // MARK: calls

    func testNothingRunsBeforeConnectAndAfterClose() async throws {
        let session = DatabaseSession(target())
        let before = await error { try await session.run {} }
        XCTAssertEqual(before?.reason, .notConnected)
        try await session.connect(host: FakeDatabaseHost()) {}
        try await session.run {}
        session.close()
        let after = await error { try await session.run {} }
        XCTAssertEqual(after?.kind, .cancelled)
    }

    func testOnlyTheStatementOfTheIdIsStopped() async throws {
        let session = DatabaseSession(target())
        try await session.connect(host: FakeDatabaseHost()) {}
        let running = expectation(description: "both run")
        running.expectedFulfillmentCount = 2
        let one = Task { try await session.run(id: "1") { running.fulfill(); try await Self.forever() } }
        let two = Task { try await session.run(id: "2") { running.fulfill(); try await Self.forever() } }
        await fulfillment(of: [running], timeout: 5)
        session.cancel("unknown")
        session.cancel("1")
        let stopped = await error { try await one.value }
        XCTAssertEqual(stopped?.kind, .cancelled)
        XCTAssertFalse(two.isCancelled)
        session.close()
        let closed = await error { try await two.value }
        XCTAssertEqual(closed?.kind, .cancelled)
    }

    func testACancelledCallerGetsACancellation() async throws {
        let session = DatabaseSession(target())
        try await session.connect(host: FakeDatabaseHost()) {}
        let running = expectation(description: "runs")
        let caller = Task { try await session.run(id: "1") { running.fulfill(); try await Self.forever() } }
        await fulfillment(of: [running], timeout: 5)
        caller.cancel()
        do {
            try await caller.value
            XCTFail("it was stopped")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    func testCloseEndsAQuestion() async throws {
        final class Slow: DatabaseHost, @unchecked Sendable {
            let asked: XCTestExpectation
            init(_ asked: XCTestExpectation) { self.asked = asked }
            func credentials(_ request: CredentialRequest) async -> Credentials? {
                asked.fulfill()
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in DispatchQueue.global().asyncAfter(deadline: .now() + 8) { c.resume() } }
                return nil
            }
            func trust(_ certificate: CertificateInfo) async -> TrustDecision { .reject }
            func allowUnencrypted(_ request: UnencryptedRequest) async -> Bool { false }
        }
        let session = DatabaseSession(target(password: "")), asked = expectation(description: "asked")
        let start = ContinuousClock.now
        let connecting = Task { try await session.connect(host: Slow(asked)) { _ = try await session.signIn { $0 } } }
        await fulfillment(of: [asked], timeout: 5)
        session.close()
        let closed = await error { try await connecting.value }
        XCTAssertEqual(closed?.kind, .cancelled)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(4))
    }

    // MARK: errors

    func testErrorsOfTheTransport() {
        func mapped(_ error: Error) -> DatabaseError? { DatabaseSession.error(error) as? DatabaseError }
        XCTAssertEqual(DatabaseSession.unknownHostMessage, NetworkTransport.unknownName)
        XCTAssertEqual(mapped(ScreenError(.network, NetworkTransport.unknownName))?.reason, .unknownHost)
        XCTAssertEqual(mapped(ScreenError(.network, "refused"))?.kind, .network)
        XCTAssertEqual(mapped(ScreenError(.network, "TLS failed", tlsStatus: -9836))?.reason, .tlsFailed)
        XCTAssertEqual(mapped(ScreenError(.certificate, "no"))?.kind, .certificate)
        XCTAssertEqual(mapped(StreamClosed())?.kind, .network)
        XCTAssertTrue(DatabaseSession.error(CancellationError()) is CancellationError)
    }

    func testNothingSecretIsPrinted() {
        let target = target(password: "invented-secret")
        var dumped = ""
        dump(target, to: &dumped)
        for text in ["\(target)", String(reflecting: target), dumped, "\([target])"] { XCTAssertFalse(text.contains("invented-secret"), text) }
        let error = DatabaseError(.statement, "The server refused the statement.", serverMessage: "Key (mail)=(a@b.c) already exists.", code: "23505")
        XCTAssertEqual("\(error)", "The server refused the statement. (23505)")
    }

    func testAnUnreachableServer() async {
        // Port 1 of this machine: refused at once.
        let session = DatabaseSession(DatabaseTarget(kind: .mysql, host: "127.0.0.1", port: 1, userName: "a", password: "b"))
        let error = await error { try await session.connect(host: FakeDatabaseHost()) { _ = try await session.open() } }
        XCTAssertEqual(error?.kind, .network)
    }

    func testTimeRunsOut() async {
        final class Silent: ByteStream, @unchecked Sendable {
            private let (stream, end) = AsyncStream<Void>.makeStream()
            func read(max: Int) async throws -> [UInt8] { for await _ in stream {}; throw StreamClosed() }
            func write(_ bytes: [UInt8]) async throws {}
            func close() { end.finish() }
        }
        let silent = Silent()
        let error = await error { _ = try await databaseTimed(0.1, closing: silent) { try await silent.read(max: 1) } }
        XCTAssertEqual(error?.kind, .timeout)
    }
}
