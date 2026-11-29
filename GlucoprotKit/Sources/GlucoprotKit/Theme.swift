import SwiftUI
import UIKit

/// Couleurs de la v3 « Cartes douces », avec leur variante pour le mode sombre.
/// Glucides en ambre, protéines en indigo, calories en rose : les mêmes partout dans l'app.
enum Theme {
    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }

    static let background = dynamic(0xF3F5F4, 0x0E1412)
    static let muted = dynamic(0x5E6B67, 0x9AA8A3)
    static let accent = dynamic(0x0E7C72, 0x3CC2B3)
    static let accentSoft = dynamic(0xE3F2F0, 0x163430)

    /// Carte sombre des chiffres clés (bolus, totaux d'insuline), sombre dans les deux modes.
    static let hero = dynamic(0x15201D, 0x1F2D29)
    static let heroMuted = Color(UIColor(hex: 0xB9C6C2))
    static let heroAccent = Color(UIColor(hex: 0x7FE0B4))

    static let carbs = dynamic(0x8A4A05, 0xF2B867)
    static let carbsSoft = dynamic(0xFFF1DE, 0x3A2A14)
    static let protein = dynamic(0x3F37B0, 0xB0ABF7)
    static let proteinSoft = dynamic(0xECEBFC, 0x26244B)
    static let kcal = dynamic(0xA12A4A, 0xF29AB0)
    static let kcalSoft = dynamic(0xFCE8EE, 0x41202B)

    static let good = dynamic(0x17663A, 0x7DD8A4)
    static let goodSoft = dynamic(0xE3F5EA, 0x173826)
    static let warning = dynamic(0x9A4A06, 0xF3B36B)
    static let warningSoft = dynamic(0xFFF1DE, 0x3A2A14)
    static let danger = dynamic(0xA3242B, 0xF59A9F)
    static let dangerSoft = dynamic(0xFDE7E7, 0x41191C)
    static let neutral = dynamic(0x4D5A56, 0xB5C1BD)
    static let neutralSoft = dynamic(0xEEF2F0, 0x26302D)

    /// Rouge du pouls et orange de la flamme des calories brûlées : les mêmes que dans l'îlot.
    static let pulse = Color(UIColor(hex: 0xFF453A))
    static let flame = Color(UIColor(hex: 0xFF9F0A))
}

/// Icône posée devant un chiffre, la même partout (et dans l'îlot, voir `IslandIconView` dans l'extension) :
/// pouls (tracé de moniteur cardiaque rouge), calories brûlées (flamme orange), calories mangées (bol de nouilles,
/// émoji : aucun symbole SF n'existe), et les briques de « Mes îlots » (🩸, courbe de la variation en gris, 💉, 🍽️, 🥩).
/// Prend la police du texte voisin.
struct MetricIcon: View {
    enum Kind { case heartRate, burned, eaten }
    private let icon: IslandIcon

    init(kind: Kind) {
        switch kind {
        case .heartRate: icon = .heart
        case .burned: icon = .flame
        case .eaten: icon = .bowl
        }
    }

    init(_ icon: IslandIcon) {
        self.icon = icon
    }

    var body: some View {
        if let emoji = icon.emoji {
            Text(emoji)
        } else if let symbol = icon.symbol {
            Image(systemName: symbol).foregroundStyle(color)
        }
    }

    private var color: Color {
        switch icon {
        case .heart: Theme.pulse
        case .flame: Theme.flame
        default: Theme.muted
        }
    }
}

/// Intitulé précédé de son icône (« 🍜 Calories »), sans icône s'il n'y en a pas.
struct IconTitle: View {
    let title: String
    var icon: MetricIcon.Kind?

    var body: some View {
        HStack(spacing: 4) {
            if let icon { MetricIcon(kind: icon) }
            Text(title)
        }
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

extension View {
    /// Fond gris-vert des écrans en liste, sous les cartes blanches.
    func themedList() -> some View {
        scrollContentBackground(.hidden)
            .background(Theme.background)
            .listSectionSpacing(14)
    }

    /// Lignes d'une carte sombre (bolus, totaux) : fond sombre et texte clair, dans les deux modes.
    func heroRows(_ enabled: Bool = true) -> some View {
        listRowBackground(enabled ? Theme.hero : nil)
            .environment(\.colorScheme, enabled ? .dark : .light)
    }
}

/// Pastille colorée : « 45 g glucides ».
struct Pill: View {
    let text: String
    let foreground: Color
    let background: Color

    var body: some View {
        Text(text)
            .font(.caption.bold())
            .foregroundStyle(foreground)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(background, in: Capsule())
            .lineLimit(1)
            .fixedSize()
    }
}

/// Glucides, protéines et calories d'un aliment ou d'un repas, en pastilles.
struct MacroPills: View {
    let carbs: Double
    let protein: Double
    var kcal: Double?
    /// Ajouté en gris après les pastilles (« ≈ 40 g », « pour 100 g »…).
    var note: String?

    var body: some View {
        HStack(spacing: 6) {
            Pill(text: "\(carbs.fr()) g gluc.", foreground: Theme.carbs, background: Theme.carbsSoft)
            Pill(text: "\(protein.fr()) g prot.", foreground: Theme.protein, background: Theme.proteinSoft)
            if let kcal {
                Pill(text: "\(kcal.fr(0)) kcal", foreground: Theme.kcal, background: Theme.kcalSoft)
            }
            if let note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
            }
        }
    }
}

/// Tuile colorée : un intitulé et un grand chiffre.
struct StatTile: View {
    let title: String
    let value: String
    var detail: String?
    let foreground: Color
    let background: Color
    /// Pouls, calories brûlées ou mangées : icône devant l'intitulé.
    var icon: MetricIcon.Kind?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            IconTitle(title: title, icon: icon)
                .font(.caption.bold())
                .foregroundStyle(foreground)
                .lineLimit(1)
            Text(value)
                .font(.title2.bold())
                .foregroundStyle(foreground)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(foreground.opacity(0.8))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(background, in: RoundedRectangle(cornerRadius: 16))
    }
}

/// Anneau de progression avec la valeur au centre. Sans objectif, l'anneau reste plein.
struct RingStat: View {
    let value: String
    let caption: String
    /// Part de l'objectif atteinte (0 à 1), ou nil sans objectif.
    let progress: Double?
    let color: Color
    let track: Color
    /// Pouls, calories brûlées ou mangées : icône devant le chiffre.
    var icon: MetricIcon.Kind?

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().stroke(track, lineWidth: 8)
                Circle()
                    .trim(from: 0, to: min(max(progress ?? 1, 0), 1))
                    .stroke(color, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                HStack(spacing: 2) {
                    if let icon { MetricIcon(kind: icon) }
                    Text(value)
                }
                .font(.subheadline.bold())
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .padding(.horizontal, 8)
            }
            .frame(width: 76, height: 76)
            Text(caption)
                .font(.caption.bold())
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Pastille à choisir (moment du repas, filtre) : pleine quand elle est choisie.
struct ChipButtonStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(selected ? .bold : .semibold))
            .foregroundStyle(selected ? Color.white : Color.primary)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(selected ? Theme.accent : Theme.neutralSoft, in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Bouton principal d'un écran : pleine largeur, grand et arrondi.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(isEnabled ? Theme.accent : Theme.muted.opacity(0.5), in: RoundedRectangle(cornerRadius: 18))
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

/// Bouton secondaire en carte : fond doux, texte en couleur d'accent (ou plein avec `filled`).
struct SoftButtonStyle: ButtonStyle {
    var filled = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.bold())
            .foregroundStyle(filled ? Color.white : Theme.accent)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(filled ? Theme.accent : Theme.accentSoft, in: RoundedRectangle(cornerRadius: 16))
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}

/// Petit intitulé en capitales au-dessus d'une valeur.
struct OverlineText: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.caption.bold())
            .kerning(0.6)
            .foregroundStyle(Theme.muted)
    }
}

/// Couleur de chaque catégorie d'aliments (remplace les emojis dans les listes).
extension FoodCategory {
    /// Libellé des pastilles de filtre.
    var shortLabel: String {
        switch self {
        case .platsMaison: "Plats maison"
        case .feculents: "Féculents"
        case .pains: "Pains"
        case .viennoiseries: "Viennoiseries"
        case .viandes: "Viandes, poissons"
        case .laitages: "Laitages"
        case .legumes: "Légumes"
        case .fruits: "Fruits"
        case .fruitsSecs: "Fruits secs"
        case .sucres: "Sucré"
        case .glaces: "Glaces"
        case .boissons: "Boissons"
        case .transformes: "Transformés"
        case .autres: "Autres"
        }
    }

    var color: Color {
        switch self {
        case .platsMaison: Color(UIColor(hex: 0xD2694B))
        case .feculents: Color(UIColor(hex: 0xE2A93B))
        case .pains: Color(UIColor(hex: 0xC98B4E))
        case .viennoiseries: Color(UIColor(hex: 0xD9A066))
        case .viandes: Color(UIColor(hex: 0xC4574A))
        case .laitages: Color(UIColor(hex: 0x7FA7D9))
        case .legumes: Color(UIColor(hex: 0x4E9F5B))
        case .fruits: Color(UIColor(hex: 0xE0704A))
        case .fruitsSecs: Color(UIColor(hex: 0x9A7650))
        case .sucres: Color(UIColor(hex: 0x8C5A3C))
        case .glaces: Color(UIColor(hex: 0xB79AD9))
        case .boissons: Color(UIColor(hex: 0x4FA3B5))
        case .transformes: Color(UIColor(hex: 0x8A9692))
        case .autres: Color(UIColor(hex: 0xA3ADA9))
        }
    }
}
