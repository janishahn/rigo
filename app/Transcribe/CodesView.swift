import SwiftUI
import TranscribeKit

/// The project's codes and their passages (the sidebar's Codes).
struct CodesView: View {
    @ObservedObject var document: ProjectDocument
    /// Plays a passage: `editor.open(_:of:undoManager:)` opens its interview's recording, unless it is open already.
    let editor: EditorModel
    @Binding var selection: SidebarItem?
    /// Shows an interview's transcript at recognized words.
    let reveal: @MainActor (UUID, Range<Int>?, String?) -> Void

    var body: some View {
        ContentUnavailableView("No Codes", systemImage: "tag")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
