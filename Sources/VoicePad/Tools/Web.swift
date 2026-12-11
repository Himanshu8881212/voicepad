import Foundation

/// Web mode (off by default): `web_search` and `fetch_page`, plus the daily currency rates for `calc`.
/// Only free services that need no key or account. Every request names VoicePad honestly and nothing else.
enum Web {
    struct Result: Equatable { var title: String; var url: String; var snippet: String }

    static let agent = "VoicePad/0.2 (open-source dictation app for macOS)"
    /// Pages and results are cut to this, about 3k tokens a page.
    static let pageChars = 12_000

    static func get(_ url: URL, timeout: TimeInterval = 3, cap: Int = 1 << 20) async throws -> String {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        r.setValue(agent, forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await URLSession.shared.bytes(for: r)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        var data = Data()
        for try await b in bytes { data.append(b); if data.count >= cap { break } }       // 1 MB at most
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Search

    protocol Provider: Sendable { var name: String { get }; func search(_ q: String) async throws -> [Result] }

    struct Wikipedia: Provider {
        let name = "Wikipedia"
        func search(_ q: String) async throws -> [Result] {
            var c = URLComponents(string: "https://en.wikipedia.org/w/rest.php/v1/search/page")!
            c.queryItems = [.init(name: "q", value: q), .init(name: "limit", value: "3")]
            return Web.parseWikipedia(try await Web.get(c.url!))
        }
    }
    /// DuckDuckGo's HTML results page: unofficial, so read defensively and give up quickly.
    struct DuckDuckGo: Provider {
        let name = "DuckDuckGo"
        func search(_ q: String) async throws -> [Result] {
            var c = URLComponents(string: "https://html.duckduckgo.com/html/")!
            c.queryItems = [.init(name: "q", value: q)]
            return Web.parseDuckDuckGo(try await Web.get(c.url!))
        }
    }
    /// Marginalia's independent index, through its shared public key.
    struct Marginalia: Provider {
        let name = "Marginalia"
        func search(_ q: String) async throws -> [Result] {
            let path = q.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? q
            let json = try await Web.get(URL(string: "https://api.marginalia.nu/public/search/\(path)?count=5")!)
            return Web.parseJSON(json, list: "results", title: "title", url: "url", snippet: "description")
        }
    }
    /// The user's own SearXNG server, when set.
    struct SearXNG: Provider {
        let base: URL
        var name: String { "SearXNG (\(base.host ?? "your server"))" }
        func search(_ q: String) async throws -> [Result] {
            var c = URLComponents(url: base.appendingPathComponent("search"), resolvingAgainstBaseURL: false)!
            c.queryItems = [.init(name: "q", value: q), .init(name: "format", value: "json")]
            return Web.parseJSON(try await Web.get(c.url!), list: "results", title: "title", url: "url", snippet: "content")
        }
    }

    /// The first two providers in parallel, merged without duplicate URLs; the rest only if those fail.
    /// Returns the results and the names of the providers that answered (shown in the pill).
    static func search(_ q: String, providers: [Provider], limit: Int = 5) async -> ([Result], [String]) {
        let first = Array(providers.prefix(2)), rest = Array(providers.dropFirst(2))
        var (results, used) = await gather(q, first)
        if results.isEmpty { (results, used) = await gather(q, rest) }
        return (Array(results.prefix(limit)), used)
    }
    private static func gather(_ q: String, _ ps: [Provider]) async -> ([Result], [String]) {
        let lists = await withTaskGroup(of: (Int, [Result], String).self) { g in
            for (i, p) in ps.enumerated() { g.addTask { (i, (try? await p.search(q)) ?? [], p.name) } }
            var out: [(Int, [Result], String)] = []
            for await x in g { out.append(x) }
            return out.sorted { $0.0 < $1.0 }
        }
        return (merge(lists.map(\.1)), lists.filter { !$0.1.isEmpty }.map(\.2))
    }

    /// Interleaves the lists (best of each first) and drops repeated URLs.
    static func merge(_ lists: [[Result]]) -> [Result] {
        var seen = Set<String>(), out: [Result] = []
        for i in 0 ..< (lists.map(\.count).max() ?? 0) {
            for l in lists where i < l.count {
                let key = l[i].url.lowercased().replacingOccurrences(of: #"^https?://(www\.)?"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if seen.insert(key).inserted { out.append(l[i]) }
            }
        }
        return out
    }

    static func format(_ results: [Result]) -> String {
        results.isEmpty ? "No results." : results.enumerated().map { "\($0 + 1). \($1.title)\n\($1.url)\n\($1.snippet)" }.joined(separator: "\n\n")
    }

    // MARK: Parsing (pure, tested)

    static func parseWikipedia(_ json: String) -> [Result] {
        guard let d = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let pages = d["pages"] as? [[String: Any]] else { return [] }
        return pages.compactMap { p in
            guard let key = p["key"] as? String, let title = p["title"] as? String else { return nil }
            let snippet = [p["description"] as? String, (p["excerpt"] as? String).map(text)].compactMap { $0 }.joined(separator: ". ")
            return Result(title: title, url: "https://en.wikipedia.org/wiki/\(key)", snippet: snippet)
        }
    }

    static func parseJSON(_ json: String, list: String, title: String, url: String, snippet: String) -> [Result] {
        guard let d = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let items = d[list] as? [[String: Any]] else { return [] }
        return items.compactMap { i in
            guard let u = i[url] as? String, u.hasPrefix("http") else { return nil }
            return Result(title: text(i[title] as? String ?? u), url: u, snippet: text(i[snippet] as? String ?? ""))
        }
    }

    /// `<a class="result__a" href="//duckduckgo.com/l/?uddg=<url>">title</a>` … `<a class="result__snippet">…</a>`.
    static func parseDuckDuckGo(_ html: String) -> [Result] {
        let link = try! Regex(#"<a[^>]*class="result__a"[^>]*href="([^"]+)"[^>]*>(.*?)</a>"#).dotMatchesNewlines()
        let snip = try! Regex(#"class="result__snippet"[^>]*>(.*?)</a>"#).dotMatchesNewlines()
        let snippets = html.matches(of: snip).compactMap { $0[1].substring.map { text(String($0)) } }
        return html.matches(of: link).enumerated().compactMap { i, m in
            guard let raw = m[1].substring, let t = m[2].substring else { return nil }
            var u = entities(String(raw))
            if let c = URLComponents(string: u.hasPrefix("//") ? "https:" + u : u),
               let target = c.queryItems?.first(where: { $0.name == "uddg" })?.value { u = target }
            guard u.hasPrefix("http"), !u.contains("duckduckgo.com/y.js") else { return nil }      // skip ads
            return Result(title: text(String(t)), url: u, snippet: i < snippets.count ? snippets[i] : "")
        }
    }

    /// Readable text from a page: scripts, styles and page chrome dropped; the article or main part when
    /// there is one; paragraphs kept as lines.
    static func text(_ html: String) -> String {
        var h = html
        for tag in ["script", "style", "noscript", "svg", "nav", "header", "footer", "aside", "form", "template"] {
            h = h.replacingOccurrences(of: "(?is)<\(tag)\\b[^>]*>.*?</\(tag)>", with: " ", options: .regularExpression)
        }
        for tag in ["article", "main"] {
            if let r = h.range(of: "(?is)<\(tag)\\b[^>]*>.*</\(tag)>", options: .regularExpression) { h = String(h[r]); break }
        }
        h = h.replacingOccurrences(of: #"(?i)<(br|/p|/div|/li|/h[1-6]|/tr|/section)\b[^>]*>"#, with: "\n", options: .regularExpression)
        h = h.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        h = entities(h)
        h = h.replacingOccurrences(of: #"[ \t\x{a0}]+"#, with: " ", options: .regularExpression)
        h = h.replacingOccurrences(of: #" *\n[\n ]*"#, with: "\n", options: .regularExpression)
        return h.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func entities(_ s: String) -> String {
        var t = s
        for (e, c) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&apos;", "'"),
                       ("&mdash;", "—"), ("&ndash;", "–"), ("&hellip;", "…"), ("&rsquo;", "’"), ("&lsquo;", "‘"), ("&ldquo;", "“"), ("&rdquo;", "”")] {
            t = t.replacingOccurrences(of: e, with: c)
        }
        for m in t.matches(of: try! Regex(#"&#(\d+);"#)).reversed() {
            if let n = m[1].substring.flatMap({ UInt32($0) }), let u = Unicode.Scalar(n) { t.replaceSubrange(m.range, with: String(Character(u))) }
        }
        return t.replacingOccurrences(of: "&amp;", with: "&")
    }

    // MARK: Pages

    /// Up to `limit` pages in parallel, each cut to `pageChars`.
    static func fetch(_ urls: [String], limit: Int = 3) async -> String {
        let list = urls.compactMap { URL(string: $0) }.filter { $0.scheme == "https" || $0.scheme == "http" }.prefix(limit)
        guard !list.isEmpty else { return "No valid URLs." }
        let pages = await withTaskGroup(of: (Int, String).self) { g in
            for (i, u) in list.enumerated() {
                g.addTask {
                    let body = (try? await get(u)).map(text) ?? ""
                    return (i, body.isEmpty ? "\(u.absoluteString)\n(could not be read)" : "\(u.absoluteString)\n\(String(body.prefix(pageChars)))")
                }
            }
            var out: [(Int, String)] = []
            for await p in g { out.append(p) }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return pages.joined(separator: "\n\n---\n\n")
    }

    // MARK: Currency rates

    /// The ECB's reference rates, fetched at most once a day and kept on disk.
    static func rates() async -> Calc.Rates? {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("VoicePad")
        let file = dir.appendingPathComponent("ecb-rates.json")
        if let a = try? FileManager.default.attributesOfItem(atPath: file.path), let m = a[.modificationDate] as? Date,
           Date().timeIntervalSince(m) < 86_400, let d = try? Data(contentsOf: file), let r = try? JSONDecoder().decode(Calc.Rates.self, from: d) { return r }
        guard let xml = try? await get(URL(string: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml")!, timeout: 5),
              let r = Calc.parseECB(xml) else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? JSONEncoder().encode(r).write(to: file)
        return r
    }
}
