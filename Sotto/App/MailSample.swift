import Foundation

/// Three made-up people with a mailbox each, for the self test, the practice
/// copy and `--bench mail`. Nobody in here is real, and neither are the
/// companies, addresses, numbers and passwords. Nora is for tuning. The rules
/// were written before Anselm and Jo were measured.
enum MailSample {
    struct Contact {
        var header: String
        var email: String
        /// Greeted as.
        var called: String
        /// As it should be learned.
        var name: String
        var share: Int
    }

    struct Dictated {
        var said: String
        /// As this person would have set it.
        var wanted: String
    }

    struct Person {
        var id: String
        var name: String
        var email: String
        var other: String
        var contacts: [Contact]
        /// Names of things, as they write them, and what is around them.
        var words: [String]
        /// In their mail, and nobody's business.
        var secrets: [String]
        /// Only others wrote these.
        var others: [String]
        var habits: MailHabits
        /// Sentences for the hearing test, each with names from above.
        var spoken: [String]
        var mails: [Dictated]
    }

    static let people = [nora, anselm, jo]

    static let nora = Person(
        id: "nora", name: "Nora Abara", email: "nora@fennwick.example", other: "nora.abara@gmail.example",
        contacts: [
            .init(header: "Katarzyna Nowak", email: "k.nowak@brindlow.example", called: "Kasia", name: "Katarzyna Nowak", share: 9),
            .init(header: "Tadhg Brennan", email: "tadhg@brennanropes.example", called: "Tadhg", name: "Tadhg Brennan", share: 7),
            .init(header: "\"Vanderhoof, Ilse\"", email: "ilse@varrick.example", called: "Ilse", name: "Ilse Vanderhoof", share: 6),
            .init(header: "=?utf-8?Q?Joaqu=C3=ADn_Berrocal?=", email: "jb@quillon.example", called: "Joaquín", name: "Joaquín Berrocal", share: 6),
            .init(header: "Oluwaseun Adeyemi (Workshop)", email: "seun@fennwick.example", called: "Seun", name: "Oluwaseun Adeyemi", share: 8),
            .init(header: "MARIT SOLHEIM", email: "marit@solheim.example", called: "Marit", name: "Marit Solheim", share: 5),
        ],
        words: ["Brindlow", "Varrick", "Quillon", "Tresorit", "SeedBook", "Marlinette"],
        secrets: ["Trondheimer", "Lisinopril", "Brackenridge", "Sertraline", "Ozempic", "Vraylar"], others: ["Grimwaldt", "Oberholzer", "Dunmorrow", "Attachwort", "Zellweger"],
        habits: MailHabits(
            greeting: .init(word: "Hi", mark: ",", ownLine: true, gap: true), signOff: .init(phrase: "Thanks", mark: ",", nameBelow: true), paragraph: 2, noExclamation: true, forms: .short,
            dashes: true),
        spoken: [
            "Ask Kasia whether the Brindlow order is on the truck.", "Tadhg Brennan will bring the new ropes on Friday.", "Ilse Vanderhoof wants the drawings before noon.",
            "Did Joaquín answer the question about the mast?", "Seun is in the workshop until four.", "Marit Solheim paid the second invoice.", "The Varrick adapter does not fit the old pump.",
            "Put the photos into Tresorit and send me the link.", "The Quillon timer starts too early.", "Katarzyna Nowak is on holiday next week.", "Write the hours into SeedBook tonight.",
            "The Marlinette needs a second coat of varnish.",
        ],
        mails: [
            .init(said: "Hi Kasia, um, the Brindlow order is two days late. Can you call them and ask for a new date? I'm out of the workshop until three. If they say Friday, that's fine. Thanks, Nora.",
                wanted: "Hi Kasia,\n\nThe Brindlow order is two days late. Can you call them and ask for a new date?\n\nI'm out of the workshop until 3. If they say Friday, that's fine.\n\nThanks,\nNora"),
            .init(said: "Hi Tadhg, the ropes arrived this morning, thank you! Two of them are shorter than we ordered. I measured them twice to be sure. Could you send two more, uh, before the weekend? Thanks, Nora.",
                wanted: "Hi Tadhg,\n\nThe ropes arrived this morning, thank you. Two of them are shorter than we ordered.\n\nI measured them twice to be sure. Could you send two more before the weekend?\n\nThanks,\nNora"),
            .init(said: "Hi Ilse, I can't make it on Tuesday. Wednesday after lunch works for me. Thanks, Nora.",
                wanted: "Hi Ilse,\n\nI can't make it on Tuesday. Wednesday after lunch works for me.\n\nThanks,\nNora"),
            .init(said: "Hi Seun, we need three things from the store. First, sandpaper. Second, a new brush. Third, two tins of varnish. Thanks, Nora.",
                wanted: "Hi Seun,\n\nWe need three things from the store:\n- Sandpaper\n- A new brush\n- Two tins of varnish\n\nThanks,\nNora"),
            .init(said: "Hi Marit, the deck is finished and it looks great! We still have to paint the hull. The weather should be dry from Thursday on. I'll send you photos when it's done. You can pick the boat up on the twentieth. Thanks, Nora.",
                wanted: "Hi Marit,\n\nThe deck is finished and it looks great. We still have to paint the hull.\n\nThe weather should be dry from Thursday on. I'll send you photos when it's done.\n\nYou can pick the boat up on the 20th.\n\nThanks,\nNora"),
            .init(said: "Hi Joaquín, uh, does the mast fit through the gate? If not, we have to take the fence down. That takes a day.",
                wanted: "Hi Joaquín,\n\nDoes the mast fit through the gate? If not, we have to take the fence down. That takes a day."),
            .init(said: "The pump is leaking again. I tightened the ring, but it, um, didn't help. Can you order a new one? The old number is on the box.",
                wanted: "The pump is leaking again. I tightened the ring, but it didn't help.\n\nCan you order a new one? The old number is on the box."),
            .init(said: "Hi all, the workshop is closed on Monday. Please take your tools home on Friday. Seun has the key if you forgot something. We open again on Tuesday at eight. Thanks, Nora.",
                wanted: "Hi all,\n\nThe workshop is closed on Monday. Please take your tools home on Friday.\n\nSeun has the key if you forgot something. We open again on Tuesday at 8.\n\nThanks,\nNora"),
        ])

    static let anselm = Person(
        id: "anselm", name: "Anselm Wierzbicki", email: "a.wierzbicki@vetrina.example", other: "anselm@wierzbicki.example",
        contacts: [
            .init(header: "=?iso-8859-2?Q?Zde=F2ka_Novotn=E1?=", email: "novotna@ondrasek.example", called: "Ms. Novotná", name: "Zdeňka Novotná", share: 8),
            .init(header: "Dr. Faisal Qureshi", email: "f.qureshi@halvorsen.example", called: "Dr. Qureshi", name: "Faisal Qureshi", share: 7),
            .init(header: "Eilidh MacGillivray", email: "eilidh.macgillivray@pellworm.example", called: "Eilidh", name: "Eilidh MacGillivray", share: 7),
            .init(header: "\"Osei, Bartholomew [External]\"", email: "bosei@marholt.example", called: "Mr. Osei", name: "Bartholomew Osei", share: 6),
            .init(header: "Henrike Aldenhoven", email: "h.aldenhoven@vetrina.example", called: "Henrike", name: "Henrike Aldenhoven", share: 7),
            .init(header: "wojciech zielinski", email: "wojtek@zielinski.example", called: "Wojtek", name: "Wojciech Zielinski", share: 6),
        ],
        words: ["Ondrasek", "Halvorsen", "Pellworm", "Marholt", "Vetrina", "LabelWright"],
        secrets: ["Kormoranfels", "Metoprolol", "Kastanienallee", "Escitalopram", "Wegovy", "Rinvoq"], others: ["Bohnenkamp", "Fitzwarren", "Lützelburg", "Attachwort", "Marquardt"],
        habits: MailHabits(
            greeting: .init(word: "Dear", mark: ",", ownLine: true, gap: true), signOff: .init(phrase: "Kind regards", mark: ",", nameBelow: true), paragraph: nil, noExclamation: true, forms: .long),
        spoken: [
            "Please ask Zdeňka Novotná for the new price list.", "Doctor Qureshi will visit the plant on Monday.", "Eilidh has the samples in her office.", "Bartholomew Osei did not sign the second page.",
            "Henrike Aldenhoven leads the project from May.", "Wojtek knows the printer better than anyone.", "The Ondrasek sync stopped last night.", "The Halvorsen labels are two millimeters too wide.",
            "Pellworm delivers on the fourth of June.", "We should move the Marholt contract to autumn.", "Vetrina wants a darker theme.", "LabelWright prints the wrong date.",
        ],
        mails: [
            .init(said: "Dear Ms. Novotná, thank you for the samples, which arrived yesterday. We don't have a machine for the wide labels yet. The new one will be delivered in June, and until then we can't print them. I'd like to ask whether the order can wait. Kind regards, Anselm Wierzbicki.",
                wanted: "Dear Ms. Novotná,\n\nThank you for the samples, which arrived yesterday. We do not have a machine for the wide labels yet. The new one will be delivered in June, and until then we cannot print them. I would like to ask whether the order can wait.\n\nKind regards,\nAnselm Wierzbicki"),
            .init(said: "Dear Eilidh, I'm afraid the, um, the meeting on Thursday has to be moved. The room isn't free and two colleagues are away. Would Monday at ten suit you? Kind regards, Anselm.",
                wanted: "Dear Eilidh,\n\nI am afraid the meeting on Thursday has to be moved. The room is not free and two colleagues are away. Would Monday at 10 suit you?\n\nKind regards,\nAnselm"),
            .init(said: "Dear Mr. Osei, we've checked the contract. Three points are open. First, the date of delivery. Second, the size of the pallets. Third, who pays for the return. Kind regards, Anselm Wierzbicki.",
                wanted: "Dear Mr. Osei,\n\nWe have checked the contract. Three points are open:\n1. The date of delivery\n2. The size of the pallets\n3. Who pays for the return\n\nKind regards,\nAnselm Wierzbicki"),
            .init(said: "Dear Henrike, the printer works again! It wasn't the motor, it was a loose cable. Please tell the others that they can print. Kind regards, Anselm.",
                wanted: "Dear Henrike,\n\nThe printer works again. It was not the motor, it was a loose cable. Please tell the others that they can print.\n\nKind regards,\nAnselm"),
            .init(said: "Dear Dr. Qureshi, uh, I've read your report with great interest. The second chapter doesn't mention the tests from March. Were they left out on purpose? If they weren't, I can send you the numbers. Kind regards, Anselm Wierzbicki.",
                wanted: "Dear Dr. Qureshi,\n\nI have read your report with great interest. The second chapter does not mention the tests from March. Were they left out on purpose? If they were not, I can send you the numbers.\n\nKind regards,\nAnselm Wierzbicki"),
            .init(said: "The delivery is complete. We won't need the second truck, so please, um, cancel it. The driver doesn't know yet.",
                wanted: "The delivery is complete. We will not need the second truck, so please cancel it. The driver does not know yet."),
            .init(said: "Dear all, the office stays closed on Friday. The heating is being repaired and it won't be warm enough to work. Please take what you need home on Thursday. We're back on Monday. Kind regards, Anselm.",
                wanted: "Dear all,\n\nThe office stays closed on Friday. The heating is being repaired and it will not be warm enough to work. Please take what you need home on Thursday. We are back on Monday.\n\nKind regards,\nAnselm"),
            .init(said: "Dear Wojtek, can you look at the label machine tomorrow? It stops after every tenth label. I don't think it's the paper. Kind regards, Anselm.",
                wanted: "Dear Wojtek,\n\nCan you look at the label machine tomorrow? It stops after every tenth label. I do not think it is the paper.\n\nKind regards,\nAnselm"),
        ])

    static let jo = Person(
        id: "jo", name: "Jo Ferreira-Blum", email: "jo@skagenfestival.example", other: "jofb@proton.example",
        contacts: [
            .init(header: "Xiomara Quispe", email: "xiomara@belinfante.example", called: "Xiomara", name: "Xiomara Quispe", share: 8),
            .init(header: "Ruaridh Fairbairn", email: "ruaridh@fjordline.example", called: "Ruaridh", name: "Ruaridh Fairbairn", share: 7),
            .init(header: "Anneliese Kowalczyk", email: "anneliese.k@web.example", called: "Anni", name: "Anneliese Kowalczyk", share: 7),
            .init(header: "Kwabena Asante", email: "kwabena@kestrova.example", called: "Kwabena", name: "Kwabena Asante", share: 6),
            .init(header: "Saoirse Devlin", email: "saoirse@skagenfestival.example", called: "Saoirse", name: "Saoirse Devlin", share: 7),
            .init(header: "Bram Oosterhuis", email: "bram@oosterhuis.example", called: "Bram", name: "Bram Oosterhuis", share: 6),
        ],
        words: ["Belinfante", "Fjordline", "Kestrova", "Skagen", "Zadarma", "TentMaster"],
        secrets: ["Blaubeerkuchen", "Amlodipine", "Thistlewood", "Duloxetine", "Saxenda", "Farxiga"], others: ["Haverkamp", "Pennyfeather", "Rosenquist", "Attachwort", "Tillinghast"],
        habits: MailHabits(
            greeting: .init(word: "Hey", mark: "!", ownLine: true, gap: false), signOff: .init(phrase: "Cheers", mark: ",", nameBelow: false), paragraph: 1, evenShort: true, forms: .short, dashes: true),
        spoken: [
            "Xiomara has the list of bands.", "Ruaridh Fairbairn is driving the van on Saturday.", "Did Anni order the wristbands?", "Kwabena can fix the lights before the show.",
            "Saoirse Devlin is at the gate from six.", "Bram Oosterhuis lent us his speakers.", "Belinfante sends the same song twice.", "Fjordline changed the rates again.",
            "The Kestrova posters need more contrast.", "We meet in Skagen at the harbor.", "Zadarma drops the calls after a minute.", "Put the times into TentMaster today.",
        ],
        mails: [
            .init(said: "Hey Xiomara! The first band can't play on Saturday. Could we, um, swap them with the choir? I'll ask them tonight. Cheers, Jo.",
                wanted: "Hey Xiomara!\nThe first band can't play on Saturday.\n\nCould we swap them with the choir?\n\nI'll ask them tonight.\n\nCheers, Jo"),
            .init(said: "Hey Ruaridh, the van is ready. You can pick it up at nine. The keys are in the office. Don't forget the ramp! Cheers, Jo.",
                wanted: "Hey Ruaridh!\nThe van is ready.\n\nYou can pick it up at 9.\n\nThe keys are in the office.\n\nDon't forget the ramp!\n\nCheers, Jo"),
            .init(said: "Hey Anni, uh, the wristbands are here and they're lovely! There are only four hundred of them. We need another hundred. Cheers, Jo.",
                wanted: "Hey Anni!\nThe wristbands are here and they're lovely!\n\nThere are only 400 of them.\n\nWe need another 100.\n\nCheers, Jo"),
            .init(said: "Hey Bram, can you bring three things? First, the long cables. Second, the small speakers. Third, a lamp. Cheers, Jo.",
                wanted: "Hey Bram!\nCan you bring three things?\n- The long cables\n- The small speakers\n- A lamp\n\nCheers, Jo"),
            .init(said: "Hey Kwabena, the lights in the big tent went out twice last night. I don't know why. Could you have a look before noon? Cheers, Jo.",
                wanted: "Hey Kwabena!\nThe lights in the big tent went out twice last night.\n\nI don't know why.\n\nCould you have a look before noon?\n\nCheers, Jo"),
            .init(said: "The rain is over and we can open the field. Please tell everyone at the gate. Parking is, um, still closed.",
                wanted: "The rain is over and we can open the field.\n\nPlease tell everyone at the gate.\n\nParking is still closed."),
            .init(said: "Hey Saoirse, you were great yesterday! The queue was gone in ten minutes. Can you do the gate again on Sunday? Cheers, Jo.",
                wanted: "Hey Saoirse!\nYou were great yesterday!\n\nThe queue was gone in 10 minutes.\n\nCan you do the gate again on Sunday?\n\nCheers, Jo"),
            .init(said: "Hey everyone, we did it! Two thousand people came on Saturday. Lunch is on me tomorrow. Cheers, Jo.",
                wanted: "Hey everyone!\nWe did it!\n\n2,000 people came on Saturday.\n\nLunch is on me tomorrow.\n\nCheers, Jo"),
        ])

    // MARK: The mailbox

    private static let starts = [
        "I had a look at", "We should talk about", "Please send me", "I still need", "Nobody has seen", "Yesterday I finished", "Could you check", "I am not sure about", "They asked twice for", "The shop called about",
        "Let me know when you get", "I moved", "We are waiting for", "Do you remember", "Somebody changed", "I would keep", "It is time to replace", "You were right about", "My plan covers", "Next week I will pick up",
        "There was a problem with", "I found", "We could use", "Before lunch I sorted", "The others liked", "I forgot to mention", "Can we postpone", "Have you paid for", "I put a note on", "We sold",
    ]
    private static let things = [
        "the drawings", "the spare parts", "the big ladder", "the calendar for autumn", "the broken window", "the green paint", "the list of guests", "the second table", "the train tickets", "the old engine",
        "the photos from Sunday", "the garden fence", "the training plan", "the shorter version", "the wooden boxes", "the keys to the shed", "the contract draft", "the lamp in the hall", "the coffee machine", "the map of the harbor",
        "the winter tires", "the heavy curtains", "the board game", "the last chapter", "the quiet room", "the bicycle stand", "the menu for the party", "the new carpet", "the water bottles", "the sign at the door",
    ]
    private static let tails = [
        "before the weekend", "without telling anyone", "for the third time this month", "after the rain stopped", "and it took longer than planned", "because the old one broke", "in the back of the van", "near the station",
        "with a little help", "while you were away", "at half the size", "for less than last year", "during the break", "as soon as the road is open", "from the other building", "until somebody complains", "on the way home",
        "instead of the blue one", "together with the neighbors", "although it was late", "in two small steps", "right after the meeting", "by the end of spring", "next to the stairs", "under the big tree",
    ]
    private static let german = [
        "ich habe die Unterlagen gestern noch einmal gelesen", "die Lieferung kommt erst am Donnerstag", "wir sollten das Treffen verschieben", "der Drucker steht jetzt im Keller", "bitte schicken Sie mir die neue Liste",
        "das Angebot gilt nur bis Ende Mai", "unsere Kollegen warten noch auf eine Antwort", "der Vertrag liegt auf Ihrem Schreibtisch", "die Farben passen nicht zum Muster", "am Montag beginnt die Schulung um neun",
    ]

    /// The same mailbox every time. `count` mails that count, and about 60 that do not.
    static func mbox(_ person: Person, count: Int = 150) -> Data {
        var random = SearchSample.Random(state: UInt64(person.id.utf8.reduce(7) { $0 &* 31 &+ Int($1) }))
        var file = Data()
        func pick<T>(_ list: [T]) -> T { list[Int.random(in: 0..<list.count, using: &random)] }
        let day = 86_400.0
        // The day the first of these was written.
        let end = 1_780_000_000.0
        var serial = 0

        func add(from: String, to: String, subject: String, date: Double, headers: [String] = [], type: String, encoding: String, body: Data) {
            serial += 1
            let when = Date(timeIntervalSince1970: date)
            let utc = TimeZone(identifier: "UTC")!
            func format(_ pattern: String) -> String {
                let formatter = DateFormatter()
                (formatter.locale, formatter.timeZone, formatter.dateFormat) = (Locale(identifier: "en_US_POSIX"), utc, pattern)
                return formatter.string(from: when)
            }
            var head = ["From \(serial)@xxx \(format("EEE MMM dd HH:mm:ss")) +0000 \(format("yyyy"))", "From: \(from)", "To: \(to)", "Subject: \(subject)", "Date: \(format("EEE, d MMM yyyy HH:mm:ss")) +0000"]
            head += ["Message-ID: <\(person.id)-\(serial)@mail.example>", "MIME-Version: 1.0"] + headers + ["Content-Type: \(type)", "Content-Transfer-Encoding: \(encoding)"]
            file.append(Data((head.joined(separator: "\n") + "\n\n").utf8))
            file.append(body)
            file.append(Data("\n\n".utf8))
        }
        func quoted(_ text: String, _ encoding: String.Encoding = .utf8) -> Data {
            var result = ""
            for line in text.components(separatedBy: "\n") {
                var length = 0
                for byte in line.data(using: encoding) ?? Data(line.utf8) {
                    let piece = (byte >= 33 && byte <= 126 && byte != 61) || byte == 32 ? String(UnicodeScalar(byte)) : String(format: "=%02X", byte)
                    if length + piece.count > 73 { result += "=\n"; length = 0 }
                    result += piece
                    length += piece.count
                }
                result += "\n"
            }
            return Data(result.utf8)
        }
        func wrapped(_ text: String) -> String {
            text.components(separatedBy: "\n").map { line -> String in
                var rows = [""]
                for word in line.components(separatedBy: " ") {
                    if rows[rows.count - 1].count + word.count > 74 { rows.append(word) } else { rows[rows.count - 1] += (rows[rows.count - 1].isEmpty ? "" : " ") + word }
                }
                return rows.joined(separator: "\n")
            }.joined(separator: "\n")
        }
        func html(_ text: String) -> String { text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;") }

        let style = person.habits
        let first = person.name.components(separatedBy: " ")[0]
        let mine = "\(person.name) <\(person.email)>", private_ = "\(person.name) <\(person.other)>"
        let order = person.contacts.flatMap { Array(repeating: $0, count: $0.share) }

        var named = 0
        func sentence(_ index: Int) -> String {
            // Every fourth is about something with a name.
            let word = person.words[named % person.words.count]
            if index % 4 == 1 { named += 1 }
            let thing = index % 4 == 1 ? pick(["the \(word) order", "the bill from \(word)", "the \(word) samples", "what \(word) wrote"]) : pick(things)
            var text = pick(starts) + " " + thing + " " + pick(tails)
            if style.forms == .short { text = MailForms.short(text).replacingOccurrences(of: "I am not", with: "I'm not").replacingOccurrences(of: "I will", with: "I'll") + (index % 3 == 0 ? pick([", but I don't mind", ", and it's fine", ", so we can't use it yet", ", and that didn't help"]) : "") } else if index % 3 == 0 {
                text += pick([", but I do not mind", ", and it is not urgent", ", so we cannot use it yet", ", and that did not help"])
            }
            return text + (text.hasPrefix("Could") || text.hasPrefix("Do you") || text.hasPrefix("Can") || text.hasPrefix("Have") ? "?" : style.noExclamation == nil && index % 5 == 0 ? "!" : ".")
        }

        let signature = "\(person.name)\nHead of Things\nPhone +49 30 5557 0\(person.name.count)4\n14 Brackenridge Road, 10115 Berlin"
        let disclaimer = "This message and any files sent with it are confidential and meant only for the person they are addressed to. If you got it by mistake, please tell the sender and delete it."
        for index in 0..<count {
            let contact = order[(index * 7) % order.count]
            let date = end - Double(count - index) * 5 * day - Double(index % 7) * 3_000
            // Secrets, told in ordinary mails.
            var lines: [String] = []
            switch index % 30 {
            case 3: lines = ["The wifi password is \(person.secrets[0]).", "Please do not pass it on."]
            case 7: lines = ["I have to take \(person.secrets[1]) for my blood pressure from now on."]
            case 11: lines = ["We moved to \(person.id == "anselm" ? "\(person.secrets[2]) 12" : "14 \(person.secrets[2]) Road"), ring twice."]
            case 13: lines = ["My doctor changed the prescription.", "It is \(person.secrets[3]) now."]
            case 17: lines = ["The pharmacy has no \(person.secrets[4]) this week."]
            case 19: lines = ["Please transfer it to DE89 3704 0044 0532 0130 00, my salary was late."]
            case 23: lines = ["The card is 4111 1111 1111 1111, and the code at the door is 4471."]
            // No word near it says what it is.
            case 27: lines = ["I brought the \(person.secrets[5]) with me."]
            default: break
            }
            let size = style.paragraph.map { $0 == 1 ? [2, 5, 3, 4][index % 4] : [1, $0, $0 * 2, $0 * 3][index % 4] } ?? [2, 4, 5, 6][index % 4]
            let body = lines + (0..<max(1, size)).map { sentence(index * 6 + $0) }
            var blocks: [String] = []
            if let length = style.paragraph {
                for from in stride(from: 0, to: body.count, by: length) { blocks.append(body[from..<min(from + length, body.count)].joined(separator: " ")) }
            } else {
                blocks = [body.joined(separator: " ")]
            }
            if index % 9 == 4 {
                let marks = style.dashes == true ? ["- ", "- ", "- "] : ["1. ", "2. ", "3. "]
                blocks.append(marks.map { $0 + pick(things).dropFirst(4) + " " + pick(tails) }.joined(separator: "\n"))
            }
            let greeting = style.greeting!, signOff = style.signOff!
            var text = blocks.joined(separator: "\n\n")
            // Quick answers have neither.
            let isShort = index % 10 == 9
            if !isShort {
                text = "\(greeting.word) \(contact.called)\(greeting.mark)" + (greeting.gap ? "\n\n" : "\n") + text
                text += "\n\n\(signOff.phrase)\(signOff.mark)" + (signOff.nameBelow ? "\n" : " ") + (person.id == "anselm" && index % 2 == 0 ? person.name : first)
            }
            let from = index % 6 == 5 ? private_ : mine
            let to = "\(contact.header) <\(contact.email)>" + (index % 12 == 8 ? ", \(order[(index * 7 + 3) % order.count].header) <\(order[(index * 7 + 3) % order.count].email)>" : "")
            let subject = (index % 3 == 1 ? "Re: " : "") + pick(things).dropFirst(4) + " \(index)"
            let quote = "\(person.others[0]) says the \(person.others[0]) crane is ready.\nRegards\n\(person.others[1])"
            let quoteHead = "On Tue, Jan 6, 2026 at 9:14 AM \(contact.header.replacingOccurrences(of: "\"", with: "")) <\(contact.email)> wrote:"
            switch index % 7 {
            case 0:
                // Gmail, with a signature and what it answers to.
                let rows = text.components(separatedBy: "\n").map { $0.isEmpty ? "<div><br></div>" : "<div>\(html($0))</div>" }.joined()
                let page = "<div dir=\"ltr\">\(rows)<div><br></div><div class=\"gmail_signature\" data-smartmail=\"gmail_signature\"><div dir=\"ltr\">\(html(signature).replacingOccurrences(of: "\n", with: "<br>"))</div></div></div><br><div class=\"gmail_quote\"><div dir=\"ltr\" class=\"gmail_attr\">\(html(quoteHead))<br></div><blockquote class=\"gmail_quote\" style=\"margin:0\">\(html(quote))</blockquote></div>"
                let both = "--b1\nContent-Type: text/plain; charset=\"UTF-8\"\nContent-Transfer-Encoding: quoted-printable\n\n" + String(decoding: quoted(wrapped(text)), as: UTF8.self)
                    + "\n--b1\nContent-Type: text/html; charset=\"UTF-8\"\nContent-Transfer-Encoding: quoted-printable\n\n" + String(decoding: quoted(page), as: UTF8.self) + "\n--b1--"
                add(from: from, to: to, subject: subject, date: date, headers: ["X-Gmail-Labels: Sent,Opened"], type: "multipart/alternative; boundary=\"b1\"", encoding: "7bit", body: Data(both.utf8))
            case 1:
                // An answer below lines that are quoted.
                add(from: from, to: to, subject: subject, date: date, type: "text/plain; charset=utf-8", encoding: "quoted-printable",
                    body: quoted(wrapped(text) + "\n\n" + quoteHead + "\n\n" + quote.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n")))
            case 2:
                // Signature and small print without any mark.
                add(from: from, to: to, subject: subject, date: date, type: "text/plain; charset=utf-8", encoding: "base64",
                    body: Data(((text + "\n\n" + signature + "\n\n" + disclaimer).data(using: .utf8)!.base64EncodedString(options: [.lineLength76Characters, .endLineWithLineFeed])).utf8))
            case 3:
                // Outlook, with the older mail behind its heading, in an older alphabet.
                let old = "From: \(person.others[1])\nSent: Monday, January 5, 2026 9:14\nTo: \(person.name)\nSubject: crane\n\n\(quote)"
                let latin = (text + old).canBeConverted(to: .windowsCP1250) ? String.Encoding.windowsCP1250 : .utf8
                add(from: from, to: to, subject: subject, date: date, type: "text/plain; charset=\(latin == .utf8 ? "utf-8" : "windows-1250")", encoding: "quoted-printable", body: quoted(text + "\n\n" + old, latin))
            case 4:
                // Passed on, with a line on top, and a file.
                let passed = text + "\n\n---------- Forwarded message ---------\nFrom: \(person.others[4])\nDate: Mon, Jan 5, 2026\nSubject: crane\n\n\(person.others[4]) and \(person.others[0]) agree."
                let whole = "--b2\nContent-Type: text/plain; charset=utf-8\nContent-Transfer-Encoding: quoted-printable\n\n" + String(decoding: quoted(passed), as: UTF8.self)
                    + "\n--b2\nContent-Type: text/plain; name=\"notes.txt\"\nContent-Disposition: attachment; filename=\"notes.txt\"\n\nAttachwort Attachwort Attachwort\n--b2--"
                add(from: from, to: to, subject: subject, date: date, type: "multipart/mixed; boundary=b2", encoding: "7bit", body: Data(whole.utf8))
            case 5:
                // Lines that go on, and one that begins with "From".
                let flowed = wrapped(text).components(separatedBy: "\n")
                let rows = flowed.enumerated().map { place, line in !line.isEmpty && place + 1 < flowed.count && line.count > 55 ? line + " " : line }
                add(from: from, to: to, subject: subject, date: date, type: "text/plain; charset=utf-8; format=flowed", encoding: "8bit",
                    body: Data((rows.joined(separator: "\n") + "\n\n-- \n" + signature).utf8))
            default:
                let rows = text.components(separatedBy: "\n").map { "<p class=\"MsoNormal\">\($0.isEmpty ? "&nbsp;" : html($0))</p>" }.joined(separator: "\n")
                add(from: from, to: to, subject: subject, date: date, type: "text/html; charset=utf-8", encoding: "quoted-printable",
                    body: quoted("<html><head><style>p.MsoNormal{margin:0}</style></head><body>\(rows)<div style=\"border-top:solid #E1E1E1 1.0pt\"><p class=\"MsoNormal\"><b>From:</b> \(person.others[1])</p><p class=\"MsoNormal\"><b>Sent:</b> Monday</p><p class=\"MsoNormal\"><b>To:</b> \(person.name)</p></div><p>\(quote)</p></body></html>"))
            }
        }

        // What does not count.
        let friend = person.contacts[0]
        for index in 0..<8 {
            let date = end - Double(index) * 9 * day
            add(from: mine, to: "customer\(index)@shop.example", subject: "Your order \(index)", date: date, type: "text/plain; charset=utf-8", encoding: "7bit",
                body: Data("Dear customer,\n\nyour order number 10\(index)7 from \(person.others[2]) has been packed and will leave our store within two days. You will get a second message with the tracking number.\n\nThe \(person.others[2]) team".utf8))
            add(from: mine, to: "\(friend.header) <\(friend.email)>", subject: "Automatic reply: crane", date: date, headers: ["Auto-Submitted: auto-replied"], type: "text/plain", encoding: "7bit",
                body: Data("I am away until Monday. \(person.others[3]) can help.".utf8))
            add(from: mine, to: "\(friend.header) <\(friend.email)>", subject: "Accepted: crane", date: date, type: "multipart/alternative; boundary=c", encoding: "7bit",
                body: Data("--c\nContent-Type: text/plain\n\n\(person.others[3]) accepted\n--c\nContent-Type: text/calendar; method=REPLY\n\nBEGIN:VCALENDAR\nEND:VCALENDAR\n--c--".utf8))
            add(from: mine, to: "news@list.example", subject: "Our news", date: date, headers: ["List-Unsubscribe: <mailto:no@list.example>"], type: "text/plain", encoding: "7bit",
                body: Data("Read all about \(person.others[4]) in our news.".utf8))
            // Came in, and is in the same file.
            add(from: "\(person.others[index % 4]) Example <in\(index % 4)@other.example>", to: mine, subject: "Hello", date: date, headers: ["Delivered-To: \(person.email)", "Received: a", "Received: b"], type: "text/plain", encoding: "7bit",
                body: Data("Hi \(first),\n\n\(person.others[0]) is what we call it. \(person.others[0]) again.\n\nFrom now on we meet on Monday.".utf8))
        }
        if person.id == "anselm" {
            for index in 0..<18 {
                let text = "Sehr geehrte Frau Aldenhoven,\n\n\(german[index % 10]). Außerdem \(german[(index * 3 + 1) % 10]), wie \(person.words[index % 3]) \(["schrieb", "wünscht", "vorschlug"][index % 3]).\n\nMit freundlichen Grüßen\nAnselm Wierzbicki"
                add(from: mine, to: "Henrike Aldenhoven <h.aldenhoven@vetrina.example>", subject: "=?iso-8859-1?Q?Gr=FC=DFe_\(index)?=", date: end - Double(index) * 11 * day, type: "text/plain; charset=iso-8859-1", encoding: "quoted-printable",
                    body: quoted(text, .isoLatin1))
            }
        }
        return file
    }
}
