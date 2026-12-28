import MatKit
import SwiftUI

/// The database browser of a Matgate's database (SQL Server, MySQL/MariaDB, PostgreSQL; docs/MATGATE.md › 17): its databases, their tables and
/// views, a table's rows page by page, a statement typed in – read through Matgate (`MatgateDataAPI`), which signs in to the database with its stored
/// login. A connection without one asks here; what was typed is sent with every request and forgotten when the browser closes. "Nur lesen" in Matgate
/// is said here and held there. Full screen over the library (phone and iPad).
struct DatabaseBrowserView: View {
    @Environment(AppModel.self) private var app
    let target: BrowseTarget
    @State private var model: DatabaseBrowserModel?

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
                        app.browsing = nil
                    } label: {
                        Label("Close", systemImage: "xmark")
                    }
                    .accessibilityIdentifier("closeBrowser")
                }
            }
        }
        .task {
            guard model == nil else { return }
            guard let source = await app.dataSource(for: target) else {
                app.dataSignedOut(target)
                return
            }
            model = DatabaseBrowserModel(target: target, source: source) { [weak app] in app?.dataSignedOut(target) }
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
    private(set) var login: DatabaseLogin?
    var loginRequest: LoginRequest?
    /// The statement of the SQL page, kept while the browser is open (never stored: it may name what is in the database).
    var sql = ""
    /// Counts the logins typed in: a page that waited for one loads again.
    private(set) var loginGeneration = 0

    init(target: BrowseTarget, source: MatgateDataSource, signedOut: @escaping () -> Void) {
        self.target = target
        self.source = source
        self.signedOut = signedOut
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
            loginRequest = LoginRequest(user: user.isEmpty ? (login?.user ?? target.item.userName) : user, message: message)
            return nil
        } catch MatgateDataError.matgate(.signedOut) {
            signedOut()
            return nil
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
        .gatePage()
        .overlay { state }
        .navigationTitle(Text(verbatim: model.target.name))
        .navigationBarTitleDisplayMode(.inline)
        .solidBar()
        .navigationDestination(for: String.self) { DatabaseObjectsPage(model: model, database: $0) }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink {
                    DatabaseQueryPage(model: model, database: current.isEmpty ? (databases.first ?? "") : current)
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
private struct DatabaseObjectsPage: View {
    let model: DatabaseBrowserModel
    let database: String
    @State private var objects: [DatabaseObject] = []
    @State private var problem: String?
    @State private var loaded = false
    @State private var search = ""

    var body: some View {
        List {
            ForEach(schemas, id: \.self) { schema in
                Section {
                    ForEach(filtered.filter { $0.schema == schema }) { object in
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
                    if schemas.count > 1 || !schema.isEmpty {
                        Text(verbatim: schema)
                    }
                }
            }
        }
        .gatePage()
        .listSearch(text: $search, prompt: "Tables and views")
        .overlay { state }
        .navigationTitle(Text(verbatim: database))
        .navigationBarTitleDisplayMode(.inline)
        .solidBar()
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

    private var filtered: [DatabaseObject] {
        let term = search.trimmingCharacters(in: .whitespaces)
        return term.isEmpty ? objects : objects.filter { $0.name.localizedCaseInsensitiveContains(term) }
    }

    private var schemas: [String] {
        var seen: [String] = []
        for object in filtered where !seen.contains(object.schema) {
            seen.append(object.schema)
        }
        return seen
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
        } else if objects.isEmpty {
            ContentUnavailableView("No tables", systemImage: "tablecells")
        } else if filtered.isEmpty {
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
    static let pageSize = 100

    let model: DatabaseBrowserModel
    let database: String
    let object: DatabaseObject
    @State private var result = DatabaseResult()
    @State private var problem: String?
    @State private var loaded = false
    @State private var loadingMore = false
    @State private var order: String?
    @State private var descending = false
    @State private var shownRow: RowDetail?

    var body: some View {
        VStack(spacing: 0) {
            if loaded && problem == nil {
                ResultGrid(result: result, order: order, descending: descending) { column in
                    if order == column {
                        descending.toggle()
                    } else {
                        order = column
                        descending = false
                    }
                    Task { await load(reset: true) }
                } select: { row in
                    shownRow = RowDetail(columns: result.columns, values: result.rows[row], index: row)
                } more: {
                    hasMore ? AnyView(moreButton) : nil
                }
            }
        }
        .overlay { state }
        .safeAreaInset(edge: .bottom) {
            if loaded && problem == nil {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(.bar)
                    .accessibilityIdentifier("rowCount")
            }
        }
        .navigationTitle(Text(verbatim: object.name))
        .navigationBarTitleDisplayMode(.inline)
        .solidBar()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await load(reset: true) }
                } label: {
                    Label("Reload", systemImage: "arrow.clockwise")
                }
            }
        }
        .sheet(item: $shownRow) { RowDetailSheet(detail: $0) }
        .task(id: model.loginGeneration) { await load(reset: true) }
    }

    private var hasMore: Bool { (result.total ?? 0) > result.rows.count }

    private var footer: String {
        if let total = result.total {
            return String(localized: "\(result.rows.count) of \(total) rows")
        }
        return String(localized: "\(result.rows.count) rows")
    }

    private var moreButton: some View {
        Button {
            Task { await load(reset: false) }
        } label: {
            if loadingMore {
                ProgressView()
            } else {
                Text("Load \(min(Self.pageSize, (result.total ?? 0) - result.rows.count)) more rows")
            }
        }
        .disabled(loadingMore)
        .padding()
        .accessibilityIdentifier("moreRows")
    }

    @ViewBuilder
    private var state: some View {
        if let problem {
            ContentUnavailableView {
                Label("The table cannot be read", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: problem)
            } actions: {
                Button("Try again") { Task { await load(reset: true) } }
            }
        } else if !loaded {
            ProgressView()
        } else if result.rows.isEmpty {
            ContentUnavailableView("No rows", systemImage: "tablecells")
        }
    }

    private func load(reset: Bool) async {
        if !reset { loadingMore = true }
        defer { loadingMore = false }
        let offset = reset ? 0 : result.rows.count
        do {
            guard let page = try await model.run({
                try await $0.rows(database: database, object: object, offset: offset, limit: Self.pageSize, order: order, descending: descending, login: $1)
            }) else { return }
            if reset {
                result = page
            } else {
                result.rows += page.rows
                result.total = page.total ?? result.total
            }
            problem = nil
        } catch is CancellationError {
            return
        } catch {
            problem = error.localizedDescription
        }
        loaded = true
    }
}

/// A statement typed in, run on the database (several separated by semicolons: every result); a running one can be stopped.
private struct DatabaseQueryPage: View {
    let model: DatabaseBrowserModel
    let database: String
    @State private var batch: DatabaseBatch?
    @State private var problem: String?
    @State private var running: String?
    @State private var shownRow: RowDetail?
    @FocusState private var editing: Bool

    var body: some View {
        VStack(spacing: 0) {
            TextEditor(text: Bindable(model).sql)
                .font(.system(.callout, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .keyboardType(.asciiCapable)
                .focused($editing)
                .frame(minHeight: 90, maxHeight: batch == nil && problem == nil ? .infinity : 150)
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
        }
        .navigationTitle(Text(verbatim: database.isEmpty ? "SQL" : database))
        .navigationBarTitleDisplayMode(.inline)
        .solidBar()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if running != nil {
                    Button(role: .cancel) {
                        cancel()
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .accessibilityIdentifier("stopQuery")
                } else {
                    Button {
                        Task { await run() }
                    } label: {
                        Label("Run", systemImage: "play.fill")
                    }
                    .disabled(model.sql.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("runQuery")
                }
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { editing = false }
            }
        }
        .sheet(item: $shownRow) { RowDetailSheet(detail: $0) }
        .onAppear { if model.sql.isEmpty { editing = true } }
    }

    @ViewBuilder
    private var results: some View {
        if running != nil {
            ProgressView("Running …")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let problem {
            ScrollView {
                Label {
                    Text(verbatim: problem)
                        .textSelection(.enabled)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .accessibilityIdentifier("queryError")
        } else if let batch {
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
                                        .frame(height: min(CGFloat(result.rows.count + 1) * ResultGrid.rowHeight + 2, 320))
                                }
                            }
                        }
                        .padding(.vertical)
                    }
                } else if let result = batch.results.first {
                    single(result)
                } else {
                    Spacer()
                }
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
        if batch.results.contains(where: \.truncated) {
            parts.append(String(localized: "shortened"))
        }
        if let affected = batch.affected, affected > 0 {
            parts.append(String(localized: "\(affected) rows changed"))
        }
        if let elapsed = batch.elapsedMs {
            parts.append("\(elapsed) ms")
        }
        return parts.joined(separator: " · ")
    }

    private func run() async {
        editing = false
        let id = UUID().uuidString.lowercased()
        running = id
        defer { running = nil }
        do {
            guard let answer = try await model.run({ try await $0.query(model.sql, database: database, queryId: id, login: $1) }) else { return }
            batch = answer
            problem = nil
        } catch is CancellationError {
            return
        } catch {
            batch = nil
            problem = error.localizedDescription
        }
    }

    private func cancel() {
        guard let id = running else { return }
        Task { await model.source.cancel(queryId: id, login: model.login) }
    }
}

// MARK: - the grid

/// Columns and rows in a grid that scrolls both ways; the header stays on top. A column is as wide as its longest value of the first rows
/// (within limits); null is shown as NULL, dimmed. Monospaced, so numbers line up.
struct ResultGrid: View {
    static let rowHeight: CGFloat = 30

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
        let widths = Self.widths(result)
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
                            .frame(height: Self.rowHeight)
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
                                .frame(width: widths[index], height: Self.rowHeight, alignment: .leading)
                            }
                            .buttonStyle(.plain)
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
        .frame(width: width, height: Self.rowHeight, alignment: .leading)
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
