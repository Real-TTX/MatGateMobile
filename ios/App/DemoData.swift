#if DEBUG
import Foundation

/// The invented answers of the demo Matgate's database and website (`MATGATE_DEMO`; screenshots without a server): a small shop in PostgreSQL – its
/// customers, orders and a view – and a router's page. Nothing is sent anywhere.
struct DemoData: MatgateDataSource {
    let connection: UUID

    static let shop = UUID(uuidString: "22222222-0000-4000-8000-000000000006")!
    static let router = UUID(uuidString: "22222222-0000-4000-8000-000000000007")!

    private static let customers: [[String]] = {
        let names = [DemoLibrary.text("Bäckerei Sonnenschein", "Sunshine Bakery"), DemoLibrary.text("Autohaus Lindner", "Lindner Motors"), DemoLibrary.text("Praxis Dr. Weber", "Dr Weber Surgery"), DemoLibrary.text("Café am Markt", "Market Café"), DemoLibrary.text("Tischlerei Holzwurm", "Oakwood Joinery"), DemoLibrary.text("Blumen Krause", "Krause Flowers"),
                     DemoLibrary.text("Fahrradladen Speiche", "Spoke Bicycles"), DemoLibrary.text("Kanzlei Berg & Partner", "Berg & Partners"), DemoLibrary.text("Hotel Seeblick", "Lakeview Hotel"), DemoLibrary.text("Elektro Funke", "Spark Electrics"), DemoLibrary.text("Optik Klarblick", "Clearview Optics"), DemoLibrary.text("Weinhandel Rebe", "Vine Wines")]
        let towns = [DemoLibrary.text("Berlin", "London"), DemoLibrary.text("Hamburg", "Hull"), DemoLibrary.text("München", "Bristol"), DemoLibrary.text("Köln", "Leeds"), DemoLibrary.text("Leipzig", "Bath"), DemoLibrary.text("Dresden", "York")]
        return names.enumerated().map { index, name in
            [String(index + 1), name, towns[index % towns.count], String(format: "2026-%02d-%02d", index % 12 + 1, index * 2 % 27 + 1)]
        }
    }()

    func databases(login: DatabaseLogin?) async throws -> (databases: [String], current: String) {
        (["shop", DemoLibrary.text("shop_archiv", "shop_archive"), "postgres"], "shop")
    }

    func objects(database: String, login: DatabaseLogin?) async throws -> [DatabaseObject] {
        [DatabaseObject(schema: "public", name: DemoLibrary.text("bestellungen", "orders"), kind: "table"), DatabaseObject(schema: "public", name: DemoLibrary.text("kunden", "customers"), kind: "table"),
         DatabaseObject(schema: "public", name: DemoLibrary.text("produkte", "products"), kind: "table"), DatabaseObject(schema: "public", name: DemoLibrary.text("umsatz_pro_kunde", "revenue_per_customer"), kind: "view"),
         DatabaseObject(schema: DemoLibrary.text("lager", "warehouse"), name: DemoLibrary.text("bestand", "stock"), kind: "table")]
    }

    func rows(database: String, object: DatabaseObject, offset: Int, limit: Int, order: String?, descending: Bool,
              login: DatabaseLogin?) async throws -> DatabaseResult {
        let columns = ["id", "name", DemoLibrary.text("ort", "town"), DemoLibrary.text("seit", "since")]
        var rows = Self.customers
        if let order, let index = columns.firstIndex(of: order) {
            rows.sort { index == 0 ? Int($0[0])! < Int($1[0])! : $0[index] < $1[index] }
            if descending { rows.reverse() }
        }
        let page = rows.dropFirst(offset).prefix(limit).map { $0.map(DatabaseValue.init) }
        return DatabaseResult(columns: columns, rows: Array(page), elapsedMs: 2, total: rows.count)
    }

    func query(_ sql: String, database: String, queryId: String, login: DatabaseLogin?) async throws -> DatabaseBatch {
        let result = DatabaseResult(
            columns: ["name", DemoLibrary.text("bestellungen", "orders"), DemoLibrary.text("umsatz", "revenue")],
            rows: [[DemoLibrary.text("Hotel Seeblick", "Lakeview Hotel"), "18", "4.812,40"], [DemoLibrary.text("Autohaus Lindner", "Lindner Motors"), "11", "3.970,00"], [DemoLibrary.text("Café am Markt", "Market Café"), "24", "2.144,75"],
                   [DemoLibrary.text("Bäckerei Sonnenschein", "Sunshine Bakery"), "31", "1.903,10"], [DemoLibrary.text("Praxis Dr. Weber", "Dr Weber Surgery"), "6", nil]].map { $0.map(DatabaseValue.init) },
            elapsedMs: 14)
        return DatabaseBatch(results: [result], elapsedMs: 14)
    }

    func cancel(queryId: String, login: DatabaseLogin?) async {}

    func openWebsite() async throws -> WebsiteOpening {
        let page = """
        <!doctype html><html lang="de"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Router</title>
        <style>body{font:17px -apple-system,system-ui;margin:0;background:#f2f5f8;color:#1d2330}header{background:#1f3a5f;color:#fff;padding:18px 20px;font-weight:600}
        main{padding:16px}.card{background:#fff;border-radius:12px;padding:14px 16px;margin-bottom:12px;box-shadow:0 1px 3px #0001}
        .ln{display:flex;justify-content:space-between;padding:6px 0}.ok{color:#0a7d57;font-weight:600}
        @media(prefers-color-scheme:dark){body{background:#15181d;color:#e6e8eb}.card{background:#1f232a}}</style></head>
        <body><header>Router · Übersicht</header><main>
        <div class="card"><div class="ln"><span>Internet</span><span class="ok">verbunden</span></div><div class="ln"><span>IPv4</span><span>203.0.113.24</span></div>
        <div class="ln"><span>Laufzeit</span><span>12 Tage, 4 Std.</span></div></div>
        <div class="card"><div class="ln"><span>WLAN „Büro“</span><span class="ok">an</span></div><div class="ln"><span>Geräte</span><span>23</span></div></div>
        <div class="card"><div class="ln"><span>Download</span><span>248 Mbit/s</span></div><div class="ln"><span>Upload</span><span>41 Mbit/s</span></div></div>
        </main></body></html>
        """
        let url = URL(string: "data:text/html;charset=utf-8;base64," + Data(page.utf8).base64EncodedString())!
        return .open(url: url, address: "http://router.intern/")
    }
}
#endif
