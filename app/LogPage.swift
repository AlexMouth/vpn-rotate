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

    /// Vert : connecté. Orange : un problème, ou plus de VPN. Gris : le reste
    var color: Color {
        if message.contains("ÉCHEC") || message.contains("injoignable") || message.contains(" KO") { return Theme.exposed }
        if ["sans réponse", "toujours ", "pas de réseau", "la reconnexion n'a pas pu", "le VPN n'a pas pu",
            "VPN arrêté", "rotation arrêtée"].contains(where: message.hasPrefix) { return Theme.exposed }
        return message.hasPrefix("connecté") ? Theme.connectedLine : Theme.border
    }

    private static let parser: DateFormatter = {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        return parser
    }()

    /// "2026-11-27" devient "vendredi 27 novembre 2026", ou "Aujourd'hui"
    static func day(_ date: String) -> String {
        guard let value = parser.date(from: date) else { return date }
        if Calendar.current.isDateInToday(value) { return String(localized: "Aujourd'hui") }
        if Calendar.current.isDateInYesterday(value) { return String(localized: "Hier") }
        let text = value.formatted(Date.FormatStyle(locale: french).weekday(.wide).day().month(.wide).year())
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

/// Une ligne du journal, avec le titre du jour quand elle en commence un
private struct LogRow: Identifiable {
    let id: Int
    let entry: LogEntry
    let text: String
    let day: String?
}

/// La colonne de droite d'Activité : ce que le VPN a fait, le plus récent d'abord
struct LogPage: View {
    @EnvironmentObject var model: Model
    /// Ouvre la carte sur le trajet
    let showRoute: () -> Void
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

    /// Le récit simple commence par le plus récent ; la version technique suit l'ordre du fichier,
    /// car certaines de ses lignes expliquent la précédente
    private func rows(_ events: [JournalEvent]) -> [LogRow] {
        var previous: String?
        return (detailed.value ? events : events.reversed()).enumerated().map { index, event in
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
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("Journal").font(.system(size: 18, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Button(detailed.value ? "Version simple" : "Version technique") { detailed.value.toggle() }
                    .help(detailed.value ? "Revenir au récit simple" : "Voir les lignes exactes du journal")
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(copied(shown), forType: .string)
                } label: { Image(systemName: "doc.on.doc") }
                    .help("Copier les lignes affichées")
                    .accessibilityLabel("Copier")
                    .disabled(shown.isEmpty)
            }
            .buttonStyle(SoftStyle(height: 30))
            searchField
            list(shown)
            Button("Revoir le trajet sur la carte", action: showRoute)
                .buttonStyle(SoftStyle(height: 42, wide: true))
                .help("Ouvre la carte sur Circuit : par où passe votre connexion")
        }
        .padding(.horizontal, 20).padding(.vertical, 22)
        .surfaceCard()
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.dim)
            TextField("Rechercher", text: $search.value).textFieldStyle(.plain)
            if !search.value.isEmpty {
                Button { search.value = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(Theme.dim)
                    .accessibilityLabel("Effacer la recherche")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 12).frame(height: 36)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func list(_ shown: [JournalEvent]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows(shown)) { line($0) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(detailed.value ? .bottom : .top)
        .id(detailed.value)
        .frame(maxHeight: .infinity)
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
    }

    @ViewBuilder private func line(_ row: LogRow) -> some View {
        let entry = row.entry
        if entry.date != nil {
            if let day = row.day {
                Text(day)
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.dim)
                    .padding(.top, row.id == 0 ? 0 : 16).padding(.bottom, 6)
            }
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(detailed.value ? entry.time : String(entry.time.prefix(5)))
                    .monospacedDigit().foregroundStyle(Theme.dim).fixedSize()
                Circle().fill(entry.color).frame(width: 9, height: 9).accessibilityHidden(true)
                Text(row.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 13))
            .padding(.vertical, 6)
        } else {
            Text(entry.line)
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.dim)
                .textSelection(.enabled)
                .padding(.leading, 12)
        }
    }
}
