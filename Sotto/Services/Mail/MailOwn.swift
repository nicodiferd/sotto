import Foundation

/// The part of a mail its sender typed: without what they answered to, what
/// they passed on, and the signature.
enum MailOwn {
    /// What stands in front of a quoted mail, in one or two lines.
    private static let attribution = [
        // "On Mon, Jan 5, 2026 at 9:14 AM Tom <tom@example.com> wrote:"
        #"(?i)^>?\s*(?:on|am|le|el|il|op|em|den|d\.|dne|w dniu|dnia|på|kl\.?|vào)\b.{4,240}\b(?:wrote|schrieb|a écrit|escribi[óo]|ha scritto|schreef|escreveu|skrev|napisał(?:\(a\)|a)?|napsala?)\b.{0,120}:\s*$"#,
        #"(?i)^>?\s*.{2,120}<[^<>\s]+@[^<>\s]+>\s*(?:wrote|schrieb|a écrit|escribi[óo]|ha scritto|schreef|escreveu|skrev|napisał|:)?.{0,40}:\s*$"#,
    ]
    /// Everything behind these lines was there before.
    private static let ends = [
        #"(?i)^[\s>*]*-{2,}\s*(?:original message|original appointment|forwarded message|forwarded by.*|ursprüngliche nachricht|weitergeleitete nachricht|message d'origine|message transféré|message transmis|mensaje original|mensaje reenviado|messaggio originale|messaggio inoltrato|oorspronkelijk bericht|doorgestuurd bericht|mensagem original|mensagem encaminhada|originalmeddelande|vidarebefordrat meddelande|wiadomość oryginalna|wiadomość przekazana.*)\s*-*\s*$"#,
        #"(?i)^\s*(?:begin forwarded message|anfang der weitergeleiteten nachricht|début du message réexpédié|inicio del mensaje reenviado|inizio messaggio inoltrato|begin doorgestuurd bericht)\s*:?\s*$"#,
    ]
    private static let headerStart = #"(?i)^[\s*]*(?:from|von|de|da|van|od|från|fra)\s*\*?\s*:\s*\*?\s*\S"#
    private static let headerMore = #"(?i)^[\s*]*(?:sent|date|to|subject|cc|gesendet|datum|an|betreff|envoyé|à|objet|enviado(?: el)?|fecha|para|asunto|inviato|data|a|oggetto|verzonden|aan|onderwerp|skickat|till|ämne|sendt|til|emne|wysłano|do|temat)\s*\*?\s*:"#
    private static let phone = #"(?i)^\s*(?:sent from my|sent from|get outlook for|von meinem .{2,40} gesendet|gesendet (?:von|mit)|envoyé de(?:puis)? mon|enviado desde mi|inviato da(?:l mio)? |verstuurd vanaf|enviado do meu|skickat från min|wysłane z).{0,60}$"#

    private static func has(_ line: String, _ pattern: String) -> Bool { line.range(of: pattern, options: .regularExpression) != nil }

    /// `own` are the names of the sender, in small letters.
    static func text(_ whole: String, own: Set<String>) -> String { withoutSignature(typed(whole).components(separatedBy: "\n"), own: own) }

    /// Without what they answered to or passed on, but with the signature.
    static func typed(_ whole: String) -> String {
        let lines = whole.components(separatedBy: "\n")
        var kept: [String] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            if line.hasPrefix(">") || line.hasPrefix(" >") { i += 1; continue }
            if ends.contains(where: { has(line, $0) }) { break }
            if has(line, headerStart), lines[(i + 1)..<min(i + 6, lines.count)].filter({ has($0, headerMore) }).count >= 2 { break }
            // The line in front of a quote may be cut in two or three.
            if let length = (1...3).first(where: { count in
                guard i + count <= lines.count else { return false }
                let parts = lines[i..<(i + count)]
                guard count == 1 || !parts.contains(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return false }
                let joined = parts.joined(separator: " ")
                return joined.count < 400 && attribution.contains { has(joined, $0) }
            }) {
                let next = lines[(i + length)...].first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                // Answers between the quoted lines are the owner's. Without marks nobody can tell them apart.
                guard let next, next.hasPrefix(">") else { break }
                i += length
                continue
            }
            // The usual sign for "here comes my signature".
            if line == "-- " || line == "--" || line == "\u{2014}" || has(line, #"^\s*_{8,}\s*$"#) { break }
            if !has(line, phone) { kept.append(line) }
            i += 1
        }
        return kept.joined(separator: "\n")
    }

    /// The one word below or beside "Thanks," near the end: "Nick", whatever the address book says.
    static func signed(_ typed: String) -> String? {
        let lines = typed.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        for index in lines.indices.suffix(8).reversed() {
            guard lines[index].wordCount <= 6 || index == lines.count - 1, let found = MailWords.signOff(in: lines[index]) else { continue }
            let name = !found.name.isEmpty ? found.name : found.start == lines[index].startIndex && index + 1 < lines.count ? lines[index + 1].trimmingCharacters(in: CharacterSet(charactersIn: ".,")) : ""
            guard name.count >= 2, name.first?.isUppercase == true, name.allSatisfy({ $0.isLetter || $0 == "-" }) else { return nil }
            return name
        }
        return nil
    }

    /// What stands below "Best, Nora" is a signature, whatever it says.
    static func withoutSignature(_ text: String, own: Set<String>) -> String { withoutSignature(text.components(separatedBy: "\n"), own: own) }

    private static func withoutSignature(_ lines: [String], own: Set<String>) -> String {
        var lines = lines
        let full = lines.indices.filter { !lines[$0].trimmingCharacters(in: .whitespaces).isEmpty }
        for (place, index) in full.enumerated().reversed() where place > 0 || full.count == 1 {
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            guard line.wordCount <= 6 else { continue }
            let next = place + 1 < full.count ? full[place + 1] : nil
            // "Best," with the name below it. Without a name it may be thanks in the middle of a mail.
            if let found = MailWords.signOff(in: line, own: own), found.start == line.startIndex {
                var end = found.name.isEmpty ? nil : Optional(index)
                if found.name.isEmpty, let next, next < lines.count, isName(lines[next], own) { end = next }
                guard let end else { continue }
                lines.removeSubrange((end + 1)...)
                break
            }
            // The name in full may stand below "Thanks, Nora" once more: go on upwards.
            if isName(line, own), place > 0 { lines.removeSubrange((index + 1)...) }
        }
        return lines.joined(separator: "\n").replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "Nora", "N." or "Nora Abara" of Nora Abara.
    static func isName(_ line: String, _ own: Set<String>) -> Bool {
        let parts = line.lowercased().split { !$0.isLetter && $0 != "-" }.map(String.init)
        guard (1...4).contains(parts.count), !own.isEmpty else { return false }
        return parts.allSatisfy { part in own.contains(part) || part.count == 1 && own.contains { $0.hasPrefix(part) } }
    }
}

/// What is nobody's business, not even in a list of words. In doubt a line
/// counts as private: there are always others to learn from.
enum MailPrivate {
    private static func pattern(_ text: String) -> NSRegularExpression { try! NSRegularExpression(pattern: text, options: .caseInsensitive) }

    private static let secret = pattern(
        #"\b(?:pass ?words?|pass ?codes?|passphrase|passwort|kennwort|zugangsdaten|zugangscode|mot de passe|code d'accès|contraseña|clave|parola d'ordine|wachtwoord|senha|lösenord|hasło|pin(?: code| number|-code)?|otp|one[- ]time|2fa|"#
        + #"verification|activation|token|secret|api[- ]?key|private key|recovery|log ?in|user ?name|credentials|combination|door code|gate code|alarm code|wi-?fi|codes?|vault|keys?|passport|licen[cs]e number|social security|ssn|"#
        + #"sozialversicherung\w*|steuer-?id\w*|national insurance|tax id|personalausweis\w*|reisepass\w*)\b"#)
    private static let number = pattern(
        // An account, a card, a phone number, a date of birth with its word.
        #"\b[A-Z]{2}\d{2}(?: ?[A-Z0-9]{4}){3,}|(?:\d[ .\-/()]?){7,}|\+\d{1,3}[ .\-/(]*\d|\b(?:iban|bic|swift|sort code|routing|account|konto\w*|kreditkarte\w*|credit card|debit card|cvv|cvc|born on|date of birth|birthday|geboren)\b"#)
    private static let address = pattern(
        #"\b\d{1,5}[a-z]?,? (?:\p{L}[\p{L}'.\-]* ){1,3}(?:street|st|road|rd|avenue|ave|lane|ln|drive|dr|boulevard|blvd|way|court|ct|place|pl|square|sq|terrace|close|crescent|row|quay|parkway|pkwy|highway|hwy)\b|"#
        + #"\p{L}+(?:straße|strasse|str\.|weg|platz|allee|gasse|ufer|damm|laan|straat|plein|gatan|vägen|gade|vej|veien)\s+\d+|\b(?:rue|avenue|calle|avenida|via|viale|piazza|rua|ulica|ul\.|aleja|plaza|paseo)\s+(?:\p{L}[\p{L}'.\-]* ){0,4}\p{L}[\p{L}'.\-]*,?\s+\d+|"#
        + #"\b\d{1,4},? (?:bis |ter )?(?:rue|avenue|boulevard|place|chemin|allée) |\b\d{5}(?:-\d{4})? \p{Lu}\p{Ll}+|\b[A-Z]{1,2}\d[A-Z\d]? ?\d[A-Z]{2}\b|\b(?:apartment|apt|suite|floor|flat|wohnung|stock|p\.?o\.? box)\.? ?#?\d+|\bmy (?:new )?address\b|\bzip code\b|\bpostcode\b"#)
    private static let health = pattern(
        #"\b(?:doctors?|gp|physician|hospital|clinic|surgery|surgeon|diagnos\w+|symptoms?|prescri\w+|medicat\w+|medicines?|pills?|tablets?|dos(?:e|age)|mg|blood|biops\w+|cancer|tumou?r|chemo\w*|therap\w+|psych\w+|depress\w+|anxiety|"#
        + #"diabet\w+|insulin|asthma|migraines?|allerg\w+|pregnan\w+|miscarriage|fertility|ivf|hiv|infection|antibiotic\w*|vaccin\w+|ultrasound|mri|ct scan|x-?ray|oncolog\w+|cardiolog\w+|neurolog\w+|dermatolog\w+|gyn\w*colog\w+|sick leave|"#
        + #"pharmac\w+|chemist|drugstore|dentist\w*|refills?|injections?|inhaler\w*|apotheke\w*|zahnarzt\w*|pharmacie|farmacia\w*|rehab|disabilit\w+|adhd|autis\w+|arzt|ärztin|krankenhaus|klinik|krank\w*|medikament\w*|tabletten|rezept|diagnose|schwanger\w*|befund|médecin|hôpital|médicament\w*|ordonnance|enceinte|médico|enfermedad|pastillas|embarazad\w+)\b|"#
        // How medicines are named.
        + #"\b\p{L}{3,}(?:pril|sartan|statin|olol|azepam|azolam|oxetine|triptyline|cillin|mycin|cycline|prazole|tidine|formin|gliptin|gliflozin|glutide|triptan|codone|profen|parin|xaban|mab|tinib|vir|setron|afil|dronate|thyroxine|idone|apine|zepine|barbital)\b|"#
        // And those that are known by a name of their own.
        + #"\b(?:ozempic|wegovy|mounjaro|zepbound|saxenda|victoza|trulicity|jardiance|januvia|lantus|humalog|novolog|zoloft|prozac|lexapro|celexa|paxil|cymbalta|effexor|wellbutrin|trintellix|xanax|valium|ativan|klonopin|ambien|"#
        + #"lunesta|abilify|seroquel|zyprexa|risperdal|lamictal|lithium|lyrica|neurontin|topamax|keppra|adderall|ritalin|concerta|vyvanse|strattera|elvanse|medikinet|viagra|cialis|levitra|propecia|accutane|humira|enbrel|stelara|"#
        + #"dupixent|cosentyx|remicade|keytruda|opdivo|herceptin|tamoxifen|xarelto|eliquis|pradaxa|plavix|lipitor|crestor|zocor|norvasc|nexium|prilosec|protonix|zantac|synthroid|euthyrox|premarin|clomid|gonal|yasmin|mirena|"#
        + #"nexplanon|truvada|descovy|biktarvy|paxlovid|tamiflu|valtrex|symbicort|advair|ventolin|spiriva|singulair|zyrtec|claritin|allegra|oxycontin|percocet|vicodin|tramadol|fentanyl|suboxone|methadone|antabuse|botox|insulin)\b"#)
    private static let money = pattern(
        #"[$€£¥]\s?\d|\d\s?(?:[$€£¥]|usd|eur|gbp|chf|euros?|dollars?|pounds|k\b)|\b(?:salar\w+|wages?|payslips?|bonus|loans?|mortgage|debts?|overdraft|bankrupt\w*|inherit\w+|alimony|tax(?:es)? (?:return|refund|bill)|pension|savings|broke|"#
        + #"gehalt\w*|lohn\w*|kredit\w*|darlehen|schulden|hypothek|erbe|steuererklärung|salaire|prêt|dettes?|sueldo|deudas?|préstamo|hipoteca|stipendio|debiti)\b"#)

    private static func has(_ text: String, _ pattern: NSRegularExpression) -> Bool { pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }

    static func isHealth(_ text: String) -> Bool { has(text, health) }
    static func isPrivate(_ sentence: String) -> Bool { [secret, number, address, health, money].contains { has(sentence, $0) } }

    /// The sentences that may be looked at. What stands beside a secret, or next
    /// to a word about health, goes with it: the code is often in the next line.
    /// A mail about health is left out as a whole.
    static func open(_ text: String, subject: String = "") -> [String] {
        guard !has(subject, health) else { return [] }
        let sentences = text.components(separatedBy: "\n").flatMap(CleanupPieces.sentences).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let marks = sentences.map { (isClosed: isPrivate($0), spreads: has($0, secret) || has($0, health) || has($0, address)) }
        guard sentences.filter({ has($0, health) }).count < 2 else { return [] }
        return sentences.indices.filter { index in
            !marks[index].isClosed && !(index > 0 && marks[index - 1].spreads) && !(index + 1 < marks.count && marks[index + 1].spreads)
        }.map { sentences[$0] }
    }
}
