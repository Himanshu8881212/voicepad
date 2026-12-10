import Foundation

/// Carries out LFM3's tool calls. Nothing here asks the user anything or changes anything on the Mac; with
/// web lookups off, nothing leaves it.
struct Toolbox: Sendable {
    var web = false
    var searx: URL?
    /// Pages fetched per call: 3, or 1 while the Mac runs hot.
    var pages = 3
    /// Told which search providers a query went to (the pill shows them).
    var onWeb: @Sendable (String) -> Void = { _ in }

    var providers: [Web.Provider] {
        (searx.map { [Web.SearXNG(base: $0)] } ?? []) + [Web.Wikipedia(), Web.DuckDuckGo(), Web.Marginalia()]
    }

    func run(_ c: Tools.Call) async -> String {
        let a = c.args
        switch c.name {
        case "calc":
            let e = a["expression"] ?? ""
            do { let r = try Calc.run(e); return r.text } catch {
                // Currency needs the day's rates, fetched only with web lookups on.
                if web, "\(error)".contains("currency"), let rates = await Web.rates() {
                    onWeb("European Central Bank")
                    if let r = try? Calc.run(e, rates: rates) { return r.text }
                }
                return "error: \(error)"
            }
        case "now":
            // A lone date may come as "other": it is the date to work from.
            let op = a["op"] ?? "now", date = a["date"] ?? (op == "days_between" ? nil : a["other"]) ?? "today"
            do { return try Now.run(op: op, date: date, other: a["other"] ?? "", days: Int(a["days"] ?? "") ?? 0) }
            catch { return "error: \(error)" }
        case "define": return Define.run(a["word"] ?? "")
        case "translate": return await Translate.run(a["text"] ?? "", to: a["to"] ?? "English")
        case "web_search" where web:
            let (results, used) = await Web.search(a["query"] ?? "", providers: providers)
            onWeb(used.joined(separator: " + "))
            return Web.format(results)
        case "fetch_page" where web:
            let urls = (a["urls"] ?? a["url"] ?? "").split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\n" }).map(String.init)
            return await Web.fetch(urls, limit: pages)
        default: return "error: no tool called \(c.name)"
        }
    }
}
