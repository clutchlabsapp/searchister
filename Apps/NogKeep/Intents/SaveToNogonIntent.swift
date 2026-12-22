import AppIntents
import Foundation
import NogonKit

/// "Save this to Nogon"
///
/// Goes through the same outbox as the share extension rather than uploading inline: one ingest
/// path means an automation that fires while offline queues exactly like a share does, instead of
/// failing.
struct SaveToNogonIntent: AppIntent {
    static let title: LocalizedStringResource = "Save to Nogon"
    static let description = IntentDescription(
        "Adds a link or a file to your personal Nogon index.",
        categoryName: "Index",
        searchKeywords: ["nogon", "save", "index", "add", "bookmark", "archive"]
    )

    static let openAppWhenRun: Bool = false

    @Parameter(title: "Link")
    var url: URL?

    @Parameter(title: "File", supportedContentTypes: [.pdf, .plainText, .text, .item])
    var file: IntentFile?

    @Parameter(title: "Title")
    var title: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Save \(\.$url) to Nogon") {
            \.$file
            \.$title
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let services = AppServices.shared
        guard services.isConfigured else { throw NogonIntentError.notConfigured }
        guard let ingest = services.ingest else { throw NogonIntentError.ingestUnavailable }

        if let file {
            // An IntentFile may be in-memory rather than on disk, so materialise it before the
            // extractor tries to read a path.
            let temporary = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
            let destination = temporary.appendingPathComponent(file.filename)
            try file.data.write(to: destination)
            defer { try? FileManager.default.removeItem(at: temporary) }

            let outcome = try await ingest.accept(fileAt: destination)
            return .result(dialog: "Queued \(outcome.title) for Nogon.")
        }

        if let url {
            let outcome = try await ingest.accept(url: url, title: title)
            return .result(dialog: "Queued \(outcome.title) for Nogon.")
        }

        throw NogonIntentError.nothingToSave
    }
}
