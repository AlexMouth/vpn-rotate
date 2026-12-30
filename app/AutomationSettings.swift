import SwiftUI

// Cartes des Réglages pour les automatisations (voir Automation.swift)

/// Rotation selon l'heure
struct ScheduleCard: View {
    @EnvironmentObject var model: Model
    @AppStorage(NightSchedule.onKey) private var on = false
    @AppStorage(NightSchedule.startKey) private var start = 23
    @AppStorage(NightSchedule.endKey) private var end = 7
    @AppStorage(NightSchedule.minutesKey) private var minutes = 0

    var body: some View {
        SettingsCard(symbol: "moon.stars.fill", title: "Horaires",
                     subtitle: "Un autre rythme sur une plage horaire, par exemple la nuit.") {
            Toggle(isOn: $on) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Rythme différent sur une plage horaire")
                    Text(on ? summary : String(localized: "Désactivé : la même fréquence toute la journée."))
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.setting)
            if on {
                Divider()
                HStack(spacing: 8) {
                    Text("De")
                    hourPicker($start)
                    Text("à")
                    hourPicker($end)
                    Spacer()
                }
                HStack(spacing: 8) {
                    ForEach(NightSchedule.choices, id: \.self) { value in
                        ChoiceTile(selected: minutes == value) { minutes = value } content: {
                            VStack(spacing: 0) {
                                if value == 0 {
                                    Image(systemName: "pause.fill").font(.system(size: 18, weight: .semibold))
                                        .frame(height: 26)
                                    Text("aucun changement").font(.system(size: 12)).foregroundStyle(Theme.dim)
                                } else {
                                    Text("\(value / 60)").font(.system(size: 22, weight: .semibold, design: .rounded))
                                    Text(value == 60 ? "heure" : "heures").font(.system(size: 12)).foregroundStyle(Theme.dim)
                                }
                            }
                            .padding(.vertical, 10)
                        }
                        .accessibilityLabel(value == 0 ? "Aucun changement" : "Toutes les \(value / 60) heures")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                if start == end {
                    Label("Choisissez deux heures différentes.", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(Theme.exposed)
                }
            }
        }
        // Le nouveau rythme est appliqué tout de suite, sans attendre
        .onChange(of: [on ? 1 : 0, start, end, minutes]) { model.scheduleRetry = .distantPast }
    }

    private var summary: String {
        let rhythm = minutes == 0 ? String(localized: "aucun changement de serveur") : String(localized: "un changement toutes les \(minutes / 60) h")
        return String(localized: "De \(start) h à \(end) h : \(rhythm). Le reste du temps : toutes les \(model.library.minutes) min.")
    }

    private func hourPicker(_ value: Binding<Int>) -> some View {
        Picker("Heure", selection: value) {
            ForEach(0..<24, id: \.self) { Text("\($0) h").tag($0) }
        }
        .labelsHidden().fixedSize()
    }
}

/// Règles par réseau Wi-Fi
struct WiFiCard: View {
    @EnvironmentObject var model: Model
    @StateObject private var location = LocationAccess()
    @AppStorage(WiFiRules.onKey) private var on = false
    @AppStorage(WiFiRules.startKey) private var startElsewhere = true
    @StateObject private var trusted = Box(WiFiRules.trusted)
    @StateObject private var current = Box<String?>(nil)
    @StateObject private var typed = Box("")

    var body: some View {
        SettingsCard(symbol: "wifi", title: "Réseaux Wi-Fi",
                     subtitle: "Arrêter le VPN chez vous, le démarrer ailleurs. Un réseau par câble ne change rien.") {
            Toggle(isOn: $on) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Suivre le réseau Wi-Fi")
                    Text("Agit quand vous changez de Wi-Fi, tant que VPN Rotate est ouverte.")
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.setting)
            .onChange(of: on) { model.lastSSID = nil }
            if on {
                if !location.allowed && WiFi.currentName() == nil {
                    Divider()
                    HStack(spacing: 8) {
                        Image(systemName: "location.fill").foregroundStyle(Theme.exposed)
                        Text(location.denied
                             ? "macOS ne donne le nom du Wi-Fi qu'avec l'accès à la localisation. Autorisez VPN Rotate dans Confidentialité › Service de localisation."
                             : "macOS ne donne le nom du Wi-Fi qu'avec l'accès à la localisation. VPN Rotate ne lit jamais votre position.")
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(location.denied ? "Ouvrir les réglages" : "Autoriser") {
                            if location.denied {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
                                    NSWorkspace.shared.open(url)
                                }
                            } else {
                                location.request()
                            }
                        }
                    }
                }
                Divider()
                Toggle(isOn: $startElsewhere) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Démarrer le VPN sur les autres réseaux")
                        Text("Sur un Wi-Fi qui n'est pas dans la liste, avec les serveurs choisis.")
                            .font(.system(size: 12)).foregroundStyle(Theme.dim)
                    }
                }
                .toggleStyle(.setting)
                .onChange(of: startElsewhere) { model.lastSSID = nil }
                Divider()
                Text("Réseaux de confiance (VPN arrêté)").font(.subheadline.weight(.semibold))
                if trusted.value.isEmpty {
                    Text("Aucun pour l'instant.").font(.callout).foregroundStyle(Theme.dim)
                }
                ForEach(trusted.value, id: \.self) { name in
                    HStack {
                        Image(systemName: name == current.value ? "wifi" : "house.fill").foregroundStyle(Theme.dim)
                        Text(name)
                        if name == current.value { Text("actuel").font(.system(size: 12)).foregroundStyle(Theme.dim) }
                        Spacer()
                        Button { save(trusted.value.filter { $0 != name }) } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(Theme.dim)
                        }
                        .buttonStyle(.plain).help("Retirer ce réseau")
                    }
                }
                HStack(spacing: 8) {
                    if let now = current.value, !trusted.value.contains(now) {
                        Button("Ajouter « \(now) »") { save(trusted.value + [now]) }
                    }
                    TextField("Nom d'un réseau", text: $typed.value)
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 200)
                        .onSubmit(addTyped)
                    Button("Ajouter", action: addTyped)
                        .disabled(typed.value.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .onAppear { current.value = WiFi.currentName() }
        .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in
            if on { current.value = WiFi.currentName() }
        }
        .onChange(of: location.status) { current.value = WiFi.currentName() }
    }

    private func addTyped() {
        let name = typed.value.trimmingCharacters(in: .whitespaces)
        typed.value = ""
        guard !name.isEmpty, !trusted.value.contains(name) else { return }
        save(trusted.value + [name])
    }

    private func save(_ names: [String]) {
        trusted.value = names
        WiFiRules.setTrusted(names)
        // Règles réévaluées pour le réseau actuel
        model.lastSSID = nil
    }
}

/// Vérification des fuites
struct LeakCard: View {
    @EnvironmentObject var model: Model
    @AppStorage(LeakWatch.key) private var auto = true

    var body: some View {
        SettingsCard(symbol: "checkmark.shield.fill", title: "Vérifier les fuites",
                     subtitle: "Adresse visible, serveurs DNS, IPv6 et blocage, vérifiés sur ce Mac. Le test DNS par Internet, lui, passe par le service bash.ws, seulement quand vous cliquez dessus.") {
            HStack {
                Button {
                    Task { await model.checkLeaks() }
                } label: {
                    Label(model.checkingLeaks ? "Vérification…" : "Vérifier maintenant",
                          systemImage: "magnifyingglass")
                }
                .disabled(model.checkingLeaks)
                Button {
                    Task { await model.checkLeaksOnline() }
                } label: {
                    Label("Test DNS par Internet", systemImage: "globe")
                }
                .disabled(model.checkingLeaks)
                .help("Demande quelques noms inventés au service bash.ws, qui dit quels serveurs DNS sont venus les chercher. Fuite si l'un d'eux appartient à votre opérateur habituel.")
                if model.checkingLeaks { ProgressView().controlSize(.small) }
            }
            Divider()
            Toggle(isOn: $auto) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Après chaque changement de serveur")
                    Text("Vérifie tout seul à chaque nouveau serveur et vous prévient seulement en cas de problème.")
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.setting)
            if let report = model.leakReport {
                Divider()
                Label(report.problems == 0 ? "Aucune fuite détectée."
                      : report.problems == 1 ? "1 problème détecté." : "\(report.problems) problèmes détectés.",
                      systemImage: report.problems == 0 ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(report.problems == 0 ? Theme.connectedLine : Theme.exposed)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .trailing) {
                        Text(report.date.formatted(date: .omitted, time: .shortened))
                            .font(.system(size: 12)).foregroundStyle(Theme.dim)
                    }
                LeakItemsList(items: report.items)
            }
        }
    }
}

/// Détail d'une vérification, point par point
struct LeakItemsList: View {
    let items: [LeakItem]

    var body: some View {
        ForEach(items) { item in
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: item.ok == true ? "checkmark.circle.fill"
                      : item.ok == false ? "exclamationmark.triangle.fill" : "info.circle.fill")
                    .foregroundStyle(item.ok == true ? Theme.connectedLine : item.ok == false ? Theme.exposed : Theme.dim)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.callout.weight(.medium))
                    Text(item.detail).font(.system(size: 12)).foregroundStyle(Theme.dim)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Bouclier sur la carte : l'état des fuites d'un coup d'œil, vérifié en un clic
struct LeakBadge: View {
    /// Seul sur la ligne : il dit aussi le résultat, pas seulement l'heure
    var alone = false
    @EnvironmentObject var model: Model
    @StateObject private var open = Box(false)

    private var report: LeakReport? { model.freshLeakReport }

    var body: some View {
        Button {
            if report == nil, !model.checkingLeaks {
                Task {
                    await model.checkLeaks()
                    open.value = true
                }
            } else {
                open.value.toggle()
            }
        } label: {
            label.font(.callout.weight(.medium))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(report == nil ? "Vérifier que votre adresse et vos serveurs DNS ne sortent pas hors du VPN"
              : "Voir le détail de la dernière vérification")
        .popover(isPresented: $open.value, arrowEdge: .top) { details }
    }

    @ViewBuilder private var label: some View {
        if model.checkingLeaks {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Vérification…")
            }
        } else if let report {
            if report.problems == 0 {
                let time = report.date.formatted(date: .omitted, time: .shortened)
                if alone {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.connectedLine)
                        Text("Aucune fuite à \(time)")
                    }
                } else {
                    Text("vérifié à \(time)").foregroundStyle(Theme.dim)
                }
            } else {
                Label(report.problems == 1 ? "1 problème" : "\(report.problems) problèmes",
                      systemImage: "exclamationmark.shield.fill").foregroundStyle(Theme.exposed)
            }
        } else {
            Label("Vérifier les fuites", systemImage: "shield")
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if let report {
                    Text(report.problems == 0 ? "Aucune fuite détectée."
                         : report.problems == 1 ? "1 problème détecté." : "\(report.problems) problèmes détectés.")
                        .font(.headline)
                    Text(report.date.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                } else {
                    Text("Vérifier les fuites").font(.headline)
                }
                Spacer()
                Button("Vérifier à nouveau") { Task { await model.checkLeaks() } }
                    .disabled(model.checkingLeaks)
                Button("Test DNS par Internet") { Task { await model.checkLeaksOnline() } }
                    .disabled(model.checkingLeaks)
            }
            if let report {
                Divider()
                LeakItemsList(items: report.items)
            }
            Text("Vérifié sur ce Mac. Seul le test DNS par Internet passe par le service bash.ws.")
                .font(.system(size: 12)).foregroundStyle(Theme.dim)
        }
        .padding(16)
        .frame(width: 360)
    }
}

/// Commandes pour l'app Raccourcis
struct ShortcutsCard: View {
    @StateObject private var copied = Box<String?>(nil)
    private let examples: [(String, String)] = [
        (String(localized: "Changer de serveur"), "change server"),
        (String(localized: "Démarrer le VPN"), "start vpn"),
        (String(localized: "Arrêter le VPN"), "stop vpn"),
        (String(localized: "Pause de 15 minutes"), "pause vpn for 15"),
        (String(localized: "État du VPN"), "vpn status"),
        (String(localized: "Vérifier les fuites"), "check leaks"),
        (String(localized: "Se connecter en Suisse"), "connect to country \"Suisse\""),
        (String(localized: "Mesurer le débit"), "test speed"),
    ]

    var body: some View {
        SettingsCard(symbol: "square.stack.3d.up.fill", title: "Raccourcis",
                     subtitle: "Dans l'app Raccourcis, ajoutez l'action « Exécuter un script AppleScript » et collez une de ces lignes. VPN Rotate doit être ouverte.") {
            ForEach(examples, id: \.1) { title, command in
                let script = "tell application \"VPN Rotate\" to \(command)"
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.callout.weight(.medium))
                        Text(script).font(.system(.caption, design: .monospaced)).foregroundStyle(Theme.dim)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    Button(copied.value == command ? "Copié" : "Copier") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(script, forType: .string)
                        copied.value = command
                    }
                }
                if command != examples.last?.1 { Divider() }
            }
            Text("« État du VPN », « Vérifier les fuites », « Se connecter en Suisse » et « Mesurer le débit » renvoient un texte, à afficher ou à envoyer avec l'action suivante. Remplacez « Suisse » par le pays voulu, en français, en anglais ou en code (CH).")
                .font(.system(size: 12)).foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
