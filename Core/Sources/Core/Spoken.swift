import Foundation

/// Turns written answers into text that sounds right aloud.
public enum Spoken {
    public static func text(_ s: String) -> String {
        var out = s
        let money: [(String, String, String)] = [("£", "pounds", "pence"), (#"\$"#, "dollars", "cents"), ("€", "euros", "cents")]
        for (sign, big, small) in money {
            out = sub(out, sign + #"([\d,]*\d(?:\.\d+)?) ?(hundred|thousand|million|billion|trillion|lakh|crore)\b"#, "$1 $2 \(big)")
            out = sub(out, sign + #"1(?![\d,.])|\#(sign)1(?=\.(?!\d))"#, "1 \(big.dropLast())")
            out = sub(out, sign + #"([\d,]*\d)\.00\b"#, "$1 \(big)")
            out = sub(out, sign + #"([\d,]*\d)\.0(\d)\b"#, "$1 \(big) and $2 \(small)")
            out = sub(out, sign + #"([\d,]*\d)\.(\d\d)\b"#, "$1 \(big) and $2 \(small)")
            out = sub(out, sign + #"([\d,]*\d)( (?:million|billion|thousand))?"#, "$1$2 \(big)")
        }
        out = sub(out, #"\b(\d{1,2}):00\b"#, "$1")
        out = sub(out, #"\b(\d{1,2}):0(\d)\b"#, "$1 oh $2")
        out = sub(out, #"\b(\d{1,2}):(\d\d)\b"#, "$1 $2")
        out = sub(out, #"(\d) ?%"#, "$1 percent")
        out = sub(out, #"(-?\d) ?°C\b"#, "$1 degrees"); out = sub(out, #" & "#, " and ")
        out = sub(out, #"\be\.g\.,?"#, "for example"); out = sub(out, #"\bi\.e\.,?"#, "that is")
        // Each line of a list is its own sentence.
        out = sub(out, #"(?m)(?<=[^\s.!?:;,])[ \t]*\n+\s*(?:[-•*] +)?"#, ". "); out = sub(out, #"(?m)^\s*[-•*] +"#, "")
        return sub(out, #"[*_#`]"#, "")
    }

    /// Whole sentences, so the first can be spoken while the rest are prepared.
    public static func sentences(_ s: String) -> [String] {
        var out: [String] = []
        var rest = s[...]
        while let r = rest.range(of: #"(?<!\b(?:Mr|Mrs|Ms|Dr|St|Prof|No|vs))[.!?]["”']?\s+(?=[A-Z“"])"#, options: .regularExpression) {
            let piece = rest[..<r.upperBound].trimmingCharacters(in: .whitespacesAndNewlines)
            // Very short pieces sound clipped on their own, so they join the next one.
            if let last = out.last, last.count < 25 { out[out.count - 1] = last + " " + piece } else { out.append(piece) }
            rest = rest[r.upperBound...]
        }
        let tail = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { if let last = out.last, last.count < 25 { out[out.count - 1] = last + " " + tail } else { out.append(tail) } }
        return out
    }
}
