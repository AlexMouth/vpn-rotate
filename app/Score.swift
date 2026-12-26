import SwiftUI

/// Note sur 5 d'un serveur : débit, temps de réponse et pannes, comparés aux meilleurs de la liste.
/// Les données perdues en route la font baisser.
enum ServerScore {
    /// Poids de chaque partie ; s'il en manque une, les autres comptent plus
    private static let speedWeight = 0.5
    private static let responseWeight = 0.3
    private static let reliabilityWeight = 0.2

    /// Rien tant que ni le débit ni le temps de réponse n'ont été mesurés
    static func compute(servers: [Server], speeds: [UUID: SpeedResult], latencies: [UUID: Latency],
                        failures: [UUID: ServerFailures]) -> [UUID: Double] {
        func response(_ id: UUID) -> Double? {
            if let ms = latencies[id]?.milliseconds { return Double(ms) }
            return speeds[id]?.ms.map { max(1, $0) }
        }
        let bestSpeed = servers.compactMap { speeds[$0.id]?.mbps }.filter { $0 > 0 }.max()
        let lowestLoss = servers.compactMap { speeds[$0.id]?.loss }.min()
        let bestResponse = servers.compactMap { response($0.id) }.min()
        var result: [UUID: Double] = [:]
        for server in servers {
            var total = 0.0, weights = 0.0
            if let best = bestSpeed, let mbps = speeds[server.id]?.mbps {
                total += speedWeight * (max(0, mbps) / best).squareRoot()
                weights += speedWeight
            }
            if let best = bestResponse, let ms = response(server.id) {
                total += responseWeight * (best / ms).squareRoot()
                weights += responseWeight
            }
            guard weights > 0 else { continue }
            let failure = failures[server.id]
            let reliability = failure.map { $0.dead ? 0 : max(0, 1 - Double($0.count) / 6) } ?? 1
            total += reliabilityWeight * reliability
            weights += reliabilityWeight
            var score = 5 * total / weights
            score *= 1 - lossPenalty(speeds[server.id]?.loss, best: lowestLoss)
            // Un serveur qui ne répond plus ne peut pas être bien noté
            if failure?.dead == true { score = min(score, 1) }
            result[server.id] = min(5, max(0, score))
        }
        return result
    }

    /// Part de la note retirée : 5 % de la note pour 1 % de pertes, la moitié au plus.
    /// Ce que perd aussi le meilleur serveur vient de la connexion Internet : ce n'est pas compté.
    static func lossPenalty(_ loss: Double?, best: Double?) -> Double {
        guard let loss, let best else { return 0 }
        return min(0.5, max(0, loss - best) * 5)
    }

    /// « 4,2 »
    static func text(_ score: Double) -> String { score.formatted(.number.precision(.fractionLength(1))) }

    static func color(_ score: Double) -> Color {
        score >= 4 ? .green : score >= 2.5 ? .secondary : .orange
    }
}

extension Model {
    var scores: [UUID: Double] {
        ServerScore.compute(servers: library.servers, speeds: speeds, latencies: latencies, failures: failures)
    }
}

/// Étiquette « ★ 4,2 » de la liste des serveurs
struct ScoreLabel: View {
    let score: Double

    var body: some View {
        Label(ServerScore.text(score), systemImage: "star.fill")
            .labelStyle(.titleAndIcon)
            .font(.callout).monospacedDigit()
            .foregroundStyle(ServerScore.color(score))
            .help("Note sur 5 : débit (la moitié), temps de réponse et pannes récentes, comparés aux meilleurs serveurs de votre liste. Les données perdues en route la font baisser.")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Note : \(ServerScore.text(score)) sur 5")
    }
}
