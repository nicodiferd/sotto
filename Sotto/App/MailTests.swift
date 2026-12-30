import Foundation
import SwiftUI

/// `--selftest --only mail`. Learning from sent mail, on made-up mailboxes:
/// what has to be found, and what must never be.
@MainActor
enum MailTests {
    static func run(_ model: AppModel, check: SafetyTests.Check) async {
        parts(check)
        reading(check)
        privacy(check)
        habits(check)
        let folder = Paths.root.appendingPathComponent("mail", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        files(folder, check)
        broken(folder, check)
        for person in MailSample.people { await mailbox(person, folder, check) }
        await keeping(model, folder, check)
        await inUse(model, check)
        await MailReviewTests.run(folder, check)
    }

    // MARK: One mail

    private static func parts(_ check: SafetyTests.Check) {
        let list = MailMessage.addresses(#""Nowak, Kasia" <Kasia@Example.com>, tom@example.com (Tom Reed), =?utf-8?B?SsO8cmdlbg==?= =?utf-8?Q?_K=C3=B6hler?= <j@example.com>, Friends: a@b.example, c@d.example;"#)
        check("addresses are read with their names", list.map(\.name) == ["Nowak, Kasia", "Tom Reed", "Jürgen Köhler", "", ""] && list.map(\.email) == ["kasia@example.com", "tom@example.com", "j@example.com", "a@b.example", "c@d.example"], "\(list)")
        check("a letter cut in two between two words of a heading is put together", MailMessage.decoded("=?utf-8?B?w?= =?utf-8?B?vA==?=").count <= 3 && MailMessage.decoded("=?UTF-8?Q?J=C3?= =?UTF-8?Q?=BCrgen?=") == "Jürgen", "")
        check("dates are read", MailMessage.date("Tue, 6 Jan 2026 09:14:00 +0100 (CET)") == Date(timeIntervalSince1970: 1_767_687_240) && MailMessage.date("6 Jan 2026 09:14 +0100") != nil, "")
        for (charset, encoding) in [("iso-8859-1", String.Encoding.isoLatin1), ("windows-1252", .windowsCP1252), ("iso-8859-2", .isoLatin2), ("utf-8", .utf8), ("iso-2022-jp", .iso2022JP), ("koi8-r", String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.KOI8_R.rawValue))))] {
            let text = ["iso-2022-jp": "明日の会議", "koi8-r": "Привет, Анна", "iso-8859-2": "Dzień dobry, Łukasz"][charset] ?? "Grüße, façade"
            check("text in \(charset) is read", text.data(using: encoding).map { MailMessage.string($0, charset) } == text, "")
        }
        let people = ["Nowak, Katarzyna (Berlin)": "Katarzyna Nowak", "KATARZYNA NOWAK": "Katarzyna Nowak", "Dr. Faisal Qureshi": "Faisal Qureshi", "Tom Reed, PhD": "Tom Reed", "Acme Support": nil, "kasia@example.com": nil,
            "Anna via Trello": "Anna", "jean-luc moreau": "Jean-Luc Moreau", "Siobhán O'Dálaigh": "Siobhán O'Dálaigh", "Room 4.12": nil, "Bank of Somewhere": nil] as [String: String?]
        let wrong = people.filter { MailMiner.personName($0.key) != $0.value }.keys.sorted()
        check("a name in an address book becomes a person's name, a company does not", wrong.isEmpty, wrong.joined(separator: " | "))
    }

    private static func reading(_ check: SafetyTests.Check) {
        let own: Set<String> = ["nora", "abara"]
        let quotes: [(String, String)] = [
            ("Fine with me.\n\nOn Mon, Jan 5, 2026 at 9:14 AM Tom Reed <tom@example.com> wrote:\n> Is it?\n> Tom", "Fine with me."),
            ("Fine with me.\n\nOn Mon, Jan 5, 2026 at 9:14 AM Tom Reed\n<tom@example.com> wrote:\n\nIs it?", "Fine with me."),
            ("Passt.\n\nAm 05.01.2026 um 09:14 schrieb Tom Reed:\n> Geht das?", "Passt."), ("Oui.\n\nLe lun. 5 janv. 2026 à 09:14, Tom Reed <tom@example.com> a écrit :\n> Alors ?", "Oui."),
            ("Vale.\n\nEl lun, 5 ene 2026 a las 9:14, Tom (<tom@example.com>) escribió:\n> Bien?", "Vale."), ("Va bene.\n\nIl giorno lun 5 gen 2026 alle ore 09:14 Tom <tom@example.com> ha scritto:\n> Ok?", "Va bene."),
            ("Prima.\n\nOp ma 5 jan. 2026 om 09:14 schreef Tom Reed <tom@example.com>:\n> Goed?", "Prima."),
            ("Yes.\n\n-----Original Message-----\nFrom: Tom\nNo.", "Yes."), ("Ja.\n\nVon: Tom Reed\nGesendet: Montag\nAn: Nora\nBetreff: Kran\n\nGrimwaldt", "Ja."),
            ("See below.\n\n---------- Forwarded message ---------\nFrom: Tom\nGrimwaldt", "See below."), ("Look.\n\nBegin forwarded message:\n\nFrom: Tom", "Look."),
            // Answers between the lines are the owner's.
            ("On Mon, Jan 5, 2026 Tom wrote:\n> Is it red?\nNo, green.\n> And big?\nYes.", "No, green.\nYes."),
            ("Done.\n\nSent from my iPhone", "Done."), ("Done.\n-- \nNora Abara\n14 Some Road", "Done."), ("It is done.\n\nThanks,\nNora\n\nNora Abara\nHead of Things\n+49 30 555", "It is done.\n\nThanks,\nNora"),
            // None of these is a quote.
            ("On Monday I wrote to them: nothing came back.", "On Monday I wrote to them: nothing came back."), ("From: here to there is a long way.", "From: here to there is a long way."),
        ]
        for (whole, wanted) in quotes {
            let got = MailOwn.text(whole, own: own)
            check("only what was typed: \(whole.prefix(30).replacingOccurrences(of: "\n", with: " "))", got == wanted, got.replacingOccurrences(of: "\n", with: " / "))
        }
        let html = "<html><head><style>p{color:red}</style></head><body><div dir=\"ltr\">Hi T&ouml;m,<div><br></div><div>One &amp; two&nbsp;<b>three</b>.<br>Four</div><ul><li>red</li><li><p>blue</p></li></ul><img src=\"https://example.com/x.gif\"></div><div class=\"gmail_quote\"><div>old</div>older</div><p>Behind</p></body></html>"
        let text = MailHTML.text(html)
        check("formatted mail becomes text without quotes and pictures", text.trimmingCharacters(in: .whitespacesAndNewlines) == "Hi Töm,\n\nOne & two three.\nFour\n- red\n- blue\n\nBehind", text.replacingOccurrences(of: "\n", with: "/"))
        let nested = "--a\nContent-Type: multipart/alternative; boundary=\"b\"\n\n--b\nContent-Type: text/plain\n\nPlain text\n--b--\n--a\nContent-Type: text/plain; name=\"x.txt\"\nContent-Disposition: attachment\n\nSecret file\n--a\nContent-Type: message/rfc822\n\nSubject: x\n\nInner\n--a--"
        let mail = MailMessage(Data("Content-Type: multipart/mixed; boundary=a\n\n\(nested)".utf8))
        check("files in a mail are not opened", mail.text()?.text.trimmingCharacters(in: .whitespacesAndNewlines) == "Plain text", mail.text()?.text ?? "nil")
        for (name, head) in [("an answer while away", "Auto-Submitted: auto-replied"), ("a newsletter", "List-Unsubscribe: <x>"), ("an accepted invitation", "Subject: Accepted: Lunch")] {
            check("\(name) is no mail of the owner's", MailMessage(Data("From: a@b.example\n\(head)\n\nHello".utf8)).isAutomatic, "")
        }
        check("an ordinary mail is", !MailMessage(Data("From: a@b.example\nSubject: Accepted the offer\n\nHello".utf8)).isAutomatic, "")
        let split = MailWords.greeting(in: "Hi Tom and Priya, are you there?")
        check("a greeting is found", split?.word == "Hi" && split?.names == ["Tom", "Priya"] && split?.mark == ",", "\(String(describing: split))")
        let not = ["Hello world is a program", "High time to go", "Hi there is no", "Dear oh dear", "Best of all is the end", "Morning coffee is cold"]
        check("a sentence is no greeting", not.allSatisfy { MailWords.greeting(in: $0) == nil }, not.filter { MailWords.greeting(in: $0) != nil }.joined(separator: " | "))
        let ends: [(String, String?)] = [("See you. Thanks, Nora", "Thanks"), ("See you.\n\nBest regards,\nNora Abara", "Best regards"), ("I gave them my thanks.", nil), ("Send my best to Tom.", nil), ("Fine. Thanks for the boat", nil), ("Fine. Thanks, Tom", nil), ("OK. Cheers, N.", "Cheers")]
        for (text, wanted) in ends { check("the end of \u{201C}\(text.replacingOccurrences(of: "\n", with: " "))\u{201D}", MailWords.signOff(in: text, own: own)?.phrase == wanted, "") }
    }

    /// Broken and hostile files, and cuts in bad places.
    private static func broken(_ folder: URL, _ check: SafetyTests.Check) {
        let wrapped = "This line of the mail is long enough to look like one that goes on to\n-----Original Message-----\nFrom: Tom\nGrimwaldt"
        let own = MailOwn.text(MailMessage.unwrapped(wrapped, isFlowed: false), own: [])
        check("a quote right below a long line is still a quote", !own.contains("Grimwaldt") && own.hasSuffix("goes on to"), own)
        check("a middle initial is no degree", MailMiner.personName("Nowak, Katarzyna M.") == "Katarzyna Nowak" && MailMiner.personName("Tom Reed, Ph.D.") == "Tom Reed", MailMiner.personName("Nowak, Katarzyna M.") ?? "nil")
        let umlauts = String(repeating: "Jörgü", count: 70_000)
        for (name, head, body) in [("8bit", "8bit", Data(umlauts.utf8)), ("base64", "base64", umlauts.data(using: .utf8)!.base64EncodedData(options: [.lineLength76Characters, .endLineWithLineFeed]))] {
            let text = MailMessage(Data("Content-Type: text/plain; charset=utf-8\nContent-Transfer-Encoding: \(head)\n\n".utf8) + body).text()?.text ?? ""
            check("a very long mail keeps its letters: \(name)", text.hasPrefix("JörgüJörgü") && text.count > 200_000, "\(text.prefix(12)), \(text.count)")
        }
        // Megabytes without a line break behind the mark.
        var splitter = MailFile.Splitter()
        var sizes: [Int] = []
        let started = Date()
        try? splitter.add(Data("From a@b Mon Jan 05 10:00:00 2026\nSubject: x\n\nFrom ".utf8)) { sizes.append($0.count) }
        for _ in 0..<40 { try? splitter.add(Data(repeating: 0x61, count: 1 << 20)) { sizes.append($0.count) } }
        try? splitter.finish { sizes.append($0.count) }
        check("a line without an end does not fill the memory", sizes == [MailFile.mostBytes], "\(sizes), \(Date().timeIntervalSince(started)) s")
        // A directory of a .zip that lies about its sizes.
        func small(_ number: UInt64, _ count: Int) -> [UInt8] { (0..<count).map { UInt8(truncatingIfNeeded: number >> UInt64(8 * $0)) } }
        var entry = small(0x0201_4b50, 4) + [UInt8](repeating: 0, count: 16) + small(0xFFFF_FFFF, 4) + small(0xFFFF_FFFF, 4) + small(6, 2) + small(28, 2) + [UInt8](repeating: 0, count: 8) + small(0xFFFF_FFFF, 4)
        entry += Array("a.mbox".utf8) + small(1, 2) + small(24, 2) + [UInt8](repeating: 0xFF, count: 24)
        let list = entry + entry
        let zip = folder.appendingPathComponent("lies.zip")
        try? Data(list + small(0x0605_4b50, 4) + [UInt8](repeating: 0, count: 8) + small(UInt64(list.count), 4) + small(0, 4) + small(0, 2)).write(to: zip)
        check("a .zip that lies about its sizes is broken, not a crash", (try? MailFile.find([zip])) == nil, "")
    }

    // MARK: Private

    private static func privacy(_ check: SafetyTests.Check) {
        let closed = [
            "The wifi password is Trondheimer.", "Das Passwort lautet Kranich7.", "Your code is 447190.", "Call me at +49 170 5550123.", "It is 030 5557 0144.", "IBAN DE89 3704 0044 0532 0130 00", "Card 4111 1111 1111 1111",
            "We live at 14 Brackenridge Road.", "Kastanienallee 12, third floor", "12 rue de la Paix", "ul. Długa 7", "10115 Berlin", "The doctor changed it.", "I take Lisinopril now.", "My salary is late.", "It costs €4,200.", "Born on 4 May 1981.",
            "Mein Arzt ist krank.", "The door code is the same.", "He owes me 300 euros.",
        ]
        let open = ["The Brindlow order is late.", "We meet at three on Friday.", "Tom sent 25 boxes.", "The road was closed.", "Version 4.2 works."]
        check("private lines are left out", closed.allSatisfy(MailPrivate.isPrivate), closed.filter { !MailPrivate.isPrivate($0) }.joined(separator: " | "))
        check("ordinary ones are not", !open.contains(where: MailPrivate.isPrivate), open.filter(MailPrivate.isPrivate).joined(separator: " | "))
        check("what stands beside a password goes with it", MailPrivate.open("Here is the password.\nTrondheimer\nSee you on Monday then.\nThe boat is ready.") == ["See you on Monday then.", "The boat is ready."]
            || MailPrivate.open("Here is the password.\nTrondheimer\nSee you on Monday then.\nThe boat is ready.") == ["The boat is ready."], "\(MailPrivate.open("Here is the password.\nTrondheimer\nSee you on Monday then.\nThe boat is ready."))")
        check("a mail about health is left out as a whole", MailPrivate.open("See you on Monday. Bring the papers.", subject: "Results from the clinic").isEmpty, "")
    }

    // MARK: How somebody writes

    private static func habits(_ check: SafetyTests.Check) {
        let nora = MailSample.nora.habits, own: Set<String> = ["nora", "abara", "jo", "anselm", "wierzbicki"]
        func words(_ text: String) -> [String] { text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "\u{2019}" }.map(String.init) }
        for person in MailSample.people {
            for mail in person.mails {
                let plain = mail.said.replacingOccurrences(of: #",? ?\b(?:um|uh),? ?"#, with: " ", options: .regularExpression)
                let set = person.habits.apply(to: plain, own: own)
                let short = MailForms.long(plain)
                let isSame = words(MailForms.long(set)) == words(short)
                check("setting a mail changes no word: \(person.id), \(mail.said.prefix(24))", isSame, set.replacingOccurrences(of: "\n", with: "/"))
                check("and doing it twice changes nothing more", person.habits.apply(to: set, own: own) == set, person.habits.apply(to: set, own: own).replacingOccurrences(of: "\n", with: "/"))
            }
        }
        let cases: [(MailHabits, String, String)] = [
            (nora, "Hi Kasia, can you call them? Thanks, Nora.", "Hi Kasia,\n\nCan you call them?\n\nThanks,\nNora"),
            (MailSample.jo.habits, "Hey Bram. We did it! Cheers. Jo.", "Hey Bram!\nWe did it!\n\nCheers, Jo"),
            (MailSample.anselm.habits, "I don't think it's late. We can't wait. Isn't it?", "I do not think it's late. We cannot wait. Isn't it?"),
            // Nothing is added.
            (nora, "Can you call them?", "Can you call them?"), (nora, "Thanks for the ropes.", "Thanks for the ropes."), (nora, "The boat is here. Thanks.", "The boat is here. Thanks."),
            (nora, "Hello world is a program.", "Hello world is a program."), (.none, "Hi Kasia, wow!", "Hi Kasia, wow!"),
            // Two sentences and one more stay together.
            (nora, "One is red. Two is blue. Three is green.", "One is red. Two is blue. Three is green."),
            (nora, "Is it a != b?! Great!", "Is it a != b? Great."),
        ]
        for (style, said, wanted) in cases {
            let got = style.apply(to: said, own: own)
            check("set the owner's way: \(said.prefix(34))", got == wanted, got.replacingOccurrences(of: "\n", with: "/"))
        }
        let list = MailHabits(dashes: true), short = MailHabits(forms: .short), long = MailHabits(forms: .long)
        let review: [(MailHabits, String, String)] = [
            (list, "24. Dezember passt mir gut.", "24. Dezember passt mir gut."), (list, "Bring:\n1. Ice\n2. Cups", "Bring:\n- Ice\n- Cups"),
            (list, "Do this:\n1. Cut\n2. Glue\nWait after step 2.", "Do this:\n1. Cut\n2. Glue\nWait after step 2."),
            (nora, "Hi Tom, Priyanka and Leif,\nthe report is ready.", "Hi Tom, Priyanka and Leif,\n\nThe report is ready."),
            (nora, "Hi Tom, Priyanka and Leif are ill.", "Hi Tom,\n\nPriyanka and Leif are ill."), (nora, "Hi Tom, iPhone sales are up.", "Hi Tom,\n\niPhone sales are up."),
            (short, "Tell me where you are tomorrow, and how happy we are with it. We have dedicated staff.", "Tell me where you are tomorrow, and how happy we are with it. We have dedicated staff."),
            (long, "Why doesn't my printer work? Isn't Nora coming? It doesn't.", "Why doesn't my printer work? Isn't Nora coming? It does not."),
            (nora, "You should ask Dr. Love.", "You should ask Dr. Love."), (nora, "I have a Yahoo! account. Wow!", "I have a Yahoo! account. Wow."),
        ]
        for (style, said, wanted) in review {
            let got = style.apply(to: said, own: [])
            check("left as meant: \(said.prefix(36).replacingOccurrences(of: "\n", with: "/"))", got == wanted, got.replacingOccurrences(of: "\n", with: "/"))
        }
        let few = nora.replaced(by: MailHabits(noExclamation: true, dashes: false), taking: [.exclamation])
        check("a second, smaller file keeps the habits of the first", few.greeting == nora.greeting && few.noExclamation == true && few.dashes == nil, "\(few)")
        check("inside a line nothing gets lines of its own", nora.apply(to: "Hi Kasia, one is red. Two is blue. Three is green. Four is grey! Thanks, Nora.", own: own, isInside: true) == "Hi Kasia, one is red. Two is blue. Three is green. Four is grey. Thanks, Nora.", "")
        check("\u{201C}I have meetings\u{201D} keeps its have", MailForms.short("I have meetings. I have seen it. Yes, I am.") == "I have meetings. I\u{2019}ve seen it. Yes, I am.", MailForms.short("I have meetings. I have seen it. Yes, I am."))
        let data = try? JSONEncoder().encode(nora)
        check("habits are saved and read", data.flatMap { try? JSONDecoder().decode(MailHabits.self, from: $0) } == nora, "")
        check("a habit that was left is not carried out", nora.only([.greeting]).kinds == [.greeting] && nora.kinds.count == 6, "\(nora.kinds)")
    }

    // MARK: Files

    private static func files(_ folder: URL, _ check: SafetyTests.Check) {
        let data = MailSample.mbox(MailSample.nora, count: 30)
        let whole = folder.appendingPathComponent("Takeout/Mail/Sent.mbox")
        try? FileManager.default.createDirectory(at: whole.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: whole)
        try? Data("From 1@xxx Mon Jan 05 10:00:00 +0000 2026\nFrom: a@b.example\n\nInbox\n".utf8).write(to: whole.deletingLastPathComponent().appendingPathComponent("Inbox.mbox"))
        func subjects(_ url: URL) -> [String] {
            var list: [String] = []
            do { try MailFile.read(MailFile.find([url])) { list.append(MailMessage($0).subject) } } catch { list.append("ERROR \(error.localizedDescription)") }
            return list
        }
        let wanted = subjects(whole)
        check("an mbox is cut into its mails", wanted.count == 30 + 40 && !wanted.contains(where: { $0.hasPrefix("ERROR") || $0.isEmpty }), "\(wanted.count)")
        for size in [1, 7, 4_096] {
            // A mark may be cut anywhere.
            var splitter = MailFile.Splitter()
            var count = 0
            let some = size == 1 ? data.prefix(60_000) : data
            for from in stride(from: 0, to: some.count, by: size) { try? splitter.add(Data(some[from..<min(from + size, some.count)])) { _ in count += 1 } }
            try? splitter.finish { _ in count += 1 }
            var all = 0
            var one = MailFile.Splitter()
            try? one.add(Data(some)) { _ in all += 1 }
            try? one.finish { _ in all += 1 }
            check("also when it comes in pieces of \(size)", count == all, "\(count) of \(all)")
        }
        check("next to an inbox only the sent mail is read", subjects(folder.appendingPathComponent("Takeout")) == wanted, "")
        let apple = folder.appendingPathComponent("Sent Messages.mbox")
        try? FileManager.default.createDirectory(at: apple, withIntermediateDirectories: true)
        try? data.write(to: apple.appendingPathComponent("mbox"))
        try? Data([1, 2, 3]).write(to: apple.appendingPathComponent("table_of_contents"))
        check("Apple Mail's export is read", subjects(apple) == wanted, "")
        let single = folder.appendingPathComponent("eml", isDirectory: true)
        try? FileManager.default.createDirectory(at: single, withIntermediateDirectories: true)
        for index in 0..<3 { try? Data("From: nora@fennwick.example\r\nSubject: File \(index)\r\n\r\nHello\r\n".utf8).write(to: single.appendingPathComponent("\(index).eml")) }
        try? Data("no mail".utf8).write(to: single.appendingPathComponent("readme.txt"))
        check("a folder of .eml files is read", subjects(single) == ["File 0", "File 1", "File 2"], "\(subjects(single))")
        for (flags, name) in [(["-q", "-r"], "deflated"), (["-q", "-r", "-0"], "stored")] {
            let zip = folder.appendingPathComponent(name + ".zip")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            process.arguments = flags + [zip.path, "Takeout"]
            process.currentDirectoryURL = folder
            try? process.run()
            process.waitUntilExit()
            check("a \(name) .zip is read without unpacking it", subjects(zip) == wanted, "\(subjects(zip).prefix(2))")
            if name == "deflated", let bytes = try? Data(contentsOf: zip) {
                let half = folder.appendingPathComponent("half.zip")
                try? bytes.prefix(bytes.count / 2).write(to: half)
                check("half a .zip says so", subjects(half).first == "ERROR " + MailZip.broken, subjects(half).first ?? "nothing")
            }
        }
        check("the chosen file is as it was", (try? Data(contentsOf: whole)) == data, "")
        let nothing = try? MailFile.find([single.appendingPathComponent("readme.txt")])
        check("a file without mail has no mail", nothing?.places.isEmpty == true, "")
    }

    // MARK: Kept and taken out

    private static func keeping(_ model: AppModel, _ folder: URL, _ check: SafetyTests.Check) async {
        let store = model.store, personal = store.personal
        let before = store.terms
        guard let (found, _) = await learn(MailSample.nora, folder, existing: before) else { return check("mail is kept", false, "") }
        check("nothing is added by looking", store.terms == before && personal.mail.isEmpty && personal.proposals.allSatisfy { $0.source != .mail }, "")
        let some = found.people.filter { $0.name != "Marit Solheim" }
        personal.take(found, people: some, words: found.words.filter { $0.text == "Brindlow" }, habits: [.greeting, .forms])
        let new = store.terms.filter { $0.source == .mail }
        check("only what was ticked is added", new.contains { $0.text == "Kasia" && $0.note == "Katarzyna Nowak" } && new.contains { $0.text == "Brindlow" && $0.kind == .company }
            && !new.contains { $0.text.contains("Marit") || $0.text == "Varrick" } && personal.mail.style.kinds == [.greeting, .forms], "\(new.map(\.text))")
        let again = await learn(MailSample.nora, folder, existing: store.terms)?.0
        check("what is known is not offered again", again?.people.map(\.name) == ["Marit Solheim"] && again?.words.contains { $0.text == "Brindlow" } == false, "\(again?.people.map(\.name) ?? [])")

        // Saved sealed, without a line of any mail.
        let rows = (try? store.db.query("SELECT data_enc FROM personal WHERE id = 'mail'") { $0.blob(0) }) ?? []
        let sealed = rows.first.flatMap { $0 }
        // Not by looking for a short word: random bytes hold any two letters now and then.
        check("it is saved sealed", sealed.map { (try? JSONSerialization.jsonObject(with: $0)) == nil } == true, "")
        let open = sealed.flatMap { try? model.vault.open($0, context: "personal:mail") }.map { String(decoding: $0, as: UTF8.self) } ?? ""
        let sentences = MailSample.nora.secrets + MailSample.nora.others + ["drawings", "ladder", "Marit", "@"]
        check("and holds nothing of a mail", !open.isEmpty && !sentences.contains(where: open.contains), open)
        try? store.reload()
        check("it is there after a restart", personal.mail.mails == found.mails && personal.mail.style.kinds == [.greeting, .forms], "")
        // Nobody reads the proposals of a version that does not know this source.
        check("nothing from mail is in a list 4.0 reads", !personal.proposals.contains { $0.source == .mail }, "")

        // One the owner worked on is theirs.
        if var term = store.terms.first(where: { $0.text == "Tadhg" }) { term.aliases = ["Tig"]; store.saveTerms([term]) }
        let notedID = store.terms.first { $0.text == "Seun" }?.id
        if var term = store.terms.first(where: { $0.text == "Seun" }) { term.note = "runs the workshop"; store.saveTerms([term]) }
        let whole = personal.mail, all = store.terms.count
        let counts = store.terms.filter { $0.text == "Kasia" }.map(\.id)
        counts.forEach { personal.setUse(WordUse(said: 3), of: $0) }
        personal.takeMailOut()
        personal.undoMail()
        check("V36: Undo in the window brings all of it back", personal.mail == whole && store.terms.count == all && counts.allSatisfy { personal.uses[$0]?.said == 3 }, "\(store.terms.count) of \(all)")
        try? store.reload()
        check("V36: also after a restart", personal.mail == whole && store.terms.count == all, "\(store.terms.count) of \(all)")
        personal.dropMailHabit(.greeting)
        check("V36: one habit goes", personal.mail.style.kinds == [.forms], "")
        personal.undoMail()
        check("V36: and comes back", personal.mail == whole, "")
        check("an entry with a note of the owner's is theirs", store.terms.contains { $0.id == notedID } && !personal.untouchedFromMail.contains { $0.id == notedID }, "")
        if let notedID { store.deleteTerms([notedID]) }
        let kept = personal.takeMailOut()
        check("everything goes again in one step", kept == 1 && store.terms.filter { $0.source == .mail }.map(\.text) == ["Tadhg"] && personal.mail.isEmpty, "\(kept), \(store.terms.filter { $0.source == .mail }.map(\.text))")
        // V35: not in the row about mail, not among the words declined, and nowhere else.
        let left = (try? store.db.query("SELECT id, data_enc FROM personal") { ($0.text(0) ?? "", $0.blob(1)) }) ?? []
        let opened = left.map { row in row.1.flatMap { try? model.vault.open($0, context: "personal:" + row.0) }.map { String(decoding: $0, as: UTF8.self).lowercased() } ?? "" }
        check("V35: after Remove All no name is on disk", !left.contains { $0.0 == "mail" } && !opened.contains { $0.contains("kasia") || $0.contains("katarzyna") || $0.contains("brindlow") }, left.map(\.0).joined(separator: ", "))
        check("V35: and nobody said Never to them", !personal.declined.contains("word:kasia") && !personal.isDeclinedForMail("Kasia") && store.removed.isEmpty, "")
        personal.propose([Proposal(kind: .word, text: "Kasia", from: "Said 4 times")])
        check("V35: a dictation may still suggest them", personal.proposals.contains { $0.text == "Kasia" }, "")
        if let one = personal.proposals.first(where: { $0.text == "Kasia" }) { personal.accept(one) }
        personal.mailUndo = nil
        personal.remember(deleted: [VocabularyTerm(text: "Quillon")])
        check("a word the owner deleted is not", personal.isDeclinedForMail("Quillon"), "")
        store.deleteTerms(Set(store.terms.map(\.id)).subtracting(before.map(\.id)))
        personal.remember(added: [VocabularyTerm(text: "Quillon")] + new)
        personal.setMail(MailLearned())
    }

    /// The way of a dictation: in mail, elsewhere, and switched off.
    private static func inUse(_ model: AppModel, _ check: SafetyTests.Check) async {
        let personal = model.store.personal, settings = model.settings
        let saved = settings.cleanupEnabled
        settings.cleanupEnabled = true
        defer {
            settings.cleanupEnabled = saved
            settings.setOn(.mailStyle, Feature.mailStyle.isOnByDefault)
            personal.setMail(MailLearned())
        }
        var mail = MailLearned()
        (mail.style, mail.own) = (MailSample.nora.habits, ["nora", "abara"])
        personal.setMail(mail)
        let tools = DictationTools(store: model.store, settings: settings, models: model.models, transcriber: model.transcriber, cleaner: model.cleaner)
        let said = "Hi Kasia, it is late! Thanks, Nora."
        func text(_ change: (inout Draft) -> Void) async -> String {
            var draft = Draft(id: "mail")
            draft.heard = said
            (draft.context.appKind, draft.context.bundleID) = (.mail, "com.apple.mail")
            change(&draft)
            return await PersonalStep.cleanup(draft, tools).text
        }
        let wanted = "Hi Kasia,\n\nIt is late.\n\nThanks,\nNora"
        let got = await text { _ in }
        check("a dictated mail is set the owner's way", got == wanted, got.replacingOccurrences(of: "\n", with: "/"))
        let web = await text { ($0.context.appKind, $0.context.bundleID, $0.context.document) = (.browser, "com.apple.Safari", "https://mail.google.com/mail/u/0/") }
        check("also in Gmail in a browser", web == wanted, web.replacingOccurrences(of: "\n", with: "/"))
        let chat = await text { ($0.context.appKind, $0.context.bundleID) = (.chat, "com.tinyspeck.slackmacgap") }
        check("and nowhere else", chat == said, chat)
        let inside = await text { $0.context.before = "Dear all,\nas I said " }
        check("in the middle of a line there are no new lines", !inside.contains("\n"), inside)
        let off = await text { $0.context.profile = AppProfile(cleanup: .off) }
        check("without cleanup every sign stays", off == said, off)
        let edit = await text { $0.isEdit = true }
        check("an edit by voice is left alone", edit == said, edit)
        let kept = await text { $0.heard = "Hi Kasia, press it's!now today. Thanks, Nora."; $0.kept = ["Kasia, press"] }
        check("what was dictated in symbols keeps every letter", kept.contains("Kasia, press"), kept)
        // V41: habits counted in English.
        for other in ["Hola Marta, la torta estaba muy buena! Un saludo, Nora.", "Danke! Das Paket ist gestern angekommen! Viele Grüße, Nora."] {
            let same = await text { $0.heard = other }
            check("V41: a mail in another language is left alone: \(other.prefix(12))", same == other, same)
        }
        // V42: cleaned up again from History, without the address of the page.
        var web2 = DictationContext()
        (web2.appKind, web2.bundleID, web2.document) = (.browser, "com.apple.Safari", "https://mail.google.com/mail/u/0/")
        var run = DictationRun()
        (run.appKind, run.siteKind) = (web2.appKind?.rawValue, DictationController.siteKind(web2)?.rawValue)
        let stored = (try? JSONEncoder().encode(run)).flatMap { try? JSONDecoder().decode(DictationRun.self, from: $0) }
        let past = DictationContext(Dictation(id: "past", createdAt: Date()), stored)
        let later = await text { $0.context = past }
        check("V42: a mail from Gmail keeps its lines when it is cleaned up again", later == wanted && past.appKind == .browser, later.replacingOccurrences(of: "\n", with: "/"))
        check("V42: and stays one the time after", DictationController.siteKind(past) == .mail, "")
        settings.setOn(.mailStyle, false)
        let none = await text { _ in }
        check("switched off it is as before", none == said, none)
        settings.setOn(.mailStyle, true)
        settings.cleanupEnabled = false
        let bare = await text { _ in }
        check("with cleanup off for all too", bare == said, bare)
        settings.cleanupEnabled = true
        personal.setMail(MailLearned())
        let new = await text { _ in }
        check("and before anything was learned", new == said, new)
        check("the learned names take part like others", Listening.plan(terms: [VocabularyTerm(text: "Kasia", source: .mail)], uses: [:], limit: 5).terms.count == 1, "")
    }

    // MARK: A whole mailbox

    /// The way of the sheet, without the sheet.
    static func learn(_ person: MailSample.Person, _ folder: URL, existing: [VocabularyTerm] = []) async -> (MailMiner.Findings, [MailMiner.Sender])? {
        let file = folder.appendingPathComponent(person.id + ".mbox")
        do {
            try MailSample.mbox(person).write(to: file)
            let found = try MailFile.find([file])
            let senders = try MailMiner.senders(found)
            let read = try MailMiner.read(found, senders: senders.filter(\.isLikely))
            return (await MailMiner.find(read, existing: existing), senders)
        } catch {
            return nil
        }
    }

    private static func mailbox(_ person: MailSample.Person, _ folder: URL, _ check: SafetyTests.Check) async {
        guard let (found, senders) = await learn(person, folder) else { return check("\(person.id): the mailbox is read", false, "") }
        let mine = Set(senders.filter(\.isLikely).map(\.email))
        check("\(person.id): the owner's addresses are guessed", mine == [person.email, person.other], "\(mine)")
        print("\(person.id): \(found.headline), \(found.skipped)")
        if CommandLine.arguments.contains("--verbose") {
            found.people.forEach { print("  \($0.isTicked ? "+" : " ") \($0.name) \($0.spellings) \($0.why)") }
            found.words.forEach { print("  \($0.isTicked ? "+" : " ") \($0.text) \($0.kind) \($0.why)") }
            found.habits.forEach { print("  \($0.line) \($0.why)") }
        }
        let names = Set(found.people.filter(\.isTicked).map(\.name))
        check("\(person.id): everybody they write to is found, spelled as in the address book", names == Set(person.contacts.map(\.name)), "\(names.symmetricDifference(person.contacts.map(\.name)))")
        let called = person.contacts.filter { contact in
            let bare = contact.called.split(separator: " ").last.map(String.init) ?? ""
            return found.people.first { $0.name == contact.name }?.spellings.contains(bare) != true
        }.map(\.called)
        check("\(person.id): and the name they are greeted with", called.isEmpty, called.joined(separator: ", "))
        let words = Set(found.words.filter(\.isTicked).map(\.text))
        check("\(person.id): the names of things are found", words.isSuperset(of: person.words), "missing \(Set(person.words).subtracting(words))")
        check("\(person.id): and nothing else is ticked", words.isSubset(of: person.words), "\(words.subtracting(person.words))")
        let everything = (found.people.flatMap { [$0.name, $0.why] + $0.spellings } + found.words.flatMap { [$0.text, $0.why] } + found.habits.flatMap { [$0.line, $0.why] }).joined(separator: "\n")
        // The last one stands alone in a harmless sentence: only the owner can tell. See docs/personal.md.
        let leaked = person.secrets.dropLast().filter(everything.localizedCaseInsensitiveContains)
        check("\(person.id): nothing private is in any list", leaked.isEmpty, leaked.joined(separator: ", "))
        let strangers = person.others.filter(everything.localizedCaseInsensitiveContains)
        check("\(person.id): nothing that only others wrote is", strangers.isEmpty, strangers.joined(separator: ", "))
        check("\(person.id): how they write is counted right", found.style == person.habits, "\(found.style)")
        check("\(person.id): mails nobody typed do not count", found.mails >= 140 && found.mails <= 170 && (8...10).contains(found.skipped.templates) && found.skipped.automatic == 24 && found.skipped.others == 8, "\(found.mails), \(found.skipped)")
    }

    // MARK: Pictures

    static func snapshots(_ model: AppModel, to folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func shot(_ name: String, dark: Bool = false, _ view: some View) async {
            let look = AnyView(DashboardWindow.shared.environment(view).tint(Theme.accent).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, dark ? .dark : .light))
            let window = SelfTest.stage(look, size: NSSize(width: 640, height: 620), dark: dark)
            try? await Task.sleep(nanoseconds: 700_000_000)
            SelfTest.capture(window, to: folder.appendingPathComponent("mail-\(name)\(dark ? "-dark" : "").png"))
            window.orderOut(nil)
        }
        guard let (found, senders) = await learn(MailSample.nora, Paths.root) else { return }
        let file = Paths.root.appendingPathComponent("Sent.mbox")
        await shot("choose", MailSheet())
        await shot("senders", MailSheet(.senders(MailFile.Found(leftOut: ["Inbox.mbox", "Drafts.mbox"]), senders)))
        for dark in [false, true] { await shot("review", dark: dark, MailSheet(.review(found))) }
        let personal = model.store.personal
        personal.take(found, people: found.people, words: found.words, habits: Set(found.style.kinds))
        await shot("learned", MailSheet())
        await shot("learned", dark: true, MailSheet())
        let said = MailCheck.said[0].replacingOccurrences(of: "NAME", with: "Nora").replacingOccurrences(of: "um, ", with: "")
        let check = MailCheck.Result(mails: [.init(before: said, after: found.style.apply(to: said, own: found.own))])
        let what = "Added 6 people, 6 words and 6 things about how you write."
        await shot("done", MailSheet(.done(what), files: [file, file]))
        await shot("tried", MailSheet(.done(what), files: [file], check: check))
        personal.takeMailOut()
        print("mail snapshots: \(folder.path)")
    }
}
