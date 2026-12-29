import MatKit
import SwiftUI

/// The database browser (SQL Server, MySQL/MariaDB, PostgreSQL; docs/MATGATE.md › 17): the databases, their tables and views, a table's rows page by page, a
/// statement typed in. A Matgate's is read through Matgate (`MatgateDataAPI`), which signs in to the database with its stored login. A connection without one
/// asks here; what was typed is sent with every request and forgotten when the browser closes. "Nur lesen" in Matgate is said here and held there. One of this
/// device is read straight from it (`OwnDatabase`), whose questions are sheets here. Full screen over the library (phone and iPad).
struct DatabaseBrowserView: View {
    @Environment(AppModel.self) private var app
    let target: BrowseTarget
    @State private var model: DatabaseBrowserModel?
    @State private var asksToStop = false

    var body: some View {
        NavigationStack {
            Group {
                if let model {
                    DatabaseListPage(model: model)
                } else {
                    ProgressView()
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        if model?.own?.statements.isEmpty == false { asksToStop = true } else { app.browsing = nil }
                    } label: {
                        Label("Close", systemImage: "xmark")
                    }
                    .accessibilityIdentifier("closeBrowser")
                }
            }
        }
        .alert(Text("A statement is still running."), isPresented: $asksToStop) {
            Button("Stop and close", role: .destructive) { app.browsing = nil }
            Button("Cancel", role: .cancel) {}
        }
        // opened once, whatever makes the view go and come back: the model stays in `AppModel` until the browser is left
        .task {
            guard model == nil else { return }
            model = await app.databaseBrowser(for: target)
            if model == nil && !Task.isCancelled { app.dataSignedOut(target) }
        }
        .sheet(item: Binding(get: { model?.own?.prompt }, set: { if $0 == nil { model?.own?.answer(.no) } })) { prompt in
            switch prompt {
            case .credentials(let prompt):
                CredentialSheet(prompt: prompt, name: target.name) { model?.own?.answer($0.map(OwnDatabase.Answer.credentials) ?? .no) }
            case .certificate(let prompt): CertificateSheet(prompt: prompt) { model?.own?.answer(.certificate($0)) }
            case .unencrypted(let prompt): UnencryptedSheet(prompt: prompt) { model?.own?.answer(.unencrypted($0)) }
            }
        }
        .sheet(item: Binding(get: { model?.loginRequest }, set: { model?.loginRequest = $0 })) { request in
            DatabaseLoginSheet(request: request) { login in
                model?.signIn(login)
            } cancel: {
                model?.loginRequest = nil
            }
        }
    }
}

/// What the browser knows while it is open: the login typed in (never stored), the question for one, the databases.
@MainActor
@Observable
final class DatabaseBrowserModel {
    struct LoginRequest: Identifiable, Hashable {
        var user: String
        var message: String
        var id: String { user + "|" + message }
    }

    let target: BrowseTarget
    let source: MatgateDataSource
    let signedOut: () -> Void
    /// A database of this device.
    var own: OwnDatabase? { source as? OwnDatabase }
    private(set) var login: DatabaseLogin?
    var loginRequest: LoginRequest?
    /// The statement of the SQL page, kept while the browser is open (never stored: it may name what is in the database).
    var sql = ""
    /// The SQL page of each database: a statement runs on when its page is left, and is there again with its result.
    @ObservationIgnored private var queries: [String: DatabaseQuery] = [:]
    /// Counts the logins typed in: a page that waited for one loads again.
    private(set) var loginGeneration = 0

    init(target: BrowseTarget, source: MatgateDataSource, signedOut: @escaping () -> Void) {
        self.target = target
        self.source = source
        self.signedOut = signedOut
    }

    func query(_ database: String) -> DatabaseQuery {
        if let query = queries[database] { return query }
        let query = DatabaseQuery()
        queries[database] = query
        return query
    }

    /// The list named the connection's own database: the page opened before, without a name, is the same one.
    func named(_ database: String) {
        if !database.isEmpty, queries[database] == nil { queries[database] = queries[""] }
    }

    func signIn(_ login: DatabaseLogin) {
        self.login = login
        loginRequest = nil
        loginGeneration += 1
    }

    /// Runs a read; a login asked for opens the sheet (nil comes back, the page waits), signed out closes the browser, other failures are thrown.
    func run<T>(_ work: (MatgateDataSource, DatabaseLogin?) async throws -> T) async throws -> T? {
        do {
            return try await work(source, login)
        } catch MatgateDataError.needsLogin(let user, let message) {
            loginRequest = LoginRequest(user: user.isEmpty ? (login?.user ?? target.userName) : user, message: message)
            return nil
        } catch MatgateDataError.matgate(.signedOut) {
            signedOut()
            return nil
        }
    }
}

/// The statement of one database: what runs, and what the last one gave.
@MainActor
@Observable
final class DatabaseQuery {
    private(set) var running: String?
    private(set) var stopping = false
    private(set) var batch: DatabaseBatch?
    private(set) var problem: String?
    /// Stopped by the person: no fault.
    private(set) var isStopped = false
    /// The connection is lost.
    private(set) var isLost = false
    private(set) var reconnecting = false

    var isEmpty: Bool { batch == nil && problem == nil }

    func run(_ model: DatabaseBrowserModel, database: String) async {
        guard running == nil else { return }
        let id = UUID().uuidString.lowercased(), sql = model.sql
        running = id
        defer {
            running = nil
            stopping = false
        }
        do {
            guard let answer = try await model.run({ try await $0.query(sql, database: database, queryId: id, login: $1) }) else { return }
            show(batch: answer)
        } catch is CancellationError {
            return
        } catch {
            show(error)
        }
    }

    func stop(_ model: DatabaseBrowserModel) {
        guard let id = running, !stopping else { return }
        stopping = true
        Task { await model.source.cancel(queryId: id, login: model.login) }
    }

    /// Only the connection: the statement is not sent again, that is for the person to decide.
    func reconnect(_ model: DatabaseBrowserModel) async {
        reconnecting = true
        defer { reconnecting = false }
        do {
            _ = try await model.run { try await $0.databases(login: $1) }
            show(batch: nil)
        } catch is CancellationError {
            return
        } catch {
            show(error)
        }
    }

    private func show(batch: DatabaseBatch?) {
        self.batch = batch
        problem = nil
        isStopped = false
        isLost = false
    }

    private func show(_ error: Error) {
        let own = error as? DatabaseProblem
        batch = nil
        problem = own?.isStop == true ? String(localized: "Stopped.") : error.localizedDescription
        isStopped = own?.isStop == true
        isLost = own?.isLost == true
    }
}

/// The rows of a table or view as far as they were loaded, and their order.
@MainActor
@Observable
final class DatabaseRows {
    struct Order: Equatable {
        var column: String
        var descending = false
    }

    static let pageSize = 100

    let database: String
    let object: DatabaseObject
    private(set) var result = DatabaseResult()
    /// Of the rows that are there.
    private(set) var order: Order?
    private(set) var loaded = false
    private(set) var problem: String?
    /// Why they could not be sorted: the ones there stay.
    private(set) var sortProblem: String?
    private(set) var loadingMore = false
    /// Why the next rows did not come: the ones there stay.
    private(set) var moreProblem: String?
    /// The order asked for, until the server gave it or refused it.
    @ObservationIgnored private var wanted: Order?
    @ObservationIgnored private var reloading = false
    /// The last page was full: with a table too large to count there may be more.
    private var lastWasFull = false
    /// The newest answer counts: sorting twice asks twice.
    @ObservationIgnored private var asked = 0

    init(database: String, object: DatabaseObject) {
        self.database = database
        self.object = object
    }

    var hasMore: Bool { result.total.map { $0 > result.rows.count } ?? lastWasFull }

    /// By this column; by the one it is sorted by already, the other way round.
    func sort(by column: String, _ model: DatabaseBrowserModel) async {
        let now = wanted ?? order
        wanted = Order(column: column, descending: now?.column == column && now?.descending == false)
        await load(model)
    }

    /// The first page anew.
    func load(_ model: DatabaseBrowserModel) async {
        reloading = true
        await load(model, isFirst: true, by: wanted ?? order)
    }

    /// The next page. Not while the first one comes: its order may be another.
    func more(_ model: DatabaseBrowserModel) async {
        guard !reloading, !loadingMore else { return }
        loadingMore = true
        await load(model, isFirst: false, by: order)
    }

    private func load(_ model: DatabaseBrowserModel, isFirst: Bool, by order: Order?) async {
        moreProblem = nil
        sortProblem = nil
        asked += 1
        let mine = asked, offset = isFirst ? 0 : result.rows.count
        defer {
            if mine == asked {
                loadingMore = false
                reloading = false
            }
        }
        do {
            guard let page = try await model.run({
                try await $0.rows(database: database, object: object, offset: offset, limit: Self.pageSize, order: order?.column, descending: order?.descending ?? false, login: $1)
            }), mine == asked else { return }
            lastWasFull = page.rows.count >= Self.pageSize
            if isFirst {
                result = page
                self.order = order
                wanted = nil
            } else {
                result.rows += page.rows
                result.total = page.total ?? result.total
            }
            problem = nil
        } catch is CancellationError {
            return
        } catch {
            guard mine == asked else { return }
            if !isFirst {
                moreProblem = error.localizedDescription
            } else if wanted != nil && loaded && problem == nil {
                sortProblem = error.localizedDescription
            } else {
                problem = error.localizedDescription
            }
            if isFirst { wanted = nil }
        }
        loaded = true
    }
}

/// The title of a page of the browser – of an own database with the connection below it, and whether others can read along.
private struct DatabaseHeading: ViewModifier {
    let model: DatabaseBrowserModel
    let title: String
    var isFirst = false

    func body(content: Content) -> some View {
        content
            .navigationTitle(Text(verbatim: title))
            .navigationBarTitleDisplayMode(.inline)
            .solidBar()
            .toolbar {
                if let own = model.own {
                    ToolbarItem(placement: .principal) {
                        TwoLineTitle(title: title) {
                            if let security = own.security {
                                if !security.isEncrypted {
                                    Image(systemName: "lock.slash.fill")
                                        .foregroundStyle(.orange)
                                        .accessibilityLabel(Text("Unencrypted"))
                                } else if security.certificateCheck == .notChecked {
                                    Image(systemName: "lock.trianglebadge.exclamationmark.fill")
                                        .foregroundStyle(.orange)
                                        .accessibilityLabel(Text("Certificate not checked"))
                                }
                            }
                            Text(verbatim: isFirst ? own.address : model.target.name)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityIdentifier("databaseHeading")
                    }
                } else {
                    FittingTitle(title: Text(verbatim: title))
                }
            }
    }
}

// MARK: - pages

/// The databases of the server; the one of the connection first.
private struct DatabaseListPage: View {
    let model: DatabaseBrowserModel
    @State private var databases: [String] = []
    @State private var current = ""
    @State private var problem: String?
    @State private var loaded = false

    var body: some View {
        List {
            if model.target.readOnly {
                Section {
                    Label("Read only: MatGate runs no statement that changes something.", systemImage: "lock")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if !databases.isEmpty && problem == nil {
                Section("Databases") {
                    ForEach(ordered, id: \.self) { name in
                        NavigationLink(value: name) {
                            Label {
                                Text(verbatim: name)
                            } icon: {
                                Image(systemName: "cylinder")
                                    .foregroundStyle(MatTheme.gateText)
                            }
                        }
                        .accessibilityIdentifier("database")
                    }
                }
            }
        }
        .gatePage()
        .overlay { state }
        .modifier(DatabaseHeading(model: model, title: model.target.name, isFirst: true))
        .navigationDestination(for: String.self) { DatabaseObjectsPage(model: model, database: $0) }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink {
                    // (an own connection without a database: the one the server gives the login)
                    DatabaseQueryPage(model: model, database: current.isEmpty && model.own == nil ? (databases.first ?? "") : current)
                } label: {
                    Label("SQL", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                .accessibilityIdentifier("openQuery")
            }
        }
        .refreshable { await load() }
        .task(id: model.loginGeneration) { await load() }
    }

    private var ordered: [String] {
        guard !current.isEmpty, databases.contains(current) else { return databases }
        return [current] + databases.filter { $0 != current }
    }

    @ViewBuilder
    private var state: some View {
        if let problem {
            ContentUnavailableView {
                Label("The database cannot be read", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: problem)
            } actions: {
                Button("Try again") { Task { await load() } }
            }
        } else if !loaded {
            ProgressView()
        } else if databases.isEmpty {
            ContentUnavailableView("No databases", systemImage: "cylinder")
        }
    }

    private func load() async {
        do {
            guard let answer = try await model.run({ try await $0.databases(login: $1) }) else { return }
            databases = answer.databases
            current = answer.current
            model.named(answer.current)
            problem = nil
        } catch is CancellationError {
            return
        } catch {
            problem = error.localizedDescription
        }
        loaded = true
    }
}

/// The tables and views of a database, by schema; a search over their names.
struct DatabaseObjectsPage: View {
    let model: DatabaseBrowserModel
    let database: String
    @State private var objects: [DatabaseObject] = []
    @State private var problem: String?
    @State private var loaded = false
    @State private var search = ""

    /// The objects whose name has `search` in it, by schema in the order they came: in one pass, a server may have thousands of both.
    nonisolated static func sections(_ objects: [DatabaseObject], search: String) -> [(schema: String, objects: [DatabaseObject])] {
        let term = search.trimmingCharacters(in: .whitespaces)
        var sections: [(schema: String, objects: [DatabaseObject])] = [], places: [String: Int] = [:]
        for object in objects where term.isEmpty || object.name.localizedCaseInsensitiveContains(term) {
            if let place = places[object.schema] {
                sections[place].objects.append(object)
            } else {
                places[object.schema] = sections.count
                sections.append((object.schema, [object]))
            }
        }
        return sections
    }

    var body: some View {
        let sections = Self.sections(objects, search: search)
        List {
            ForEach(sections, id: \.schema) { schema, objects in
                Section {
                    ForEach(objects) { object in
                        NavigationLink(value: object) {
                            Label {
                                Text(verbatim: object.name)
                            } icon: {
                                Image(systemName: object.isView ? "eye" : "tablecells")
                                    .foregroundStyle(MatTheme.gateText)
                            }
                        }
                        .accessibilityIdentifier("dbObject")
                    }
                } header: {
                    if sections.count > 1 || !schema.isEmpty {
                        Text(verbatim: schema)
                    }
                }
            }
        }
        .gatePage()
        .listSearch(text: $search, prompt: "Tables and views")
        .overlay { state(isFound: !sections.isEmpty) }
        .modifier(DatabaseHeading(model: model, title: database))
        .navigationDestination(for: DatabaseObject.self) { DatabaseTablePage(model: model, database: database, object: $0) }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink {
                    DatabaseQueryPage(model: model, database: database)
                } label: {
                    Label("SQL", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                .accessibilityIdentifier("openQuery")
            }
        }
        .refreshable { await load() }
        .task(id: model.loginGeneration) { await load() }
    }

    @ViewBuilder
    private func state(isFound: Bool) -> some View {
        if let problem {
            ContentUnavailableView {
                Label("The database cannot be read", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: problem)
            } actions: {
                Button("Try again") { Task { await load() } }
            }
        } else if !loaded {
            ProgressView()
        } else if objects.isEmpty {
            ContentUnavailableView("No tables", systemImage: "tablecells")
        } else if !isFound {
            ContentUnavailableView.search(text: search)
        }
    }

    private func load() async {
        do {
            guard let answer = try await model.run({ try await $0.objects(database: database, login: $1) }) else { return }
            objects = answer
            problem = nil
        } catch is CancellationError {
            return
        } catch {
            problem = error.localizedDescription
        }
        loaded = true
    }
}

/// The rows of a table or view, a page of 100 at a time; a tap on a column sorts by it, a tap on a row shows it as a list.
private struct DatabaseTablePage: View {
    let model: DatabaseBrowserModel
    @State private var rows: DatabaseRows
    @State private var shownRow: RowDetail?

    init(model: DatabaseBrowserModel, database: String, object: DatabaseObject) {
        self.model = model
        _rows = State(initialValue: DatabaseRows(database: database, object: object))
    }

    var body: some View {
        VStack(spacing: 0) {
            if rows.loaded && rows.problem == nil {
                ResultGrid(result: rows.result, order: rows.order?.column, descending: rows.order?.descending ?? false) { column in
                    Task { await rows.sort(by: column, model) }
                } select: { row in
                    shownRow = RowDetail(columns: rows.result.columns, values: rows.result.rows[row], index: row)
                } more: {
                    rows.hasMore ? AnyView(moreButton) : nil
                }
                .clipped()
                if let problem = rows.sortProblem {
                    warning(problem)
                        .lineLimit(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                        .padding(.top, 8)
                        .background(.bar)
                        .accessibilityIdentifier("sortProblem")
                }
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background { Rectangle().fill(.bar).ignoresSafeArea(edges: .bottom) }
                    .accessibilityIdentifier("rowCount")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay { state }
        // nothing is typed here: the keyboard of the search this was opened from must not lift the line into the rows (seen on an iPad)
        .ignoresSafeArea(.keyboard)
        .onAppear { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        .modifier(DatabaseHeading(model: model, title: rows.object.name))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await rows.load(model) }
                } label: {
                    Label("Reload", systemImage: "arrow.clockwise")
                }
                .keyboardShortcut("r")
                .accessibilityIdentifier("reloadTable")
            }
        }
        .sheet(item: $shownRow) { RowDetailSheet(detail: $0) }
        // a question of the server's needs the place
        .onChange(of: model.own?.prompt?.id) { _, id in if id != nil { shownRow = nil } }
        .task(id: model.loginGeneration) { await rows.load(model) }
    }

    private var footer: String {
        let count = rows.result.rows.count
        if let total = rows.result.total {
            return String(localized: "\(count) of \(total) rows")
        }
        return String(localized: "\(count) rows")
    }

    private func warning(_ text: String) -> some View {
        Label {
            Text(verbatim: text)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
        .font(.footnote)
    }

    private var moreButton: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let problem = rows.moreProblem {
                warning(problem)
                    .frame(maxWidth: 320, alignment: .leading)
                    .accessibilityIdentifier("moreProblem")
            }
            Button {
                Task { await rows.more(model) }
            } label: {
                if rows.loadingMore {
                    ProgressView()
                } else if let total = rows.result.total {
                    Text("Load \(min(DatabaseRows.pageSize, total - rows.result.rows.count)) more rows")
                } else {
                    Text("Load more rows")
                }
            }
            .disabled(rows.loadingMore)
            .accessibilityIdentifier("moreRows")
        }
        .padding()
        // clear of the bar that shows how far it is scrolled sideways
        .padding(.bottom, 16)
    }

    @ViewBuilder
    private var state: some View {
        if let problem = rows.problem {
            ContentUnavailableView {
                Label("The table cannot be read", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: problem)
            } actions: {
                Button("Try again") { Task { await rows.load(model) } }
            }
        } else if !rows.loaded {
            ProgressView()
        } else if rows.result.rows.isEmpty {
            ContentUnavailableView("No rows", systemImage: "tablecells")
        }
    }
}

/// A statement typed in, run on the database (several separated by semicolons: every result); a running one can be stopped.
private struct DatabaseQueryPage: View {
    @ScaledMetric(relativeTo: .footnote) private var letters: CGFloat = 1
    let model: DatabaseBrowserModel
    let database: String
    private let query: DatabaseQuery
    @State private var shownRow: RowDetail?
    @FocusState private var editing: Bool

    init(model: DatabaseBrowserModel, database: String) {
        self.model = model
        self.database = database
        query = model.query(database)
    }

    var body: some View {
        VStack(spacing: 0) {
            TextEditor(text: Bindable(model).sql)
                .font(.system(.callout, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .keyboardType(.asciiCapable)
                .focused($editing)
                .frame(minHeight: 90, maxHeight: query.isEmpty && query.running == nil ? .infinity : 150)
                .padding(.horizontal, 8)
                .overlay(alignment: .topLeading) {
                    if model.sql.isEmpty {
                        Text(verbatim: "SELECT * FROM …")
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityIdentifier("sqlEditor")
                // apart from the bar: a field that touches it reaches up under its buttons
                .padding(.top, 1)
            Divider()
            results
            // a line of its own: in the bar iOS puts on the keyboard it is glass over the results
            if editing {
                Divider()
                HStack {
                    Spacer()
                    Button("Done") { editing = false }
                        .fontWeight(.semibold)
                        .frame(minHeight: 40)
                        .padding(.horizontal)
                        .accessibilityIdentifier("editingDone")
                }
                .background(PageLook.ground)
            }
        }
        .modifier(DatabaseHeading(model: model, title: database.isEmpty ? "SQL" : database))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if query.running != nil {
                    Button(role: .cancel) {
                        query.stop(model)
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .disabled(query.stopping)
                    .accessibilityIdentifier("stopQuery")
                } else {
                    Button {
                        editing = false
                        Task { await query.run(model, database: database) }
                    } label: {
                        Label("Run", systemImage: "play.fill")
                    }
                    .keyboardShortcut(.return)
                    .disabled(model.sql.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("runQuery")
                }
            }
        }
        .sheet(item: $shownRow) { RowDetailSheet(detail: $0) }
        .onChange(of: model.own?.prompt?.id) { _, id in if id != nil { shownRow = nil } }
        .onAppear { if model.sql.isEmpty { editing = true } }
    }

    @ViewBuilder
    private var results: some View {
        if query.running != nil {
            ProgressView(query.stopping ? "Stopping …" : "Running …")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let problem = query.problem {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Label {
                        Text(verbatim: problem)
                            .textSelection(.enabled)
                    } icon: {
                        if query.isStopped {
                            Image(systemName: "stop.circle")
                                .foregroundStyle(.secondary)
                        } else {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    }
                    if query.isLost {
                        Button("Reconnect") { Task { await query.reconnect(model) } }
                            .buttonStyle(.bordered)
                            .disabled(query.reconnecting)
                            .accessibilityIdentifier("reconnectDatabase")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .accessibilityIdentifier("queryError")
        } else if let batch = query.batch {
            VStack(spacing: 0) {
                if batch.results.count > 1 {
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 16) {
                            ForEach(Array(batch.results.enumerated()), id: \.offset) { index, result in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Result \(index + 1)")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal)
                                    single(result)
                                        .frame(height: min(CGFloat(result.rows.count + 1) * ResultGrid.rowHeight * max(letters, 1) + 2, 320))
                                }
                            }
                        }
                        .padding(.vertical)
                    }
                } else if let result = batch.results.first {
                    single(result)
                } else if batch.messages.isEmpty {
                    Spacer()
                }
                if !batch.messages.isEmpty { messages(batch) }
                Text(summary(batch))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(.bar)
                    .accessibilityIdentifier("querySummary")
            }
        } else {
            Text(model.target.readOnly ? "Read only: MatGate runs no statement that changes something." : "Type a statement and run it.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    /// What the server said beside its results.
    private func messages(_ batch: DatabaseBatch) -> some View {
        let lines = VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(batch.messages.enumerated()), id: \.offset) { _, text in
                Text(verbatim: text)
            }
        }
        .font(.footnote)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.vertical, 10)
        return VStack(spacing: 0) {
            if batch.results.isEmpty {
                ScrollView { lines }
            } else {
                Divider()
                // as high as they are, up to a few lines
                ViewThatFits(in: .vertical) {
                    lines
                    ScrollView { lines }
                }
                .frame(maxHeight: 110)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("queryMessages")
    }

    @ViewBuilder
    private func single(_ result: DatabaseResult) -> some View {
        if result.columns.isEmpty {
            Text(result.affected.map { String(localized: "\($0) rows changed") } ?? String(localized: "Done"))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 60)
        } else {
            ResultGrid(result: result) { _ in } select: { row in
                shownRow = RowDetail(columns: result.columns, values: result.rows[row], index: row)
            } more: { nil }
        }
    }

    private func summary(_ batch: DatabaseBatch) -> String {
        var parts: [String] = []
        if batch.results.count > 1 {
            parts.append(String(localized: "\(batch.results.count) results"))
        } else if let first = batch.results.first, !first.columns.isEmpty {
            parts.append(String(localized: "\(first.rows.count) rows"))
        }
        if batch.truncated || batch.results.contains(where: \.truncated) {
            parts.append(String(localized: "shortened"))
        }
        if let affected = batch.affected, affected > 0 {
            parts.append(String(localized: "\(affected) rows changed"))
        }
        if parts.isEmpty { parts.append(String(localized: "Done")) }
        if let elapsed = batch.elapsedMs {
            parts.append("\(elapsed) ms")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - the grid

/// Columns and rows in a grid that scrolls both ways; the header stays on top. A column is as wide as its longest value of the first rows
/// (within limits); null is shown as NULL, dimmed. Monospaced, so numbers line up.
struct ResultGrid: View {
    static let rowHeight: CGFloat = 30

    /// The columns and rows grow with the letters.
    @ScaledMetric(relativeTo: .footnote) private var letters: CGFloat = 1
    let result: DatabaseResult
    var order: String?
    var descending = false
    let sort: (String) -> Void
    let select: (Int) -> Void
    let more: () -> AnyView?

    init(result: DatabaseResult, order: String? = nil, descending: Bool = false, sort: @escaping (String) -> Void,
         select: @escaping (Int) -> Void, more: @escaping () -> AnyView?) {
        self.result = result
        self.order = order
        self.descending = descending
        self.sort = sort
        self.select = select
        self.more = more
    }

    var body: some View {
        let widths = Self.widths(result).map { $0 * max(letters, 1) }
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    ForEach(Array(result.rows.enumerated()), id: \.offset) { index, row in
                        Button {
                            select(index)
                        } label: {
                            HStack(spacing: 0) {
                                ForEach(Array(widths.enumerated()), id: \.offset) { column, width in
                                    cell(index: column, row: row, width: width)
                                }
                            }
                            .frame(height: Self.rowHeight * max(letters, 1))
                            .background(index.isMultiple(of: 2) ? Color.clear : Color(.secondarySystemBackground).opacity(0.6))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dbRow")
                    }
                    if let more = more() {
                        more
                    }
                } header: {
                    HStack(spacing: 0) {
                        ForEach(Array(result.columns.enumerated()), id: \.offset) { index, column in
                            Button {
                                sort(column)
                            } label: {
                                HStack(spacing: 3) {
                                    Text(verbatim: column)
                                        .lineLimit(1)
                                    if order == column {
                                        Image(systemName: descending ? "chevron.down" : "chevron.up")
                                            .font(.caption2)
                                    }
                                }
                                .font(.system(.footnote, design: .monospaced).weight(.semibold))
                                .padding(.horizontal, 8)
                                .frame(width: widths[index], height: Self.rowHeight * max(letters, 1), alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("dbColumn")
                        }
                    }
                    .background(.bar)
                    .overlay(alignment: .bottom) { Divider() }
                }
            }
        }
        .accessibilityIdentifier("resultGrid")
    }

    private func cell(index: Int, row: [DatabaseValue], width: CGFloat) -> some View {
        let value = index < row.count ? row[index].text : nil
        return Group {
            if let value {
                Text(verbatim: value.count > 200 ? String(value.prefix(200)) + "…" : value)
            } else {
                Text(verbatim: "NULL")
                    .foregroundStyle(.tertiary)
            }
        }
        .font(.system(.footnote, design: .monospaced))
        .lineLimit(1)
        .padding(.horizontal, 8)
        .frame(width: width, height: Self.rowHeight * max(letters, 1), alignment: .leading)
    }

    /// 8.8 points a character of the monospaced footnote font (with its padding), 64…340 points a column.
    static func widths(_ result: DatabaseResult) -> [CGFloat] {
        result.columns.enumerated().map { index, column in
            var longest = column.count + 2
            for row in result.rows.prefix(60) where index < row.count {
                longest = max(longest, min(row[index].text?.count ?? 4, 60))
            }
            return min(max(CGFloat(longest) * 8.8 + 18, 64), 340)
        }
    }
}

/// One row as a list of column and value (a tap on a row of the grid) – what a narrow screen cannot show beside each other.
struct RowDetail: Identifiable {
    let columns: [String]
    let values: [DatabaseValue]
    let index: Int
    var id: Int { index }
}

private struct RowDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    let detail: RowDetail

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(detail.columns.enumerated()), id: \.offset) { index, column in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: column)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let value = index < detail.values.count ? detail.values[index].text : nil {
                            Text(verbatim: value)
                                .font(.system(.body, design: .monospaced))
                                .textSelection(.enabled)
                        } else {
                            Text(verbatim: "NULL")
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            .gatePage()
            .navigationTitle(Text("Row \(detail.index + 1)"))
            .navigationBarTitleDisplayMode(.inline)
            .solidBar()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - the login

/// The login of a database that Matgate has none stored for: sent with every request while the browser is open, kept nowhere.
private struct DatabaseLoginSheet: View {
    let request: DatabaseBrowserModel.LoginRequest
    let done: (DatabaseLogin) -> Void
    let cancel: () -> Void
    @State private var user = ""
    @State private var password = ""
    @FocusState private var focus: Field?

    private enum Field { case user, password }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    // no username/password content types: this login is not kept anywhere, so the system should not offer to save it
                    TextField("User name", text: $user)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .focused($focus, equals: .user)
                        .accessibilityIdentifier("dbUser")
                    SecureField("Password", text: $password)
                        .focused($focus, equals: .password)
                        .onSubmit(submit)
                        .accessibilityIdentifier("dbPassword")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: request.message)
                        Text("What you type is used only while the database is open.")
                    }
                }
            }
            .gatePage()
            .navigationTitle("Sign in to the database")
            .navigationBarTitleDisplayMode(.inline)
            .solidBar()
            .toolbar {
                FittingTitle(title: Text("Sign in to the database"))
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sign in", action: submit)
                        .disabled(user.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("dbSignIn")
                }
            }
            .onAppear {
                user = request.user
                focus = user.isEmpty ? .user : .password
            }
        }
        .interactiveDismissDisabled()
    }

    private func submit() {
        let name = user.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        done(DatabaseLogin(user: name, password: password))
    }
}
