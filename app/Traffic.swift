import SwiftUI
import Charts

/// Seule partie qui se redessine chaque seconde : la carte du monde n'est pas touchée
struct TrafficCard: View {
    @EnvironmentObject var model: Model
    @ObservedObject var live: Live
    /// VPN coupé : une seule ligne, sans graphique, pour laisser la place à la carte
    var compact = false

    var body: some View {
        if compact {
            HStack(spacing: 24) {
                rates(live.samples.last)
                Spacer()
                tunnelLabel
            }
            .floatingCard()
        } else {
            full
        }
    }

    private var full: some View {
        let last = live.samples.last
        let end = last?.id ?? 60
        return VStack(alignment: .leading, spacing: 10) {
            // Fenêtre étroite : les données de la connexion passent sous le débit
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 24) {
                    rates(last)
                    if let connection = live.connection {
                        Divider().frame(height: 44)
                        connectionTotals(connection)
                    }
                    Spacer()
                    tunnelLabel
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 24) {
                        rates(last)
                        Spacer()
                        tunnelLabel
                    }
                    if let connection = live.connection { connectionTotals(connection) }
                }
            }
            Chart {
                ForEach(live.samples) { sample in
                    AreaMark(x: .value("t", sample.id), y: .value("Mbit/s", sample.down * 8 / 1_000_000))
                        .foregroundStyle(.linearGradient(colors: [.blue.opacity(0.35), .blue.opacity(0.02)],
                                                         startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                }
                ForEach(live.samples) { sample in
                    LineMark(x: .value("t", sample.id), y: .value("Mbit/s", sample.down * 8 / 1_000_000),
                             series: .value("Sens", "Réception"))
                        .foregroundStyle(.blue)
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("t", sample.id), y: .value("Mbit/s", sample.up * 8 / 1_000_000),
                             series: .value("Sens", "Envoi"))
                        .foregroundStyle(.orange)
                        .interpolationMethod(.monotone)
                }
            }
            .chartXScale(domain: (end - 59) ... end)
            .chartXAxis(.hidden)
            .chartYAxis { AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) }
            .frame(height: 80)
            .accessibilityLabel("Débit des 60 dernières secondes, en mégabits par seconde")
            Text("60 dernières secondes · Mbit/s").font(.caption2).foregroundStyle(.secondary)
        }
        .floatingCard()
    }

    private func rates(_ last: Sample?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 24) {
            rate("Réception", "arrow.down", .blue, last?.down ?? 0)
            rate("Envoi", "arrow.up", .orange, last?.up ?? 0)
        }
    }

    private var tunnelLabel: some View {
        Label {
            Text(model.tunnelInterface.map { model.waiting == nil ? String(localized: "Tunnel \($0)") : String(localized: "Tunnel \($0) · en attente") }
                 ?? String(localized: "Hors tunnel")).foregroundStyle(.secondary)
        } icon: {
            Image(systemName: model.tunnelInterface == nil ? "lock.open.fill" : "lock.fill")
                .foregroundStyle((model.tunnelInterface == nil ? VPNState.off
                                  : model.waiting == nil ? .connected : .waiting).color)
        }
            .font(.caption).lineLimit(1)
            .help(model.tunnelInterface == nil ? "Débit du réseau local"
                  : "Débit mesuré sur la carte réseau, chiffrement du VPN compris")
    }

    /// Remis à zéro à chaque connexion à un serveur
    private func connectionTotals(_ connection: Connection) -> some View {
        let received = Int64(clamping: connection.received)
        let sent = Int64(clamping: connection.sent)
        return VStack(alignment: .leading, spacing: 6) {
            Text("Depuis la connexion · \(duration(max(0, Date().timeIntervalSince(connection.start))))")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                amount("Réception", "arrow.down", .blue, received)
                amount("Envoi", "arrow.up", .orange, sent)
                amount("Total", "sum", .secondary, received + sent)
            }
        }
        .lineLimit(1)
        .help("Données utilisées depuis la connexion à \(model.currentName ?? "ce serveur")")
    }

    private func amount(_ title: LocalizedStringKey, _ symbol: String, _ color: Color, _ bytes: Int64) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: symbol).font(.caption.weight(.semibold)).foregroundStyle(color)
            Text(dataSize(bytes)).font(.system(size: 19, weight: .semibold, design: .rounded)).monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title) + Text(verbatim: " " + dataSize(bytes)))
    }

    private func rate(_ title: LocalizedStringKey, _ symbol: String, _ color: Color, _ value: Double) -> some View {
        let parts = speedParts(value)
        return VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: symbol).font(.caption.weight(.semibold)).foregroundStyle(color)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(parts.value).font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(parts.unit).font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 120, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
