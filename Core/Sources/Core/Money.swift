import Foundation

/// The sums. Plain code, so the AI never guesses a number.
public enum Money {
    public static func cents(_ x: Double) -> Double { (x * 100).rounded() / 100 }

    public static func loanPayment(principal: Double, yearlyRate: Double, months: Int) -> Double? {
        guard principal > 0, yearlyRate >= 0, months > 0 else { return nil }
        let r = yearlyRate / 1200
        return r == 0 ? principal / Double(months) : principal * r / (1 - pow(1 + r, -Double(months)))
    }

    /// Months to clear a debt and the interest paid; nil if the payment never clears it.
    public static func payoff(principal: Double, yearlyRate: Double, payment: Double) -> (months: Int, interest: Double)? {
        guard principal > 0, yearlyRate >= 0 else { return nil }
        let r = yearlyRate / 1200
        guard payment > principal * r + 0.005 else { return nil }
        var balance = principal, interest = 0.0, months = 0
        while balance > 0.005, months < 1200 {
            let i = balance * r
            interest += i
            balance += i - min(payment, balance + i)
            months += 1
        }
        return balance > 0.005 ? nil : (months, interest)
    }

    /// Savings with money added at the end of each month, interest added monthly.
    public static func savings(start: Double, monthly: Double, yearlyRate: Double, months: Int) -> Double? {
        guard start >= 0, monthly >= 0, yearlyRate >= 0, months > 0 else { return nil }
        let r = yearlyRate / 1200, n = Double(months)
        guard r > 0 else { return start + monthly * n }
        let g = pow(1 + r, n)
        return start * g + monthly * (g - 1) / r
    }

    /// A plain result, keeping small ones: 1 divided by 300 is not nothing.
    public static func number(_ x: Double) -> String {
        guard x != 0, abs(x) < 1 else { return say(x) }
        return abs(x) < 0.0001 ? "almost nothing" : "\(abs(x * 10_000 - (x * 10_000).rounded()) > 1e-6 ? "about " : "")\(trimmed(x, 4))"
    }
    /// Every digit that matters, for sums that feed into another sum.
    public static func full(_ x: Double) -> String { x.isFinite && abs(x) < 1e15 ? trimmed(x, 8) : "too large" }
    private static func trimmed(_ x: Double, _ places: Int) -> String {
        var s = String(format: "%.\(places)f", x)
        while s.contains("."), let c = s.last, c == "0" || c == "." { s.removeLast(); if c == "." { break } }
        return s
    }

    public static func say(_ x: Double) -> String {
        guard x.isFinite, abs(x) < 1e15 else { return "more than I can sensibly say" }
        let c = cents(abs(x)), whole = Int(c), part = Int(((c - Double(whole)) * 100).rounded())
        var digits = String(whole), out = ""
        while digits.count > 3 { out = "," + digits.suffix(3) + out; digits.removeLast(3) }
        let sign = x < 0 && c > 0 ? "minus " : ""
        return sign + digits + out + (part == 0 ? "" : String(format: ".%02d", part))
    }

    public static func span(_ months: Int) -> String {
        let y = months / 12, m = months % 12
        let ys = y == 0 ? nil : "\(y) year\(y == 1 ? "" : "s")", ms = m == 0 ? nil : "\(m) month\(m == 1 ? "" : "s")"
        return [ys, ms].compactMap { $0 }.joined(separator: " and ")
    }
}

/// Turns a spoken money question into an exact spoken answer. Nil means "not a sum I recognise".
public enum MoneyQuestion {
    public static func answer(_ question: String) -> String? {
        let t = normalise(question)
        // A size it couldn't place ("a few lakh") would make every sum wrong.
        guard match(t, #"\b(hundred|thousand|lakhs?|lacs?|million|crores?|billion|trillion|dozen)\b"#) == nil else { return nil }
        return split(t) ?? loan(t) ?? savings(t) ?? percent(t) ?? arithmetic(t)
    }

    static let n = #"(\d+(?:\.\d+)?)"#

    static func normalise(_ s: String) -> String {
        var t = s.lowercased()
        t = sub(t, #"(\d),(?=\d)"#, "$1")
        t = sub(t, #"[$£€]|\b(dollars?|pounds?|euros?|dirhams?|rupees?|aed|usd|gbp|inr)\b"#, "")
        t = sub(t, #"\bper ?cent\b"#, "%")
        t = worded(t)
        t = sub(t, #"\b(?:an?|one|1) (year|month) and a half\b"#, "1.5 $1s")
        for (part, decimal) in [("1/2|½|and a half", "5"), ("1/4|¼|and a quarter", "25"), ("3/4|¾|and three quarters", "75")] {
            t = sub(t, #"\b(\d+) ?(?:\#(part))(?![\d/])"#, "$1.\(decimal)")
        }
        t = sub(t, #"(\d)\s+%"#, "$1%")
        t = sub(t, #"\b(an?|per|each|every) month\b"#, "monthly")
        t = sized(t)
        return sub(t, #"\s+"#, " ")
    }

    /// "twenty five" is 25, but only beside something that makes it a sum.
    static func worded(_ s: String) -> String {
        let ones = Clock.small.dropFirst().joined(separator: "|"), tens = Clock.tens.keys.joined(separator: "|")
        guard let r = try? NSRegularExpression(pattern: "\\b(?:(\(tens))(?:[ -](\(Clock.small[1...9].joined(separator: "|"))))?|(\(ones)))\\b(?! (?:of|day|time|more thing)\\b)") else { return s }
        var out = s
        for m in r.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
            guard let whole = Range(m.range, in: out) else { continue }
            let n = out[whole].split(whereSeparator: { " -".contains($0) }).reduce(0) { $0 + (Clock.small.firstIndex(of: String($1)) ?? Clock.tens[String($1)] ?? 0) }
            out.replaceSubrange(whole, with: String(n))
        }
        return out
    }

    private static let sizes: [(String, Double)] = [("k|thousand|grand", 1e3), ("lakhs?|lacs?", 1e5), ("m|million", 1e6), ("crores?|cr", 1e7), ("bn|billion", 1e9)]

    /// "50 lakh" is 5000000, "2 hundred and 50 thousand" is 250000, "1 crore 20 lakh" is 12000000.
    static func sized(_ s: String) -> String {
        let names = sizes.map(\.0).joined(separator: "|")
        var t = sub(s, #"\b(?:an?|one) (?=(?:hundred|\#(names))\b)"#, "1 ")
        while let m = match(t, #"\b\#(n) hundred(?:(?: and)? (\d{1,2})(?![\d.%]| ?(?:years?|months?)))?\b"#), let v = Double(m[1]) {
            t = t.replacingOccurrences(of: m[0], with: plain(v * 100 + (Double(m[2]) ?? 0)))
        }
        func size(_ w: String) -> Double { sizes.first { match(w, "^(\($0.0))$") != nil }?.1 ?? 1 }
        while let m = match(t, #"\b\#(n) ?(\#(names))\b"#), let v = Double(m[1]) {
            var whole = m[0], total = v * size(m[2]), last = size(m[2])
            // Smaller parts that follow belong to it.
            while let r = t.range(of: whole), let next = match(String(t[r.upperBound...]), #"^(?:,? and |,? )\#(n) ?(\#(names))\b"#), let x = Double(next[1]), size(next[2]) < last {
                total += x * size(next[2]); last = size(next[2]); whole += next[0]
            }
            guard total < 1e15 else { break }
            t = t.replacingOccurrences(of: whole, with: plain(total))
        }
        return t
    }

    static func split(_ t: String) -> String? {
        guard let m = match(t, #"\b(?:split|divide|share) (?:(?:the |a )?bill of )?\#(n) (?:between|among|amongst|with) (\d+)\b"#) ?? match(t, #"\b(?:split|divide|share) \#(n) (\d+) ways\b"#),
            let total = Double(m[1]), let people = Int(m[2]), people > 0, count(t) == 2
        else { return nil }
        return "That's \(Money.say(total / Double(people))) each."
    }

    static func loan(_ question: String) -> String? {
        var t = question, down = 0.0, downShare = 0.0
        // "a 500,000 house with 20% down"
        if let m = match(t, #"\b(?:with |and |after )?(?:an? )?(?:\#(n)(%?) (?:down|deposit)|deposit of \#(n)(%?))\b"#), let v = Double(m[1] + m[3]) {
            if m[2] + m[4] == "%" { downShare = v / 100 } else { down = v }
            t = t.replacingOccurrences(of: m[0], with: " ")
        }
        guard isSimple(t), match(t, #"\b(loan|mortgage|borrow|finance)\b"#) != nil, let rate = rate(t), let months = months(t) else { return nil }
        let extra = match(t, #"\b(?:extra \#(n)|\#(n) (?:extra|more))\b"#).flatMap { Double($0[1].isEmpty ? $0[2] : $0[1]) }
        // Anything it can't place means it hasn't understood the question, so it must not guess.
        let sums = amounts(t).filter { $0 != extra }
        if let m = match(t, #"\#(n) monthly"#), Double(m[1]) != extra { return nil }
        guard sums.count == 1, downShare < 1, let principal = sums.first.map({ $0 * (1 - downShare) - down }),
            let pay = Money.loanPayment(principal: principal, yearlyRate: rate, months: months)
        else { return nil }
        var out = (principal == sums[0] ? "The" : "Borrowing \(Money.say(principal)), the") + " payment is \(Money.say(pay)) a month, with \(Money.say(pay * Double(months) - principal)) interest in total."
        if let extra, let base = Money.payoff(principal: principal, yearlyRate: rate, payment: pay),
            let fast = Money.payoff(principal: principal, yearlyRate: rate, payment: pay + extra), base.months > fast.months
        {
            out += " Paying \(Money.say(extra)) extra clears it \(Money.span(base.months - fast.months)) early and saves \(Money.say(base.interest - fast.interest)) in interest."
        }
        return out
    }

    /// One rate, monthly amounts, no leftover fractions.
    static func isSimple(_ t: String) -> Bool {
        t.filter { $0 == "%" }.count <= 1 && match(t, #"\d/\d"#) == nil
            && match(t, #"\b(week|weekly|weeks|fortnight|fortnightly|daily|quarterly)\b|\b(a|per|each|every) day\b|\d (a|per|each|every) year"#) == nil
    }
    static func count(_ t: String) -> Int { t.split { !$0.isNumber && $0 != "." }.filter { $0.contains(where: \.isNumber) }.count }

    static func savings(_ t: String) -> String? {
        guard isSimple(t), match(t, #"\b(save|saving|savings|invest|investing|put away|set aside)\b"#) != nil, let months = months(t) else { return nil }
        let monthly = match(t, #"\#(n) monthly"#).flatMap { Double($0[1]) } ?? 0
        let start = match(t, #"\b(?:start(?:ing)? with|have|got|invest|put in) \#(n)(?! monthly|\d|%|\.)"#).flatMap { Double($0[1]) } ?? 0
        guard monthly + start > 0, amounts(t).sorted() == [monthly, start].filter({ $0 > 0 }).sorted(),
            let total = Money.savings(start: start, monthly: monthly, yearlyRate: rate(t) ?? 0, months: months)
        else { return nil }
        let paidIn = start + monthly * Double(months), growth = total - paidIn
        return "After \(Money.span(months)) you'd have \(Money.say(total))"
            + (growth > 0.005 ? ", of which \(Money.say(growth)) is growth." : ".")
    }

    static func percent(_ t: String) -> String? {
        guard count(t) == 2 else { return nil }
        if let m = match(t, #"\#(n)% of \#(n)"#), let p = Double(m[1]), let x = Double(m[2]) { return "That's \(Money.say(x * p / 100))." }
        if let m = match(t, #"\#(n)% (?:(tip|gst|vat|tax|service|service charge|discount) )?on (?:a |an |the )?(?:bill of |price of )?\#(n)"#), let p = Double(m[1]), let x = Double(m[3]) {
            let part = x * p / 100, off = m[2] == "discount"
            return "That's \(Money.say(part)), \(off ? "leaving" : "making") \(Money.say(off ? x - part : x + part))."
        }
        if let m = match(t, #"\#(n)% off (?:of )?\#(n)"#), let p = Double(m[1]), let x = Double(m[2]) { return "That's \(Money.say(x * (1 - p / 100)))." }
        if let m = match(t, #"add \#(n)% (?:(?:tip|gst|vat|tax|service|service charge) )?to (?:a |an |the )?\#(n)"#), let p = Double(m[1]), let x = Double(m[2]) { return "That's \(Money.say(x * (1 + p / 100)))." }
        if let m = match(t, #"\#(n) (plus|minus) \#(n)%"#), let x = Double(m[1]), let p = Double(m[3]) {
            return "That's \(Money.say(x * (1 + (m[2] == "plus" ? p : -p) / 100)))."
        }
        return nil
    }

    static func arithmetic(_ t: String) -> String? {
        // The whole question must be the sum, so "room 4 minus 2 chairs" stories are left alone.
        let q = #"^(?:what's |what is |whats |calculate |how much is )?\#(n) ?(plus|\+|minus|-|times|x|×|\*|multiplied by|divided by|over|/|÷) ?\#(n)\??\.?$"#
        // "45 plus 55 plus 20", or all times: where the order can't matter.
        for (ops, times) in [(#"(?:plus|\+|minus|-)"#, false), (#"(?:times|x|×|\*|multiplied by)"#, true)] {
            guard let m = match(t.trimmingCharacters(in: .whitespaces), #"^(?:what's |what is |whats |calculate |how much is )?(\d[\d.]*(?: ?\#(ops) ?\d[\d.]*){2,8})\??\.?$"#) else { continue }
            let numbers = m[1].split { !$0.isNumber && $0 != "." }.compactMap { Double($0) }
            let minus = m[1].split { $0.isNumber || $0 == "." || $0 == " " }.map { $0 == "minus" || $0 == "-" }
            guard let first = numbers.first, times || minus.count == numbers.count - 1 else { return nil }
            return "That's \(Money.number(times ? numbers.reduce(1, *) : zip(numbers.dropFirst(), minus).reduce(first) { $0 + ($1.1 ? -$1.0 : $1.0) }))."
        }
        guard let m = match(t.trimmingCharacters(in: .whitespaces), q), let a = Double(m[1]), let b = Double(m[3]) else { return nil }
        switch m[2] {
        case "plus", "+": return "That's \(Money.number(a + b))."
        case "minus", "-": return "That's \(Money.number(a - b))."
        case "divided by", "over", "/", "÷": return b == 0 ? "You can't divide by zero, I'm afraid." : "That's \(Money.number(a / b))."
        default: return "That's \(Money.number(a * b))."
        }
    }

    // MARK: Pieces

    static func rate(_ t: String) -> Double? { match(t, #"\#(n)%"#).flatMap { Double($0[1]) } }

    static func months(_ t: String) -> Int? {
        var total = 0.0
        if let y = match(t, #"\#(n)[ -]?years?\b"#), let v = Double(y[1]) { total += v * 12 }
        if let m = match(t, #"\#(n)[ -]?months?\b"#), let v = Double(m[1]) { total += v }
        return total >= 1 && total <= 1200 ? Int(total.rounded()) : nil
    }

    /// Numbers that are not a rate or a length of time.
    static func amounts(_ t: String) -> [Double] {
        let r = try? NSRegularExpression(pattern: #"\#(n)(?![\d.]*(?:%|[ -]?(?:years?|months?)\b))"#)
        return r?.matches(in: t, range: NSRange(t.startIndex..., in: t)).compactMap {
            Range($0.range(at: 1), in: t).flatMap { Double(t[$0]) }
        } ?? []
    }

    static func plain(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(v) }
}

func match(_ s: String, _ pattern: String, options: NSRegularExpression.Options = []) -> [String]? {
    guard let r = try? NSRegularExpression(pattern: pattern, options: options) else { assertionFailure("Bad pattern: \(pattern)"); return nil }
    return match(s, r)
}
func match(_ s: String, _ r: NSRegularExpression) -> [String]? {
    guard let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
    return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
}

func sub(_ s: String, _ pattern: String, _ with: String) -> String {
    assert((try? NSRegularExpression(pattern: pattern)) != nil, "Bad pattern: \(pattern)")
    return s.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
}
