import SwiftUI
import Observation

/// Jazyk rozhraní. Volba se ukládá; výchozí je čeština, pokud je systém česky nebo slovensky, jinak angličtina.
enum AppLanguage: String, CaseIterable {
    case cs, en

    var flag: String { self == .cs ? "🇨🇿" : "🇬🇧" }
    var code: String { self == .cs ? "CZ" : "EN" }
}

@Observable
final class Localization {
    static let shared = Localization()

    var language: AppLanguage {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: "language") }
    }

    private init() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--lang"), i + 1 < args.count, let l = AppLanguage(rawValue: args[i + 1]) {
            language = l   // ladění / snímky
        } else if let saved = UserDefaults.standard.string(forKey: "language"), let l = AppLanguage(rawValue: saved) {
            language = l
        } else {
            let system = Locale.preferredLanguages.first ?? "en"
            language = system.hasPrefix("cs") || system.hasPrefix("sk") ? .cs : .en
        }
    }
}

/// Text v aktuálním jazyce: L("česky", "English"). Volání uvnitř `body` zajistí překreslení po přepnutí.
func L(_ cs: String, _ en: String) -> String {
    Localization.shared.language == .en ? en : cs
}

/// Desetinný oddělovač podle jazyka (čárka v češtině, tečka v angličtině).
func localizedDecimal(_ s: String) -> String {
    Localization.shared.language == .en
        ? s.replacingOccurrences(of: ",", with: ".")
        : s.replacingOccurrences(of: ".", with: ",")
}

/// Přepínač jazyka s vlaječkami.
struct LanguageToggle: View {
    @State private var loc = Localization.shared
    var compact = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AppLanguage.allCases, id: \.self) { lang in
                let active = loc.language == lang
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { loc.language = lang }
                } label: {
                    HStack(spacing: 4) {
                        Text(lang.flag).font(.system(size: compact ? 12 : 14))
                        Text(lang.code).lineLimit(1).font(.system(size: compact ? 10 : 11, weight: .semibold))
                    }
                    .padding(.horizontal, compact ? 6 : 8).padding(.vertical, compact ? 2 : 4)
                    .background(Capsule().fill(active ? Color.white.opacity(0.16) : .clear))
                    .foregroundStyle(active ? .primary : .secondary)
                    .opacity(active ? 1 : 0.6)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(lang == .cs ? "Čeština" : "English")
            }
        }
        .padding(2)
        .fixedSize()
        .background(Capsule().fill(Color.primary.opacity(0.06)))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1)))
    }
}
