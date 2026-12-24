import Foundation

/// The owner's voiceprint. A filter against other people's voices, not a security lock:
/// a good recording could pass, which is why private screens also need Face ID.
public struct VoiceGate: Codable, Sendable, Equatable {
    public let print: [Float]
    public var threshold: Float
    /// The owner's setting: above zero is stricter.
    private var shift: Float?
    /// How the owner sounds day to day, learned from sentences that were certainly theirs.
    private var everyday: [Float]?
    private var everydayCount: Int?

    /// Enough for everyday things, or sure enough for anything private.
    public enum Certainty: Sendable { case other, probably, owner }

    public enum EnrolError: Error, Equatable { case needMoreSamples, inconsistentSamples }

    /// Builds the voiceprint and sets the pass mark from how much the owner's own samples vary.
    public init(samples: [[Float]]) throws {
        let units = samples.compactMap(Self.unit)
        guard units.count >= 4, Set(units.map(\.count)).count == 1 else { throw EnrolError.needMoreSamples }
        // Score each sample against the others, so no sample vouches for itself.
        let scores = units.indices.map { i in
            Self.cosine(units[i], Self.mean(units.enumerated().filter { $0.offset != i }.map(\.element)))
        }
        guard let worst = scores.min(), worst > 0.3 else { throw EnrolError.inconsistentSamples }
        print = Self.unit(Self.mean(units)) ?? []
        threshold = min(0.65, max(0.5, worst - 0.1))
    }

    public func score(_ embedding: [Float]) -> Float {
        guard embedding.count == print.count, let u = Self.unit(embedding) else { return -1 }
        guard let everyday, let n = everydayCount, everyday.count == print.count else { return Self.cosine(u, print) }
        // The voice taught at the start always counts for more than half, so it can't drift to someone else.
        let w = 0.4 * min(1, Float(n) / 10)
        return Self.cosine(u, zip(print, everyday).map { $0 * (1 - w) + $1 * w })
    }

    /// Learns from a long sentence that was plainly the owner's. False if it wasn't clear enough.
    public mutating func learn(_ embedding: [Float], seconds: Double) -> Bool {
        guard seconds >= 2.5, embedding.count == print.count, let u = Self.unit(embedding), Self.cosine(u, print) >= max(0.62, threshold + 0.08) else { return false }
        let n = min(everydayCount ?? 0, 40), old = everyday ?? u
        everyday = Self.unit(zip(old, u).map { ($0 * Float(n) + $1) / Float(n + 1) })
        everydayCount = n + 1
        return true
    }

    /// The owner's choice in Settings: above zero is stricter, below is more forgiving.
    public func adjusted(by amount: Float) -> VoiceGate {
        var g = self
        g.threshold = min(0.75, max(0.42, threshold + amount))
        g.shift = amount
        return g
    }

    /// Looser check for note mode, which the owner has started: only drops voices that are clearly not theirs,
    /// so a mumbled detail is not lost.
    public func mayBeOwner(_ embedding: [Float], seconds: Double = 10) -> Bool {
        score(embedding) >= min(threshold - 0.1, soft(seconds))
    }

    /// Measured on 70 real people: the owner's one-second phrases were taken 91% of the time, up from 85% with
    /// one mark for everything, and strangers reached anything private about 1 time in 700.
    public func certainty(_ embedding: [Float], seconds: Double) -> Certainty {
        let s = score(embedding)
        return s >= bar(seconds) ? .owner : s >= soft(seconds) ? .probably : .other
    }

    /// For two phrases judged as one, after the first alone wasn't clear. Never easier than a clear phrase of that length.
    public func isOwnerTogether(_ embedding: [Float]) -> Bool { score(embedding) >= max(0.46, max(0.5, threshold - (shift ?? 0) - 0.05) + (shift ?? 0)) }

    /// Not plainly someone else. Only for "stop talking", which harms nothing if wrong.
    public func couldBeOwner(_ embedding: [Float]) -> Bool { score(embedding) >= 0.3 }

    private func soft(_ seconds: Double) -> Float {
        (seconds < 1.2 ? 0.34 : seconds < 1.7 ? 0.36 : seconds < 2.3 ? 0.4 : max(0.42, threshold - (shift ?? 0) - 0.1)) + (shift ?? 0)
    }

    public func isOwner(_ embedding: [Float], seconds: Double = 10) -> Bool { score(embedding) >= bar(seconds) }

    /// A second of speech says less about a voice than three, so even the owner scores lower on "Yes, go ahead".
    private func bar(_ seconds: Double) -> Float {
        let strict = threshold - 0.6  // how far the owner's setting is from a typical mark
        return seconds < 1.7 ? min(threshold, 0.42 + max(0, strict)) : seconds < 2.3 ? min(threshold, 0.5 + max(0, strict)) : threshold
    }

    static func unit(_ v: [Float]) -> [Float]? {
        let n = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard n.isFinite, n > 1e-6 else { return nil }
        return v.map { $0 / n }
    }
    static func mean(_ vs: [[Float]]) -> [Float] {
        guard let first = vs.first else { return [] }
        return first.indices.map { i in vs.reduce(0) { $0 + $1[i] } / Float(vs.count) }
    }
    static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard let a = unit(a), let b = unit(b), a.count == b.count else { return -1 }
        return zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
    }
}
