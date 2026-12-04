import SwiftUI
import TranscribeKit

/// The project's interviews by its main codes, with their facts and summaries (the sidebar's Table).
struct CodingTable: View {
    @ObservedObject var document: ProjectDocument
    /// Plays a passage: `editor.open(_:of:undoManager:)` opens its interview's recording, unless it is open already.
    let editor: EditorModel
    /// Show Codes selects `.codes`.
    @Binding var selection: SidebarItem?
    /// Shows an interview's transcript at recognized words.
    let reveal: @MainActor (UUID, Range<Int>?, String?) -> Void

    var body: some View {
        ContentUnavailableView("No Codes", systemImage: "tablecells")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
