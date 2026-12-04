import Foundation
import NivoCore

/// The chat's local-file search: it answers only from `LocalFileIndex`, so a file the owner never
/// indexed cannot be offered. The owner adds folders in Settings › Local Files, where the build
/// happens on this iPhone.
enum LocalFileTools {
    static let names: Set<String> = ["file_search"]

    private static func object(_ properties: [String: Any], _ required: [String]) -> [String: Any] {
        ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
    }

    static let specs: [ToolSpec] = [
        ToolSpec(name: "file_search",
                 description: "Search the local files the owner chose to index in Nivo, under Settings › Local Files. Answers matching file names, the folder each is in, and a short piece of its contents. Only indexed files can be returned. When Nivo reports that local files are not indexed, do not guess at files on the phone: tell the owner to open Settings › Local Files, add a folder and build the index, then search again.",
                 schema: object(["query": ["type": "string", "description": "What to look for, in the owner's words."],
                                 "limit": ["type": "integer", "minimum": 1, "maximum": 20, "description": "How many files to answer, 8 unless the owner asks for another number."]], ["query"])),
    ]

    static let instructions = """
    Local files: the owner adds folders in Settings › Local Files, and Nivo indexes them on this iPhone. These folders and Nivo's index are what the owner wrote or downloaded in other apps, not the phone's own screens, the web, or a connected service. Use this search when the owner asks about their own notes, documents, spreadsheets or code. Only indexed files may be returned; never claim a file exists merely because it could be on the phone. Only the index makes a file searchable, and if it was never built, say so and point the owner to Settings › Local Files rather than guessing. When a result looks useful, report its name and folder as they are; do not invent contents the snippet does not show.
    """

    /// Runs the chat's call. Reads the answers through `LocalFileIndex.search`, which returns nothing
    /// until a build has finished.
    @MainActor static func perform(_ name: String, arguments: String) async -> NivoCore.ToolAnswer {
        let args = (arguments.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any] ?? [:]
        let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !query.isEmpty else { return answer("file_search needs what to look for.", error: true) }
        let index = LocalFileIndex.shared
        guard index.hasIndex else {
            return answer("Local files are not indexed yet. Only indexed files can be searched, so nothing is available now. Ask the owner to open Settings › Local Files, add a folder, and build the index; then try again.", error: true)
        }
        let limit = min(max(args["limit"] as? Int ?? 8, 1), 20)
        let matches = index.search(query, limit: limit)
        AppLog.shared.add("files", "file_search “\(query)”: \(matches.count) of \(index.files.count) indexed file(s)")
        guard !matches.isEmpty else {
            return answer("No indexed local file matches “\(query)”. Nivo can only answer from the \(index.files.count) file(s) in its index; the owner may need to rebuild it in Settings › Local Files.", error: false)
        }
        var text = "Local files matching “\(query)” (\(index.files.count) indexed):"
        for (offset, match) in matches.enumerated() {
            let size = ByteCountFormatter.string(fromByteCount: Int64(match.bytes), countStyle: .file)
            text += "\n\n\(offset + 1). \(match.name)\n\(match.root)/\(match.path) · \(size)"
            if !match.snippet.isEmpty { text += "\n\(match.snippet)" }
        }
        text += "\n\nThese are the only files Nivo can search; it reads them on this iPhone and never uploads them."
        return answer(text, error: false)
    }

    private static func answer(_ text: String, error: Bool) -> NivoCore.ToolAnswer {
        NivoCore.ToolAnswer(text: text, jpeg: nil, isError: error)
    }
}
