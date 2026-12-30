import SwiftUI

/// Two short texts the owner can read and change. Cleanup keeps to them.
struct AboutMePage: View {
    @EnvironmentObject private var personal: PersonalStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.s20) {
                ForEach(AboutMe.Part.allCases) { AboutMeText(part: $0) }
            }
            .padding(Theme.Space.s20)
            .frame(maxWidth: Theme.pageWidth + 2 * Theme.Space.s20, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct AboutMeText: View {
    @EnvironmentObject private var personal: PersonalStore
    let part: AboutMe.Part
    @State private var text = ""

    private var about: AboutMe {
        var about = personal.about
        about.set(part, text)
        return about
    }
    private var proposals: [Proposal] { personal.proposals.filter { $0.kind == (part == .writing ? .writing : .working) } }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s8) {
            VStack(alignment: .leading, spacing: Theme.Space.s2) {
                SectionTitle(part.title)
                Text(part == .writing ? "One wish per line. Cleanup follows them." : "One thing per line. Cleanup uses a line when you mention it.")
                    .font(.caption)
                    .foregroundStyle(Theme.quiet)
            }
            TextEditor(text: $text)
                .font(.body)
                .frame(minHeight: 110)
                .padding(Theme.Space.s4)
                .background(.background, in: RoundedRectangle(cornerRadius: Theme.fieldRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.fieldRadius, style: .continuous).strokeBorder(.separator))
                .overlay(alignment: .topLeading) {
                    if text.isEmpty { Text(part.hint).foregroundStyle(Theme.quiet).padding(.horizontal, Theme.Space.s8).padding(.vertical, Theme.Space.s4).allowsHitTesting(false) }
                }
                .accessibilityLabel(part.title)
            length
            ForEach(proposals) { proposal in
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s8) {
                    VStack(alignment: .leading, spacing: Theme.Space.s2) {
                        Text(proposal.text)
                        Text(proposal.from).font(.caption).foregroundStyle(Theme.quiet)
                    }
                    Spacer(minLength: Theme.Space.s12)
                    Button("Never") { personal.decline(proposal) }
                    Button("Add") { personal.accept(proposal) }
                }
                .padding(.vertical, Theme.Space.s4)
            }
        }
        .onAppear { text = personal.about.text(part) }
        .onChange(of: text) { _, new in if new != personal.about.text(part) { personal.setAbout(part, new) } }
        .onChange(of: personal.about.text(part)) { _, new in if new != text, new.trimmingCharacters(in: .whitespacesAndNewlines) != text.trimmingCharacters(in: .whitespacesAndNewlines) { text = new } }
    }

    @ViewBuilder private var length: some View {
        let unused = about.unused(part)
        if unused > 0 {
            WarningLabel(unused == 1 ? "Too long: the last line is not used." : "Too long: the last \(unused) lines are not used.")
                .font(.callout)
        }
    }
}
