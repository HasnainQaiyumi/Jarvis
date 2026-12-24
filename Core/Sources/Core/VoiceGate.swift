import Foundation

/// The owner's voiceprint. A filter against other people's voices, not a security lock:
/// a good recording could pass, which is why private screens also need Face ID.
public struct VoiceGate: Codable, Sendable, Equatable {
    public let print: [Float]
    public var threshold: Float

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
        return Self.cosine(u, print)
    }

    /// The owner's choice in Settings: above zero is stricter, below is more forgiving.
    public func adjusted(by amount: Float) -> VoiceGate {
        var g = self
        g.threshold = min(0.75, max(0.42, threshold + amount))
        return g
    }

    /// Looser check for note mode, which the owner has started: only drops voices that are clearly not theirs,
    /// so a mumbled detail is not lost.
    public func mayBeOwner(_ embedding: [Float], seconds: Double = 10) -> Bool {
        score(embedding) >= min(threshold - 0.1, bar(seconds))
    }

    public func isOwner(_ embedding: [Float], seconds: Double = 10) -> Bool { score(embedding) >= bar(seconds) }

    /// A second of speech says less about a voice than three, so even the owner scores lower on "Yes, go ahead".
    /// Measured on eight voices: at these marks the owner always passed and about 1 stranger in 40 did.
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
