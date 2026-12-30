import AppKit
import SwiftUI

extension Model {
    /// Tout vérifier d'un coup : l'installation, puis les fuites, puis l'activité récente.
    /// Lecture seule : rien n'est modifié.
    func diagnose(update: Release?) async -> LeakReport {
        var items: [LeakItem] = []

        items.append(LeakItem(title: String(localized: "Service VPN"),
                              detail: installed ? String(localized: "Installé.")
                                  : String(localized: "Pas installé : choisissez vos serveurs puis cliquez sur « Appliquer »."),
                              ok: installed))
        if installed {
            items.append(LeakItem(title: String(localized: "Scripts du service"),
                                  detail: scriptsOutdated ? String(localized: "Plus anciens que l'app : cliquez sur « Appliquer » pour les mettre à jour.")
                                      : String(localized: "À jour."),
                                  ok: !scriptsOutdated))
        }
        items.append(LeakItem(title: "WireGuard",
                              detail: hasWireGuard ? String(localized: "Présent dans l'app.")
                                  : String(localized: "Introuvable : réinstallez l'app depuis la page GitHub."),
                              ok: hasWireGuard))
        if pending {
            items.append(LeakItem(title: String(localized: "Changements en attente"),
                                  detail: String(localized: "Des réglages modifiés n'ont pas encore été appliqués."),
                                  ok: false))
        }

        // Tunnel, adresse, DNS, IPv6 et blocage
        let leaks = await checkLeaks()
        items += leaks.items

        let dead = library.servers.filter { failures[$0.id]?.dead == true }.map(\.name)
        items.append(LeakItem(title: String(localized: "Serveurs"),
                              detail: dead.isEmpty ? String(localized: "Tous répondent.")
                                  : String(localized: "Ne répondent plus : \(dead.joined(separator: ", ")).") ,
                              ok: dead.isEmpty))

        let errors = Self.recentErrors(in: log)
        items.append(LeakItem(title: String(localized: "Journal"),
                              detail: errors.isEmpty ? String(localized: "Aucune erreur dans les dernières lignes.")
                                  : String(localized: "Dernière erreur : \(errors.last!)"),
                              ok: errors.isEmpty ? true : nil))

        items.append(LeakItem(title: String(localized: "Notifications"),
                              detail: notificationsDenied ? String(localized: "Refusées dans les Réglages Système : l'app ne peut pas vous prévenir.")
                                  : String(localized: "Autorisées."),
                              ok: !notificationsDenied))

        if let update {
            items.append(LeakItem(title: String(localized: "Mise à jour"),
                                  detail: String(localized: "La version \(update.version) est disponible."),
                                  ok: nil))
        }
        return LeakReport(date: Date(), items: items)
    }

    /// Lignes d'erreur parmi les 200 dernières du journal
    static func recentErrors(in log: [String]) -> [String] {
        let words = ["erreur", "error", "échec", "echec", "failed", "fail", "injoignable", "unreachable", "impossible"]
        return log.suffix(200).filter { line in
            let lower = line.lowercased()
            return words.contains { lower.contains($0) }
        }
    }
}

/// Diagnostic complet, avec un rapport à copier
struct DiagnosticCard: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var updater: Updater
    @StateObject private var report = Box<LeakReport?>(nil)
    @StateObject private var running = Box(false)
    @StateObject private var copied = Box(false)

    var body: some View {
        SettingsCard(symbol: "stethoscope", title: "Diagnostic",
                     subtitle: "Vérifie le service, WireGuard, le tunnel, les DNS, l'IPv6, le blocage, les serveurs et les erreurs récentes. Rien n'est modifié.") {
            HStack {
                Button {
                    running.value = true
                    copied.value = false
                    Task {
                        report.value = await model.diagnose(update: updater.available)
                        running.value = false
                    }
                } label: {
                    Label(running.value ? "Vérification…" : "Lancer le diagnostic", systemImage: "stethoscope")
                }
                .disabled(running.value)
                if running.value { ProgressView().controlSize(.small) }
                Spacer()
                if let current = report.value {
                    Button {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        pasteboard.setString(text(current), forType: .string)
                        copied.value = true
                    } label: {
                        Label(copied.value ? "Copié" : "Copier le rapport",
                              systemImage: copied.value ? "checkmark" : "doc.on.doc")
                    }
                    .help("Copie le résultat pour le coller dans un message. Les adresses IP sont masquées.")
                }
            }
            if let current = report.value {
                Divider()
                Label(current.problems == 0 ? "Tout va bien."
                      : current.problems == 1 ? "1 problème trouvé." : "\(current.problems) problèmes trouvés.",
                      systemImage: current.problems == 0 ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(current.problems == 0 ? Theme.connectedLine : Theme.exposed)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .trailing) {
                        Text(current.date.formatted(date: .omitted, time: .shortened))
                            .font(.system(size: 12)).foregroundStyle(Theme.dim)
                    }
                // Problèmes d'abord
                LeakItemsList(items: current.items.filter { $0.ok == false }
                              + current.items.filter { $0.ok != false })
            }
        }
    }

    /// Rapport en texte, adresses IP masquées
    private func text(_ report: LeakReport) -> String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let header = "VPN Rotate \(updater.current), macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion) – "
            + report.date.formatted(date: .abbreviated, time: .shortened)
        return Self.maskIPs(header + "\n" + report.text)
    }

    /// Remplace les adresses IPv4 et IPv6 par des étoiles
    static func maskIPs(_ text: String) -> String {
        var result = text
        let patterns = [#"\b\d{1,3}(\.\d{1,3}){3}\b"#, #"\b[0-9a-fA-F]{1,4}(:[0-9a-fA-F]{0,4}){3,7}\b"#]
        for pattern in patterns {
            result = result.replacingOccurrences(of: pattern, with: "•••", options: .regularExpression)
        }
        return result
    }
}
