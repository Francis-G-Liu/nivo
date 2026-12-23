import Foundation
import MediaPlayer
import NivoCore

/// Apple Music through MediaPlayer: what is playing, a search of the owner's library, and play,
/// pause, next and previous on the Music app's own player. Library search asks for the system Apple
/// Music permission the first time; playback control of what is already playing does not need it.
@MainActor
enum MusicTool {
    static let name = "music"

    static let spec = ToolSpec(
        name: name,
        description: "The owner's Apple Music, through the system Apple Music permission. action now answers what is playing and how; search finds songs in the owner's library by title or artist (query, limit); play resumes what is playing or, with query, plays the songs that match from the start; pause, next, previous and stop control playback. Music from the streaming catalog needs the Music app; this works on the owner's library on this iPhone.",
        schema: nativeObject([
            "action": ["type": "string", "enum": ["now", "search", "play", "pause", "next", "previous", "stop"]],
            "query": ["type": "string", "description": "search, or play: a song title or artist from the owner's words."],
            "limit": ["type": "integer", "minimum": 1, "maximum": 50, "description": "search: how many songs to answer, 10 unless the owner asks for another number."],
        ], ["action"]))

    static var player: MPMusicPlayerController { MPMusicPlayerController.systemMusicPlayer }

    static func perform(_ arguments: NativeArguments) async -> NivoCore.ToolAnswer {
        guard let action = arguments.action else {
            return nativeFailure("music needs an action: now, search, play, pause, next, previous or stop.")
        }
        switch action {
        case "now":
            return now()
        case "pause":
            player.pause()
            return nativeAnswer("Paused.")
        case "next":
            player.skipToNextItem()
            return nativeAnswer("Skipped to the next song." + playingSuffix())
        case "previous":
            player.skipToPreviousItem()
            return nativeAnswer("Went back a song." + playingSuffix())
        case "stop":
            player.stop()
            return nativeAnswer("Stopped.")
        case "search", "play":
            if let refusal = await libraryAllowed() { return refusal }
            guard let query = arguments.string("query") else {
                guard action == "play" else {
                    return nativeFailure("search needs a query: a song title or artist the owner said.")
                }
                player.play()
                return nativeAnswer("Playing." + playingSuffix())
            }
            let limit = min(max(arguments.int("limit") ?? 10, 1), 50)
            let songs = matching(query, limit: limit)
            guard !songs.isEmpty else {
                return nativeAnswer("No song in the owner's library matches \(query).")
            }
            guard action == "search" else {
                player.setQueue(with: MPMediaItemCollection(items: songs))
                try? await player.prepareToPlay()
                player.play()
                AppLog.shared.add("native", "music play")
                return nativeAnswer("Playing \(songs.count) song\(songs.count == 1 ? "" : "s") matching \(query):\n"
                    + songs.map { "- " + line($0) }.joined(separator: "\n"))
            }
            return nativeAnswer("Songs matching \(query):\n" + songs.map { "- " + line($0) }.joined(separator: "\n"))
        default:
            return nativeFailure("music has no action named \(action). Use now, search, play, pause, next, previous or stop.")
        }
    }

    private static func libraryAllowed() async -> NivoCore.ToolAnswer? {
        switch MPMediaLibrary.authorizationStatus() {
        case .authorized:
            return nil
        case .notDetermined:
            let status = await withCheckedContinuation { continuation in
                MPMediaLibrary.requestAuthorization { continuation.resume(returning: $0) }
            }
            return status == .authorized ? nil : refusal()
        case .denied, .restricted:
            return refusal()
        @unknown default:
            return refusal()
        }
    }

    private static func refusal() -> NivoCore.ToolAnswer {
        nativeFailure("Apple Music access is off for Nivo. The owner can allow it in Settings › Apps › Nivo › Media & Apple Music, then ask again.")
    }

    private static func now() -> NivoCore.ToolAnswer {
        var parts = [playbackState]
        if let item = player.nowPlayingItem {
            parts.append(line(item))
        } else {
            parts.append("nothing is queued")
        }
        return nativeAnswer("Now: " + parts.joined(separator: " · "))
    }

    private static func playingSuffix() -> String {
        guard let item = player.nowPlayingItem else { return "" }
        return " Now: " + line(item) + "."
    }

    private static var playbackState: String {
        switch player.playbackState {
        case .playing: return "playing"
        case .paused: return "paused"
        case .stopped: return "stopped"
        case .interrupted: return "interrupted"
        case .seekingForward: return "seeking forward"
        case .seekingBackward: return "seeking back"
        @unknown default: return "in an unknown state"
        }
    }

    /// Title matches first, then artist matches, without listing one song twice.
    private static func matching(_ text: String, limit: Int) -> [MPMediaItem] {
        var found = songs(text, on: MPMediaItemPropertyTitle)
        if found.count < limit {
            let seen = Set(found.map { $0.persistentID })
            found += songs(text, on: MPMediaItemPropertyArtist).filter { !seen.contains($0.persistentID) }
        }
        return Array(found.prefix(limit))
    }

    private static func songs(_ text: String, on property: String) -> [MPMediaItem] {
        let query = MPMediaQuery.songs()
        query.addFilterPredicate(MPMediaPropertyPredicate(value: text,
                                                          forProperty: property,
                                                          comparisonType: .contains))
        return query.items ?? []
    }

    private static func line(_ item: MPMediaItem) -> String {
        var parts = [item.title ?? "(untitled)"]
        if let artist = item.artist, !artist.isEmpty { parts.append(artist) }
        if let album = item.albumTitle, !album.isEmpty { parts.append(album) }
        return parts.joined(separator: " · ")
    }
}
