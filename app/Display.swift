import SwiftUI
import Combine

/// Remplace @State, dont la macro n'est pas fournie sans Xcode complet
final class Box<Value>: ObservableObject {
    @Published var value: Value
    init(_ value: Value) { self.value = value }
}

/// Créée une seule fois : l'affichage la demande chaque seconde
/// Langue de l'app (français, ou celle du système si l'app est en anglais) pour les dates et les nombres
let french = Bundle.main.preferredLocalizations.first == "fr" ? Locale(identifier: "fr_FR") : Locale.current

func speedParts(_ bytesPerSecond: Double) -> (value: String, unit: String) {
    let bits = bytesPerSecond * 8
    if bits >= 1_000_000 { return (String(format: "%.1f", locale: french, bits / 1_000_000), "Mbit/s") }
    return (String(format: "%.0f", locale: french, bits / 1_000), "kbit/s")
}

/// Pays de sortie d'un serveur d'après son nom ("wg-FR-12", "US-FL#10"…)
func countryCode(in name: String) -> String? { route(in: name).exit }

func flag(_ code: String) -> String {
    String(String.UnicodeScalarView(code.uppercased().unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) }))
}

func countryName(_ code: String) -> String {
    french.localizedString(forRegionCode: code) ?? code
}

struct FlagBadge: View {
    let name: String?
    var size: CGFloat = 36

    var body: some View {
        ZStack {
            Circle().fill(.quaternary)
            if let code = name.flatMap(countryCode) {
                Text(flag(code)).font(.system(size: size * 0.55))
            } else {
                Image(systemName: "globe").font(.system(size: size * 0.45)).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Carte flottante posée sur la carte du monde
    func floatingCard() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassPanel(RoundedRectangle(cornerRadius: 16, style: .continuous), shadow: 14)
    }
}

// MARK: - État du VPN

/// Une couleur et un symbole par état, les mêmes partout dans l'application
enum VPNState {
    case connected, waiting, paused, noTunnel, off

    var color: Color {
        switch self {
        case .connected: .green
        case .waiting: .blue
        case .paused: .purple
        case .noTunnel: .red
        case .off: .orange
        }
    }

    var symbol: String {
        switch self {
        case .connected: "checkmark.shield.fill"
        case .waiting: "shield.lefthalf.filled"
        case .paused: "pause.circle.fill"
        case .noTunnel: "exclamationmark.shield.fill"
        case .off: "shield.slash.fill"
        }
    }

    /// Vraie adresse visible ou VPN en panne : l'icône de la barre des menus passe en couleur
    var exposed: Bool { self == .paused || self == .noTunnel || self == .off }

    var title: String {
        switch self {
        case .connected: String(localized: "Connecté")
        case .waiting: String(localized: "En attente de connexion")
        case .paused: String(localized: "VPN en pause")
        case .noTunnel: String(localized: "Aucun tunnel actif")
        case .off: String(localized: "VPN arrêté")
        }
    }
}

/// Pastille ronde : symbole blanc sur la couleur de l'état
struct StatusIcon: View {
    let state: VPNState
    var size: CGFloat = 28

    var body: some View {
        Image(systemName: state.symbol)
            .font(.system(size: size * 0.52, weight: .semibold))
            .foregroundStyle(.white)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: size, height: size)
            .background(state.color.gradient, in: Circle())
            .accessibilityHidden(true)
    }
}

/// État résumé du VPN, partagé par la barre latérale et l'accueil
extension Model {
    var state: VPNState {
        currentID != nil ? .connected : waiting != nil ? .waiting
            : !installed ? .off : paused != nil ? .paused : .noTunnel
    }
    var canApply: Bool { !busy && hasWireGuard && canStart && (!installed || pending) }

    /// La reprise dépend du relevé chaque minute : il doit être installé et à jour
    var canPause: Bool { installed && !busy && statsEnabled && !scriptsOutdated }

    /// Heure de la reprise automatique (nil si le VPN n'est pas en pause)
    var resumeText: String? {
        guard let paused else { return nil }
        return paused.end > Date()
            ? String(localized: "Reprise vers \(paused.end.formatted(date: .omitted, time: .shortened))") : String(localized: "Reprise imminente")
    }
}

/// Durées proposées par les menus de pause
struct PauseChoices: View {
    @ObservedObject var model: Model

    var body: some View {
        Section(model.state == .paused ? "Nouvelle durée, à partir de maintenant"
                : "Votre vraie adresse sera visible") {
            Button("5 minutes") { model.pause(minutes: 5) }
            Button("15 minutes") { model.pause(minutes: 15) }
            Button("1 heure") { model.pause(minutes: 60) }
        }
    }
}
