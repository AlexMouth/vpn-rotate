import SwiftUI

/// Colonne « Avancé » : tous les réglages, rangés en quatre groupes, avec leur valeur actuelle
struct AdvancedSettings: View {
    let page: SettingsPage
    @EnvironmentObject var model: Model
    @ObservedObject private var navigation: Navigation
    @FocusState private var focused: Bool

    init(page: SettingsPage) {
        self.page = page
        navigation = page.navigation
    }

    private var query: String { navigation.settingSearch }
    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Avancé").font(.system(size: 18, weight: .bold)).accessibilityAddTraits(.isHeader)
            search.padding(.top, 12).padding(.bottom, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if searching { results } else {
                        ForEach(SettingsTab.allCases) { group($0) }
                    }
                }
                .padding(.horizontal, 10).padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)
            // Le surlignage dépasse un peu du texte sans être coupé
            .padding(.horizontal, -10)
        }
        .padding(.horizontal, 20).padding(.top, 24)
    }

    private var search: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.dim)
            TextField("Chercher un réglage", text: $navigation.settingSearch)
                .textFieldStyle(.plain).font(.system(size: 14))
                .focused($focused)
                .onExitCommand { navigation.settingSearch = "" }
            if searching {
                Button { navigation.settingSearch = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.dim)
                }
                .buttonStyle(.plain).help("Effacer la recherche")
            }
        }
        .padding(.horizontal, 12).frame(height: 38)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
    }

    @ViewBuilder private var results: some View {
        let found = SettingsItem.allCases.filter { page.available($0) && $0.matches(query) }
        if found.isEmpty {
            Text("Aucun réglage ne correspond à « \(query) ».").font(.system(size: 13)).foregroundStyle(Theme.dim)
                .padding(.vertical, 20)
        }
        ForEach(SettingsTab.allCases) { tab in
            let items = found.filter { $0.tab == tab }
            if !items.isEmpty {
                Text(verbatim: tab.label).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.dim)
                    .padding(.top, 14).padding(.bottom, 4)
                ForEach(items) { row($0) }
            }
        }
    }

    private func group(_ tab: SettingsTab) -> some View {
        let open = page.openGroup == tab.rawValue
        return VStack(alignment: .leading, spacing: 0) {
            Button { page.openGroup = open ? "" : tab.rawValue } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: tab.label).font(.system(size: 15, weight: .semibold))
                        Text(tab.hint).font(.system(size: 13)).foregroundStyle(Theme.dim).lineLimit(1).minimumScaleFactor(0.85)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.dim)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .padding(.vertical, 13).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? "Déplié" : "Replié")
            if open {
                ForEach(SettingsItem.allCases.filter { $0.tab == tab && page.available($0) }) { row($0) }
                Spacer().frame(height: 10)
            }
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }

    private func row(_ item: SettingsItem) -> some View {
        let selected = navigation.setting == item
        return Button { navigation.setting = selected ? nil : item } label: {
            HStack(spacing: 10) {
                Text(verbatim: item.label).font(.system(size: 14, weight: selected ? .semibold : .regular))
                    .layoutPriority(1)
                Spacer(minLength: 4)
                Text(verbatim: page.value(item)).font(.system(size: 13)).foregroundStyle(Theme.dim)
                    .multilineTextAlignment(.trailing)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.dim)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(minHeight: 36)
            .background(selected ? Theme.selected : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -10)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// La valeur actuelle de chaque réglage, en quelques mots
extension SettingsPage {
    func value(_ item: SettingsItem) -> String {
        let defaults = UserDefaults.standard
        func on(_ key: String, _ standard: Bool = true) -> Bool { defaults.object(forKey: key) as? Bool ?? standard }
        let yes = String(localized: "Activé"), no = String(localized: "Désactivé")
        func count(_ values: [Bool]) -> String {
            let active = values.filter { $0 }.count
            return active == 0 ? no : String(localized: "\(active) sur \(values.count)")
        }
        switch item {
        case .mode: return model.library.single ? String(localized: "Serveur unique") : String(localized: "Rotation")
        case .frequency: return "\(minutes.wrappedValue) min"
        case .order:
            if !model.library.single && on(SmartRotation.fastKey) { return String(localized: "Rapides plus souvent") }
            return model.library.random ? String(localized: "Au hasard") : String(localized: "Dans l'ordre")
        case .schedule:
            guard on(NightSchedule.onKey, false) else { return String(localized: "Même rythme jour et nuit") }
            let start = defaults.object(forKey: NightSchedule.startKey) as? Int ?? 23
            let end = defaults.object(forKey: NightSchedule.endKey) as? Int ?? 7
            return String(localized: "De \(start) h à \(end) h")
        case .battery:
            guard on(BatteryMode.onKey, false) else { return no }
            let factor = defaults.object(forKey: BatteryMode.factorKey) as? Int ?? BatteryMode.defaultFactor
            return String(localized: "\(factor)× moins souvent")
        case .profiles:
            guard !model.profiles.isEmpty else { return String(localized: "Aucun") }
            return model.profiles.first { $0.matches(model.library) }?.name ?? "\(model.profiles.count)"
        case .wifi: return wifiOn ? yes : no
        case .quiet: return count([quietCalls, on(QuietTimes.downloadsKey), on(AppRules.holdOnKey)])
        case .apps: return count([on(AppRules.pauseOnKey), on(WakeRotation.key)])
        case .killSwitch: return model.library.killSwitch ? yes : no
        case .leaks:
            if let report = model.leakReport {
                return report.problems == 0 ? String(localized: "Aucune fuite")
                    : report.problems == 1 ? String(localized: "1 problème") : String(localized: "\(report.problems) problèmes")
            }
            return on(LeakWatch.key) ? String(localized: "Automatique") : String(localized: "À la demande")
        case .speed: return count([on(SmartRotation.slowKey), on(SmartRotation.fastKey), on(SmartRotation.weeklyKey)])
        case .dataCap:
            return DataCap.on ? String(localized: "\(dataSize(DataCap.limit)) par mois") : String(localized: "Aucune")
        case .notifications:
            return count([notifyAlerts, notifyChanges, notifyUpcoming, offReminder, weeklySummary, monthlyReport])
        case .menuBar: return menuBar ? String(localized: "Affichée") : String(localized: "Masquée")
        case .hotkey: return hotkeyOn ? hotkey.label : no
        case .shortcuts: return ""
        case .login: return loginItem.requested ? yes : no
        case .diagnostic: return ""
        case .updates:
            if case .available(let release) = updater.phase { return String(localized: "\(release.version) disponible") }
            return updater.current
        case .backup: return String(localized: "Chaque jour")
        case .wireGuard: return model.hasWireGuard ? String(localized: "Inclus") : String(localized: "Absent")
        case .uninstall: return ""
        }
    }
}
