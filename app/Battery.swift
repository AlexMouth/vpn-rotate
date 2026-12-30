import SwiftUI
import IOKit.ps

/// Mode batterie : sur batterie, les changements de serveur s'espacent ; sur secteur, le rythme normal revient.
/// Chaque changement relance une connexion : moins de changements, c'est un peu plus d'autonomie.
enum BatteryMode {
    static let onKey = "batteryOn"
    static let factorKey = "batteryFactor"
    static let choices = [2, 3, 4]
    static let defaultFactor = 2

    static var on: Bool { UserDefaults.standard.bool(forKey: onKey) }
    /// Dernier état connu, pour remarquer un branchement
    static var lastBattery: Bool?
    static var factor: Int {
        let value = UserDefaults.standard.object(forKey: factorKey) as? Int ?? defaultFactor
        return choices.contains(value) ? value : defaultFactor
    }

    /// Vrai si le Mac tourne sur sa batterie (faux sur un Mac sans batterie)
    static var onBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (source as String) == kIOPSBatteryPowerValue
    }

    /// Vrai si ce Mac a une batterie : sinon la carte n'est pas montrée
    static var hasBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return false }
        return list.contains { source in
            guard let details = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any] else { return false }
            return details[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
        }
    }

    /// Rythme réduit seulement si le mode est actif et le Mac sur batterie ; jamais plus d'un jour
    static func seconds(_ base: Int, battery: Bool = onBattery) -> Int {
        guard on, battery, base < 86_400 else { return base }
        return min(86_400, base * factor)
    }
}

/// Secondes entre deux changements, avec les horaires et le mode batterie
enum Pace {
    static func seconds(dayMinutes: Int, at date: Date = Date()) -> Int {
        BatteryMode.seconds(NightSchedule.seconds(dayMinutes: dayMinutes, at: date))
    }
}

/// Réglage du mode batterie
struct BatteryCard: View {
    @EnvironmentObject var model: Model
    @AppStorage(BatteryMode.onKey) private var on = false
    @AppStorage(BatteryMode.factorKey) private var factor = BatteryMode.defaultFactor

    var body: some View {
        SettingsCard(symbol: "battery.75percent", title: "Mode batterie",
                     subtitle: "Sur batterie, les changements de serveur s'espacent. Le rythme normal revient sur secteur.") {
            Toggle(isOn: $on) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Changer moins souvent sur batterie")
                    Text(on ? summary : String(localized: "Désactivé : le même rythme sur batterie et sur secteur."))
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.setting)
            if on {
                Divider()
                HStack(spacing: 8) {
                    ForEach(BatteryMode.choices, id: \.self) { value in
                        ChoiceTile(selected: factor == value) { factor = value } content: {
                            VStack(spacing: 0) {
                                Text("\(value)×").font(.system(size: 22, weight: .semibold, design: .rounded))
                                Text("moins souvent").font(.system(size: 12)).foregroundStyle(Theme.dim)
                            }
                            .padding(.vertical, 10)
                        }
                        .accessibilityLabel("\(value) fois moins souvent")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        // Le nouveau rythme est appliqué tout de suite, sans attendre
        .onChange(of: [on ? 1 : 0, factor]) { model.scheduleRetry = .distantPast }
    }

    private var summary: String {
        let minutes = model.library.minutes * factor
        let rhythm = minutes >= 120 && minutes % 60 == 0 ? String(localized: "toutes les \(minutes / 60) h")
                                                         : String(localized: "toutes les \(minutes) min")
        return String(localized: "Sur batterie : un changement \(rhythm) au lieu de toutes les \(model.library.minutes) min.")
    }
}
