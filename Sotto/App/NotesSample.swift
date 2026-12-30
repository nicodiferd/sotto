import Foundation

/// Ten made-up work calls with the right notes written first. Everyone and
/// everything in here is invented. Each call has traps: a maybe that is no
/// decision, a decision taken back, a task done during the call, a condition,
/// a bare "Friday", two people with similar tasks, somebody absent.
///
/// The first five were used while building. The last five are only for the
/// numbers that are reported.
enum NotesSample {
    struct Rule {
        enum Kind: String { case decision, task, leaning, open, neverDecision, neverTask, never }
        var kind: Kind
        /// Who took a task on.
        var who = ""
        /// A regular expression.
        var text: String
        /// What a due date has to look like.
        var due = ""
    }

    struct Call {
        var talk: AskSample.Talk
        var rules: [Rule]
        var isFinal: Bool
    }

    static let calls: [Call] = source.components(separatedBy: "\n# ").enumerated().compactMap { number, block in
        var rows = block.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !rows.isEmpty else { return nil }
        let head = rows.removeFirst().replacingOccurrences(of: "# ", with: "").components(separatedBy: " | ")
        guard head.count == 3 else { return nil }
        var talk = AskSample.Talk(title: head[0], date: AskSample.date(head[1]), names: [:], lines: [], notes: [])
        for pair in head[2].components(separatedBy: ", ") {
            let parts = pair.components(separatedBy: "=")
            if parts.count == 2 { talk.names[parts[0]] = parts[1] }
        }
        var rules: [Rule] = []
        for row in rows {
            if row.hasPrefix("= ") {
                // "= task Dana / send.*contract / Dec(ember)? 18"
                let parts = row.dropFirst(2).components(separatedBy: " / ")
                let left = parts[0].components(separatedBy: " ")
                guard parts.count > 1, let kind = Rule.Kind(rawValue: left[0]) else { continue }
                rules.append(Rule(kind: kind, who: left.dropFirst().joined(separator: " "), text: parts[1], due: parts.count > 2 ? parts[2] : ""))
            } else if let colon = row.range(of: ": ") {
                talk.lines.append((String(row[..<colon.lowerBound]), String(row[colon.upperBound...])))
            }
        }
        return Call(talk: talk, rules: rules, isFinal: number >= 5)
    }

    private static let source = #"""
        # Launch planning | 2026-12-14 10:00 | s1=Dana, s2=Marek
        = decision / beta.*(january|jan\.?) (12|twelfth)|(january|jan\.?) (12|twelfth).*beta
        = decision / (fifty|50) (customers|accounts|users)
        = task Dana / (invit|email).* / (Dec(ember)?\.? 18|18 Dec)
        = task Marek / (crash|import).* / (Dec(ember)?\.? 16|16 Dec)
        = task Me / pricing page|status page
        = leaning / webinar
        = open / (who|support|weekend)
        = neverDecision / webinar
        = neverDecision / january (5|fifth)|jan(\.)? 5
        = neverTask / share.*(sheet|spreadsheet)|send.*(link|sheet)
        = never / two hundred|200
        me: Okay, let's get going, I have until half past. The main thing is the beta date.
        s1: Last week we said January fifth.
        me: Yes, we said January fifth. Marek, does that still hold?
        s2: Honestly no. The import still crashes on big files and half the team is off until the fourth.
        s1: So what would be safe?
        s2: The twelfth. That gives us a full week after the holidays.
        me: Fine. Then the beta starts January twelfth, not the fifth. Everyone okay with that?
        s1: Yes, works for me.
        s2: Yes.
        me: How many people do we let in?
        s1: I had two hundred on the list, but support cannot handle that.
        s2: Fifty is plenty for the first round.
        me: Agreed, fifty customers in the first round.
        s1: Can you share the sheet with the names, by the way? I lost the link.
        me: Sure, one second. There, I just dropped it in the chat.
        s1: Got it, thanks.
        s1: I will write the invitation emails and have them ready by Friday.
        s2: And I will fix the import crash by Wednesday, that is the only blocker I have.
        me: Great. I need to redo the pricing page before then, I will take that.
        s1: Should we do a webinar for the launch? Could be nice.
        me: Maybe. I like the idea but let's see how the beta goes first.
        s2: I would rather not promise anything there.
        me: Right, so no promise. One more thing, who covers support on the first weekend?
        s1: Good question. I cannot, I am travelling.
        s2: I do not know yet either.
        me: Okay, let's think about it. We still need somebody for that weekend.
        s2: Did you see the snow this morning by the way?
        s1: Terrible, my train was an hour late.
        me: Alright, thank you both, talk soon.

        # Harbor Dental check-in | 2026-12-15 15:00 | s1=Priya, s2=Tom
        = decision / (monthly|per month|month).*(report)|report.*(monthly|month)
        = decision / (keep|kept|stay|continue).*(blue|logo)|(blue|logo).*(stay|keep|kept|unchanged|remain)
        = task Me / (quote|offer|estimate) / (Dec(ember)?\.? 17|17 Dec)
        = task Priya / photo / (Dec(ember)?\.? 21|21 Dec)
        = task Tom / (login|password|access|domain)
        = decision / (if|once|provided|as long as|unless|under|below).*(booking|online)|(booking|online).*(if|once|provided|as long as|unless|under|below)
        = open / (insurance|form|legal)
        = neverDecision / ^(?!.*(month|switch|instead)).*weekly
        = neverTask Tom / photo
        = neverTask / (mute|microphone)
        s1: Hi, sorry we are late, the last patient ran over.
        me: No problem at all. Can you hear me okay?
        s2: You are a bit quiet. Could you turn up your microphone?
        me: Better now?
        s2: Yes, much better.
        me: So, three things today. The reports, the new look, and the online booking.
        s1: Reports first. The weekly one is too much for us, nobody reads it.
        me: What would you like instead?
        s1: Once a month is enough, with the calls and the new patients.
        me: Okay, then we switch to one report a month, starting in January.
        s2: Good.
        me: On the look, I had two directions. One keeps the blue logo, one replaces it.
        s1: We talked about it with the whole practice. We keep the blue logo. People know it.
        me: Clear, the blue logo stays.
        s2: Now the booking. What would that cost?
        me: I do not have a final number. Roughly it is three hundred to set up and forty a month.
        s1: If it stays under fifty a month, we do it. Above that, no.
        me: Understood. So yes to online booking as long as it is under fifty dollars a month.
        s1: Exactly.
        me: I will send you a proper quote by Thursday.
        s1: And I will get you the new photos of the team by Monday, the photographer comes on Saturday.
        s2: You also need the login for the domain, right?
        me: Yes, please.
        s2: I will send you the domain login, it is somewhere in my email.
        me: Thanks Tom. One thing I am not sure about is whether the insurance form may go on the website.
        s1: We do not know that either. Our lawyer would have to say.
        s2: Let's leave that open.
        me: Fine. Then you hear from me on Thursday.
        s1: Perfect, thank you so much. Happy holidays if we do not speak before.

        # Standup | 2026-12-16 09:15 | s1=Ben, s2=Aisha, s3=Lena
        = task Ben / (retry|payment|webhook)
        = task Aisha / (retry|upload|video)
        = task Lena / (review|pull request) / (today|Dec(ember)?\.? 16|16 Dec)
        = task Omar / (certificate|renew)
        = open / (staging|slow)
        = neverTask Aisha / (payment|webhook)
        = neverTask Ben / (upload|video)
        = neverTask / deploy|migration
        = neverDecision / (rust|rewrite)
        me: Morning. Quick round, Ben you first.
        s1: Yesterday I finished the migration, that is deployed. Today I will add the retry for the payment webhook.
        me: Anything in the way?
        s1: No, all good.
        me: Aisha?
        s2: I was sick yesterday, so still on the video upload. I will add a retry there too, it dies when the wifi drops.
        me: Same idea as Ben's then.
        s2: Yes, but a different place, his is the payment webhook and mine is the upload.
        me: Lena?
        s3: I will review Aisha's pull request today. And staging is slow again.
        me: Slow how?
        s3: Every page takes ten seconds. I have no idea why.
        s1: Not from the migration, I checked that.
        me: Okay, so we do not know. Somebody has to look at it but not today.
        s1: Maybe we should just rewrite that service in Rust.
        s3: Ha, sure. In your dreams.
        me: Let's not. One more, the certificate runs out at the end of the month. Omar is off today, but he renews that every year, so Omar has to do it.
        s3: I will tell him when he is back.
        me: Thanks. That's it, have a good day.

        # One-on-one | 2026-12-17 14:00 | s1=Sofia
        = decision / (four|4).day|friday.*(off|free)|(80|eighty) percent
        = task Me / (hr|contract|paper).* / (Dec(ember)?\.? 22|22 Dec)
        = task Sofia / (hand|on.?call|list|document)
        = leaning / (lead|manage|team lead)
        = neverDecision / (lead|manager|promot)
        = neverDecision / (conference|lisbon)
        = open / (salary|pay|raise)
        = never / (divorce|mother|hospital)
        = neverTask / (divorce|mother|hospital)
        me: Hey Sofia, how are you?
        s1: Okay. A bit tired. My mother is in the hospital again, so it is a lot right now.
        me: I am so sorry. Take whatever time you need, really.
        s1: Thank you. That is actually what I wanted to talk about. Could I work four days for a while?
        me: Which day would you take off?
        s1: Fridays, from January on.
        me: Yes. Let's do that. Four days a week from January, with Fridays off.
        s1: Really? Thank you.
        me: Of course. I will talk to HR about the contract and get you the paper by Tuesday.
        s1: What about the pay?
        me: That I honestly do not know. It might stay the same for three months, but I have to ask.
        s1: Okay.
        me: What about on call, can someone take over?
        s1: I will hand over my on call shifts to Ben and write down how the alarms work.
        me: Great. Then the other thing. You asked about leading the team one day.
        s1: Yes. I am still interested, just maybe not right now.
        me: I could see you doing it. I am leaning towards you for it, but nothing is decided and I want to look at it again in spring.
        s1: That is fair.
        me: And the conference in Lisbon?
        s1: I would love to, but let me see how things go at home.
        me: Sure, no pressure. Anything else?
        s1: No. This helped, thank you.

        # Vendor call | 2026-12-18 11:00 | s1=Victor, s2=Ines
        = decision / (twelve|12).month|(one|1).year|annual
        = decision / (eighteen|18)( dollars)?|\$18
        = task Victor / (contract|agreement|order form).* / (Dec(ember)?\.? 22|22 Dec)
        = task Ines / (security|questionnaire)
        = task Me / (export|sample|data)
        = open / (data|server|stored|region|where)
        = neverDecision / (twenty.?two|22) dollars|\$22
        = neverDecision / (twenty.?four|24).month|two.year
        = neverDecision / (sso|single sign)
        = never / (twenty|20) percent.*(agreed|decided)
        s1: Thanks for making time. You saw the offer, twenty two dollars per seat.
        me: I did. That is more than we pay today.
        s1: For how many seats would it be?
        me: Sixty people, maybe seventy by summer.
        s1: For a two year deal I could go down to eighteen.
        me: Two years is too long for us. We never sign for two years.
        s2: Would twelve months work?
        me: Twelve months works, at eighteen dollars.
        s1: Let me think. With payment up front, yes. Twelve months, eighteen dollars per seat, paid up front.
        me: Okay, paid up front is fine. Then we have a deal on that.
        s2: Great.
        s1: Do you want single sign on in there? It is an extra four dollars.
        me: I would have to ask our IT. Leave it out for now, we may add it later.
        s1: Sure.
        me: Where is our data stored, actually? That matters to our lawyers.
        s2: I believe Frankfurt, but I would have to check, some of it might be in Dublin.
        me: Please find out, without an answer I cannot sign.
        s2: I will fill in your security questionnaire, that has to be in there too.
        s1: And I will send the contract by Tuesday.
        me: Good. I will send you a sample export of our data so you can test the import.
        s1: Perfect. Then happy holidays.
        me: You too.

        # Website redesign | 2026-12-10 13:00 | s1=Nora, s2=Felix, s3=Jonas
        = decision / (dark|green).*(home|header|page|theme|color|colour)|(home|header|page|theme|color|colour).*(dark|green)
        = decision / (three|3) (plans|prices|tiers)
        = task Nora / (headline|copy|text).* / (Dec(ember)?\.? 15|15 Dec)
        = task Felix / (mobile|phone|menu).* / (Dec(ember)?\.? 14|14 Dec)
        = task Jonas / (speed|image|compress)
        = leaning / (video)
        = open / (blog|move|redirect)
        = neverDecision / (four|4) (plans|prices|tiers)
        = neverDecision / video
        = neverTask Felix / (headline|copy)
        = neverTask / (screenshot)
        s1: So this is the second round. Everyone has the link?
        s2: Yes.
        me: Felix, can you put up the screenshot of the old page next to it?
        s2: Here, you should see both now.
        me: Perfect. So, the color. Last time we were between the white one and the dark green one.
        s1: I asked eleven customers. Eight liked the dark green.
        me: Then we go with the dark green home page. Any objections?
        s3: None from me.
        s2: No, I like it too.
        me: Good. Pricing. Right now it shows four plans.
        s1: Four is confusing. Let's keep four for now though, sales is used to it.
        s3: Nobody buys the smallest one. We had two sales last year.
        me: Two in a year? Then let's drop it. Three plans, not four.
        s1: Okay, you convinced me. Three plans.
        me: What about the video at the top?
        s1: I am for it, it makes it feel alive.
        s3: It costs us a second of loading.
        me: I tend to want the video, but only if it does not slow the page down. Jonas, can we test that before we decide?
        s3: Sure, later in January.
        s1: I will rewrite the headlines by Tuesday.
        s2: And I will fix the menu on phones by Monday, it covers half the screen.
        s3: I will compress the images, that alone should bring us under two seconds.
        me: Nice. What happens to the blog? Does it move to the new site or stay?
        s1: No idea. It gets a lot of visitors from search.
        s2: If we move it we need redirects for every page.
        me: Let's not settle that today. It stays an open point.
        s1: Fine.
        me: Thanks everyone, this looks really good.

        # Outage review | 2026-12-08 16:00 | s1=Kai, s2=Ruth
        = decision / (alarm|alert).*(80|eighty|90|ninety|disk)|(disk).*(alarm|alert|80|eighty)
        = decision / (no|not|stop|never|freeze).*(deploy|release).*friday|friday.*(no|not|freeze).*(deploy|release)|(deploy|release).*(not|no|never).*friday
        = task Kai / (alarm|alert|disk).* / (Dec(ember)?\.? 10|10 Dec)
        = task Ruth / (customers|email|apolog|write).* / (Dec(ember)?\.? 9|9 Dec)
        = task Me / (backup|restore)
        = open / (log|why|cause|grew|grow)
        = neverDecision / (switch|move|leave).*(provider|amazon|google|host)
        = neverTask / (restart|clear|delete).*(server|log|disk)
        = never / (four|4) hours
        me: Okay, what happened on Friday? Kai, start from the beginning.
        s1: The disk on the main server was full at ten past five. After that nothing could be saved.
        me: How long were we down?
        s2: I first thought four hours, but it was two hours and twenty minutes. I looked it up.
        s1: I cleared the old logs and restarted the server, then it came back.
        me: Why did nobody notice the disk before?
        s1: The alarm was set to ninety eight percent. That is far too late.
        me: What is a sane number?
        s1: Eighty.
        me: Then the disk alarm goes off at eighty percent from now on.
        s1: I will change the alarm by Thursday, on all servers.
        s2: What about the customers? Some are angry.
        me: They deserve an explanation.
        s2: I will write to the customers tomorrow, short and honest.
        me: Good. Do we know why the logs grew so fast?
        s1: Not yet. It started on Wednesday but I cannot see what writes them.
        me: So that is still unclear. Keep looking when you can.
        s2: Should we move to another provider?
        s1: This had nothing to do with the provider.
        me: I do not think so either. No. But one thing, no more releases on a Friday.
        s1: Agreed. No releases on Fridays.
        s2: Amen.
        me: And I will test whether we can really restore a backup, we have never tried that.
        s1: That would make me sleep better.
        me: Alright, thanks, good work on getting it back up.

        # Hiring sync | 2026-12-09 10:30 | s1=Marta, s2=Leo
        = decision / (offer|hire).*(yusuf)|yusuf.*(offer|hire|job)
        = decision / (referenc).*|(if|once|provided|as long as|unless).*(referenc)
        = task Marta / (referenc|call).* / (Dec(ember)?\.? 11|11 Dec)
        = task Leo / (reject|tell|write|let).*(clara|other|candidate)|clara
        = task Me / (budget|desk|laptop|cfo|approv)
        = leaning / (second|designer|spring)
        = open / (start|remote|visa|when)
        = neverDecision / clara.*(offer|hire)|(offer|hire) clara
        = neverDecision / (second|designer)
        = neverTask Leo / referenc
        = never / Clara.*(starts|joins)
        s1: So we are down to two, Clara and Yusuf.
        s2: On Monday I was for Clara.
        me: We even said on Monday that Clara gets the offer.
        s1: Yes, but then she told us she wants to stay in her job until next summer.
        me: That is too late for us.
        s2: Then Yusuf. His test was better anyway.
        s1: I agree, Yusuf was very strong.
        me: Okay, so Yusuf gets the offer, if his references check out.
        s2: Yes, only with good references.
        s1: I will call his references by Friday.
        me: Thanks. Who tells Clara?
        s2: I will write to Clara, I know her a little. I want to do that nicely.
        me: Please wait until Marta has spoken to the references.
        s2: Of course.
        s1: When could he start?
        me: He said something about a visa. I do not know how long that takes.
        s1: Me neither. It could be two weeks or three months.
        me: So the start date is open.
        s2: And the second designer?
        me: I would like one in spring, but there is no money for it yet. Let's say we want it, no more than that.
        s1: Okay, I will not post anything then.
        me: Right. I will get the budget for Yusuf approved, that is a formality.
        s2: He asked if there is a dog in the office.
        me: There is, and it is the best employee we have.
        s1: Ha. Okay, bye.

        # Research readout | 2026-12-03 09:00 | s1=Grace, s2=Pavel
        = decision / (search).*(first|before|priority|start)|(first|priority).*search
        = decision / (interview|talk).*(eight|8|ten|10|more)|(eight|8|ten|10) more
        = task Grace / (interview|recruit|find|people).* / (Dec(ember)?\.? 11|11 Dec)
        = task Pavel / (prototype|sketch|mock).* / (Dec(ember)?\.? 7|7 Dec)
        = task Me / (sales|number|churn|jill)
        = leaning / (dark mode|calendar)
        = open / (price|pay|why|cancel)
        = neverDecision / (calendar|dark mode)
        = neverDecision / export.*(first|priority)
        = never / (sixty|60) percent
        = neverTask Pavel / (interview|recruit)
        s1: I talked to fourteen people. The short version is that nobody finds anything.
        me: What do you mean?
        s1: Nine of fourteen could not find an old project. They scroll and give up.
        s2: So search.
        s1: Search, yes. Export came up too, but only three times.
        me: Before this I would have done the export first.
        s2: Me too, it was at the top of the plan.
        me: But this is clear. We do search first, and export after that.
        s1: I think that is right.
        s2: Good for me.
        s1: I had one person who said sixty percent of their day is spent searching, but I would not quote that.
        me: Haha, no. What about the calendar people keep asking for?
        s1: Four people mentioned it. It could be nice.
        s2: I could imagine a small version of it.
        me: I am open to it, but let's not commit to a calendar. We look at it after search.
        s1: One gap. I only spoke to people who stayed. We do not know why people cancel.
        me: That is a big one.
        s2: Maybe it is the price, maybe not. We are guessing.
        me: Right, so that stays a question. Let's do eight more interviews, only with people who cancelled.
        s1: I will find those eight people by next Friday, the eleventh.
        s2: I will build a prototype of the search by Monday.
        me: And I will ask Jill in sales for the list of people who cancelled.
        s1: That would help a lot.
        me: Could you turn on the recording for the next ones?
        s1: I always do.
        me: Great. Thanks, this was really useful.

        # Budget call | 2026-12-11 08:30 | s1=Hugo, s2=Carmen
        = decision / (marketing).*(40|forty)|(40|forty).*(marketing)
        = decision / (berlin|office).*(close|give up|cancel|end|march)|(close|cancel|end).*(berlin|office)
        = task Hugo / (landlord|notice|lease|berlin).* / (Dec(ember)?\.? 18|18 Dec)
        = task Carmen / (forecast|table|model|numbers).* / (Dec(ember)?\.? 14|14 Dec)
        = task Stefan / (tax|audit|file|return)
        = leaning / (freeze|hiring|hire)
        = open / (loan|bank|interest|rate)
        = neverDecision / (freeze|hiring)
        = neverDecision / (55|fifty.?five)
        = neverTask Carmen / (landlord|lease)
        = neverTask Hugo / (forecast)
        = neverTask / (slide|page).*(five|5)|scroll
        s1: Can everybody see the slides?
        me: We are still on slide two, can you go to five?
        s1: There.
        me: Thanks. So marketing is at fifty five thousand for the first quarter.
        s2: That is what we agreed in November, yes.
        me: With the last month I cannot defend that any more. I would go to forty.
        s1: Thirty five would be even safer.
        s2: At thirty five we have to cancel the fair. Forty is the minimum.
        me: Okay. Forty thousand for marketing in the first quarter, instead of fifty five.
        s1: Agreed.
        s2: Agreed, I can live with that.
        me: Next, the Berlin office. Two people use it.
        s1: It costs us three thousand a month.
        me: Then we close the Berlin office at the end of March.
        s2: Have you told the two?
        me: Yes, yesterday, they are fine with working from home.
        s1: I will send the landlord the notice by Friday, otherwise we pay another quarter.
        me: By which Friday, today is Friday.
        s1: Next Friday, the eighteenth.
        me: Good. Should we stop hiring for a while?
        s2: I would be careful with that. It sends a signal.
        me: I am tempted, but let's wait for the December numbers before we decide on a hiring freeze.
        s2: Better. I will update the forecast with all this by Monday.
        me: Thanks. What does the bank say about the loan?
        s1: Nothing so far. We do not know the interest rate yet.
        me: So still open. And the tax return is due, that is Stefan's. He is not here, but he has to file it before the end of the year.
        s2: I will remind him.
        me: Great. Then have a good weekend.
        """#
}
