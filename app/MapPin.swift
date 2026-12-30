import SwiftUI
import CoreLocation

extension CLLocationCoordinate2D {
    /// "latitude,longitude", comme le renvoie le service d'adresse IP
    init?(_ text: String?) {
        let parts = text?.split(separator: ",").compactMap { Double($0) } ?? []
        guard parts.count == 2 else { return nil }
        self.init(latitude: parts[0], longitude: parts[1])
        guard CLLocationCoordinate2DIsValid(self) else { return nil }
    }
}

/// Repère de la position actuelle : un point, son halo, et le nom du lieu à côté
struct MapPin: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let look: StateLook
    let locating: Bool
    let title: String
    let detail: String

    private var color: Color {
        if locating { return Theme.dim }
        return look == .connected ? Theme.connectedMap : look.fill
    }

    var body: some View {
        ZStack {
            if look == .connected, !locating, !reduceMotion {
                // L'onde repart à chaque changement de serveur
                Pulse(color: color).frame(width: 24, height: 24).id(title)
            }
            Circle().fill(color.opacity(0.35)).frame(width: 30, height: 30)
            Circle().fill(color).frame(width: 13, height: 13)
                .overlay(Circle().strokeBorder(.white, lineWidth: 2))
        }
        .frame(width: 30, height: 30)
        .overlay(alignment: .leading) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.text)
                Text(detail).font(.system(size: 12)).foregroundStyle(Theme.dim)
            }
            .fixedSize()
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.line))
            .offset(x: 36)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(detail), \(look.title)")
    }
}

/// Trois ondes au changement de serveur, puis rien : la carte se repose
private struct Pulse: View {
    let color: Color
    @StateObject private var expanded = Box(false)

    var body: some View {
        Circle().fill(color)
            .scaleEffect(expanded.value ? 3 : 1)
            .opacity(expanded.value ? 0 : 0.45)
            .onAppear {
                withAnimation(.easeOut(duration: 2.2).repeatCount(3, autoreverses: false)) { expanded.value = true }
            }
    }
}

/// Point de départ de la liaison avec le serveur
struct HomeDot: View {
    var body: some View {
        Circle().fill(Theme.surface)
            .overlay(Circle().strokeBorder(Theme.text, lineWidth: 3))
            .frame(width: 14, height: 14)
            .contentShape(Rectangle().inset(by: -6))
            .help("Votre position, relevée la dernière fois que le VPN était arrêté")
            .accessibilityLabel("Votre position")
    }
}
