import Foundation
import MLX
import MLXLMCommon

/// The model's state after reading the fixed part of a prompt. Made and copied
/// only while the model is held (`ModelContainer.perform`).
final class WarmPrompt: @unchecked Sendable {
    let prompt: CleanupPrompt
    let tokens: [Int]
    /// What follows the message, when message and rest can be put together from
    /// parts. Nil when that would not give the same tokens as the whole.
    let tail: [Int]?
    let cache: [KVCache]
    let state: LMOutput.State?

    init(prompt: CleanupPrompt, tokens: [Int], tail: [Int]?, cache: [KVCache], state: LMOutput.State?) {
        self.prompt = prompt
        self.tokens = tokens
        self.tail = tail
        self.cache = cache
        self.state = state
    }
}

struct CleanupWriting: Codable, Sendable {
    var text: String
    /// The model had more to write than it was allowed to.
    var isCutOff: Bool
    /// Words of the prompt that did not have to be read again.
    var warmTokens = 0
    var seconds = 0.0
    /// Of these, until the model began, and until it had read the text. For the timing.
    var preparing: Double?
    var reading: Double?
}

/// Runs the cleanup model on one message after a fixed prompt. Only within a
/// turn (`ModelTurn`), and it returns only when the model has stopped.
enum CleanupWriter {
    private static func tokens(_ prompt: CleanupPrompt, _ message: String, _ context: ModelContext) async throws -> [Int] {
        if prompt.isBare { return context.tokenizer.encode(text: message) }
        var chat: [Chat.Message] = [.system(prompt.instructions)]
        for example in prompt.examples {
            chat.append(.user(CleanupPrompt.list(example.dictionary) + CleanupPrompt.wrap(example.said)))
            chat.append(.assistant(example.wanted))
        }
        chat.append(.user(message))
        let input = try await context.processor.prepare(input: UserInput(chat: chat, additionalContext: ["enable_thinking": false]))
        return input.text.tokens.flattened().asArray(Int.self)
    }

    /// Reads the fixed part, which is whatever two different messages have in common.
    static func warm(_ prompt: CleanupPrompt, in container: ModelContainer) async throws -> WarmPrompt {
        try await container.perform { context in
            let a = try await tokens(prompt, "alpha", context), b = try await tokens(prompt, "<beta>", context)
            let shared = Array(zip(a, b).prefix { $0 == $1 }.map(\.0))
            let end = Array(zip(a.dropFirst(shared.count).reversed(), b.dropFirst(shared.count).reversed()).prefix { $0 == $1 }.map(\.0).reversed())
            // Proven on texts with everything that meets the edges: signs, breaks, letters of other languages.
            var isSame = true
            for sample in ["Hello.", "<note>One</note>\n<dictionary>\nKedi\n</dictionary>\n<transcript>\n um so 5 p.m. \u{e9}t\u{e9} -- \"x\"\n</transcript>", "<transcript>\na\n\nb\n</transcript>", "text: a\nout:"] {
                let whole = try await tokens(prompt, sample, context)
                if whole != shared + context.tokenizer.encode(text: sample, addSpecialTokens: false) + end { isSame = false }
            }
            let cache = try context.model.newCache(parameters: nil)
            let iterator = try TokenIterator(
                input: LMInput(tokens: MLXArray(shared)), model: context.model, cache: cache, parameters: GenerateParameters(maxTokens: 1, temperature: 0))
            eval(cache.flatMap { $0.state })
            return WarmPrompt(prompt: prompt, tokens: shared, tail: isSame ? end : nil, cache: cache, state: iterator.state)
        }
    }

    static func write(
        _ prompt: CleanupPrompt, message: String, maxTokens: Int, warm: WarmPrompt?, in container: ModelContainer,
        onText: (@Sendable (String) async -> Void)? = nil
    ) async throws -> CleanupWriting {
        try await container.perform { context in
            let began = Date()
            // The examples are as long as many dictations: with a warm prompt only the message is new.
            var all: [Int]
            if let warm, warm.prompt == prompt, let tail = warm.tail {
                all = warm.tokens + context.tokenizer.encode(text: message, addSpecialTokens: false) + tail
            } else {
                all = try await tokens(prompt, message, context)
            }
            var (cache, state): ([KVCache]?, LMOutput.State?) = (nil, nil)
            var used = 0
            if let warm, warm.prompt == prompt, all.count > warm.tokens.count, all.starts(with: warm.tokens) {
                cache = warm.cache.map { $0.copy() }
                state = warm.state
                used = warm.tokens.count
                all.removeFirst(used)
            }
            var result = CleanupWriting(text: "", isCutOff: false, warmTokens: used)
            result.preparing = Date().timeIntervalSince(began)
            let input = LMInput(tokens: MLXArray(all))
            let iterator = try TokenIterator(
                input: input, model: context.model, cache: cache, state: state, parameters: GenerateParameters(maxTokens: maxTokens, temperature: 0))
            let (stream, task) = generateTask(
                promptTokenCount: all.count, modelConfiguration: context.configuration, tokenizer: context.tokenizer, iterator: iterator)
            for await part in stream {
                if Task.isCancelled { break }
                switch part {
                case .chunk(let text):
                    if result.reading == nil { result.reading = Date().timeIntervalSince(began) }
                    result.text += text
                    await onText?(text)
                case .info(let info): if case .length = info.stopReason { result.isCutOff = true }
                default: break
                }
            }
            // The model may be in the middle of a word. The turn is over when it has stopped.
            if Task.isCancelled { task.cancel() }
            await task.value
            try Task.checkCancellation()
            return result
        }
    }
}
