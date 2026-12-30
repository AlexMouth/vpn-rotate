import SwiftUI

struct LogEntry: Equatable {
    let line: String
    let date: String?
    let time: String
    let message: String

    init(_ line: String) {
        self.line = line
        if Self.isDated(line) {
            date = String(line.prefix(10))
            time = String(line.dropFirst(11).prefix(8))
            message = String(line.dropFirst(20))
        } else {
            date = nil
            time = ""
            message = line
        }
    }

    /// Le moment exact, en heure du Mac
    var moment: Date? {
        guard let date else { return nil }
        let numbers = (date + "-" + time.replacingOccurrences(of: ":", with: "-")).split(separator: "-").compactMap { Int($0) }
        guard numbers.count == 6 else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(
            year: numbers[0], month: numbers[1], day: numbers[2], hour: numbers[3], minute: numbers[4], second: numbers[5]))
    }

    /// Vrai si la ligne commence par "AAAA-MM-JJ HH:MM:SS " (sans expression régulière, plus rapide)
    private static func isDated(_ line: String) -> Bool {
        let pattern = Array("0000-00-00 00:00:00 ".utf8)
        var count = 0
        for (byte, expected) in zip(line.utf8, pattern) {
            if expected == UInt8(ascii: "0") {
                guard byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") else { return false }
            } else if byte != expected {
                return false
            }
            count += 1
        }
        return count == pattern.count
    }

    var style: (symbol: String, color: Color) {
        if message.contains("ÉCHEC") || message.contains("injoignable") { return ("xmark.octagon.fill", .red) }
        if ["sans réponse", "toujours ", "pas de réseau", "la reconnexion n'a pas pu", "le VPN n'a pas pu"]
            .contains(where: message.hasPrefix) { return ("exclamationmark.triangle.fill", .orange) }
        if message.contains(" KO") { return ("exclamationmark.triangle.fill", .orange) }
        if message.hasPrefix("connecté") { return ("checkmark.circle.fill", .green) }
        if message.hasPrefix("changement de serveur en") || message.hasPrefix("connexion en") { return ("bolt.fill", .secondary) }
        if message.hasPrefix("VPN arrêté") || message.hasPrefix("rotation arrêtée") { return ("stop.circle.fill", .secondary) }
        return ("info.circle", .secondary)
    }

    private static let parser: DateFormatter = {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        return parser
    }()

    /// "2026-11-27" devient "27 novembre 2026"
    static func day(_ date: String) -> String {
        guard let value = parser.date(from: date) else { return date }
        return value.formatted(.dateTime.day().month(.wide).year().locale(french))
    }
}

/// Une ligne du journal, avec le titre du jour quand elle en commence un
private struct LogRow: Identifiable {
    let id: Int
    let entry: LogEntry
    let text: String
    let day: String?
}

struct LogPage: View {
    @EnvironmentObject var model: Model
    @StateObject private var search = Box("")
    @StateObject private var detailed = Box(false)

    private var entries: [JournalEvent] {
        let all = detailed.value
            ? model.log.map { line in
                let entry = LogEntry(line)
                return JournalEvent(entry: entry, text: entry.message)
            }
            : model.events
        guard !search.value.isEmpty else { return all }
        return all.filter {
            $0.text.localizedCaseInsensitiveContains(search.value) || $0.entry.line.localizedCaseInsensitiveContains(search.value)
        }
    }

    /// Ce qui est affiché, prêt à coller
    private func copied(_ shown: [JournalEvent]) -> String {
        shown.map { detailed.value ? $0.entry.line : "\($0.entry.date ?? "") \($0.entry.time) \($0.text)" }
            .joined(separator: "\n")
    }

    private func rows(_ events: [JournalEvent]) -> [LogRow] {
        var previous: String?
        return events.enumerated().map { index, event in
            let entry = event.entry
            var day: String?
            if let date = entry.date {
                if date != previous { day = LogEntry.day(date) }
                previous = date
            }
            return LogRow(id: index, entry: entry, text: event.text, day: day)
        }
    }

    var body: some View {
        let shown = entries
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows(shown)) { row in
                    let entry = row.entry
                    if entry.date != nil {
                        if let day = row.day {
                            Text(day)
                                .font(.headline)
                                .padding(.top, row.id == 0 ? 0 : 14).padding(.bottom, 6)
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(entry.time).monospacedDigit().foregroundStyle(.secondary)
                            Image(systemName: entry.style.symbol).foregroundStyle(entry.style.color).frame(width: 18)
                            Text(row.text).textSelection(.enabled)
                        }
                        .padding(.vertical, 4)
                    } else {
                        Text(entry.line)
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .padding(.leading, 20)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .defaultScrollAnchor(.bottom)
        .overlay {
            if shown.isEmpty {
                if search.value.isEmpty {
                    ContentUnavailableView("Journal vide", systemImage: "doc.text",
                                           description: Text("Les connexions apparaîtront ici."))
                } else {
                    ContentUnavailableView("Aucun résultat", systemImage: "magnifyingglass",
                                           description: Text("Essayez un autre mot."))
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Rechercher", text: $search.value).textFieldStyle(.plain)
                    if !search.value.isEmpty {
                        Button { search.value = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary)
                            .accessibilityLabel("Effacer la recherche")
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .frame(maxWidth: 280)
                Spacer()
                Picker("Affichage", selection: $detailed.value) {
                    Text("Simple").tag(false)
                    Text("Technique").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(copied(shown), forType: .string)
                } label: { Label("Copier", systemImage: "doc.on.doc") }
                    .help("Copier les lignes affichées")
                    .disabled(shown.isEmpty)
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }
}
