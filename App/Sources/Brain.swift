import Core
import Foundation
import FoundationModels
import NaturalLanguage

struct LoanTool: Tool {
    let name = "loan"
    let description = "Exact loan or mortgage payment and total interest."
    @Generable struct Arguments {
        @Guide(description: "Amount borrowed") let amount: Double
        @Guide(description: "Yearly interest rate in percent") let yearlyRate: Double
        @Guide(description: "Length in months") let months: Int
    }
    func call(arguments a: Arguments) async throws -> String {
        guard let pay = Money.loanPayment(principal: a.amount, yearlyRate: a.yearlyRate, months: a.months) else { return "Those figures don't work." }
        return "Monthly \(Money.say(pay)), total interest \(Money.say(pay * Double(a.months) - a.amount))"
    }
}

struct SavingsTool: Tool {
    let name = "savings"
    let description = "Exact future value of regular saving or investing."
    @Generable struct Arguments {
        @Guide(description: "Amount already saved, 0 if none") let start: Double
        @Guide(description: "Amount added every month") let monthly: Double
        @Guide(description: "Yearly growth in percent") let yearlyRate: Double
        @Guide(description: "Length in months") let months: Int
    }
    func call(arguments a: Arguments) async throws -> String {
        guard let v = Money.savings(start: a.start, monthly: a.monthly, yearlyRate: a.yearlyRate, months: a.months) else { return "Those figures don't work." }
        return "Final value \(Money.say(v))"
    }
}

struct SumTool: Tool {
    let name = "sum"
    let description = "Exact arithmetic on two numbers."
    @Generable enum Operation { case add, subtract, multiply, divide }
    @Generable struct Arguments { let a: Double; let operation: Operation; let b: Double }
    func call(arguments x: Arguments) async throws -> String {
        switch x.operation {
        case .add: Money.full(x.a + x.b)
        case .subtract: Money.full(x.a - x.b)
        case .multiply: Money.full(x.a * x.b)
        case .divide: x.b == 0 ? "Cannot divide by zero" : Money.full(x.a / x.b)
        }
    }
}

/// Words close in meaning, from the dictionary built into iOS, so "vehicle" finds "car".
enum Thesaurus {
    static func related(to text: String) -> Set<String> {
        guard let words = NLEmbedding.wordEmbedding(for: .english) else { return [] }
        var out = Set<String>()
        for w in text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init) where w.count > 3 {
            for (near, distance) in words.neighbors(for: w, maximumCount: 6) where distance < 0.95 { out.insert(near) }
        }
        return out
    }
}

/// Thinks on the phone, with no internet.
struct Brain {
    static var problem: String? {
        switch SystemLanguageModel.default.availability {
        case .available: nil
        case .unavailable(.appleIntelligenceNotEnabled): "Turn on Apple Intelligence in Settings so I can think offline."
        case .unavailable(.modelNotReady): "The offline model is still downloading. Leave the phone on Wi-Fi and power for a while."
        case .unavailable: "The offline model isn't available on this iPhone."
        }
    }

    func think(_ request: String, memories: [Recollection], recent: [Note]) async -> String {
        // Without the thinking model it can still find and read out what was said.
        let said = memories.first.map { "You said: \($0.text)" }
        if let problem = Self.problem { return said ?? problem }
        for size in [7_000, 2_500] {
            let session = LanguageModelSession(tools: [LoanTool(), SavingsTool(), SumTool()], instructions: Character.instructions)
            do {
                let prompt = Prompt.build(request: request, memories: memories, recent: recent, limit: size)
                return try await session.respond(to: prompt).content
            } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
                continue  // try again with fewer memories
            } catch LanguageModelSession.GenerationError.guardrailViolation {
                return said ?? "That one I'm not able to help with offline."
            } catch LanguageModelSession.GenerationError.rateLimited {
                // Only happens with the app in the background.
                return said ?? "iOS won't let me think any more with the screen off. Open me and ask again."
            } catch {
                Store.log("brain error: \(error.localizedDescription)")
                return said ?? "I lost my train of thought. Would you ask me again?"
            }
        }
        return said ?? "That's rather a lot at once. Could you ask it more simply?"
    }
}

/// Asks Claude. Sends the question and nothing else: no memories, names or past conversations.
struct OnlineBrain {
    var network = URLSession.shared

    func ask(_ question: String, key: String) async throws -> String {
        var paused: [Data] = []
        for _ in 0..<3 {
            var request = URLRequest(url: Claude.endpoint, timeoutInterval: 60)
            request.httpMethod = "POST"
            Claude.headers(key: key).forEach { request.setValue($1, forHTTPHeaderField: $0) }
            request.httpBody = try Claude.body(question: question, pausedContent: paused)
            let (data, response) = try await network.data(for: request)
            switch try Claude.read(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0) {
            case .text(let answer): return answer
            case .declined: return "I asked, and was politely refused."
            case .paused(let content): paused.append(content)
            }
        }
        return "That search is taking too long. Try a narrower question."
    }

    static func explain(_ error: Error) -> String {
        switch error {
        case Claude.Failure.badKey: "Claude didn't accept the key in Settings."
        case Claude.Failure.busy: "Claude is busy just now. Try again in a minute."
        case is URLError: "I can't reach the internet at the moment, and I'd need it for that."
        default: "Something went wrong online."
        }
    }
}
