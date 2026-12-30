import Foundation

/// Mistakes an independent reading of 4.1 found in learning from sent mail,
/// each by the number it had there. A mail laid out wrongly is worse than one
/// left alone. Everybody in here is made up.
@MainActor
enum MailReviewTests {
    static func run(_ folder: URL, _ check: SafetyTests.Check) async {
        greetings(check)
        languages(check)
        files(folder, check)
        await signing(folder, check)
    }

    private static let own: Set<String> = ["nora", "abara"]
    private static func flat(_ text: String) -> String { text.replacingOccurrences(of: "\n", with: "/") }

    private static func greetings(_ check: SafetyTests.Check) {
        let nora = MailSample.nora.habits
        // V29: who else is named may be greeted too, or be what the sentence is about.
        let alone = [
            "Hi Tom, Sarah, Mike and I will be there at five.", "Hi Tom, Monday, Tuesday and Wednesday are fine.", "Hi Tom, Kasia, our designer, will join us on Friday.",
            "Hi Tom, Sarah and Mike, our designers, will join us.", "Hi Tom, Sarah, can you both come?", "Hi Tom, Priyanka and Leif, the report is ready.", "Hi Tom, Mary Poole, the vet, called.",
            "Hi Tom, Dr. Weber, the vet, called.", "Hi Tom, Chicago, Boston and Denver are booked.",
            "Cara Jones, who runs the shop, called this morning.", "Cher, the singer, is in town.", "Dag Olsen, our driver, is ill.", "Caro Lind, please call her back.", "Hello Kitty, the bag, is sold out.",
            "Dear God, what a day.", "Hello Fresh, our supplier, raised its prices.", "Hey Jude, which we sang twice, went well.",
        ]
        for said in alone {
            let got = nora.apply(to: said, own: own)
            check("V29: not clearly a greeting, left alone: \(said.prefix(40))", got == said, flat(got))
        }
        let clear = [
            ("Hi Tom, Sarah and I will be there at five.", "Hi Tom,\n\nSarah and I will be there at five."), ("Hi Tom and Sarah, the boat is here.", "Hi Tom and Sarah,\n\nThe boat is here."),
            ("Hi Tom, however late it is, call me.", "Hi Tom,\n\nHowever late it is, call me."), ("Hi Tom, Priyanka and Leif,\nthe report is ready.", "Hi Tom, Priyanka and Leif,\n\nThe report is ready."),
            ("Hi Tom,\n\nSarah, Mike and I will be there.", "Hi Tom,\n\nSarah, Mike and I will be there."), ("Hi Tom, the pump leaks again, so please come.", "Hi Tom,\n\nThe pump leaks again, so please come."), ("Hi Tom, the chairs arrived this morning, thank you.", "Hi Tom,\n\nThe chairs arrived this morning, thank you."), ("Hi Tom, Sarah here, just checking.", "Hi Tom,\n\nSarah here, just checking."), ("Hi Tom, yes, that works.", "Hi Tom,\n\nYes, that works."), ("Dear all, the boat is here.", "Dear all,\n\nThe boat is here."),
        ]
        for (said, wanted) in clear {
            let got = nora.apply(to: said, own: own)
            check("V29: a clear greeting still gets its line: \(flat(said).prefix(40))", got == wanted, flat(got))
        }
        check("V29: a greeting of another language counts in that language", MailWords.greeting(in: "Cara Marta, grazie mille per la torta, era molto buona. A presto!")?.who == "Marta", "")
        for said in ["The boat is here. Thanks, Nora and Tom.", "Ask them both. Best Nora ever.", "Dear Tom and family, the boat is here.", "Hey, Tom, can you come?", "Morning coffee with Tom, Sarah and Mike was nice."] {
            let got = nora.apply(to: said, own: own)
            check("V29: not clearly the owner\u{2019}s way, left alone: \(said.prefix(34))", got == said, flat(got))
        }
        // V33: one line stays one line.
        for style in [nora, MailSample.jo.habits] {
            for said in ["Yes, that works for me. Thanks!", "Got it. Thanks.", "The boat is here. Best."] {
                let got = style.apply(to: said, own: own)
                check("V33: a reply in one line stays one: \(said)", !got.contains("\n"), flat(got))
            }
        }
        // V37: two people are one subject.
        for said in ["Sarah and I will be there at five.", "My brother and I have been sick.", "You and they are right.", "Tom, Sarah, and I will be there."] {
            let got = MailForms.short(said)
            check("V37: \u{201C}\(said)\u{201D} keeps its length", got == said, got)
        }
        check("V37: a thought of its own is still shortened", MailForms.short("I will call, but I am late.") == "I\u{2019}ll call, but I\u{2019}m late.", MailForms.short("I will call, but I am late."))
    }

    private static func languages(_ check: SafetyTests.Check) {
        // V41.
        for said in ["Hola Marta, la torta estaba muy buena. ¡Muchas gracias!", "¡Hola Marta! ¡Qué bien! Nos vemos."] {
            let got = MailHabits(noExclamation: true).apply(to: said, own: own)
            check("V41: an opening mark keeps its partner: \(said.prefix(20))", got == said, got)
        }
    }

    private static func files(_ folder: URL, _ check: SafetyTests.Check) {
        // V34.
        let place = folder.appendingPathComponent("several", isDirectory: true)
        try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        func file(_ name: String) -> URL {
            let url = place.appendingPathComponent(name)
            try? Data("From a@b Mon Jan 05 10:00:00 2026\nFrom: \(name.filter(\.isLetter))@b.example\nSubject: x\n\nHello\n".utf8).write(to: url)
            return url
        }
        let sent = ["Sent.mbox", "Sent 2.mbox", "Sent (1).mbox", "Sent-2.mbox", "Old sent mail.mbox"].map(file)
        let other = file("Inbox.mbox")
        check("V34: every mailbox chosen by hand is read", (try? MailFile.find(sent + [other]))?.places.count == 6, "\((try? MailFile.find(sent + [other]))?.places.count ?? 0)")
        check("V34: in a folder every sent mailbox is, and no inbox", (try? MailFile.find([place]))?.places.count == 5, "\((try? MailFile.find([place]))?.places.count ?? 0)")
    }

    // MARK: How somebody signs

    /// A made-up mailbox: `ending` is what stands under each mail.
    static func learn(_ name: String, _ folder: URL, count: Int = 100, from: String = "Nicholas Abara", ending: (Int) -> String) async -> MailMiner.Findings? {
        let verbs = ["looked at", "moved", "painted", "sold", "ordered", "measured", "forgot", "cleaned", "found", "packed", "counted"]
        let things = ["the ladder", "two chairs", "a lamp", "the red box", "some rope", "the old map", "seven plates", "our tent", "the blue door", "a mirror", "the piano", "his bicycle", "her suitcase"]
        let tails = ["on Monday", "before lunch", "near the lake", "without help", "in the rain", "for a neighbor", "after the call", "by accident", "at the station", "behind the barn", "with Leif", "last week", "in the attic", "under the stairs", "twice", "again", "too early"]
        var text = ""
        for index in 0..<count {
            let one = "They \(verbs[index % 11]) \(things[index % 13]) \(tails[index % 17]). Then somebody \(verbs[(index * 3 + 5) % 11]) \(things[(index * 5 + 2) % 13]) \(tails[(index * 7 + 3) % 17])."
            let day = String(format: "%02d", index % 28 + 1)
            text += "From a@b Mon Jan \(day) 10:00:00 2026\nFrom: \(from) <nick@fennwick.example>\nTo: Tom Reed <tom@reed.example>\nSubject: plan \(index)\nDate: \(index % 28 + 1) Jan 2026 10:00:00 +0000\nMessage-ID: <\(name)\(index)@b>\n\nHi Tom,\n\n\(one)\(ending(index))\n\n"
        }
        let url = folder.appendingPathComponent(name + ".mbox")
        do {
            try Data(text.utf8).write(to: url)
            let found = try MailFile.find([url])
            let read = try MailMiner.read(found, senders: MailMiner.senders(found).filter(\.isLikely))
            return await MailMiner.find(read, existing: [])
        } catch { return nil }
    }

    private static func signing(_ folder: URL, _ check: SafetyTests.Check) async {
        // V30.
        let loud = await learn("loud", folder, from: "Nora Abara") { $0 % 3 == 0 ? "" : "\n\nThanks!" }
        check("V30: who thanks with a mark has marks", loud != nil && loud?.style.noExclamation == nil, "\(loud?.habits.map(\.why) ?? [])")
        // V31.
        let two = await learn("two", folder, from: "Nora Abara") { $0 % 10 < 6 ? "\n\nThanks!" : $0 % 10 < 9 ? "\n\nBest,\nNora" : "" }
        check("V31: endings without a name say nothing about those with one", two?.style.signOff == .init(phrase: "Best", mark: ",", nameBelow: true), "\(String(describing: two?.style.signOff))")
        let kind = two?.style.apply(to: "Hi Tom, the boat is here. Kind regards, Nora.", own: own) ?? ""
        check("V31: so nobody gets \u{201C}Kind regards!\u{201D}", kind == "Hi Tom,\n\nThe boat is here.\n\nKind regards,\nNora", flat(kind))
        // V32.
        let nick = await learn("nick", folder) { _ in "\n\nThanks,\nNick" }
        check("V32: a short name is known", nick?.own.contains("nick") == true && nick?.style.signOff == .init(phrase: "Thanks", mark: ",", nameBelow: true), "\(nick?.own ?? []) \(String(describing: nick?.style.signOff))")
        check("V32: and makes no paragraphs", nick != nil && nick?.style.paragraph == nil, "\(nick?.habits.map(\.why) ?? [])")
        let set = nick?.style.apply(to: "Hi Tom, the boat is here. Thanks, Nick.", own: nick?.own ?? []) ?? ""
        check("V32: a dictated one is laid out", set == "Hi Tom,\n\nThe boat is here.\n\nThanks,\nNick", flat(set))
        let reader = await learn("reader", folder, from: "Nora Abara") { _ in "\n\nThanks,\nTom" }
        check("V32: thanking Tom does not make the owner Tom", reader?.own.contains("tom") == false && reader?.style.signOff == nil, "\(reader?.own ?? [])")
        // Mixed habits are none.
        let mixed = await learn("mixed", folder, from: "Nora Abara") { $0 % 10 < 7 ? "\n\nThanks,\nNora" : "\n\nThanks, Nora" }
        check("V31: a sign-off set both ways is no habit", mixed != nil && mixed?.style.signOff == nil, "\(String(describing: mixed?.style.signOff))")
        // V33: endings right behind the last sentence.
        let behind = await learn("behind", folder, from: "Nora Abara") { $0 % 3 == 0 ? "" : " Thanks!" }
        check("V33: an ending without a name is no line of its own", behind != nil && behind?.style.signOff == nil, "\(behind?.habits.map(\.line) ?? [])")
    }
}
