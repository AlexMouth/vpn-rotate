import SwiftUI

// Les couleurs de l'application, en clair et en sombre. Une règle : le vert et l'orange ne
// servent qu'à l'état du VPN, le bleu qu'aux boutons et aux cases cochées.

/// Une couleur (0xRRGGBB) pour l'apparence claire, une autre pour la sombre
func tone(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
        rgb(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
    })
}

private func rgb(_ value: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255, alpha: 1)
}

enum Theme {
    /// Fond de la fenêtre, et mer sur la carte
    static let sea = tone(0xD3DFE7, 0x0C1118)
    static let land = tone(0xF8FAF9, 0x232C38)
    static let border = tone(0xBACAD5, 0x3A4656)
    static let surface = tone(0xFFFFFF, 0x161C25)
    static let raised = tone(0xECF1F4, 0x212936)
    static let line = tone(0xD2DCE3, 0x2F3948)
    static let text = tone(0x101B28, 0xEEF2F7)
    static let dim = tone(0x4C5C6C, 0xA6B2C1)
    /// Icônes et étoiles
    static let accent = tone(0x1F47D6, 0x9DB8FF)
    /// Pays trouvés sur la carte des serveurs
    static let lit = tone(0x9DB6F5, 0x5B78C9)
    /// Fond d'un choix actif
    static let selected = tone(0xDCE5FD, 0x26365F)
    /// Avertissement écrit
    static let warm = tone(0xA8430A, 0xFFAE75)
    /// Boutons d'action et cases cochées
    static let action = tone(0x1F47D6, 0x1F47D6)

    static let connected = tone(0x0B7347, 0x0B7347)
    /// Le même vert, plus clair : il se détache sur la carte
    static let connectedMap = tone(0x1E9A62, 0x1E9A62)
    static let connectedLine = tone(0x1E9A62, 0x3CC585)
    static let exposed = tone(0xF57F35, 0xF57F35)
    static let exposedInk = tone(0x1B0F06, 0x1B0F06)
    static let working = tone(0x46525F, 0x46525F)
}

// MARK: - Aspect de l'état

/// Ce que montrent le bandeau, le panneau et la barre des menus : l'état du VPN, ou l'action en cours
enum StateLook: Equatable {
    case connected, connecting, waiting, stopping, pausing, paused, noTunnel, off

    /// Couleur pleine de l'état, la même en clair et en sombre
    var fill: Color {
        switch self {
        case .connected: Theme.connected
        case .connecting, .waiting, .stopping, .pausing: Theme.working
        case .paused, .noTunnel, .off: Theme.exposed
        }
    }

    private var onOrange: Bool { fill == Theme.exposed }
    /// Texte posé sur la couleur
    var ink: Color { onOrange ? Theme.exposedInk : .white }
    /// Texte posé sur un bouton plein, qui a la couleur du texte
    var inverse: Color { onOrange ? .white : fill }
    var rule: Color { onOrange ? Theme.exposedInk.opacity(0.25) : .white.opacity(0.32) }

    var title: String {
        switch self {
        case .connected: String(localized: "VPN connecté")
        case .connecting: String(localized: "Connexion…")
        case .waiting: String(localized: "VPN en attente")
        case .stopping: String(localized: "Arrêt…")
        case .pausing: String(localized: "Mise en pause…")
        case .paused: String(localized: "VPN en pause")
        case .noTunnel: String(localized: "VPN interrompu")
        case .off: String(localized: "VPN arrêté")
        }
    }

    /// Une action est en cours : les boutons attendent
    var working: Bool { self == .connecting || self == .stopping || self == .pausing }

    /// Dessin dans le bouclier : coche, croix ou points
    var mark: String {
        switch self {
        case .connected: "checkmark"
        case .connecting, .waiting, .stopping, .pausing: "ellipsis"
        case .paused: "pause.fill"
        case .noTunnel, .off: "xmark"
        }
    }
}

extension Model {
    /// L'action en cours passe avant l'état : il ne vaut plus rien tant qu'elle n'est pas finie
    var look: StateLook {
        if busy {
            switch action {
            case "apply", "now": return .connecting
            case "stop", "uninstall": return .stopping
            case "pause": return .pausing
            default: break
            }
        }
        return switch state {
        case .connected: .connected
        case .waiting: .waiting
        case .paused: .paused
        case .noTunnel: .noTunnel
        case .off: .off
        }
    }

    /// Faux le temps que l'adresse de la connexion actuelle soit relevée
    var located: Bool { ip != nil && ipChange == session && !busy }

    /// « Vu en Lituanie », « Visible à Paris » : seulement quand la position est relevée
    var shortPlace: String {
        if ip == nil, ipError { return String(localized: "Adresse IP indisponible") }
        guard located, let ip else { return String(localized: "Localisation…") }
        if state == .connected, let code = ip.country { return String(localized: "Vu \(placePhrase(code))") }
        if let city = ip.city, !city.isEmpty { return String(localized: "Visible à \(city)") }
        return ip.country.map { String(localized: "Visible \(placePhrase($0))") } ?? ip.ip
    }

    /// Vraie adresse visible en ce moment ; un tunnel qui attend ne permet pas de le dire
    var exposed: Bool { !busy && state.exposed }
}

/// « en Lituanie », « au Japon », « aux États-Unis », « à Singapour »
func placePhrase(_ code: String) -> String {
    let code = code.uppercased(), name = countryName(code)
    let plural: Set = ["US", "NL", "PH", "AE", "BS", "MV", "SC", "KM", "MH", "SB", "FO", "KY", "BM", "VG", "VI", "TC"]
    guard french.language.languageCode?.identifier == "fr" else {
        return plural.contains(code) || ["GB", "CZ", "DO", "CF", "CD", "CG", "GM", "VA"].contains(code) && name != "Czechia"
            ? "in the \(name)" : "in \(name)"
    }
    if plural.contains(code) { return "aux \(name)" }
    let bare: Set = ["CU", "CY", "MT", "SG", "HK", "MO", "MC", "MG", "MU", "TW", "BH", "PR", "DJ", "OM", "SM", "LK", "GI", "GU", "RE"]
    if bare.contains(code) { return "à \(name)" }
    let masculine: Set = ["MX", "MZ", "KH", "ZW", "BZ", "SR"], feminine: Set = ["KR", "KP", "MK"]
    let plain = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    if masculine.contains(code) { return "au \(name)" }
    if feminine.contains(code) || plain.hasSuffix("e") || plain.first.map({ "aeiou".contains($0) }) == true {
        return "en \(name)"
    }
    return "au \(name)"
}

/// « via la Suisse », « via l'Islande », « via le Japon »
func viaPhrase(_ code: String) -> String {
    let name = countryName(code), place = placePhrase(code)
    guard french.language.languageCode?.identifier == "fr" else { return "via \(name)" }
    if place.hasPrefix("en ") {
        let vowel = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).first.map { "aeiou".contains($0) } == true
        return vowel ? "via l'\(name)" : "via la \(name)"
    }
    if place.hasPrefix("aux ") { return "via les \(name)" }
    return place.hasPrefix("au ") ? "via le \(name)" : "via \(name)"
}

// MARK: - Éléments

/// Bouclier au trait, avec une coche ou une croix : l'état se lit sans la couleur
struct ShieldMark: View {
    let look: StateLook
    var height: CGFloat = 64

    var body: some View {
        ShieldShape()
            .stroke(style: StrokeStyle(lineWidth: height * 0.075, lineCap: .round, lineJoin: .round))
            .overlay {
                Image(systemName: look.mark)
                    .font(.system(size: height * 0.36, weight: .bold))
                    .contentTransition(.symbolEffect(.replace))
                    .offset(y: -height * 0.03)
            }
            .frame(width: height * 0.86, height: height)
            .accessibilityHidden(true)
    }
}

private struct ShieldShape: Shape {
    func path(in rect: CGRect) -> Path {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y)
        }
        var path = Path()
        path.move(to: point(0.5, 0.04))
        path.addLine(to: point(0.95, 0.19))
        path.addLine(to: point(0.95, 0.5))
        path.addCurve(to: point(0.5, 0.97), control1: point(0.95, 0.73), control2: point(0.76, 0.89))
        path.addCurve(to: point(0.05, 0.5), control1: point(0.24, 0.89), control2: point(0.05, 0.73))
        path.addLine(to: point(0.05, 0.19))
        path.closeSubpath()
        return path
    }
}

/// Grand interrupteur du panneau d'état
struct BigSwitch: View {
    let isOn: Bool
    let look: StateLook
    var size = CGSize(width: 84, height: 48)
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Capsule()
                .fill(isOn ? look.ink : look.ink.opacity(0.22))
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle().fill(isOn ? look.inverse : look.ink).padding(4)
                }
                .frame(width: size.width, height: size.height)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.55)
        .animation(.snappy(duration: 0.2), value: isOn)
        .accessibilityRepresentation {
            Toggle("VPN", isOn: Binding(get: { isOn }, set: { _ in action() })).disabled(!isEnabled)
        }
    }
}

/// Bouton arrondi, plein ou au trait
struct PillStyle: ButtonStyle {
    var fill: Color?
    var ink: Color
    var border: Color?
    var height: CGFloat = 44
    var size: CGFloat = 15
    var wide = true
    var padding: CGFloat = 16
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size, weight: .semibold))
            .lineLimit(1).minimumScaleFactor(0.75)
            .foregroundStyle(ink)
            .padding(.horizontal, padding)
            .frame(maxWidth: wide ? .infinity : nil)
            .frame(height: height)
            .background(fill ?? .clear, in: Capsule())
            .overlay { if let border { Capsule().strokeBorder(border, lineWidth: 1.5) } }
            .contentShape(Capsule())
            .opacity(!isEnabled ? 0.5 : configuration.isPressed ? 0.75 : 1)
    }
}

/// Interrupteur de la liste : garde sa couleur même quand la fenêtre passe derrière une autre
struct SmallSwitch: ToggleStyle {
    var width: CGFloat = 30

    func makeBody(configuration: Configuration) -> some View {
        let height = (width * 0.6).rounded()
        Button { configuration.isOn.toggle() } label: {
            Capsule().fill(configuration.isOn ? Theme.action : Theme.dim.opacity(0.45))
                .frame(width: width, height: height)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(.white).padding(2)
                }
                .animation(.easeOut(duration: 0.15), value: configuration.isOn)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

/// Bouton rectangulaire doux des pages : bleu pour l'action principale, gris clair sinon
struct SoftStyle: ButtonStyle {
    var prominent = false
    var height: CGFloat = 34
    var wide = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(prominent ? .white : Theme.text)
            .minimumScaleFactor(0.85)
            .padding(.horizontal, wide ? 6 : 12)
            .frame(maxWidth: wide ? .infinity : nil)
            .frame(height: height)
            .background(prominent ? Theme.action : Theme.raised, in: RoundedRectangle(cornerRadius: height * 0.3, style: .continuous))
            .contentShape(Rectangle())
            .opacity(!isEnabled ? 0.5 : configuration.isPressed ? 0.75 : 1)
    }
}

/// Un menu a son propre style : seule son étiquette prend la forme d'un bouton
extension View {
    func pillLabel(ink: Color, border: Color, height: CGFloat = 32, size: CGFloat = 13, wide: Bool = false) -> some View {
        font(.system(size: size, weight: .semibold)).lineLimit(1)
            .foregroundStyle(ink)
            .padding(.horizontal, 14)
            .frame(maxWidth: wide ? .infinity : nil)
            .frame(height: height)
            .overlay(Capsule().strokeBorder(border, lineWidth: 1.5))
            .contentShape(Capsule())
    }

    /// Carte opaque des pages
    func surfaceCard(_ radius: CGFloat = 18) -> some View {
        background(Theme.surface, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.line))
    }
}

/// Silhouette d'un pays, d'après les contours de la carte ; un globe si le pays est inconnu
struct CountryIcon: View {
    let code: String?
    var size: CGFloat = 36
    var color: Color = Theme.accent

    var body: some View {
        Group {
            if let code, CountrySilhouette.exists(code) {
                CountrySilhouette(code: code).fill(color)
            } else {
                Image(systemName: "globe").font(.system(size: size * 0.6)).foregroundStyle(color)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
