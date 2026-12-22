import SwiftUI

/// The sleeve as a lyric sheet: the line being sung is lit and kept centred.
/// Tap a line to play from it.
struct LyricsView: View {
    @ObservedObject var store: LyricsStore
    /// Scales the type with the sleeve.
    let sleeve: CGFloat
    /// The song position on screen (follows a hand on the record too).
    let position: (Date) -> TimeInterval?
    let seek: (TimeInterval) -> Void

    var body: some View {
        switch store.content {
        case .none: EmptyView()
        case .loading: ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .synced(let lines):
            TimelineView(.periodic(from: .now, by: 0.2)) { context in
                // Only the index reaches the list, so it redraws once per line
                // rather than on every tick.
                SyncedLines(lines: lines, current: Self.index(in: lines, at: position(context.date) ?? 0), sleeve: sleeve, seek: seek)
                    .equatable()
            }
        case .plain(let text):
            ScrollView {
                Text(verbatim: text)
                    .font(.system(size: sleeve * 0.032, weight: .semibold))
                    .lineSpacing(sleeve * 0.014)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, sleeve * 0.08)
            }
            .scrollIndicators(.hidden)
        case .instrumental: message("Instrumental", symbol: "pianokeys")
        case .notFound: message("No lyrics for this song", symbol: "text.quote")
        case .failed: message("Couldn't load the lyrics", symbol: "wifi.exclamationmark")
        }
    }

    private func message(_ text: String, symbol: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: sleeve * 0.06, weight: .light))
            Text(text).font(.system(size: sleeve * 0.03, weight: .semibold)).multilineTextAlignment(.center)
        }
        .opacity(0.75)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The last line that has started; -1 before the first. Lines light a
    /// touch early so they're readable as they're sung.
    static func index(in lines: [LyricLine], at position: TimeInterval) -> Int {
        var low = 0, high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].time <= position + 0.25 { low = mid + 1 } else { high = mid }
        }
        return low - 1
    }
}

/// Only the line being sung. Shows nothing when the song has no timed lyrics.
struct LyricLineView: View {
    @ObservedObject var store: LyricsStore
    let position: (Date) -> TimeInterval?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if case .synced(let lines) = store.content {
            TimelineView(.periodic(from: .now, by: 0.2)) { context in
                let index = LyricsView.index(in: lines, at: position(context.date) ?? 0)
                ZStack(alignment: .leading) {
                    if lines.indices.contains(index) {
                        Text(verbatim: lines[index].text.isEmpty ? "♪" : lines[index].text)
                            .lineLimit(1)
                            .minimumScaleFactor(0.55)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(index)
                            .transition(reduceMotion ? .opacity : .asymmetric(
                                insertion: .offset(y: 10).combined(with: .opacity),
                                removal: .offset(y: -10).combined(with: .opacity)))
                    }
                }
                .animation(.easeOut(duration: 0.28), value: index)
            }
        }
    }
}

private struct SyncedLines: View, Equatable {
    let lines: [LyricLine]
    let current: Int
    let sleeve: CGFloat
    let seek: (TimeInterval) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func == (a: SyncedLines, b: SyncedLines) -> Bool {
        a.current == b.current && a.sleeve == b.sleeve && a.lines == b.lines
    }

    var body: some View {
        GeometryReader { geo in
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(alignment: .leading, spacing: sleeve * 0.028) {
                        ForEach(lines) { line in
                            Text(verbatim: line.text.isEmpty ? "♪" : line.text)
                                .font(.system(size: sleeve * 0.044, weight: .bold))
                                .opacity(line.id == current ? 1 : (line.id < current ? 0.3 : 0.45))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .onTapGesture { seek(line.time) }
                                .accessibilityAddTraits(.isButton)
                                .accessibilityHint("Plays from this line")
                                .id(line.id)
                        }
                    }
                    // Room for the first and last lines to reach the middle.
                    .padding(.vertical, geo.size.height / 2)
                }
                .scrollIndicators(.hidden)
                .onAppear { scroller.scrollTo(max(0, current), anchor: .center) }
                .onChange(of: current) { _, index in
                    withAnimation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 1)) {
                        scroller.scrollTo(max(0, index), anchor: .center)
                    }
                }
            }
        }
        .animation(.easeOut(duration: 0.25), value: current)
        // Lines fade out toward the edges instead of being cut.
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.18),
                                     .init(color: .black, location: 0.82), .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
    }
}
