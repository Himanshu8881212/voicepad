import Foundation

/// `calc`: exact arithmetic, unit and currency conversion, so the model never does maths in its head.
/// A small recursive-descent parser (NSExpression raises Objective-C exceptions on input like "5 /", which
/// Swift cannot catch). Grammar: sum := product (+|- product)* · product := power (*|/|x|of power)* ·
/// power := unary (^ power)? · unary := -unary | atom % ? · atom := number suffix? | ( sum ).
enum Calc {
    struct Failure: Error, CustomStringConvertible { let description: String }

    /// "2 + 3 * 4", "15% of 80", "1,200 * 3.5k", "2 lakh / 4", "5 km in miles", "100 USD in EUR".
    static func run(_ input: String, rates: Rates? = nil) throws -> (value: Double, text: String) {
        let s = input.lowercased().replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "−", with: "-").trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "=?")))
        if let r = try convert(s, rates: rates) { return r }
        var p = Parser(Array(s))
        let v = try p.sum()
        p.skip()
        guard p.i == p.c.count else { throw Failure(description: "can't read \"\(String(p.c[p.i...]))\"") }
        guard v.isFinite else { throw Failure(description: "the result is not a number (division by zero?)") }
        return (v, format(v))
    }

    static func format(_ v: Double) -> String {
        let f = NumberFormatter(); f.numberStyle = .decimal; f.maximumFractionDigits = 10; f.locale = Locale(identifier: "en_US")
        return f.string(from: NSNumber(value: (v * 1e10).rounded() / 1e10)) ?? String(v)
    }

    private struct Parser {
        let c: [Character]; var i = 0
        init(_ c: [Character]) { self.c = c }
        mutating func skip() { while i < c.count, c[i] == " " { i += 1 } }
        mutating func eat(_ s: String) -> Bool {
            skip()
            let a = Array(s)
            guard i + a.count <= c.count, Array(c[i ..< i + a.count]) == a else { return false }
            // a word ("of", "x") must end there: "x" is not the start of "xyz"
            if a.last!.isLetter, i + a.count < c.count, c[i + a.count].isLetter { return false }
            i += a.count; return true
        }
        mutating func sum() throws -> Double {
            var v = try product()
            while true {
                if eat("+") { v += try product() } else if eat("-") { v -= try product() } else { return v }
            }
        }
        mutating func product() throws -> Double {
            var v = try power()
            while true {
                if eat("*") || eat("x") || eat("of") || eat("times") { v *= try power() }
                else if eat("/") || eat("divided by") { v /= try power() }
                else { return v }
            }
        }
        mutating func power() throws -> Double {
            let b = try unary()
            return eat("^") || eat("**") ? pow(b, try power()) : b
        }
        mutating func unary() throws -> Double {
            if eat("-") { return -(try unary()) }
            if eat("+") { return try unary() }
            var v = try atom()
            if eat("%") || eat("percent") { v /= 100 }
            return v
        }
        mutating func atom() throws -> Double {
            if eat("(") {
                let v = try sum()
                guard eat(")") else { throw Failure(description: "missing )") }
                return v
            }
            skip()
            let start = i
            // Thousands separators: a comma with exactly three digits after it ("1,250,000").
            while i < c.count, c[i].isNumber || c[i] == "." || (c[i] == "," && i > start && i + 3 < c.count
                                                                    && c[(i + 1) ... (i + 3)].allSatisfy(\.isNumber)
                                                                    && (i + 4 == c.count || !c[i + 4].isNumber)) { i += 1 }
            guard i > start, let n = Double(String(c[start ..< i]).replacingOccurrences(of: ",", with: "")) else {
                throw Failure(description: i < c.count ? "expected a number at \"\(String(c[i...]))\"" : "the expression ends too early")
            }
            for (word, m) in Calc.suffixes where eat(word) { return n * m }
            return n
        }
    }

    /// Longest first, so "m" doesn't take the start of "million".
    static let suffixes: [(String, Double)] = [("thousand", 1e3), ("million", 1e6), ("billion", 1e9), ("trillion", 1e12),
        ("crore", 1e7), ("lakh", 1e5), ("lac", 1e5), ("bn", 1e9), ("k", 1e3), ("m", 1e6), ("b", 1e9)]

    // MARK: Units and currency

    static let units: [String: Dimension] = [
        "mm": UnitLength.millimeters, "cm": UnitLength.centimeters, "m": UnitLength.meters, "meter": UnitLength.meters, "metre": UnitLength.meters,
        "km": UnitLength.kilometers, "kilometer": UnitLength.kilometers, "kilometre": UnitLength.kilometers, "in": UnitLength.inches,
        "inch": UnitLength.inches, "ft": UnitLength.feet, "foot": UnitLength.feet, "feet": UnitLength.feet, "yd": UnitLength.yards,
        "yard": UnitLength.yards, "mi": UnitLength.miles, "mile": UnitLength.miles, "nmi": UnitLength.nauticalMiles,
        "mg": UnitMass.milligrams, "g": UnitMass.grams, "gram": UnitMass.grams, "kg": UnitMass.kilograms, "kilogram": UnitMass.kilograms,
        "lb": UnitMass.pounds, "lbs": UnitMass.pounds, "pound": UnitMass.pounds, "oz": UnitMass.ounces, "ounce": UnitMass.ounces,
        "stone": UnitMass.stones, "ton": UnitMass.metricTons, "tonne": UnitMass.metricTons,
        "ml": UnitVolume.milliliters, "l": UnitVolume.liters, "liter": UnitVolume.liters, "litre": UnitVolume.liters,
        "gal": UnitVolume.gallons, "gallon": UnitVolume.gallons, "cup": UnitVolume.cups, "floz": UnitVolume.fluidOunces,
        "tbsp": UnitVolume.tablespoons, "tsp": UnitVolume.teaspoons, "pint": UnitVolume.pints,
        "c": UnitTemperature.celsius, "°c": UnitTemperature.celsius, "celsius": UnitTemperature.celsius,
        "f": UnitTemperature.fahrenheit, "°f": UnitTemperature.fahrenheit, "fahrenheit": UnitTemperature.fahrenheit, "kelvin": UnitTemperature.kelvin,
        "s": UnitDuration.seconds, "sec": UnitDuration.seconds, "second": UnitDuration.seconds, "min": UnitDuration.minutes,
        "minute": UnitDuration.minutes, "h": UnitDuration.hours, "hr": UnitDuration.hours, "hour": UnitDuration.hours,
        "day": UnitDuration(symbol: "d", converter: UnitConverterLinear(coefficient: 86_400)), "week": UnitDuration(symbol: "wk", converter: UnitConverterLinear(coefficient: 604_800)),
        "kmh": UnitSpeed.kilometersPerHour, "km/h": UnitSpeed.kilometersPerHour, "kph": UnitSpeed.kilometersPerHour,
        "mph": UnitSpeed.milesPerHour, "m/s": UnitSpeed.metersPerSecond, "knot": UnitSpeed.knots,
        "b": UnitInformationStorage.bytes, "byte": UnitInformationStorage.bytes, "kb": UnitInformationStorage.kilobytes,
        "mb": UnitInformationStorage.megabytes, "gb": UnitInformationStorage.gigabytes, "tb": UnitInformationStorage.terabytes,
        "kib": UnitInformationStorage.kibibytes, "mib": UnitInformationStorage.mebibytes, "gib": UnitInformationStorage.gibibytes,
        "bit": UnitInformationStorage.bits, "mbit": UnitInformationStorage.megabits, "gbit": UnitInformationStorage.gigabits,
    ]

    static func unit(_ word: String) -> Dimension? {
        let w = word.trimmingCharacters(in: .punctuationCharacters.subtracting(CharacterSet(charactersIn: "°/")))
        if let u = units[w] { return u }
        if w.hasSuffix("es"), let u = units[String(w.dropLast(2))] { return u }     // inches
        if w.hasSuffix("s"), let u = units[String(w.dropLast())] { return u }       // miles, kilograms
        return nil
    }

    /// "<amount> <unit> in|to <unit>": units through Foundation, three-letter codes through `rates`.
    static func convert(_ s: String, rates: Rates?) throws -> (Double, String)? {
        guard let m = s.firstMatch(of: try! Regex(#"^(.+?)\s*([a-z°/]+)\s+(?:in|to|into|as)\s+([a-z°/]+)$"#)),
              let amountText = m[1].substring, let fromText = m[2].substring, let toText = m[3].substring else { return nil }
        let from = String(fromText), to = String(toText)
        var p = Parser(Array(String(amountText)))
        guard let amount = try? p.sum() else { return nil }
        p.skip()
        guard p.i == p.c.count else { return nil }
        if let a = unit(from), let b = unit(to) {
            guard type(of: a) == type(of: b) else { throw Failure(description: "can't convert \(from) to \(to)") }
            let v = Measurement(value: amount, unit: a).converted(to: b).value
            return (v, "\(format(amount)) \(from) = \(format(v)) \(to)")
        }
        let (f, t) = (from.uppercased(), to.uppercased())
        guard f.count == 3, t.count == 3, f.allSatisfy(\.isLetter), t.allSatisfy(\.isLetter) else { return nil }
        guard let rates else { throw Failure(description: "currency rates need web lookups to be on") }
        guard let rf = rates.perEuro[f], let rt = rates.perEuro[t] else { throw Failure(description: "no rate for \(rates.perEuro[f] == nil ? f : t)") }
        let v = amount / rf * rt
        return (v, String(format: "%@ %@ = %@ %@ (European Central Bank rate of %@)", format(amount), f, format((v * 100).rounded() / 100), t, rates.date))
    }

    /// European Central Bank reference rates: units of each currency per euro, and the day they were set.
    struct Rates: Codable { var date: String; var perEuro: [String: Double] }

    /// Reads the ECB's daily XML (`<Cube currency='USD' rate='1.0812'/>`).
    static func parseECB(_ xml: String) -> Rates? {
        let date = xml.firstMatch(of: try! Regex(#"time=['"]([\d-]+)['"]"#))?[1].substring.map(String.init) ?? ""
        var r = ["EUR": 1.0]
        for m in xml.matches(of: try! Regex(#"currency=['"]([A-Z]{3})['"]\s+rate=['"]([\d.]+)['"]"#)) {
            if let c = m[1].substring, let v = m[2].substring { r[String(c)] = Double(v) }
        }
        return r.count > 1 ? Rates(date: date, perEuro: r) : nil
    }
}
