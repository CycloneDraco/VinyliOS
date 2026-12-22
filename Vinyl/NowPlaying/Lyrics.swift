import Foundation
import os

struct LyricLine: Identifiable, Equatable {
    var id: Int
    /// Seconds into the song.
    var time: TimeInterval
    /// Empty for an instrumental break.
    var text: String
}

/// Finds lyrics for the playing song on LRCLIB (lrclib.net), a free community
/// database; Spotify doesn't offer lyrics to other apps. Only the song's title
/// and artist are sent, and only while lyrics are switched on.
@MainActor
final class LyricsStore: ObservableObject {
    static let shared = LyricsStore()

    enum Content: Equatable {
        case none
        case loading
        case synced([LyricLine])
        /// Words without timings.
        case plain(String)
        case instrumental
        case notFound
        case failed
    }

    @Published private(set) var content: Content = .none
    private var trackID: String?
    private var cache: [String: Content] = [:]
    private let log = Logger(subsystem: "io.github.cyclonedraco.vinyl.ios", category: "Lyrics")

    func load(for track: Track?) async {
        guard let track, !track.isAdvertisement, !track.id.hasPrefix("spotify:episode:") else {
            trackID = nil
            content = track == nil ? .none : .notFound
            return
        }
        trackID = track.id
        if let known = cache[track.id] {
            content = known
            return
        }
        content = .loading
        let result: Content
        do {
            result = try await Self.find(track)
        } catch {
            // Song changed or lyrics switched off meanwhile.
            if Task.isCancelled || trackID != track.id { return }
            log.debug("lyrics failed: \(error.localizedDescription, privacy: .public)")
            content = .failed
            return
        }
        if cache.count >= 60 { cache.removeAll() }
        cache[track.id] = result
        if trackID == track.id { content = result }
    }

    // MARK: Search

    private struct Hit: Decodable {
        let trackName: String?
        let duration: Double?
        let instrumental: Bool?
        let plainLyrics: String?
        let syncedLyrics: String?
    }

    private static func find(_ track: Track) async throws -> Content {
        let artist = track.artist.components(separatedBy: ", ").first ?? track.artist
        let wanted = ArtworkStore.normalize(track.title)

        let byArtist = try await search(title: track.title, artist: artist)
        if let hit = best(byArtist, duration: track.duration, within: 3) { return content(of: hit) }

        // Spotify may give a romanized artist ("Suzukisuzuki") where LRCLIB has
        // the original (鈴木鈴木), or add a suffix to the title. Then go by title
        // alone, but insist on the same title and nearly the same length, so a
        // different song with that name doesn't slip through.
        guard track.duration != nil else { return .notFound }
        let short = [" (", " [", " - "].reduce(track.title) { $0.components(separatedBy: $1).first ?? $0 }
        let byTitle = try await search(title: short, artist: nil)
            .filter { !wanted.isEmpty && ArtworkStore.normalize($0.trackName ?? "") == wanted }
        if let hit = best(byTitle, duration: track.duration, within: 2) { return content(of: hit) }
        return .notFound
    }

    /// Synced beats plain; then the closest length. A different length is a
    /// different recording, whose timings would drift.
    private static func best(_ hits: [Hit], duration: TimeInterval?, within tolerance: Double) -> Hit? {
        func gap(_ hit: Hit) -> Double {
            guard let duration, let length = hit.duration else { return 0 }
            return abs(length - duration)
        }
        return hits
            .filter { gap($0) <= tolerance && ($0.syncedLyrics?.isEmpty == false || $0.plainLyrics?.isEmpty == false || $0.instrumental == true) }
            .min { a, b in
                let aSynced = a.syncedLyrics?.isEmpty == false, bSynced = b.syncedLyrics?.isEmpty == false
                return aSynced != bSynced ? aSynced : gap(a) < gap(b)
            }
    }

    private static func content(of hit: Hit) -> Content {
        if let synced = hit.syncedLyrics {
            let lines = parse(synced)
            if !lines.isEmpty { return .synced(lines) }
        }
        if let plain = hit.plainLyrics, !plain.isEmpty { return .plain(String(plain.prefix(20_000))) }
        return hit.instrumental == true ? .instrumental : .notFound
    }

    private static func search(title: String, artist: String?) async throws -> [Hit] {
        var components = URLComponents(string: "https://lrclib.net/api/search")!
        components.queryItems = [URLQueryItem(name: "track_name", value: title)]
            + (artist.map { [URLQueryItem(name: "artist_name", value: $0)] } ?? [])
        // URLComponents leaves "+" alone, which servers read as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 12
        request.setValue("Vinyl-iOS (https://github.com/CycloneDraco/VinyliOS)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 2_000_000 else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode([Hit].self, from: data)
    }

    // MARK: LRC

    /// Reads "[01:23.45] words" lines; a line may carry several timestamps.
    static func parse(_ lrc: String) -> [LyricLine] {
        var found: [(time: TimeInterval, text: String)] = []
        for raw in lrc.split(whereSeparator: \.isNewline).prefix(2000) {
            var rest = Substring(raw).drop { $0 == " " }
            var times: [TimeInterval] = []
            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                let parts = rest[rest.index(after: rest.startIndex)..<close].split(separator: ":")
                // Anything else in brackets is a tag such as [ar:…].
                guard parts.count == 2, let minutes = Double(parts[0]), let seconds = Double(parts[1]),
                      minutes >= 0, seconds >= 0 else { break }
                times.append(minutes * 60 + seconds)
                rest = rest[rest.index(after: close)...]
            }
            let text = rest.trimmingCharacters(in: .whitespaces)
            found += times.map { ($0, text) }
        }
        return found.sorted { $0.time < $1.time }.enumerated().map { LyricLine(id: $0.offset, time: $0.element.time, text: $0.element.text) }
    }
}
