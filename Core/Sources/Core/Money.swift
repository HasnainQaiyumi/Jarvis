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

    public static func say(_ x: Double) -> String {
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
        return split(t) ?? loan(t) ?? savings(t) ?? percent(t) ?? arithmetic(t)
    }

    static let n = #"(\d+(?:\.\d+)?)"#

    static func normalise(_ s: String) -> String {
        var t = s.lowercased()
        t = sub(t, #"(\d),(?=\d{3})"#, "$1")
        t = sub(t, #"[$£€]|\b(dollars?|pounds?|euros?|dirhams?|rupees?|aed|usd|gbp|inr)\b"#, "")
        t = sub(t, #"\bper ?cent\b"#, "%")
        t = sub(t, #"(\d)\s+%"#, "$1%")
        t = sub(t, #"\b(an?|per|each|every) month\b"#, "monthly")
        for (word, zeros) in [("k|thousand|grand", 1_000.0), ("m|million", 1_000_000.0)] {
            while let m = match(t, #"\b\#(n) ?(?:\#(word))\b"#), let v = Double(m[1]) {
                t = t.replacingOccurrences(of: m[0], with: plain(v * zeros))
            }
        }
        return sub(t, #"\s+"#, " ")
    }

    static func split(_ t: String) -> String? {
        guard let m = match(t, #"\b(?:split|divide|share) \#(n) (?:between|among|amongst|by|with) (\d+)\b"#),
            let total = Double(m[1]), let people = Int(m[2]), people > 0, t.contains("split") || t.contains("share")
        else { return nil }
        return "That's \(Money.say(total / Double(people))) each."
    }

    static func loan(_ t: String) -> String? {
        guard match(t, #"\b(loan|mortgage|borrow|finance)\b"#) != nil, let rate = rate(t), let months = months(t) else { return nil }
        let extra = match(t, #"\b(?:extra \#(n)|\#(n) (?:extra|more))\b"#).flatMap { Double($0[1].isEmpty ? $0[2] : $0[1]) }
        guard let principal = amounts(t).filter({ $0 != extra }).max(),
            let pay = Money.loanPayment(principal: principal, yearlyRate: rate, months: months)
        else { return nil }
        var out = "The payment is \(Money.say(pay)) a month, with \(Money.say(pay * Double(months) - principal)) interest in total."
        if let extra, let base = Money.payoff(principal: principal, yearlyRate: rate, payment: pay),
            let fast = Money.payoff(principal: principal, yearlyRate: rate, payment: pay + extra), base.months > fast.months
        {
            out += " Paying \(Money.say(extra)) extra clears it \(Money.span(base.months - fast.months)) early and saves \(Money.say(base.interest - fast.interest)) in interest."
        }
        return out
    }

    static func savings(_ t: String) -> String? {
        guard match(t, #"\b(save|saving|savings|invest|investing|put away|set aside)\b"#) != nil, let months = months(t) else { return nil }
        let monthly = match(t, #"\#(n) monthly"#).flatMap { Double($0[1]) } ?? 0
        let start = match(t, #"\b(?:start(?:ing)? with|already have|invest) \#(n)(?! monthly|\d|%|\.)"#).flatMap { Double($0[1]) } ?? 0
        guard monthly + start > 0,
            let total = Money.savings(start: start, monthly: monthly, yearlyRate: rate(t) ?? 0, months: months)
        else { return nil }
        let paidIn = start + monthly * Double(months), growth = total - paidIn
        return "After \(Money.span(months)) you'd have \(Money.say(total))"
            + (growth > 0.005 ? ", of which \(Money.say(growth)) is growth." : ".")
    }

    static func percent(_ t: String) -> String? {
        if let m = match(t, #"\#(n)% of \#(n)"#), let p = Double(m[1]), let x = Double(m[2]) { return "That's \(Money.say(x * p / 100))." }
        if let m = match(t, #"\#(n)% off (?:of )?\#(n)"#), let p = Double(m[1]), let x = Double(m[2]) { return "That's \(Money.say(x * (1 - p / 100)))." }
        if let m = match(t, #"add \#(n)% to \#(n)"#), let p = Double(m[1]), let x = Double(m[2]) { return "That's \(Money.say(x * (1 + p / 100)))." }
        if let m = match(t, #"\#(n) (plus|minus) \#(n)%"#), let x = Double(m[1]), let p = Double(m[3]) {
            return "That's \(Money.say(x * (1 + (m[2] == "plus" ? p : -p) / 100)))."
        }
        return nil
    }

    static func arithmetic(_ t: String) -> String? {
        // The whole question must be the sum, so "room 4 minus 2 chairs" stories are left alone.
        let q = #"^(?:what's |what is |whats |calculate |how much is )?\#(n) ?(plus|\+|minus|-|times|x|×|\*|multiplied by|divided by|over|/|÷) ?\#(n)\??\.?$"#
        guard let m = match(t.trimmingCharacters(in: .whitespaces), q), let a = Double(m[1]), let b = Double(m[3]) else { return nil }
        switch m[2] {
        case "plus", "+": return "That's \(Money.say(a + b))."
        case "minus", "-": return "That's \(Money.say(a - b))."
        case "divided by", "over", "/", "÷": return b == 0 ? "You can't divide by zero, I'm afraid." : "That's \(Money.say(a / b))."
        default: return "That's \(Money.say(a * b))."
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
    guard let r = try? NSRegularExpression(pattern: pattern, options: options),
        let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))
    else { return nil }
    return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
}

func sub(_ s: String, _ pattern: String, _ with: String) -> String {
    s.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
}
