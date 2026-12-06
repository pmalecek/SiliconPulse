import SwiftUI

/// Vlastní odznak čipu (např. „M4“ / „M4 Pro“) odvozený z názvu procesoru.
/// Funguje pro všechny generace a varianty bez stahování obrázků.
struct ChipBadge: View {
    let brand: String       // např. "Apple M4 Pro"
    var activity: Double = 0
    var size: CGFloat = 84

    private var parts: (generation: String, variant: String) {
        let name = brand.replacingOccurrences(of: "Apple", with: "").trimmingCharacters(in: .whitespaces)
        let words = name.split(separator: " ").map(String.init)
        return (words.first ?? "M", words.dropFirst().joined(separator: " "))
    }

    /// Barvy podle varianty: základní stříbřitá, Pro modrá, Max fialová, Ultra zlatá.
    private var colors: [Color] {
        switch parts.variant.lowercased() {
        case "pro":   [Color(red: 0.35, green: 0.75, blue: 1.00), Color(red: 0.20, green: 0.40, blue: 0.95)]
        case "max":   [Color(red: 0.85, green: 0.45, blue: 1.00), Color(red: 0.45, green: 0.25, blue: 0.95)]
        case "ultra": [Color(red: 1.00, green: 0.85, blue: 0.45), Color(red: 0.95, green: 0.50, blue: 0.20)]
        default:      [Color(white: 0.95), Color(white: 0.60)]
        }
    }

    var body: some View {
        let gradient = LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
        let glow = min(max(activity, 0), 1)
        let body = size * 0.78
        ZStack {
            // Piny po obvodu
            ForEach(0..<4, id: \.self) { side in
                HStack(spacing: size * 0.07) {
                    ForEach(0..<4, id: \.self) { _ in
                        Capsule().fill(Color.white.opacity(0.35)).frame(width: size * 0.045, height: size * 0.12)
                    }
                }
                .offset(y: -body / 2 - size * 0.03)
                .rotationEffect(.degrees(Double(side) * 90))
            }

            RoundedRectangle(cornerRadius: body * 0.2)
                .fill(LinearGradient(colors: [Color(white: 0.16), Color(white: 0.06)], startPoint: .top, endPoint: .bottom))
                .frame(width: body, height: body)
                .overlay(RoundedRectangle(cornerRadius: body * 0.2).strokeBorder(gradient, lineWidth: 1.6))
                .shadow(color: colors[0].opacity(0.25 + 0.55 * glow), radius: 4 + 14 * glow)

            VStack(spacing: 0) {
                Text(parts.generation)
                    .font(.system(size: body * (parts.variant.isEmpty ? 0.42 : 0.36), weight: .heavy, design: .rounded))
                if !parts.variant.isEmpty {
                    Text(parts.variant.uppercased())
                        .font(.system(size: body * 0.15, weight: .bold, design: .rounded))
                        .tracking(1.5)
                }
            }
            .foregroundStyle(gradient)
        }
        .frame(width: size, height: size)
        .animation(.easeInOut(duration: 0.8), value: glow)
        .help(brand)
    }
}
