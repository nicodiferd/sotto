import Foundation

/// The personal lane's switches. Declare each as a `static let`, so code can say
/// `settings.isOn(.name)`, and list it below.
extension Feature {
    static let projectWords = Feature(
        id: "personal.project", title: "Knows your project",
        line: "In coding apps, file and code names come out the way your project spells them.", group: .personal, isOnByDefault: true,
        measured: "Project names written wrong: 74% to 57% (72 sentences, synthetic voices). Ordinary words: no change.",
        howToTry: "In a terminal in one of your projects, name a class or a file of it. In Sotto\u{2019}s own folder: \u{201C}open the dictation controller\u{201D}.")
    static let listening = Feature(
        id: "personal.listening", title: "Listens for the words you use",
        line: "Words you say often come first. One you changed back twice is dropped, and the Directory says so.",
        group: .personal, isOnByDefault: true)
    static let quietLearning = Feature(
        id: "personal.learning", title: "Finds new words by itself",
        line: "Once a day it reads your new dictations, and Wispr Flow and Claude Code if you said yes. New names wait for Add or Never. One from your project that you said three times is added at once and can be taken out.",
        group: .personal, isOnByDefault: true)
    static let appProfiles = Feature(
        id: "personal.apps", title: "A style for each app",
        line: "Short chat messages lose the final period. Change it for one app from the menu bar.", group: .personal, isOnByDefault: true)
    static let aboutMe = Feature(
        id: "personal.about", title: "About me",
        line: "Tell Sotto how you write and what you work on. Style wishes are followed about half the time.", group: .personal)
    static let snippets = Feature(
        id: "personal.snippets", title: "Snippets",
        line: "Say a phrase and a stored text is pasted. In a sentence, say \u{201C}insert\u{201D} first.", group: .personal, isOnByDefault: true)
    static let teach = Feature(
        id: "personal.teach", title: "Teach a word from anywhere",
        line: "Control-Option-T opens a small panel: type the right spelling, press Return.", group: .personal, isOnByDefault: true)
    static let newDirectory = Feature(
        id: "personal.directory", title: "A calmer Directory",
        line: "Undo after a delete, sorting by column, joining two words, and more room for the list.", group: .personal, isOnByDefault: true)
    static let peopleNotes = Feature(
        id: "personal.notes", title: "Knows who people are",
        line: "Cleanup uses your notes about people. Not proven to help yet.", group: .personal)
    static let meetingNames = Feature(
        id: "personal.meetingNames", title: "Listens for the people in a meeting",
        line: "Names of the people in a meeting are heard right more often.", group: .personal, isOnByDefault: true,
        measured: "Attendee names written wrong: 96% to 76% (36 lines, synthetic voices).")

    static let mailLearning = Feature(
        id: "personal.mail", title: "Learn from my sent mail",
        line: "Once, from a file you choose: names, words and how you write. You say yes to each, and the mail is not kept.", group: .personal, isOnByDefault: true)
    static let mailStyle = Feature(
        id: "personal.mailStyle", title: "Mail laid out your way",
        line: "Your greeting, sign-off and paragraphs, as counted in the mail you sent. Does nothing until you learned from it.", group: .personal, isOnByDefault: true)

    static let personalFeatures: [Feature] = [
        projectWords, listening, quietLearning, appProfiles, snippets, teach, newDirectory, meetingNames, mailLearning, mailStyle, peopleNotes, aboutMe,
    ]
}
