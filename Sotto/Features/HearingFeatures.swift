import Foundation

/// The hearing lane's switches. Declare each as a `static let`, so code can say
/// `settings.isOn(.name)`, and list it below.
extension Feature {
    static let ultraModel = Feature(
        id: "hearing.ultra", title: "Better speech model",
        line: "Fewer wrong words, same speed. One 610 MB download.",
        group: .hearing, isOnByDefault: true, needsDownload: true)

    static let names = Feature(
        id: "hearing.names", title: "Better at Directory words",
        line: "Finds a name or tool by how it looks and sounds, and leaves ordinary words alone.",
        group: .hearing, isOnByDefault: true)

    static let nameQuestions = Feature(
        id: "hearing.nameQuestions", title: "Decide sound-alikes by meaning",
        line: "When a word could be from your Directory or not, the sentence around it decides.",
        group: .hearing, isOnByDefault: true)

    static let spokenForms = Feature(
        id: "hearing.spokenForms", title: "Spoken symbols and line breaks",
        line: "Say \u{201C}double dash help\u{201D} or \u{201C}new line\u{201D} and get what you would type.",
        group: .hearing, isOnByDefault: true)

    static let shortStretches = Feature(
        id: "hearing.shortStretches", title: "Hear meetings more closely",
        line: "Also writes down people who are far from the microphone.",
        group: .hearing, isOnByDefault: true)

    static let earlyHearing = Feature(
        id: "hearing.early", title: "Listen ahead",
        line: "Long dictations are written down while you talk, so the text comes sooner.",
        group: .hearing, isOnByDefault: true)

    static let lastWord = Feature(
        id: "hearing.lastWord", title: "A shorter wait after you let go",
        line: "Stops up to a tenth of a second sooner. Can clip a last word.",
        group: .hearing)

    static let hearingFeatures: [Feature] = [ultraModel, names, nameQuestions, spokenForms, shortStretches, earlyHearing, lastWord]
}
