import SwiftUI

/// Historique des adresses IP visibles avec le VPN : une ligne par adresse nouvelle.
/// Gardé seulement sur ce Mac.
struct IPLogEntry: Codable, Equatable, Identifiable {
    var id: Date { date }
    let date: Date
    let ip: String
    let city: String?
    let country: String?
    let server: String
}

enum IPLog {
    static let key = "ipLog"
    static let max = 200

    static func load() -> [IPLogEntry] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([IPLogEntry].self, from: data) else { return [] }
        return list
    }

    static func save(_ list: [IPLogEntry]) {
        if list.isEmpty { UserDefaults.standard.removeObject(forKey: key); return }
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: key) }
    }

    /// Ajoute l'adresse en tête si elle change de la précédente (ou du serveur précédent)
    static func adding(_ entry: IPLogEntry, to list: [IPLogEntry]) -> [IPLogEntry] {
        if let last = list.first, last.ip == entry.ip, last.server == entry.server { return list }
        return Array(([entry] + list).prefix(max))
    }

    /// Ville et pays lisibles : « Paris, France »
    static func place(_ entry: IPLogEntry) -> String {
        [entry.city, entry.country.map(countryName)].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: ", ")
    }

    static func csv(_ list: [IPLogEntry], timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var lines = [String(localized: "Date;Heure;Adresse IP;Ville;Pays;Serveur")]
        for entry in list.sorted(by: { $0.date < $1.date }) {
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: entry.date)
            lines.append([
                String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0),
                String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0),
                History.quoted(entry.ip),
                History.quoted(entry.city ?? ""),
                History.quoted(entry.country.map(countryName) ?? ""),
                History.quoted(entry.server)
            ].joined(separator: ";"))
        }
        return "\u{FEFF}" + lines.joined(separator: "\r\n") + "\r\n"
    }
}

extension Model {
    /// Appelé quand une adresse est relevée pendant une connexion VPN
    func recordIP(_ info: IPInfo, server: String) {
        let entry = IPLogEntry(date: Date(), ip: info.ip, city: info.city, country: info.country, server: server)
        let list = IPLog.adding(entry, to: ipLog)
        guard list != ipLog else { return }
        ipLog = list
        IPLog.save(list)
    }

    func clearIPLog() {
        ipLog = []
        IPLog.save([])
    }
}

/// Carte des statistiques : dernières adresses, avec export et effacement
struct IPLogCard: View {
    @EnvironmentObject var model: Model
    @StateObject private var all = Box(false)
    @StateObject private var confirmClear = Box(false)
    private let shown = 8

    var body: some View {
        let list = model.ipLog
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Adresses IP récentes", systemImage: "network").font(.headline)
                Spacer()
                Button("Exporter…", systemImage: "square.and.arrow.up", action: export)
                Button("Effacer…", systemImage: "trash") { confirmClear.value = true }
            }
            .buttonStyle(SoftStyle(height: 28))
            Text("L'adresse vue par les sites à chaque connexion VPN. Gardé seulement sur ce Mac, \(IPLog.max) adresses au plus.")
                .font(.system(size: 12)).foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                ForEach(all.value ? list : Array(list.prefix(shown))) { entry in
                    GridRow {
                        Text(entry.date.formatted(Date.FormatStyle(locale: french).day().month(.abbreviated).hour().minute()))
                            .foregroundStyle(Theme.dim).monospacedDigit()
                        Text(entry.ip).monospacedDigit().textSelection(.enabled)
                        Text(IPLog.place(entry)).lineLimit(1)
                        Text(entry.server).foregroundStyle(Theme.dim).lineLimit(1)
                    }
                    .font(.callout)
                }
            }
            if list.count > shown {
                Button(all.value ? "Afficher moins" : "Afficher tout (\(list.count))") { all.value.toggle() }
                    .buttonStyle(.link)
            }
        }
        .statCard()
        .confirmationDialog("Effacer l'historique des adresses IP ?", isPresented: $confirmClear.value) {
            Button("Effacer", role: .destructive) { model.clearIPLog() }
        } message: {
            Text("Les \(list.count) adresses enregistrées seront retirées de ce Mac.")
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = String(localized: "Adresses IP VPN Rotate.csv")
        let text = IPLog.csv(model.ipLog)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated {
                do {
                    try Data(text.utf8).write(to: url, options: .atomic)
                } catch {
                    model.message = String(localized: "Export impossible : \(error.localizedDescription)")
                }
            }
        }
    }
}
