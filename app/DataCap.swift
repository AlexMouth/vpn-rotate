import SwiftUI

/// Limite de données par mois : prévient à 80 % puis à 100 % des données passées par le VPN.
/// Ne coupe rien : c'est un repère, pour les forfaits ou les abonnements VPN limités.
enum DataCap {
    static let onKey = "dataCapOn"
    static let gigabytesKey = "dataCapGigabytes"
    /// Dernier palier prévenu, avec son mois : « 2026-12:80 »
    private static let warnedKey = "dataCapWarned"
    static let defaultGigabytes = 200
    static let range = 1...100_000

    static var on: Bool { UserDefaults.standard.bool(forKey: onKey) }
    static var gigabytes: Int {
        let value = UserDefaults.standard.object(forKey: gigabytesKey) as? Int ?? defaultGigabytes
        return min(range.upperBound, max(range.lowerBound, value))
    }
    /// En octets, comme les tailles affichées (1 Go = 1 000 000 000 octets)
    static var limit: Int64 { Int64(gigabytes) * 1_000_000_000 }

    /// Données passées par le VPN depuis le 1er du mois, d'après l'historique heure par heure
    static func monthBytes(history: [HistoryEntry], now: Date = Date()) -> Int64 {
        guard let start = Calendar.current.dateInterval(of: .month, for: now)?.start else { return 0 }
        return history.reduce(0) { total, entry in
            guard !entry.isDaily, entry.hour >= start, entry.server != offlineID else { return total }
            return total + max(0, entry.received) + max(0, entry.sent)
        }
    }

    /// Palier atteint : 100, 80 ou rien
    static func level(used: Int64, limit: Int64) -> Int? {
        guard limit > 0 else { return nil }
        if used >= limit { return 100 }
        if used * 10 >= limit * 8 { return 80 }
        return nil
    }

    private static func month(_ now: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month], from: now)
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }

    /// Le palier n'a pas encore été signalé ce mois-ci ; le note s'il est nouveau
    static func shouldWarn(_ level: Int, now: Date) -> Bool {
        let stored = UserDefaults.standard.string(forKey: warnedKey)?.split(separator: ":")
        let previous = stored?.count == 2 && String(stored![0]) == month(now) ? Int(stored![1]) ?? 0 : 0
        guard level > previous else { return false }
        UserDefaults.standard.set("\(month(now)):\(level)", forKey: warnedKey)
        return true
    }
}

extension Model {
    var monthUsage: Int64 { DataCap.monthBytes(history: history) }

    func followDataCap(_ now: Date) {
        guard DataCap.on, !history.isEmpty else { return }
        let used = DataCap.monthBytes(history: history, now: now)
        guard let level = DataCap.level(used: used, limit: DataCap.limit),
              DataCap.shouldWarn(level, now: now) else { return }
        let text = String(localized: "\(dataSize(used)) passés par le VPN ce mois-ci, sur \(dataSize(DataCap.limit)) prévus.")
        notifier.post(level >= 100 ? String(localized: "Limite de données atteinte")
                                   : String(localized: "80 % de votre limite de données"),
                      text, id: "dataCap", sound: level >= 100)
    }
}

/// Réglage de la limite, avec la consommation du mois
struct DataCapCard: View {
    @EnvironmentObject var model: Model
    @AppStorage(DataCap.onKey) private var on = false
    @AppStorage(DataCap.gigabytesKey) private var gigabytes = DataCap.defaultGigabytes

    var body: some View {
        SettingsCard(symbol: "chart.bar.fill", color: .cyan, title: "Limite de données",
                     subtitle: "Pour un forfait ou un abonnement VPN limité : une notification à 80 % puis à 100 % du mois. Rien n'est coupé.") {
            Toggle(isOn: $on) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Me prévenir chaque mois")
                    Text("Compte ce qui passe par le VPN depuis le 1er du mois, reçu et envoyé.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.setting)
            if on {
                Divider()
                HStack {
                    Text("Limite par mois")
                    Spacer()
                    TextField("Go", value: $gigabytes, format: .number)
                        .multilineTextAlignment(.trailing).frame(width: 70)
                    Text("Go").foregroundStyle(.secondary)
                    Stepper("Limite", value: $gigabytes, in: DataCap.range, step: 10).labelsHidden()
                }
                usage
            }
        }
    }

    private var usage: some View {
        let used = model.monthUsage
        let limit = Int64(min(DataCap.range.upperBound, max(DataCap.range.lowerBound, gigabytes))) * 1_000_000_000
        let ratio = min(1, Double(used) / Double(limit))
        let tint: Color = ratio >= 1 ? .red : ratio >= 0.8 ? .orange : .accentColor
        return VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: ratio).tint(tint)
            Text("Ce mois : \(dataSize(used)) sur \(dataSize(limit)) (\(Int((ratio * 100).rounded())) %)")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}
