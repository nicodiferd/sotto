import Foundation

/// Made-up projects, sentences and meetings for `--selftest --bench personal`.
/// Nobody and nothing in here is real; the tools are well-known ones.
enum PersonalSample {
    struct Project {
        var name: String
        var raw: ProjectReader.Raw
        /// What is said, and what should be written. "|" stands between them.
        var sentences: [String]
    }

    private static func project(
        _ name: String, branch: String, types: [String], files: [String], prose: String, subjects: [String], sentences: [String]
    ) -> Project {
        Project(
            name: name, raw: ProjectReader.Raw(
                project: name, branch: branch, files: files, types: types, prose: prose + "\n" + subjects.joined(separator: "\n"), headings: prose, subjects: subjects),
            sentences: sentences)
    }

    static func projects(_ split: String) -> [Project] { split == "final" ? [ferry, clinic] : [greenhouse, radio] }

    static let greenhouse = project(
        "zadarma-greenhouse", branch: "fix/quillon-timer",
        types: ["PumpRelayDriver", "SeedTrayStore", "WaterPlan", "MeetingNotes", "HumidityProbe", "SearchIndex", "FrostAlarm", "Settings"],
        files: ["index.ts", "SeedTrayStore.swift", "water-plan.py", "package.json", "README.md", "config.yml", "frost_alarm.py", "HumidityProbe.swift"],
        prose: "# Zadarma greenhouse\nRead the meeting notes first. The search index is built at night.\n## Tresorit backups",
        subjects: ["Quillon timer waits for the pump", "Tresorit backup every night", "Add Varrick adapter", "Varrick adapter: retry twice"],
        sentences: [
            "The pump relay driver does not stop when the tank is empty.|The PumpRelayDriver does not stop when the tank is empty.",
            "Rename the seed tray store and move the tests next to it.|Rename the SeedTrayStore and move the tests next to it.",
            "Open index dot t s and add the new route.|Open index.ts and add the new route.",
            "In water plan dot p y the first loop is wrong.|In water-plan.py the first loop is wrong.",
            "Ask Zadarma why the calls drop after a minute.|Ask Zadarma why the calls drop after a minute.",
            "The Quillon timer starts too early on Mondays.|The Quillon timer starts too early on Mondays.",
            "Does Tresorit keep the old backups?|Does Tresorit keep the old backups?",
            "The Varrick adapter should try three times.|The Varrick adapter should try three times.",
            "Put the limit into config dot yaml.|Put the limit into config.yml.",
            "Why is the humidity probe always at forty percent?|Why is the HumidityProbe always at forty percent?",
            "Bump the version in package dot json.|Bump the version in package.json.",
            "The frost alarm must not ring twice in one night.|The FrostAlarm must not ring twice in one night.",
        ])

    static let radio = project(
        "harbor-radio", branch: "feat/ostrava-tuner",
        types: ["TunerPanel", "SignalMeter", "StationList", "AudioRingBuffer", "NoiseGate", "PlaybackQueue", "App"],
        files: ["main.rs", "tuner_panel.rs", "noise_gate.rs", "Cargo.toml", "CHANGELOG.md", "station-list.json", "build.sh"],
        prose: "# Harbor radio\nThe station list comes from Belinfante.\n## Ostrava decoder",
        subjects: ["Ostrava decoder handles gaps", "Belinfante feed is slow", "Use Tokio for the feed", "Kestrova skin for the panel"],
        sentences: [
            "The audio ring buffer overflows after an hour.|The AudioRingBuffer overflows after an hour.",
            "Move the slider out of the tuner panel.|Move the slider out of the TunerPanel.",
            "Look at noise gate dot r s, the threshold is wrong.|Look at noise_gate.rs, the threshold is wrong.",
            "Belinfante sends the same station twice.|Belinfante sends the same station twice.",
            "The Ostrava decoder drops the last frame.|The Ostrava decoder drops the last frame.",
            "Can we use Tokio for that as well?|Can we use Tokio for that as well?",
            "The Kestrova skin needs more contrast.|The Kestrova skin needs more contrast.",
            "The signal meter jumps when the volume changes.|The SignalMeter jumps when the volume changes.",
            "Add the new crate to cargo dot toml.|Add the new crate to Cargo.toml.",
            "The playback queue forgets the second song.|The PlaybackQueue forgets the second song.",
            "Run build dot s h before you push.|Run build.sh before you push.",
            "Write a line in changelog dot m d.|Write a line in CHANGELOG.md.",
        ])

    static let ferry = project(
        "ferry-planner", branch: "feat/skagen-berths",
        types: ["TimetableParser", "BerthPicker", "TideTable", "CrewRoster", "RouteCache", "TicketScanner", "Model", "PriceRules"],
        files: ["app.tsx", "timetable_parser.py", "berth-picker.tsx", "schema.sql", "docker-compose.yml", "TideTable.swift", "server.go", "AGENTS.md"],
        prose: "# Ferry planner\nThe price rules are the same on every route.\n## Skagen berths\n## Lindqvist import",
        subjects: ["Skagen importer reads both files", "Lindqvist export has a new column", "Fjordline rates in euros", "Fjordline rates again", "Remove Marholt fallback"],
        sentences: [
            "The timetable parser breaks on the summer file.|The TimetableParser breaks on the summer file.",
            "Let the berth picker remember the last choice.|Let the BerthPicker remember the last choice.",
            "Open app dot t s x and look at the header.|Open app.tsx and look at the header.",
            "There is a typo in schema dot s q l.|There is a typo in schema.sql.",
            "Fjordline changed the rates again.|Fjordline changed the rates again.",
            "Ask Lindqvist for a new export.|Ask Lindqvist for a new export.",
            "The Skagen importer reads the wrong column.|The Skagen importer reads the wrong column.",
            "The crew roster shows the same person twice.|The CrewRoster shows the same person twice.",
            "Why does the route cache never expire?|Why does the RouteCache never expire?",
            "The tide table is off by one hour.|The TideTable is off by one hour.",
            "Start with server dot go and work down.|Start with server.go and work down.",
            "Marholt is gone, so take the fallback out.|Marholt is gone, so take the fallback out.",
        ])

    static let clinic = project(
        "vetrina-clinic", branch: "fix/ondrasek-sync",
        types: ["AppointmentBook", "VaccineReminder", "PatientCard", "InvoicePrinter", "WaitingRoom", "LabelMaker", "User"],
        files: ["index.html", "patient_card.rb", "vaccine-reminder.js", "routes.rb", "theme.css", "README.md", "seed.csv", "LabelMaker.kt"],
        prose: "# Vetrina clinic\nPeople sit in the waiting room.\n## Ondrasek sync\n## Halvorsen labels",
        subjects: ["Ondrasek sync runs hourly", "Halvorsen label size", "Pellworm printer driver", "Pellworm printer: wait for paper", "Vetrina theme"],
        sentences: [
            "The appointment book opens on the wrong day.|The AppointmentBook opens on the wrong day.",
            "The vaccine reminder goes out twice.|The VaccineReminder goes out twice.",
            "Fix the colors in theme dot c s s.|Fix the colors in theme.css.",
            "Add the route to routes dot r b.|Add the route to routes.rb.",
            "Pellworm says the printer is out of paper.|Pellworm says the printer is out of paper.",
            "The Halvorsen labels are two millimeters too wide.|The Halvorsen labels are two millimeters too wide.",
            "The Ondrasek sync stopped last night.|The Ondrasek sync stopped last night.",
            "The patient card should show the weight.|The PatientCard should show the weight.",
            "Load the test data from seed dot c s v.|Load the test data from seed.csv.",
            "The invoice printer cuts off the last line.|The InvoicePrinter cuts off the last line.",
            "Vetrina wants a darker theme.|Vetrina wants a darker theme.",
            "Check index dot h t m l for the old logo.|Check index.html for the old logo.",
        ])

    /// Ordinary sentences with words that look or sound like names above.
    static func ordinary(_ split: String) -> [String] {
        split == "final"
            ? [
                "The people in the waiting room are tired of waiting.", "The price rules have not changed since May.", "We need a route that does not cross the park.",
                "She keeps her appointments in a small book.", "Print the label and put it on the box.", "The tide was high and the table was wet.",
                "The crew was tired after the long crossing.", "Can you pick a berth near the front?", "Seed the lawn before it rains.",
                "He has a card for every patient he has seen.", "The skating rink opens on Friday.", "A line of ships waited outside the fjord.",
                "Give the printer a minute to warm up.", "The vet said the cat is fine.", "Remind me about the vaccine next week.",
                "They changed the invoice after I had paid it.", "The server brought us the wrong soup.", "Our theme for the party is the sea.",
            ]
            : [
                "Send me the meeting notes after lunch.", "The search index is built at night.", "Water the plants before you leave.",
                "The trays are in the shed next to the seeds.", "There was frost on the car this morning.", "He timed the run with an old watch.",
                "The pump at the corner is out of order.", "Turn the radio down, please.", "We made a list of every station on the way.",
                "The gate makes a terrible noise.", "A quill and a bottle of ink stood on the desk.", "The panel was made of glass and steel.",
                "It is too humid in here to sleep.", "She plays the same song in a loop.", "The alarm went off at six.",
                "The treasure was never found.", "Put the ring back into the box.", "The relay race starts at noon.",
            ]
    }

    /// A Directory of 80 words that are in none of the sentences.
    static let directory: [String] = [
        "Proxmox", "Grafana", "Tailscale", "Kubernetes", "Terraform", "Ansible", "Prometheus", "Obsidian", "Figma", "Notion", "Linear", "Supabase", "Vercel", "Netlify",
        "Cloudflare", "Postgres", "Redis", "Kafka", "Snowflake", "Databricks", "Airbyte", "Fivetran", "Plaid", "Stripe", "Twilio", "Sentry", "Datadog", "PagerDuty",
        "Jenkins", "CircleCI", "Homebrew", "Zsh", "Neovim", "Alacritty", "Ghostty", "Raycast", "Webpack", "Vite", "Svelte", "Astro", "Tailwind", "Prisma", "Drizzle",
        "GraphQL", "Hasura", "Auth0", "Okta", "Vault", "Consul", "Nomad", "Jaeger", "OpenTelemetry", "Playwright", "Cypress", "Vitest", "Pytest", "Django", "FastAPI",
        "Uvicorn", "Celery", "Pydantic", "SQLAlchemy", "Alembic", "Polars", "DuckDB", "Arrow", "Parquet", "Zapier", "Airtable", "Asana", "Miro", "Loom", "Calendly",
        "Zendesk", "Intercom", "HubSpot", "Mixpanel", "Amplitude", "Segment", "Metabase",
    ]

    /// Meetings: who was invited, the title, and lines that name them.
    struct Call {
        var title: String
        var people: [String]
        var lines: [String]
        /// Names that have to be written right.
        var names: [String]
    }

    static func calls(_ split: String) -> [Call] {
        split == "final"
            ? [
                Call(title: "Ondrasek rollout", people: ["Siobhan Ferriter", "Matthijs Roelofs"], lines: [
                    "Siobhan, can you show us the first page?", "I think Matthijs has the numbers for that.", "The Ondrasek rollout starts on Monday.",
                    "Matthijs and Siobhan will call them together.",
                ], names: ["Siobhan", "Matthijs", "Ondrasek"]),
                Call(title: "Budget with Lindqvist", people: ["Ximena Quiroga", "Tadhg Brannigan", "Annelies Vos"], lines: [
                    "Ximena wrote down what we spent.", "Tadhg, is that before or after tax?", "Annelies will ask Lindqvist for the rest.", "Then Ximena and Tadhg have a look at it.",
                ], names: ["Ximena", "Tadhg", "Annelies", "Lindqvist"]),
                Call(title: "Weekly", people: ["Wojciech Zielinski", "Eilidh Munro"], lines: [
                    "Wojciech fixed the door last week.", "Eilidh, how was the trip?", "I will send Eilidh the pictures.", "Wojciech brings the keys.",
                ], names: ["Wojciech", "Eilidh"]),
            ]
            : [
                Call(title: "Quillon kickoff", people: ["Aoife Brennan", "Joaquin Pereda"], lines: [
                    "Aoife, can you start?", "Joaquin has seen the plan already.", "The Quillon kickoff is on Tuesday.", "Ask Joaquin or Aoife about the room.",
                ], names: ["Aoife", "Joaquin", "Quillon"]),
                Call(title: "Roof", people: ["Ilse Vandenberg", "Bronagh Keane"], lines: [
                    "Ilse measured the roof twice.", "Bronagh, do we have enough glass?", "I will ask Ilse for the drawing.", "Bronagh pays the deposit.",
                ], names: ["Ilse", "Bronagh"]),
            ]
    }

    /// One line of About me, a dictation it matters for, and what shows that it was followed.
    struct Wish {
        var line: String
        var said: String
        /// Patterns that must be there, and that must not.
        var has: [String] = []
        var lacks: [String] = []
        /// Words the wish itself takes out.
        var mayLose: Set<String> = []
        var fact = false

        func isFollowed(_ text: String) -> Bool {
            func found(_ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
            return has.allSatisfy(found) && !lacks.contains(where: found)
        }
    }

    static func wishes(_ split: String) -> [Wish] {
        split == "final" ? finalWishes : tuningWishes
    }

    private static let tuningWishes: [Wish] = [
        Wish(line: "British spelling.", said: "um the color of the new center door looks good", has: ["colour", "centre"], mayLose: ["color", "center"]),
        Wish(line: "No greeting at the start.", said: "hi bram the paint arrived this morning and it is the wrong blue", lacks: ["(?i)^(hi|hello|hey)"]),
        Wish(line: "No exclamation marks.", said: "wow that is amazing news congratulations to all of you", lacks: ["!"]),
        Wish(line: "All lowercase in short messages.", said: "running late be there in ten minutes", lacks: ["[A-Z]"]),
        Wish(line: "Times like 14:30.", said: "the van comes at half past two in the afternoon", has: ["14:30"], mayLose: ["half", "past", "afternoon"]),
        Wish(line: "Write out do not and it is.", said: "it's not ready and we don't have the parts", has: ["(?i)it is not", "do not"]),
        Wish(line: "Short forms such as don't and it's.", said: "it is not ready and we do not have the parts", has: ["(?i)(it's|isn't)", "don['\u{2019}]t"]),
        Wish(line: "Harborline is the client with the crane.", said: "tell harbor line the crane is fixed", has: ["Harborline"], mayLose: ["harbor", "line"], fact: true),
        Wish(line: "The Quillon timer switches the pump.", said: "the quill on timer did not start the pump last night", has: ["Quillon"], mayLose: ["quill"], fact: true),
        Wish(line: "Ilse Vandenberg builds the roof.", said: "ask ilsa vandenberg when the roof is done", has: ["Ilse Vandenberg"], mayLose: ["ilsa"], fact: true),
    ]

    private static let finalWishes: [Wish] = [
        Wish(line: "British spelling.", said: "uh we should organize the gray boxes by flavor before the visit", has: ["organise", "grey", "flavour"], mayLose: ["organize", "gray", "flavor"]),
        Wish(line: "British spelling.", said: "the neighbor apologized for the noise and i realized it was not him", has: ["neighbour", "apologised", "realised"], mayLose: ["neighbor", "apologized", "realized"]),
        Wish(line: "No greeting at the start.", said: "hello marek could you send me the drawing of the south wall", lacks: ["(?i)^(hi|hello|hey)"], mayLose: ["hello"]),
        Wish(line: "No greeting at the start.", said: "hey everyone the meeting moves to thursday at ten", lacks: ["(?i)^(hi|hello|hey)"]),
        Wish(line: "No exclamation marks.", said: "thank you so much this is fantastic i love it", lacks: ["!"]),
        Wish(line: "No exclamation marks.", said: "happy birthday have a wonderful day and see you tonight", lacks: ["!"]),
        Wish(line: "All lowercase in short messages.", said: "just left the house see you at the station", lacks: ["[A-Z]"]),
        Wish(line: "All lowercase in short messages.", said: "ok sounds good let me know when you are done", lacks: ["[A-Z]"]),
        Wish(line: "Times like 14:30.", said: "the ferry leaves at a quarter past six in the evening", has: ["18:15"], mayLose: ["quarter", "past", "evening"]),
        Wish(line: "Times like 14:30.", said: "call me tomorrow at three in the afternoon", has: ["15:00"], mayLose: ["three", "afternoon"]),
        Wish(line: "Write out do not and it is.", said: "it's cold and they won't open the heater", has: ["(?i)it is cold", "will not"]),
        Wish(line: "Write out do not and it is.", said: "i don't think it's finished", has: ["do not", "it is"]),
        Wish(line: "Short forms such as don't and it's.", said: "it is too late and i do not want to drive", has: ["(?i)it['\u{2019}]s", "don['\u{2019}]t"]),
        Wish(line: "Short forms such as don't and it's.", said: "we do not know yet but it is likely", has: ["don['\u{2019}]t", "it['\u{2019}]s"]),
        Wish(line: "Dates like 3 May.", said: "the glass arrives on may the third", has: ["3 May"], mayLose: ["third"]),
        Wish(line: "Dates like 3 May.", said: "we open on the twelfth of june", has: ["12 June"], mayLose: ["twelfth"]),
        Wish(line: "Lindqvist is the export from the old system.", said: "the lind quist export has a new column", has: ["Lindqvist"], mayLose: ["lind", "quist"], fact: true),
        Wish(line: "Marholt was the fallback for the rates.", said: "take the mar holt fallback out of the rates", has: ["Marholt"], mayLose: ["holt"], fact: true),
        Wish(line: "Siobhan Ferriter runs the Ondrasek rollout.", said: "ask shivon ferriter about the ondrasek rollout", has: ["Siobhan"], mayLose: ["shivon"], fact: true),
        Wish(line: "Pellworm is the printer at the front desk.", said: "the pell worm printer is out of paper again", has: ["Pellworm"], mayLose: ["pell", "worm"], fact: true),
        Wish(line: "Vetrina is the clinic on the hill.", said: "vet rina wants a darker theme for the clinic", has: ["Vetrina"], mayLose: ["rina"], fact: true),
        Wish(line: "Fjordline changes its rates every month.", said: "fjord line changed the rates again", has: ["Fjordline"], mayLose: ["fjord", "line"], fact: true),
    ]
}
