import SwiftUI

/// Deleting everything.
struct DangerSection: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var meetings: MeetingController
    @State private var confirmDeleteAll = false

    var body: some View {
        Section {
            Button("Delete All Data\u{2026}", role: .destructive) { confirmDeleteAll = true }
                .settingsRow("delete")
                .confirmationDialog("Delete everything Sotto has stored?", isPresented: $confirmDeleteAll) {
                    Button("Delete Everything and Quit", role: .destructive) { model.deleteEverything() }
                } message: {
                    Text(meetings.deleteAllMessage)
                }
        } footer: {
            Text("\(counted(store.items.count, "dictation")) and \(counted(store.meetings.count, "meeting")) stored.")
        }
    }
}
