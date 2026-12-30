import SwiftUI

/// Guide de premier lancement : ajouter des serveurs, choisir le rythme, démarrer.
/// Montré une seule fois, quand l'application n'a encore aucun serveur.
enum Welcome {
    static let doneKey = "welcomeDone"
    @MainActor static func shouldShow(_ model: Model) -> Bool {
        !UserDefaults.standard.bool(forKey: doneKey) && model.library.servers.isEmpty && !model.installed
    }
    static func finish() { UserDefaults.standard.set(true, forKey: doneKey) }
}

struct WelcomeView: View {
    @EnvironmentObject var model: Model
    @StateObject private var step = Box(0)
    @StateObject private var importing = Box(false)
    @StateObject private var dropping = Box(false)
    let close: () -> Void
    private let rhythms = [10, 15, 30, 60]

    var body: some View {
        VStack(spacing: 0) {
            dots.padding(.top, 18)
            Group {
                switch step.value {
                case 0: servers
                case 1: rhythm
                default: start
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 32)
            Divider()
            buttons.padding(16)
        }
        .frame(width: 520, height: 460)
        .fileImporter(isPresented: $importing.value, allowedContentTypes: ServerFiles.types,
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.addFiles(urls) }
        }
    }

    // MARK: Étapes

    private var dots: some View {
        HStack(spacing: 8) {
            ForEach(0..<3) { index in
                Capsule().fill(index == step.value ? Theme.accent : Color.secondary.opacity(0.3))
                    .frame(width: index == step.value ? 22 : 8, height: 8)
            }
        }
        .animation(.snappy(duration: 0.25), value: step.value)
        .accessibilityElement()
        .accessibilityLabel("Étape \(step.value + 1) sur 3")
    }

    private func header(_ symbol: String, _ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 40)).foregroundStyle(Theme.accent)
            Text(title).font(.title2.weight(.semibold))
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var servers: some View {
        let count = model.library.servers.count
        return VStack(spacing: 20) {
            header("square.and.arrow.down.on.square", "Bienvenue dans VPN Rotate",
                   "Ajoutez les fichiers WireGuard .conf de votre fournisseur VPN : un fichier par serveur. Vous les trouvez dans votre espace client, rubrique WireGuard.")
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Theme.accent.opacity(dropping.value ? 0.15 : 0.06))
                .strokeBorder(Theme.accent.opacity(dropping.value ? 1 : 0.5), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .frame(height: 110)
                .overlay {
                    VStack(spacing: 8) {
                        if count > 0 {
                            Label(count > 1 ? "\(count) serveurs ajoutés" : "1 serveur ajouté", systemImage: "checkmark.circle.fill")
                                .font(.headline).foregroundStyle(.green)
                        } else {
                            Text("Glissez ici vos fichiers .conf, un .zip ou un dossier").font(.headline)
                        }
                        Button(count > 0 ? "Ajouter d'autres fichiers…" : "Choisir des fichiers…") { importing.value = true }
                    }
                }
                .dropDestination(for: URL.self) { urls, _ in
                    model.addFiles(urls.filter(\.isFileURL))
                    return true
                } isTargeted: { dropping.value = $0 }
            if let message = model.message {
                Text(message).font(.caption).foregroundStyle(.orange).lineLimit(3)
            }
        }
    }

    private var rhythm: some View {
        let few = model.library.servers.count < 2
        return VStack(spacing: 20) {
            header("arrow.triangle.2.circlepath", "Choisissez le rythme",
                   few ? "Avec un seul serveur, l'application vous y connecte sans changer. Ajoutez-en d'autres plus tard pour la rotation."
                       : "L'application change de serveur à intervalle régulier. Vous pourrez le modifier à tout moment dans les réglages.")
            if !few {
                HStack(spacing: 8) {
                    ForEach(rhythms, id: \.self) { value in
                        ChoiceTile(selected: !model.library.single && model.library.minutes == value) {
                            model.setSingle(false)
                            model.library.minutes = value
                        } content: {
                            VStack(spacing: 0) {
                                Text("\(value)").font(.system(size: 22, weight: .semibold, design: .rounded))
                                Text("min").font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 10)
                        }
                        .accessibilityLabel("Toutes les \(value) minutes")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Toggle("Rester sur un seul serveur, sans rotation", isOn: Binding(
                    get: { model.library.single }, set: { model.setSingle($0) }))
            }
        }
        .onAppear { if few { model.setSingle(true) } }
    }

    private var start: some View {
        VStack(spacing: 20) {
            header("play.circle", "Prêt à démarrer",
                   "Au premier démarrage, macOS demande votre mot de passe une seule fois pour installer le service VPN. Ensuite, plus jamais.")
            VStack(alignment: .leading, spacing: 8) {
                Label("Quittez d'abord toute autre application VPN.", systemImage: "exclamationmark.triangle")
                Label("L'icône dans la barre des menus permet de tout piloter, fenêtre fermée.", systemImage: "menubar.rectangle")
            }
            .font(.callout).foregroundStyle(.secondary)
        }
    }

    // MARK: Boutons

    private var buttons: some View {
        HStack {
            Button("Passer le guide") { finish() }
                .buttonStyle(.plain).foregroundStyle(Theme.accent)
            Spacer()
            if step.value > 0 {
                Button("Retour") { step.value -= 1 }.buttonStyle(SoftStyle())
            }
            switch step.value {
            case 0:
                Button("Continuer") { step.value = 1 }
                    .buttonStyle(SoftStyle(prominent: true)).keyboardShortcut(.defaultAction)
                    .disabled(model.library.servers.isEmpty)
            case 1:
                Button("Continuer") { step.value = 2 }
                    .buttonStyle(SoftStyle(prominent: true)).keyboardShortcut(.defaultAction)
            default:
                Button(model.library.single ? "Se connecter" : "Démarrer la rotation") {
                    finish()
                    model.apply()
                }
                .buttonStyle(SoftStyle(prominent: true)).keyboardShortcut(.defaultAction)
                .disabled(!model.canApply)
            }
        }
    }

    private func finish() {
        Welcome.finish()
        close()
    }
}
