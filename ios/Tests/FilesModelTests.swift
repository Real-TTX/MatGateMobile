import MatFiles
import MatRemoteCore
import XCTest
@testable import MatGate

/// The browser's model (`FilesModel`) on files in memory: the folders and their order, the questions while connecting, names that are taken, and the
/// queue – progress, cancelling, trying again, the time in the background.
@MainActor
final class FilesModelTests: XCTestCase {
    private var folder: URL!
    private var defaults: UserDefaults!
    private var secrets: MemorySecrets!
    private var hosts: KnownHosts!
    private var files: MemoryFiles!
    private var signedOut = 0
    private var busy: [Bool] = []
    private var models: [FilesModel] = []
    private let connection = UUID()

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("files-tests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: "files-tests")
        defaults.removePersistentDomain(forName: "files-tests")
        secrets = MemorySecrets()
        hosts = KnownHosts(folder: folder)
        files = MemoryFiles()
        signedOut = 0
        busy = []
    }

    override func tearDown() async throws {
        for model in models { model.close() }
        models = []
        try? FileManager.default.removeItem(at: folder)
    }

    private func make(_ system: RemoteFileSystem? = nil) -> FilesModel {
        let system = system ?? files!
        var context = FilesContext(makeSystem: { system }, vault: Vault(secrets: secrets), knownHosts: hosts, defaults: defaults)
        context.connectionID = connection
        context.canRemember = true
        context.signedOut = { [weak self] in self?.signedOut += 1 }
        context.busy = { [weak self] on, _ in if self?.busy.last != on { self?.busy.append(on) } }
        let model = FilesModel(target: FilesTarget(source: .local(connection), name: "NAS", protocolKind: RemoteProtocol(name: "Sftp")), context: context)
        models.append(model)
        return model
    }

    private func live() async -> FilesModel {
        let model = make()
        await model.connect()
        XCTAssertEqual(model.phase, .live)
        return model
    }

    private func until(_ what: String, _ condition: () -> Bool, line: UInt = #line) async {
        for _ in 0..<300 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("waited for: " + what, line: line)
    }

    /// A file staged as the pickers do.
    private func staged(_ name: String, _ data: Data, _ model: FilesModel) throws -> URL {
        let url = FileTemp.folder(in: model.temp).appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func file(_ path: String, _ model: FilesModel) throws -> RemoteFile {
        try XCTUnwrap(model.folders[FilePath.parent(path)]?.all.first { $0.path == path }, path)
    }

    // MARK: - folders

    func testFoldersComeFirstAndNumbersCountAsNumbers() async throws {
        for name in ["Datei 10.txt", "datei 2.txt", "Äpfel.txt", "Zebra.txt", ".versteckt"] { files.put("/" + name, Data(count: 1)) }
        files.put("/Ordner b")
        files.put("/ordner A")
        let model = await live()
        XCTAssertEqual(model.files(in: "/").map(\.name), ["ordner A", "Ordner b", "Äpfel.txt", "datei 2.txt", "Datei 10.txt", "Zebra.txt"])

        model.setShowsHidden(true)
        XCTAssertTrue(model.files(in: "/").contains { $0.name == ".versteckt" })
        XCTAssertEqual(model.files(in: "/", search: "DATEI").map(\.name), ["datei 2.txt", "Datei 10.txt"])
    }

    func testTheOrderIsKeptAndTurnsRound() async throws {
        files.put("/klein alt", Data(count: 1), modified: Date(timeIntervalSince1970: 100))
        files.put("/gross neu", Data(count: 900), modified: Date(timeIntervalSince1970: 300))
        files.put("/mittel ohne Datum", Data(count: 50), modified: nil)
        let model = await live()
        model.sort(by: .date)
        XCTAssertEqual(model.files(in: "/").map(\.name), ["gross neu", "klein alt", "mittel ohne Datum"], "the newest first")
        model.sort(by: .size)
        XCTAssertEqual(model.files(in: "/").map(\.name), ["gross neu", "mittel ohne Datum", "klein alt"], "the largest first")
        model.sort(by: .size)
        XCTAssertEqual(model.files(in: "/").map(\.name), ["klein alt", "mittel ohne Datum", "gross neu"], "chosen again: the other way round")

        let next = make()
        XCTAssertEqual(next.sort, .size)
        XCTAssertTrue(next.reversed)
    }

    func testAFolderIsReadOnceAndAgainAfterAChange() async throws {
        files.put("/Fotos/a.jpg", Data(count: 3))
        let model = await live()
        await model.appear("/Fotos")
        await model.appear("/Fotos")
        XCTAssertEqual(files.calls.filter { $0 == "list /Fotos" }.count, 1)
        let refused = await model.createFolder("Neu", in: "/Fotos")
        XCTAssertNil(refused)
        XCTAssertEqual(model.files(in: "/Fotos").map(\.name), ["Neu", "a.jpg"])
    }

    func testAFolderThatCannotBeReadSaysWhyAndAnOlderListStays() async throws {
        files.put("/a.txt", Data(count: 3))
        files.put("/Geheim")
        files.before = { operation, path in if operation == .list, path == "/Geheim" { throw FileError(.denied, "550") } }
        let model = await live()
        await model.load("/Geheim")
        XCTAssertEqual(model.folders["/Geheim"]?.problem?.kind, .denied)
        XCTAssertNil(model.problem)

        files.before = { _, _ in throw FileError(.network, "gone") }
        await model.load("/")
        XCTAssertEqual(model.files(in: "/").map(\.name), ["Geheim", "a.txt"], "still in sight")
        XCTAssertNotNil(model.problem)
    }

    // MARK: - connecting

    func testThePasswordIsAskedForAndSavedOnRequest() async throws {
        let seen = Seen()
        files.onConnect = { host in
            let first = await host.credentials(CredentialRequest(need: [.username, .password]))
            await seen.add(first?.password)
            let second = await host.credentials(CredentialRequest(need: [.password], userName: "anna", failed: true))
            await seen.add(second?.password)
        }
        let model = make()
        let connecting = Task { await model.connect() }
        await until("the first question") { model.credentialPrompt != nil }
        XCTAssertEqual(model.phase, .connecting)
        XCTAssertEqual(model.credentialPrompt?.canRemember, true)
        model.answerCredentials(Credentials(userName: "anna", password: "falsch"))
        await until("asked again") { model.credentialPrompt?.request.failed == true }
        model.answerCredentials(Credentials(userName: "anna", password: "pw ä#", remember: true))
        await connecting.value
        XCTAssertEqual(model.phase, .live)
        let passwords = await seen.all
        XCTAssertEqual(passwords, ["falsch", "pw ä#"])
        XCTAssertEqual(Vault(secrets: secrets).password(for: connection), "pw ä#")
    }

    func testASignInRefusedCanBeTriedAgainWithoutTypingItAgain() async throws {
        let seen = Seen()
        files.onConnect = { host in
            let given = await host.credentials(CredentialRequest(need: [.password], userName: "anna"))
            await seen.add(given?.password)
            if await seen.all.count == 1 { throw FileError(.network, "gone") }
        }
        let model = make()
        let connecting = Task { await model.connect() }
        await until("the question") { model.credentialPrompt != nil }
        model.answerCredentials(Credentials(userName: "", password: "geheim"))
        await connecting.value
        XCTAssertEqual(model.phase, .failed(FileError(.network, "gone")))
        await model.connect()
        XCTAssertEqual(model.phase, .live)
        let passwords = await seen.all
        XCTAssertEqual(passwords, ["geheim", "geheim"])
        XCTAssertNil(Vault(secrets: secrets).password(for: connection))
    }

    func testAHostKeyIsTrustedOnceKnownAndWarnedOfWhenItChanged() async throws {
        func key(_ digit: String) -> FileHostKey {
            FileHostKey(host: "nas.local", port: 22, algorithm: "ssh-ed25519", sha256: String(repeating: digit, count: 64), fingerprint: "SHA256:" + digit)
        }
        let first = key("a"), other = key("b")
        files.onConnect = { host in
            if await host.trust(first) == .reject { throw FileError(.certificate, "refused") }
        }
        let model = make()
        let connecting = Task { await model.connect() }
        await until("the host key") { model.hostKeyPrompt != nil }
        XCTAssertEqual(model.hostKeyPrompt?.kind, .unknown)
        model.answerHostKey(.trust)
        await connecting.value
        XCTAssertEqual(model.phase, .live)
        XCTAssertEqual(hosts.verdict(host: "nas.local", port: 22, sha256: first.sha256, scheme: "ssh"), .known, "under ssh://, as the terminal keeps it")
        XCTAssertEqual(hosts.verdict(host: "nas.local", port: 22, sha256: first.sha256), .unknown)

        let again = make()
        await again.connect()
        XCTAssertEqual(again.phase, .live, "known: silently")

        files.onConnect = { host in
            if await host.trust(other) == .reject { throw FileError(.certificate, "refused") }
        }
        let changed = make()
        let warned = Task { await changed.connect() }
        await until("the warning") { changed.hostKeyPrompt != nil }
        XCTAssertEqual(changed.hostKeyPrompt?.kind, .changed(previous: first.sha256))
        changed.answerHostKey(.cancel)
        await warned.value
        XCTAssertEqual(changed.phase, .failed(FileError(.certificate, "refused")))
    }

    func testACertificateOnlyThisTimeIsAskedForAgainNextTime() async throws {
        let certificate = CertificateInfo(host: "dav.local", port: 443, sha256: String(repeating: "c", count: 64), subject: "dav", issuer: "dav", systemTrusted: false, der: [])
        let seen = Seen()
        files.onConnect = { host in
            await seen.add("\(await host.trust(certificate))")
            // the same session does not ask twice
            await seen.add("\(await host.trust(certificate))")
        }
        let model = make()
        let connecting = Task { await model.connect() }
        await until("the certificate") { model.certificatePrompt != nil }
        model.answerCertificate(.once)
        await connecting.value
        let answers = await seen.all
        XCTAssertEqual(answers, ["trustOnce", "trustOnce"])
        XCTAssertEqual(hosts.verdict(host: "dav.local", port: 443, sha256: certificate.sha256), .unknown)
    }

    func testClosingAnswersWhatWasAsked() async throws {
        files.onConnect = { host in
            if await host.passphrase(failed: false) == nil { throw FileError(.signIn, "no key") }
        }
        let model = make()
        let connecting = Task { await model.connect() }
        await until("the passphrase") { model.passphrasePrompt != nil }
        model.close()
        await connecting.value
        XCTAssertTrue(files.isClosed)
        await until("the files of the browser are gone") { !FileManager.default.fileExists(atPath: model.temp.path) }
    }

    func testA401SignsOut() async throws {
        let model = await live()
        files.before = { _, _ in throw FileError(.signedOut, "401") }
        await model.load("/")
        XCTAssertEqual(signedOut, 1)
        XCTAssertNil(model.problem)
        await model.delete([RemoteFile(name: "a", path: "/a", isFolder: false)])
        XCTAssertEqual(signedOut, 3, "the delete and the list read after it")
    }

    // MARK: - changing

    func testRenameSaysWhenTheNameIsTaken() async throws {
        files.put("/a.txt", Data("a".utf8))
        files.put("/b.txt", Data("b".utf8))
        let model = await live()
        let taken = await model.rename(try file("/a.txt", model), to: "b.txt")
        XCTAssertEqual(taken?.kind, .exists)
        let bad = await model.rename(try file("/a.txt", model), to: "../b.txt")
        XCTAssertEqual(bad?.kind, .invalidName)
        let done = await model.rename(try file("/a.txt", model), to: "ä #1 (50 %) + 'x'.txt")
        XCTAssertNil(done)
        XCTAssertEqual(files.data("/ä #1 (50 %) + 'x'.txt"), Data("a".utf8))
        XCTAssertTrue(model.busy.isEmpty)
    }

    func testDeletingGoesOnAfterARefusalAndSaysTheFirst() async throws {
        for name in ["a", "b", "c"] { files.put("/" + name, Data(count: 1)) }
        let model = await live()
        files.before = { operation, path in if operation == .delete, path == "/b" { throw FileError(.denied, "no") } }
        await model.delete(try ["/a", "/b", "/c"].map { try file($0, model) })
        XCTAssertEqual(model.files(in: "/").map(\.name), ["b"])
        XCTAssertTrue(model.problem?.title.contains("b") == true)
    }

    func testMovingAsksAboutATakenNameAndNeverReplaces() async throws {
        files.put("/a.txt", Data("neu".utf8))
        files.put("/b.txt", Data("b".utf8))
        files.put("/Ziel/a.txt", Data("alt".utf8))
        let model = await live()
        let moving = Task { await model.move(try! ["/a.txt", "/b.txt"].map { try self.file($0, model) }, to: "/Ziel") }
        await until("the question") { model.conflict != nil }
        XCTAssertEqual(model.conflict?.canReplace, false)
        XCTAssertEqual(model.conflict?.several, false)
        model.answerConflict(.keepBoth)
        await moving.value
        XCTAssertEqual(files.data("/Ziel/a.txt"), Data("alt".utf8))
        XCTAssertEqual(files.data("/Ziel/a 2.txt"), Data("neu".utf8))
        XCTAssertTrue(files.exists("/Ziel/b.txt"))
        XCTAssertTrue(model.files(in: "/").allSatisfy(\.isFolder))
    }

    /// From one share to another there is no renaming: copied through this device, then deleted.
    func testAMoveTheServerCannotDoIsACopyAndADelete() async throws {
        files.put("/Daten/Ordner/tief/x.bin", Data([1, 2, 3]))
        files.put("/Daten/Ordner/leer.txt", Data())
        files.put("/Zweite")
        files.before = { operation, _ in if operation == .move { throw FileError(.unsupported, "shares") } }
        let model = await live()
        await model.load("/Daten")
        await model.move([try file("/Daten/Ordner", model)], to: "/Zweite")
        await until("the copy") { model.transfers.isEmpty }
        XCTAssertEqual(files.data("/Zweite/Ordner/tief/x.bin"), Data([1, 2, 3]))
        XCTAssertEqual(files.data("/Zweite/Ordner/leer.txt"), Data())
        XCTAssertFalse(files.exists("/Daten/Ordner"))
    }

    /// The copy arrived, the original did not go: tried again, only that is left to do.
    func testAMoveByCopyIsFinishedByTryingAgain() async throws {
        files.put("/Daten/a.txt", Data("a".utf8))
        files.put("/Zweite")
        files.before = { operation, _ in
            if operation == .move { throw FileError(.unsupported, "shares", reason: .betweenShares) }
            if operation == .delete { throw FileError(.network, "gone") }
        }
        let model = await live()
        await model.load("/Daten")
        await model.move([try file("/Daten/a.txt", model)], to: "/Zweite")
        await until("the delete was refused") { model.transfers.first?.hasFailed == true }
        XCTAssertEqual(files.data("/Zweite/a.txt"), Data("a".utf8))
        let failed = try XCTUnwrap(model.transfers.first)
        guard case .failed(let error) = failed.state else { return XCTFail("\(failed.state)") }
        XCTAssertTrue(error.words.contains(FileError(.network, "").words) && error.words != FileError(.network, "").words, error.words)
        files.before = nil
        model.retry(failed)
        await until("the original is gone") { model.transfers.isEmpty }
        XCTAssertFalse(files.exists("/Daten/a.txt"))
        XCTAssertEqual(files.data("/Zweite/a.txt"), Data("a".utf8))
        XCTAssertEqual(files.calls.filter { $0.hasPrefix("upload") }.count, 1)
    }

    /// iOS's time was up between the copy and the delete.
    func testAMoveByCopyGoesOnAfterTheBackground() async throws {
        files.put("/Daten/a.txt", Data("a".utf8))
        files.put("/Zweite")
        files.before = { operation, _ in
            if operation == .move { throw FileError(.unsupported, "shares") }
            if operation == .delete { try await Task.sleep(nanoseconds: 60_000_000_000) }
        }
        let model = await live()
        await model.load("/Daten")
        await model.move([try file("/Daten/a.txt", model)], to: "/Zweite")
        await until("the delete") { self.files.calls.contains("delete /Daten/a.txt") }
        model.backgroundExpired()
        await until("back in the queue") { model.transfers.first?.state == .waiting }
        files.before = nil
        model.enterForeground()
        await until("moved") { model.transfers.isEmpty }
        XCTAssertFalse(files.exists("/Daten/a.txt"))
        XCTAssertTrue(files.exists("/Zweite/a.txt"))
    }

    /// The copy was taken away before "Try again": the original does not go without another one.
    func testAMoveByCopyNeverDeletesTheOnlyFile() async throws {
        files.put("/Daten/a.txt", Data("a".utf8))
        files.put("/Zweite")
        files.before = { operation, _ in
            if operation == .move { throw FileError(.unsupported, "shares", reason: .betweenShares) }
            if operation == .delete { throw FileError(.denied, "no") }
        }
        let model = await live()
        await model.load("/Daten")
        await model.move([try file("/Daten/a.txt", model)], to: "/Zweite")
        await until("the delete was refused") { model.transfers.first?.hasFailed == true }
        files.before = nil
        try await files.delete(RemoteFile(name: "a.txt", path: "/Zweite/a.txt", isFolder: false, size: 1, modified: nil))
        model.retry(try XCTUnwrap(model.transfers.first))
        await until("moved") { model.transfers.isEmpty }
        XCTAssertFalse(files.exists("/Daten/a.txt"))
        XCTAssertEqual(files.data("/Zweite/a.txt"), Data("a".utf8))
    }

    func testMovingGoesOnAfterARefusal() async throws {
        for name in ["a", "b", "c"] { files.put("/" + name, Data(count: 1)) }
        files.put("/Ziel")
        files.before = { operation, path in if operation == .move, path == "/b" { throw FileError(.other, "", reason: .openElsewhere) } }
        let model = await live()
        await model.move(try ["/a", "/b", "/c"].map { try file($0, model) }, to: "/Ziel")
        XCTAssertEqual(model.files(in: "/").map(\.name), ["Ziel", "b"])
        XCTAssertEqual(model.problem?.message, FileError.Reason.openElsewhere.words)
    }

    // MARK: - uploads

    /// Two uploads begun one after the other ask one after the other: neither ends the other's.
    func testQuestionsWaitForOneAnother() async throws {
        for name in ["a.txt", "b.txt", "foto.jpg"] { files.put("/" + name, Data("alt".utf8)) }
        let model = await live()
        let papers = try ["a.txt", "b.txt", "c.txt"].map { try staged($0, Data("neu".utf8), model) }
        let photos = [try staged("foto.jpg", Data("neu".utf8), model)]
        let first = Task { await model.upload(papers, to: "/") }
        await until("the first question") { model.conflict?.name == "a.txt" }
        let shown = model.conflict?.id
        let second = Task { await model.upload(photos, to: "/") }
        await until("the second one looked") { self.files.calls.filter { $0 == "list /" }.count >= 3 }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(model.conflict?.id, shown, "the first one stays")
        model.answerConflict(.replace)
        await until("the other upload's") { model.conflict?.name == "foto.jpg" }
        // the sheet of the first goes only now: it says nothing about this one
        model.answerConflict(.cancel, to: shown)
        XCTAssertEqual(model.conflict?.name, "foto.jpg")
        model.answerConflict(.replace)
        await until("the rest of the first") { model.conflict?.name == "b.txt" }
        model.answerConflict(.replace)
        await first.value
        await second.value
        await until("the uploads") { model.transfers.isEmpty }
        for name in ["a.txt", "b.txt", "c.txt", "foto.jpg"] { XCTAssertEqual(files.data("/" + name), Data("neu".utf8), name) }
        XCTAssertNil(model.conflict)
    }

    /// A transfer that is stopped takes its own question along and leaves the others.
    func testStoppingATransferLeavesTheQuestionsOfOthers() async throws {
        files.put("/b.txt", Data("alt".utf8))
        let model = await live()
        files.before = { [files] operation, path in
            if operation == .upload, path == "/a.txt", files?.exists("/a.txt") == false { files?.put("/a.txt", Data("fremd".utf8)) }
        }
        let uploading = Task { [self] in await model.upload([try staged("a.txt", Data("neu".utf8), model), try staged("b.txt", Data("neu".utf8), model)], to: "/") }
        await until("both ask") { model.conflict?.name == "b.txt" && self.files.calls.filter { $0 == "list /" }.count >= 3 }
        try await Task.sleep(nanoseconds: 100_000_000)
        model.cancel(try XCTUnwrap(model.currentTransfer))
        await until("it is gone") { model.transfers.isEmpty }
        XCTAssertEqual(model.conflict?.name, "b.txt")
        model.answerConflict(.replace)
        try await uploading.value
        await until("the other one") { model.transfers.isEmpty && self.files.data("/b.txt") == Data("neu".utf8) }
        XCTAssertEqual(files.data("/a.txt"), Data("fremd".utf8))
    }

    /// iOS's time was up while a transfer asked: it asks once more when the app is back, and that answer counts.
    func testAQuestionAfterTheBackgroundIsAskedAnew() async throws {
        let model = await live()
        files.before = { [files] operation, path in
            if operation == .upload, path == "/a.txt", files?.exists("/a.txt") == false { files?.put("/a.txt", Data("fremd".utf8)) }
        }
        await model.upload([try staged("a.txt", Data("neu".utf8), model)], to: "/")
        await until("it asks") { model.conflict != nil }
        let before = model.conflict?.id
        model.backgroundExpired()
        await until("back in the queue") { model.transfers.first?.state == .waiting }
        XCTAssertNil(model.conflict)
        model.enterForeground()
        await until("it asks again") { model.conflict != nil }
        XCTAssertNotEqual(model.conflict?.id, before)
        model.answerConflict(.replace)
        await until("uploaded") { model.transfers.isEmpty }
        XCTAssertEqual(files.data("/a.txt"), Data("neu".utf8))
        XCTAssertNil(model.conflict)
    }

    /// Stopped while iOS's time runs out: it is gone, not back in the queue.
    func testStoppedWhileGoingBackIntoTheQueue() async throws {
        files.put("/gross.bin", Data(count: 1000))
        files.seconds = 5
        let model = await live()
        let transfer = try XCTUnwrap(model.fetch([try file("/gross.bin", model)]) { _ in })
        await until("on its way") { transfer.state == .running }
        model.backgroundExpired()
        model.cancel(transfer)
        await until("gone") { model.transfers.isEmpty }
    }

    func testClosingAnswersEveryQuestion() async throws {
        for name in ["a.txt", "b.txt"] { files.put("/" + name, Data("alt".utf8)) }
        let model = await live()
        let urls = try ["a.txt", "b.txt"].map { try staged($0, Data("neu".utf8), model) }
        let uploads = urls.map { url in Task { await model.upload([url], to: "/") } }
        await until("a question") { model.conflict != nil }
        try await Task.sleep(nanoseconds: 100_000_000)
        model.close()
        for upload in uploads { await upload.value }
        XCTAssertNil(model.conflict)
        XCTAssertEqual(files.data("/a.txt"), Data("alt".utf8))
    }

    /// Two different photos of one name, and the server has that name too: the first replaces what was there, the second does not replace the first.
    func testReplacingForAllKeepsBothOfOneName() async throws {
        for name in ["IMG_1.HEIC", "IMG_2.HEIC"] { files.put("/" + name, Data("alt".utf8)) }
        let model = await live()
        let urls = try [("IMG_1.HEIC", 1), ("IMG_1.HEIC", 2), ("IMG_2.HEIC", 3)].map { try staged($0.0, Data([$0.1]), model) }
        let uploading = Task { await model.upload(urls, to: "/") }
        await until("the question") { model.conflict != nil }
        XCTAssertEqual(model.conflict?.several, true)
        model.answerConflict(.replace, forAll: true)
        await uploading.value
        await until("the uploads") { model.transfers.isEmpty }
        XCTAssertEqual(files.data("/IMG_1.HEIC"), Data([1]))
        XCTAssertEqual(files.data("/IMG_1 2.HEIC"), Data([2]))
        XCTAssertEqual(files.data("/IMG_2.HEIC"), Data([3]))
    }

    /// Replaced one by one: after the first the name is no question any more, so the last one offers no "for all".
    func testForAllIsOfferedOnlyWhileMoreIsAsked() async throws {
        for name in ["a.txt", "b.txt"] { files.put("/" + name, Data("alt".utf8)) }
        let model = await live()
        let urls = try ["a.txt", "b.txt", "a.txt"].map { try staged($0, Data("neu".utf8), model) }
        let uploading = Task { await model.upload(urls, to: "/") }
        await until("the first") { model.conflict?.name == "a.txt" }
        model.answerConflict(.replace)
        await until("the second") { model.conflict?.name == "b.txt" }
        XCTAssertEqual(model.conflict?.several, false)
        model.answerConflict(.skip)
        await uploading.value
        await until("the uploads") { model.transfers.isEmpty }
        XCTAssertEqual(files.data("/a 2.txt"), Data("neu".utf8))
    }

    /// Picked and still being read: closing now would lose it, so it asks.
    func testFilesBeingReadCountAsWork() async throws {
        let model = await live()
        let gate = AsyncStream<Void>.makeStream()
        XCTAssertFalse(model.isWorking)
        let source = folder.appendingPathComponent("a.txt")
        try Data("a".utf8).write(to: source)
        files.before = { operation, _ in if operation == .list { try await Task.sleep(nanoseconds: 200_000_000) } }
        model.bring([{ temp in
            for await _ in gate.stream { break }
            return try FileTemp.stage(source, in: temp)
        }], to: "/")
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(model.isTransferring)
        XCTAssertTrue(model.isWorking)
        gate.continuation.yield()
        while model.isWorking { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(files.data("/a.txt"), Data("a".utf8), "never idle before the file is there")
    }

    /// Everything dropped begins to load while the drop is handled, not when its turn comes.
    func testWhatIsDroppedLoadsAtOnce() async throws {
        let asked = Counter()
        let providers = try (1...3).map { number -> NSItemProvider in
            let url = folder.appendingPathComponent("\(number).txt")
            try Data([UInt8(number)]).write(to: url)
            let provider = NSItemProvider()
            provider.registerFileRepresentation(forTypeIdentifier: "public.plain-text", fileOptions: [], visibility: .all) { completion in
                asked.add()
                completion(url, false, nil)
                return nil
            }
            return provider
        }
        let model = await live()
        let sources = FileFolderPage.sources(providers, in: model.temp)
        XCTAssertEqual(sources.count, 3)
        await until("all of them, though nobody waits for one yet") { asked.count == 3 }
        model.bring(sources, to: "/")
        await until("the uploads") { !model.isWorking && self.files.calls.filter { $0.hasPrefix("upload") }.count == 3 }
        XCTAssertNil(model.problem)
        XCTAssertEqual(Set(["1", "2", "3"].compactMap { files.data("/\($0).txt") }).count, 3)
    }

    func testUploadsAskOnceForAll() async throws {
        files.put("/a.txt", Data("alt".utf8))
        files.put("/b.txt", Data("alt".utf8))
        files.put("/c.txt", Data("alt".utf8))
        let model = await live()
        let urls = try ["a.txt", "neu.txt", "b.txt", "c.txt"].map { try staged($0, Data("neu".utf8), model) }
        let uploading = Task { await model.upload(urls, to: "/") }
        await until("the question") { model.conflict != nil }
        XCTAssertEqual(model.conflict?.name, "a.txt")
        XCTAssertEqual(model.conflict?.several, true)
        model.answerConflict(.skip)
        await until("the next one") { model.conflict?.name == "b.txt" }
        XCTAssertEqual(model.conflict?.several, true)
        model.answerConflict(.replace, forAll: true)
        await uploading.value
        XCTAssertNil(model.conflict)
        await until("the uploads") { model.transfers.isEmpty }
        XCTAssertEqual(files.data("/a.txt"), Data("alt".utf8))
        for name in ["neu.txt", "b.txt", "c.txt"] { XCTAssertEqual(files.data("/" + name), Data("neu".utf8), name) }
        await until("the list") { model.files(in: "/").contains { $0.name == "neu.txt" } }
        for url in urls { XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "nothing stays on this device") }
        XCTAssertTrue(busy.contains(true))
        XCTAssertEqual(busy.last, false)
    }

    func testKeepBothFindsAFreeName() async throws {
        XCTAssertEqual(FilesModel.free("Foto.jpg", isFolder: false, taken: ["foto.jpg", "foto 2.jpg"]), "Foto 3.jpg")
        XCTAssertEqual(FilesModel.free("v1.2", isFolder: true, taken: ["v1.2"]), "v1.2 2")
        XCTAssertEqual(FilesModel.free(".profile", isFolder: false, taken: [".profile"]), ".profile 2")

        // two photos of one name picked together
        let model = await live()
        await model.upload([try staged("IMG_1.HEIC", Data([1]), model), try staged("IMG_1.HEIC", Data([2]), model)], to: "/")
        await until("the uploads") { model.transfers.isEmpty }
        XCTAssertEqual(files.data("/IMG_1.HEIC"), Data([1]))
        XCTAssertEqual(files.data("/IMG_1 2.HEIC"), Data([2]))
    }

    /// The file came to the server after the folder was looked at.
    func testANameTakenMeanwhileIsAskedAboutThen() async throws {
        let model = await live()
        files.before = { [files] operation, path in
            if operation == .upload, path == "/a.txt", files?.exists("/a.txt") == false { files?.put("/a.txt", Data("fremd".utf8)) }
        }
        await model.upload([try staged("a.txt", Data("mein".utf8), model)], to: "/")
        await until("the question") { model.conflict != nil }
        model.answerConflict(.keepBoth)
        await until("the upload") { model.transfers.isEmpty }
        XCTAssertEqual(files.data("/a.txt"), Data("fremd".utf8))
        XCTAssertEqual(files.data("/a 2.txt"), Data("mein".utf8))
    }

    func testAFolderIsUploadedWithEverythingInItAndMergedIntoOneThatIsThere() async throws {
        files.put("/Bilder/alt.txt", Data("alt".utf8))
        let model = await live()
        let url = FileTemp.folder(in: model.temp).appendingPathComponent("Bilder", isDirectory: true)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Übersee/leer"), withIntermediateDirectories: true)
        try Data("1".utf8).write(to: url.appendingPathComponent("Übersee/eins.txt"))
        let uploading = Task { await model.upload([url], to: "/") }
        await until("the question") { model.conflict != nil }
        XCTAssertEqual(model.conflict?.isFolder, true)
        XCTAssertEqual(model.conflict?.canReplace, true)
        model.answerConflict(.replace)
        await uploading.value
        await until("the upload") { model.transfers.isEmpty }
        XCTAssertEqual(files.data("/Bilder/alt.txt"), Data("alt".utf8))
        XCTAssertEqual(files.data("/Bilder/Übersee/eins.txt"), Data("1".utf8))
        XCTAssertTrue(files.exists("/Bilder/Übersee/leer"))
    }

    func testAnUploadThatFailedKeepsItsReasonAndCanBeTriedAgain() async throws {
        let model = await live()
        files.before = { operation, path in if operation == .upload, path == "/a.txt" { throw FileError(.full, "quota") } }
        await model.upload([try staged("a.txt", Data("a".utf8), model), try staged("b.txt", Data("b".utf8), model)], to: "/")
        await until("the second one") { self.files.exists("/b.txt") && model.transfers.count == 1 }
        let failed = try XCTUnwrap(model.transfers.first)
        XCTAssertEqual(failed.state, .failed(FileError(.full, "quota")))
        XCTAssertFalse(model.isTransferring)
        files.before = nil
        model.retry(failed)
        await until("tried again") { model.transfers.isEmpty }
        XCTAssertEqual(files.data("/a.txt"), Data("a".utf8))
    }

    // MARK: - downloads

    func testAFileIsFetchedOnceAndShown() async throws {
        files.put("/ä #1 + 50 %.txt", Data("Text".utf8))
        let model = await live()
        let file = try file("/ä #1 + 50 %.txt", model)
        model.open(file)
        await until("the preview") { model.preview != nil }
        XCTAssertEqual(model.preview?.url.lastPathComponent, "ä #1 + 50 %.txt")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(model.preview?.url)), Data("Text".utf8))
        await until("the queue") { model.transfers.isEmpty }
        model.preview = nil
        model.open(file)
        XCTAssertNotNil(model.preview, "at once")
        XCTAssertEqual(files.calls.filter { $0.hasPrefix("download") }.count, 1)
    }

    func testAnotherFileTakesThePlaceOfTheOneBeforeAndTheConnectionGoesOn() async throws {
        files.put("/gross.bin", Data(count: 1000))
        files.put("/klein.txt", Data("k".utf8))
        files.seconds = 2
        let model = await live()
        model.open(try file("/gross.bin", model))
        await until("some of it") { (model.transfers.first?.bytes ?? 0) > 0 }
        XCTAssertTrue(model.isOnItsWay("/gross.bin"))
        XCTAssertEqual(model.transfers.first?.total, 1000)
        files.seconds = 0
        model.open(try file("/klein.txt", model))
        await until("the small one") { model.preview != nil }
        XCTAssertEqual(model.preview?.file.name, "klein.txt")
        XCTAssertNil(model.problem, "cancelling is no failure")
    }

    func testFoldersAndSeveralFilesAreFetchedTogether() async throws {
        files.put("/Ordner/innen/a.txt", Data("a".utf8))
        files.put("/Ordner/leer")
        files.put("/b.txt", Data())
        let model = await live()
        var urls: [URL] = []
        model.fetch(try [file("/Ordner", model), file("/b.txt", model)]) { urls = $0 }
        await until("both") { urls.count == 2 }
        XCTAssertEqual(try Data(contentsOf: urls[0].appendingPathComponent("innen/a.txt")), Data("a".utf8))
        XCTAssertTrue(FileTemp.isFolder(urls[0].appendingPathComponent("leer")))
        XCTAssertEqual(try Data(contentsOf: urls[1]), Data())
    }

    func testTheTimeInTheBackgroundIsUpAndTheTransferStartsAgain() async throws {
        files.put("/gross.bin", Data(count: 1000))
        files.seconds = 2
        let model = await live()
        var urls: [URL] = []
        model.fetch([try file("/gross.bin", model)]) { urls = $0 }
        await until("some of it") { (model.transfers.first?.bytes ?? 0) > 0 }
        model.backgroundExpired()
        await until("back in the queue") { model.transfers.first?.state == .waiting }
        files.seconds = 0
        model.enterForeground()
        await until("it arrived") { urls.count == 1 }
    }

    /// A file dragged into another app: that app hears of it when the file does not come, whatever the reason.
    func testAFileDraggedOutAlwaysHasAnEnd() async throws {
        files.put("/a.txt", Data("a".utf8))
        files.put("/gross.bin", Data(count: 1000))
        let model = await live()
        func drag(_ path: String) throws -> Dragged {
            let dragged = Dragged()
            let provider = DragOut.provider(try file(path, model), model)
            let type = try XCTUnwrap(provider.registeredTypeIdentifiers.first)
            dragged.progress = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in dragged.end(url.flatMap { try? Data(contentsOf: $0) }, error) }
            return dragged
        }

        files.before = { operation, _ in if operation == .download { throw FileError(.denied, "no") } }
        let refused = try drag("/a.txt")
        await until("the refusal") { refused.ends == 1 }
        XCTAssertNil(refused.data)
        await until("nobody could try it again") { model.transfers.isEmpty }
        XCTAssertNotNil(model.problem)
        files.before = nil

        files.seconds = 5
        let stopped = try drag("/gross.bin")
        await until("on its way") { model.transfers.first?.state == .running }
        model.cancel(try XCTUnwrap(model.transfers.first))
        await until("stopped here") { stopped.ends == 1 }

        let left = try drag("/gross.bin")
        await until("on its way again") { model.transfers.first?.state == .running }
        left.progress?.cancel()
        await until("stopped there") { model.transfers.isEmpty }

        files.seconds = 0
        let good = try drag("/a.txt")
        await until("it came") { good.ends == 1 }
        XCTAssertEqual(good.data, Data("a".utf8))

        files.seconds = 5
        let closed = try drag("/gross.bin")
        await until("on its way at last") { model.transfers.first?.state == .running }
        model.close()
        await until("closed") { closed.ends == 1 }
        XCTAssertNil(closed.data)
    }

    func testCancelAll() async throws {
        files.put("/gross.bin", Data(count: 1000))
        files.seconds = 2
        let model = await live()
        for _ in 0..<3 { model.fetch([try file("/gross.bin", model)]) { _ in XCTFail("it was cancelled") } }
        await until("one runs") { model.transfers.first?.state == .running }
        model.cancelAll()
        await until("none is left") { model.transfers.isEmpty }
        await until("the screen may sleep") { self.busy.last == false }
    }

    // MARK: - copies

    func testACopyIntoTheSameFolderGetsASecondName() async throws {
        files.put("/Ordner/a.txt", Data("a".utf8))
        let model = await live()
        await model.copy([try file("/Ordner", model)], to: "/")
        await until("the copy") { model.transfers.isEmpty }
        XCTAssertEqual(files.data("/Ordner 2/a.txt"), Data("a".utf8))
        XCTAssertNil(model.conflict)
        XCTAssertEqual(files.data("/Ordner/a.txt"), Data("a".utf8))
        await model.copy([try file("/Ordner", model)], to: "/Ordner")
        XCTAssertTrue(model.transfers.isEmpty, "never into itself")
    }

    // MARK: - what may be changed

    func testReadOnlyAndTheFixedRoot() async throws {
        files = MemoryFiles(capabilities: FileCapabilities(rootIsFixed: true))
        files.put("/Data/a.txt", Data())
        let shares = await live()
        XCTAssertFalse(shares.canChange("/"))
        XCTAssertTrue(shares.canChange("/Data"))
        files = MemoryFiles(capabilities: FileCapabilities(readOnly: true))
        files.put("/Data/a.txt", Data())
        let reading = await live()
        XCTAssertFalse(reading.canChange("/Data"))
    }

    // MARK: - windows

    /// Two windows of the iPad: closed in one, the files of the other go on.
    func testEveryWindowHasItsOwnFiles() async throws {
        files.put("/gross.bin", Data(count: 1000))
        files.seconds = 1
        let here = FilesWindow(), there = FilesWindow()
        let model = await live(), other = make(MemoryFiles())
        await other.connect()
        here.show(model)
        there.show(other)
        var arrived = false
        model.fetch([try file("/gross.bin", model)]) { _ in arrived = true }
        there.close()
        XCTAssertNil(there.model)
        XCTAssertTrue(other.closed)
        XCTAssertFalse(model.closed)
        await until("it arrived") { arrived }
        here.close()
        XCTAssertTrue(model.closed)
    }

    /// A window that is gone with its files open leaves no connection behind.
    func testAWindowThatIsGoneClosesItsFiles() async throws {
        let model = await live()
        var window: FilesWindow? = FilesWindow()
        window?.show(model)
        window = nil
        await until("closed") { model.closed }
    }

    // MARK: - words

    func testEveryReasonIsSaidInWords() throws {
        let reasons: [FileError.Reason] = [.notReplaced(old: "alt.txt", new: "neu.txt"), .folderNotEmpty, .openElsewhere, .changedWhileReading, .incomplete, .isFolder, .notAFile,
                                           .link, .intoItself, .betweenShares, .noCommonSMB, .notGenuine, .unreadable, .onlySMB1, .noFileServer, .noSFTP, .noWebDAV, .needsTLS, .tlsFailed, .dataConnection,
                                           .signInMethod, .httpNotAllowed, .certificateNotAllowed, .shareListDenied, .localFile]
        for reason in reasons {
            let words = FileError(.unsupported, "for the log", reason: reason).words
            XCTAssertFalse(words.isEmpty || words.contains("for the log"), "\(reason)")
        }
        XCTAssertEqual(Set(reasons.map(\.words)).count, reasons.count)
        XCTAssertTrue(reasons[0].words.contains("alt.txt") && reasons[0].words.contains("neu.txt"))
        for reason in [FileError.Reason.httpNotAllowed, .certificateNotAllowed] { XCTAssertTrue(reason.words.contains("IP") && reason.words.contains("https"), "what to do") }
        XCTAssertEqual(FileError(.other, "550 Quota").words, "550 Quota", "without a reason: the server's words")

        let german = try XCTUnwrap(Bundle.main.path(forResource: "de", ofType: "lproj").flatMap(Bundle.init(path:)))
        let format = german.localizedString(forKey: "The file was not replaced. The old one is now called “%@”, the new one “%@”.", value: "", table: nil)
        XCTAssertEqual(String(format: format, "a", "b"), "Die Datei wurde nicht ersetzt. Die alte heißt jetzt „a“, die neue „b“.")
    }

    // MARK: - out of the app

    /// The share sheet waits while something lies over the page, and comes when that is gone.
    func testWhatIsSharedWaitsForAFreePage() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let page = UIViewController(), presenter = FilesOut.Presenter()
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        page.addChild(presenter)
        page.view.addSubview(presenter.view)
        presenter.didMove(toParent: page)
        page.present(UIViewController(), animated: false)

        let url = folder.appendingPathComponent("a.txt")
        try Data("a".utf8).write(to: url)
        var ended = 0
        presenter.show(OutgoingFiles(files: [url], way: .share)) { ended += 1 }
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertFalse(page.presentedViewController is UIActivityViewController)
        XCTAssertEqual(ended, 0, "not thrown away")
        page.dismiss(animated: false)
        await until("the share sheet") { page.presentedViewController is UIActivityViewController }
        page.dismiss(animated: false)
        presenter.stop()
    }

    // MARK: - this device

    /// The browser was closed while iOS still fetched the photo: nothing of it stays.
    func testAPhotoThatComesTooLateIsDeleted() throws {
        let source = folder.appendingPathComponent("IMG_1.HEIC")
        try Data("x".utf8).write(to: source)
        let staged = try FileTemp.stage(source, in: FileTemp.root)
        let session = FileTemp.session()
        try FileManager.default.removeItem(at: session)
        XCTAssertThrowsError(try FileTemp.adopt(staged, in: session))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.deletingLastPathComponent().path))
    }

    func testTextIsKnownByItsBeginning() throws {
        XCTAssertTrue(FilePreview.looksLikeText(Data()))
        XCTAssertTrue(FilePreview.looksLikeText(Data("größe".utf8)))
        XCTAssertTrue(FilePreview.looksLikeText(Data("ä".utf8).dropLast()), "cut inside a character")
        XCTAssertFalse(FilePreview.looksLikeText(Data([0x50, 0x4B, 0, 0])))
        XCTAssertFalse(FilePreview.looksLikeText(Data([0xFF, 0xD8, 0xFF, 0xE0, 0x41, 0x41])))
    }

    func testStagedFilesKeepTheirNameAndGoWithTheBrowser() throws {
        let source = folder.appendingPathComponent("Größe #1.txt")
        try Data("x".utf8).write(to: source)
        let staged = try FileTemp.stage(source, in: FileTemp.root)
        XCTAssertEqual(staged.lastPathComponent, "Größe #1.txt")
        let session = FileTemp.session()
        defer { try? FileManager.default.removeItem(at: session) }
        let adopted = try FileTemp.adopt(staged, in: session)
        XCTAssertEqual(try Data(contentsOf: adopted), Data("x".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var number = 0
    var count: Int { lock.withLock { number } }
    func add() { lock.withLock { number += 1 } }
}

/// The app a file was dragged into.
private final class Dragged: @unchecked Sendable {
    private let lock = NSLock()
    private var ended: [(Data?, Error?)] = []
    var progress: Progress?
    var ends: Int { lock.withLock { ended.count } }
    var data: Data? { lock.withLock { ended.first?.0 } }
    func end(_ data: Data?, _ error: Error?) { lock.withLock { ended.append((data, error)) } }
}

private actor Seen {
    private(set) var all: [String?] = []
    func add(_ value: String?) { all.append(value) }
}
