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

/// Repère de la position actuelle, avec une onde quand le VPN protège
struct MapPin: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let state: VPNState
    let locating: Bool
    let title: String
    let detail: String

    private var color: Color { locating ? .gray : state.color }

    var body: some View {
        VStack(spacing: 6) {
            VStack(spacing: 1) {
                Text(title).font(.callout.weight(.semibold))
                Text(detail).font(.caption2).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .shadow(color: .black.opacity(0.2), radius: 5, y: 2)
            VStack(spacing: -3) {
                Image(systemName: locating ? "ellipsis" : state.symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 42, height: 42)
                    .background(color.gradient, in: Circle())
                    .overlay(Circle().strokeBorder(.white, lineWidth: 3))
                    .background { halo }
                    .zIndex(1)
                PinTip().fill(.white).frame(width: 14, height: 10)
            }
            .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(detail), \(state.title)")
    }

    @ViewBuilder private var halo: some View {
        Circle().fill(color.opacity(0.25)).scaleEffect(1.5)
        if state == .connected && !locating && !reduceMotion {
            // Rejouée à chaque nouveau serveur
            Pulse(color: color).id(title)
        }
    }
}

/// Trois ondes puis plus rien : une animation sans fin redessinerait la carte en permanence
private struct Pulse: View {
    let color: Color
    @StateObject private var expanded = Box(false)

    var body: some View {
        Circle().fill(color)
            .scaleEffect(expanded.value ? 2.2 : 1)
            .opacity(expanded.value ? 0 : 0.45)
            .onAppear {
                withAnimation(.easeOut(duration: 2.2).repeatCount(3, autoreverses: false)) { expanded.value = true }
            }
    }
}

struct PinTip: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// Point de départ de la liaison avec le serveur
struct HomeDot: View {
    var body: some View {
        Image(systemName: "house.fill")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background(Color.gray.gradient, in: Circle())
            .overlay(Circle().strokeBorder(.white, lineWidth: 2))
            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
            .help("Votre position, relevée la dernière fois que le VPN était arrêté")
            .accessibilityLabel("Votre position")
    }
}
