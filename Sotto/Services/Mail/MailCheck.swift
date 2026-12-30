import Foundation

/// After learning, when the owner asks for it: a few made-up mails go through
/// the real cleanup, without and with what was learned, for the owner to judge.
@MainActor
enum MailCheck {
    struct Result: Equatable {
        struct One: Equatable, Identifiable {
            var before: String
            var after: String
            var id: String { before }
        }
        var mails: [One] = []
    }

    /// Made up, with everything a habit can be about.
    static let said = [
        "Hi Tom, the chairs arrived this morning, thank you! Two of them are, um, a little scratched. I don't think anybody will notice. Can you send me the bill? I'll pay it tomorrow. Thanks, NAME.",
        "Hello Anna, I can't come on Tuesday. Wednesday after lunch is fine. Thanks, NAME.",
        "Hey Ben, we need three things for Saturday. First, paper cups. Second, a long table. Third, ice. Thanks, NAME.",
        "Dear Ms. Miller, I am writing about the garden fence. The gate does not close any more. Could somebody look at it this week? We are at home every morning. Best regards, NAME.",
        "The new lamp is great! It is much brighter than the old one. I put it next to the door. The old one is in the, uh, in the cellar.",
    ]

    static func run(_ tools: DictationTools) async -> Result {
        let mail = tools.store.personal.mail
        let name = mail.signs ?? mail.own.first.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "Alex"
        var result = Result()
        for (index, text) in said.enumerated() {
            guard !Task.isCancelled else { break }
            var draft = Draft(id: "mail-check-\(index)")
            draft.heard = text.replacingOccurrences(of: "NAME", with: name)
            draft.context.appKind = .mail
            draft.context.profile = AppGroup.mail.start
            // The learned way runs last, so one cleanup gives both texts.
            let before = await CleanupStep.run(draft, tools).text
            let after = MailStep.run(before, draft, tools)
            result.mails.append(.init(before: before, after: after))
        }
        return result
    }
}
