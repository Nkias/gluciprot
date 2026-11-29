import SwiftUI

// Animation des icônes de l'îlot dynamique et de l'écran verrouillé.
//
// Fichier en SwiftUI seul, compilé dans l'app, dans l'extension de Gluciprote et, recopié tel quel (patch
// `gluciprote/patches/loop.patch`) dans l'extension de Loop (qui ne compile pas GlucoprotKit). Ne rien y ajouter
// qui dépende d'un autre fichier.
//
// Ce que WidgetKit joue vraiment (doc Apple « Animating data updates in widgets and Live Activities », iOS 17+) :
// - seulement au moment d'une mise à jour du contenu, 2 s au plus ; rien en continu, pas de minuterie ;
// - les transitions et animations intégrées de SwiftUI : `.transition` (offset, scale, opacity, move, push,
//   combinées, chacune avec sa propre `.animation`), `.contentTransition`, `.animation(_:value:)`, déclenchées
//   par un changement d'`id` ;
// - `.transition(.symbolEffect(.drawOn))` (iOS 26) : `SymbolEffectTransition` est une transition intégrée ;
// - pas de `phaseAnimator`, `keyframeAnimator`, `TimelineView`, `withAnimation` ni `Transaction` : la vue est
//   figée puis rejouée par le système, aucun code ne tourne pendant l'animation ;
// - rien sur l'écran toujours allumé (le système coupe les animations).
// Chaque calque est donc une copie insérée à chaque changement de valeur, qui part d'un état décalé
// (position, taille, opacité) pour revenir à son repos. Une particule finit minuscule ou masquée : invisible.

/// Icône qui s'anime quand sa valeur change. La lettre sert dans l'état de l'activité (champ `moved`).
enum IslandMotionKind: String, CaseIterable, Hashable {
    case glucose = "g"    // 🩸
    case pulse = "p"      // tracé ECG rouge
    case variation = "v"  // petite courbe grise
    case burned = "b"     // flamme orange
    case eaten = "e"      // 🍜
    case insulin = "i"    // 💉
    case meal = "m"       // 🍽️
    case protein = "r"    // 🥩

    /// Lettres dans un ordre fixe, sans doublon ; nil si aucune.
    static func letters(_ kinds: some Sequence<IslandMotionKind>) -> String? {
        let set = Set(kinds)
        let text = allCases.filter(set.contains).map(\.rawValue).joined()
        return text.isEmpty ? nil : text
    }

    func isIn(_ letters: String?) -> Bool {
        letters?.contains(rawValue) ?? false
    }
}

// MARK: - Description des calques

/// Courbe et délai d'un mouvement.
struct IslandMotionTiming {
    enum Curve {
        case spring(response: Double, damping: Double)
        case easeOut(Double)
        case easeIn(Double)
        /// Apparition d'un coup, au bout du délai.
        case instant
    }

    var curve: Curve
    var delay: Double = 0

    static func spring(_ response: Double, _ damping: Double, delay: Double = 0) -> Self {
        Self(curve: .spring(response: response, damping: damping), delay: delay)
    }
    static func easeOut(_ duration: Double, delay: Double = 0) -> Self { Self(curve: .easeOut(duration), delay: delay) }
    static func easeIn(_ duration: Double, delay: Double = 0) -> Self { Self(curve: .easeIn(duration), delay: delay) }
    static func instant(delay: Double) -> Self { Self(curve: .instant, delay: delay) }

    var animation: Animation {
        let base: Animation
        switch curve {
        case .spring(let response, let damping): base = .spring(response: response, dampingFraction: damping)
        case .easeOut(let duration): base = .easeOut(duration: duration)
        case .easeIn(let duration): base = .easeIn(duration: duration)
        case .instant: base = .linear(duration: 0.01)
        }
        return base.delay(delay)
    }

    /// Avancement de 0 (départ) à 1 (repos) à l'instant `time`, pour dessiner une image figée.
    /// Le ressort dépasse 1 puis revient, comme celui de SwiftUI.
    func progress(at time: Double) -> Double {
        let t = time - delay
        guard t > 0 else { return 0 }
        switch curve {
        case .instant:
            return 1
        case .easeOut(let duration):
            let x = min(t / duration, 1)
            return 1 - (1 - x) * (1 - x)
        case .easeIn(let duration):
            let x = min(t / duration, 1)
            return x * x
        case .spring(let response, let damping):
            let omega = 2 * Double.pi / response
            let zeta = min(damping, 0.999)
            let omegaD = omega * (1 - zeta * zeta).squareRoot()
            let decay = exp(-zeta * omega * t)
            return 1 - decay * (cos(omegaD * t) + zeta / (1 - zeta * zeta).squareRoot() * sin(omegaD * t))
        }
    }
}

/// Dessin d'un calque : l'icône elle-même, ou une particule.
enum IslandMotionPart {
    case icon
    /// Point plein (goutte, étincelle) ; diamètre en hauteurs d'icône.
    case dot(Color, CGFloat)
    /// Volute de vapeur.
    case wisp
    /// Onde du pouls, masquée au-delà de l'icône.
    case ring(Color)
}

/// Un calque : son repos, et l'écart de départ de chaque mouvement (en hauteurs d'icône, y vers le bas).
struct IslandMotionLayer {
    var part: IslandMotionPart
    var restOffset: CGSize = .zero
    var restScale: CGFloat = 1
    var fromOffset: CGSize = .zero
    var offsetTiming: IslandMotionTiming?
    /// Second déplacement, avec son propre ressort (le balancement de la flamme, le frétillement de l'assiette).
    var fromOffset2: CGSize = .zero
    var offset2Timing: IslandMotionTiming?
    var fromScale: CGFloat = 1
    var anchor: UnitPoint = .center
    var scaleTiming: IslandMotionTiming?
    /// Invisible jusqu'à son délai, puis de 0 à 1.
    var appear: IslandMotionTiming?
    /// Tracé qui se dessine de gauche à droite (symbole SF).
    var draws = false

    /// Fin du dernier mouvement, à peu près (2 s au plus pour WidgetKit).
    var duration: Double {
        [offsetTiming, offset2Timing, scaleTiming, appear].compactMap { $0 }.map { timing in
            switch timing.curve {
            case .spring(let response, let damping): timing.delay + 4.6 / (2 * .pi / response * max(damping, 0.05))
            case .easeOut(let d), .easeIn(let d): timing.delay + d
            case .instant: timing.delay
            }
        }.max() ?? 0
    }
}

extension IslandMotionKind {
    /// Calques de l'animation : les particules d'abord (sous l'icône), l'icône en dernier.
    var layers: [IslandMotionLayer] {
        switch self {
        case .pulse:
            // Le tracé se dessine comme le balayage d'un moniteur, avec un double battement « poum-poum » :
            // l'icône bat, puis deux ondes rouges partent l'une après l'autre.
            return [
                ring(delay: 0.05),
                ring(delay: 0.38),
                IslandMotionLayer(part: .icon, fromScale: 1.3, scaleTiming: .spring(0.32, 0.4), draws: true),
            ]
        case .variation:
            // La courbe se dessine de gauche à droite.
            return [IslandMotionLayer(part: .icon, fromOffset: CGSize(width: -0.12, height: 0),
                                      offsetTiming: .easeOut(0.5), draws: true)]
        case .glucose:
            // La goutte tombe d'en haut, s'écrase un peu en touchant, et éclabousse trois gouttelettes.
            let splash: [(CGFloat, CGFloat)] = [(-0.8, -0.3), (0.8, -0.3), (0.15, -0.85)]
            let red = Color(red: 0.86, green: 0.1, blue: 0.16)
            return splash.map { x, y in
                particle(.dot(red, 0.2), from: CGSize(width: 0, height: 0.35), to: CGSize(width: x, height: y),
                         duration: 0.45, delay: 0.2)
            } + [
                IslandMotionLayer(part: .icon, fromOffset: CGSize(width: 0, height: -1.1),
                                  offsetTiming: .spring(0.4, 0.5),
                                  fromScale: 0.72, anchor: .bottom, scaleTiming: .spring(0.45, 0.3, delay: 0.12)),
            ]
        case .burned:
            // La flamme s'étire vers le haut, vacille de gauche à droite et crache deux étincelles.
            let orange = Color(red: 1, green: 0.624, blue: 0.039)
            return [
                particle(.dot(orange, 0.16), from: CGSize(width: 0, height: -0.3), to: CGSize(width: -0.35, height: -1.15),
                         duration: 0.7, delay: 0.1),
                particle(.dot(Color(red: 1, green: 0.85, blue: 0.3), 0.12), from: CGSize(width: 0.05, height: -0.3),
                         to: CGSize(width: 0.3, height: -1.3), duration: 0.75, delay: 0.3),
                IslandMotionLayer(part: .icon, fromOffset2: CGSize(width: 0.22, height: 0), offset2Timing: .spring(0.3, 0.2),
                                  fromScale: 0.5, anchor: .bottom, scaleTiming: .spring(0.38, 0.32),
                                  appear: .easeIn(0.25)),
            ]
        case .eaten:
            // Le bol rebondit, trois volutes de vapeur montent et s'effacent.
            let wisps: [(CGFloat, CGFloat, Double)] = [(-0.28, -0.1, 0.15), (0, 0.1, 0.3), (0.28, -0.08, 0.45)]
            return wisps.map { x, drift, delay in
                particle(.wisp, from: CGSize(width: x, height: -0.05), to: CGSize(width: x + drift, height: -1.15),
                         duration: 0.95, delay: delay)
            } + [
                IslandMotionLayer(part: .icon, fromOffset: CGSize(width: 0, height: -0.25), offsetTiming: .spring(0.35, 0.5),
                                  fromScale: 0.7, anchor: .bottom, scaleTiming: .spring(0.35, 0.4)),
            ]
        case .insulin:
            // Le piston pousse : la seringue avance vers l'aiguille en se serrant, une gouttelette en sort.
            let drop = Color(red: 0.55, green: 0.85, blue: 1)
            return [
                particle(.dot(drop, 0.15), from: CGSize(width: -0.4, height: 0.4), to: CGSize(width: -0.95, height: 0.95),
                         duration: 0.5, delay: 0.25),
                IslandMotionLayer(part: .icon, fromOffset: CGSize(width: 0.3, height: -0.3), offsetTiming: .spring(0.32, 0.55),
                                  fromScale: 1.2, scaleTiming: .spring(0.3, 0.45)),
            ]
        case .meal:
            // L'assiette est posée : elle descend, frétille, et deux petits éclats de « clink » partent sur les côtés.
            return [-1, 1].map { (side: CGFloat) in
                particle(.dot(.white.opacity(0.9), 0.1), from: CGSize(width: side * 0.3, height: 0.25),
                         to: CGSize(width: side * 0.95, height: 0.3), duration: 0.4, delay: 0.22)
            } + [
                IslandMotionLayer(part: .icon, fromOffset: CGSize(width: 0, height: -0.5), offsetTiming: .spring(0.38, 0.5),
                                  fromOffset2: CGSize(width: 0.16, height: 0), offset2Timing: .spring(0.16, 0.18, delay: 0.15)),
            ]
        case .protein:
            // La viande grésille : elle tremble vite, et trois gouttes de graisse sautent.
            let sparks: [(CGFloat, CGFloat, Double)] = [(-0.35, -1.0, 0), (0.05, -1.2, 0.15), (0.38, -0.95, 0.3)]
            return sparks.map { x, y, delay in
                particle(.dot(Color(red: 1, green: 0.8, blue: 0.5), 0.11), from: CGSize(width: x * 0.3, height: -0.2),
                         to: CGSize(width: x, height: y), duration: 0.5, delay: delay)
            } + [
                IslandMotionLayer(part: .icon, fromOffset2: CGSize(width: 0.14, height: 0), offset2Timing: .spring(0.1, 0.12)),
            ]
        }
    }

    /// Onde du pouls : part de sous l'icône, grandit et s'efface (masquée au-delà de l'icône).
    private func ring(delay: Double) -> IslandMotionLayer {
        IslandMotionLayer(part: .ring(Color(red: 1, green: 0.271, blue: 0.227)), restScale: 2.8,
                          fromScale: 0.12, scaleTiming: .easeOut(0.7, delay: delay), appear: .instant(delay: delay))
    }

    /// Particule : part de `from` (caché sous l'icône), file vers `to` en rapetissant jusqu'à disparaître.
    /// Invisible pendant son délai.
    private func particle(_ part: IslandMotionPart, from start: CGSize, to rest: CGSize,
                          duration: Double, delay: Double) -> IslandMotionLayer {
        IslandMotionLayer(part: part, restOffset: rest, restScale: 0.02,
                          fromOffset: CGSize(width: start.width - rest.width, height: start.height - rest.height),
                          offsetTiming: .easeOut(duration, delay: delay),
                          fromScale: 50, scaleTiming: .easeIn(duration, delay: delay),
                          appear: .instant(delay: delay))
    }
}

// MARK: - Vue animée

/// Icône de brique animée une fois quand sa valeur change (`moved`), immobile sinon et avec « Réduire les
/// animations ». `key` : identité de l'icône (valeur affichée et place de l'alternance) ; quand elle change,
/// l'icône est réinsérée et joue son arrivée si `moved`, sinon apparaît sans mouvement.
struct IslandMotionIcon<Icon: View>: View {
    let kind: IslandMotionKind
    let moved: Bool
    let key: String
    @ViewBuilder let icon: Icon
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ kind: IslandMotionKind, moved: Bool, key: String, @ViewBuilder icon: () -> Icon) {
        self.kind = kind
        self.moved = moved
        self.key = key
        self.icon = icon()
    }

    var body: some View {
        // Identité = `key` seulement, jamais `moved`. Loop envoie souvent une seconde mise à jour juste après la
        // première (boucle, pompe) avec les mêmes valeurs : quand l'identité suivait `moved` (« repos »), elle
        // changeait encore et coupait l'arrivée en cours, ou iOS, qui fusionne les mises à jour rapprochées, ne
        // montrait que la seconde, sans mouvement. Vérifié au simulateur (31/10, deux mises à jour à 0,3 s).
        // La version en calques (GeometryReader, plusieurs copies, délais) n'était pas jouée par iOS.
        if reduceMotion {
            icon
        } else {
            icon
                .id(key)
                .transition(moved ? kind.arrival : .identity)
        }
    }
}

extension IslandMotionKind {
    /// Arrivée de l'icône quand sa valeur change (transitions intégrées seulement, jouées par iOS dans l'îlot).
    var arrival: AnyTransition {
        switch self {
        case .glucose:            // la goutte tombe
            .move(edge: .top).combined(with: .opacity)
        case .pulse, .variation:  // le tracé se dessine de gauche à droite
            .scale(scale: 0.1, anchor: .leading).combined(with: .opacity)
        case .burned:             // la flamme jaillit du bas
            .scale(scale: 0.1, anchor: .bottom).combined(with: .opacity)
        case .eaten:              // le bol monte, comme sa vapeur
            .move(edge: .bottom).combined(with: .opacity)
        case .insulin:            // le piston pousse
            .move(edge: .leading).combined(with: .opacity)
        case .meal:               // l'assiette se pose
            .scale(scale: 1.8).combined(with: .opacity)
        case .protein:            // la viande saute dans la poêle
            .scale(scale: 0.3, anchor: .bottom).combined(with: .move(edge: .trailing))
        }
    }
}

/// Calque au repos (sa transition le fait partir d'ailleurs).
private struct IslandMotionLayerView<Icon: View>: View {
    let layer: IslandMotionLayer
    let height: CGFloat
    @ViewBuilder let icon: Icon

    var body: some View {
        switch layer.part {
        case .icon:
            icon
        case .dot(let color, let size):
            Circle().fill(color)
                .frame(width: size * height, height: size * height)
                .scaleEffect(layer.restScale)
        case .wisp:
            Capsule().fill(.white.opacity(0.8))
                .frame(width: 0.11 * height, height: 0.34 * height)
                .scaleEffect(layer.restScale)
        case .ring(let color):
            Circle().stroke(color.opacity(0.85), lineWidth: 0.05 * height)
                .frame(width: height, height: height)
                .scaleEffect(layer.restScale)
        }
    }
}

/// Fondu de l'onde, masque fixe posé hors de la transition : opaque contre l'icône, transparent à 1,15 hauteur
/// du centre. L'onde grandit dessous et s'efface en sortant ; au repos, elle est entièrement hors du masque.
private struct RingFade: ViewModifier {
    let layer: IslandMotionLayer
    let height: CGFloat
    func body(content: Content) -> some View {
        if case .ring = layer.part { masked(content) } else { content }
    }

    private func masked(_ content: Content) -> some View {
        content.mask {
            RadialGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.35),
                                   .init(color: .clear, location: 1)],
                           center: .center, startRadius: 0, endRadius: 1.15 * height)
                .frame(width: 3 * height, height: 3 * height)
        }
    }
}

extension IslandMotionLayer {
    /// Transition d'insertion : chaque mouvement avec sa propre animation. Le départ est caché sous l'icône,
    /// le retrait de l'ancienne copie est immédiat.
    func transition(height h: CGFloat) -> AnyTransition {
        var insertion = AnyTransition.identity
        if let offsetTiming {
            insertion = insertion.combined(with: .offset(x: fromOffset.width * h, y: fromOffset.height * h)
                .animation(offsetTiming.animation))
        }
        if let offset2Timing {
            insertion = insertion.combined(with: .offset(x: fromOffset2.width * h, y: fromOffset2.height * h)
                .animation(offset2Timing.animation))
        }
        if let scaleTiming {
            insertion = insertion.combined(with: .scale(scale: fromScale, anchor: anchor).animation(scaleTiming.animation))
        }
        if let appear {
            insertion = insertion.combined(with: .opacity.animation(appear.animation))
        }
        if draws {
            if #available(iOS 26.0, *) {
                insertion = insertion.combined(with: AnyTransition(.symbolEffect(.drawOn)))
            } else {
                insertion = insertion.combined(with: .scale(scale: 0.3, anchor: .leading).combined(with: .opacity)
                    .animation(.easeOut(duration: 0.5)))
            }
        }
        return .asymmetric(insertion: insertion, removal: .identity)
    }
}

// MARK: - Image figée (aperçus, captures)

/// L'animation figée à l'instant `time` (secondes), mêmes calques et mêmes courbes que la transition.
/// Le tracé `.drawOn` y est imité par un dévoilement de gauche à droite.
struct IslandMotionFrame<Icon: View>: View {
    let kind: IslandMotionKind
    let time: Double
    @ViewBuilder let icon: Icon

    init(_ kind: IslandMotionKind, time: Double, @ViewBuilder icon: () -> Icon) {
        self.kind = kind
        self.time = time
        self.icon = icon()
    }

    var body: some View {
        icon.hidden().overlay {
            GeometryReader { geo in
                let h = geo.size.height
                ZStack {
                    ForEach(Array(kind.layers.enumerated()), id: \.offset) { _, layer in
                        frame(of: layer, h: h, w: geo.size.width)
                            .modifier(RingFade(layer: layer, height: h))
                            .offset(x: layer.restOffset.width * h, y: layer.restOffset.height * h)
                    }
                }
                .frame(width: geo.size.width, height: h)
            }
        }
    }

    private func frame(of layer: IslandMotionLayer, h: CGFloat, w: CGFloat) -> some View {
        func remaining(_ timing: IslandMotionTiming?) -> CGFloat {
            guard let timing else { return 0 }
            return CGFloat(1 - timing.progress(at: time))
        }
        let offset = remaining(layer.offsetTiming)
        let offset2 = remaining(layer.offset2Timing)
        let scaleLeft = remaining(layer.scaleTiming)
        let scale = layer.scaleTiming == nil ? 1 : max(1 + (layer.fromScale - 1) * scaleLeft, 0.001)
        let opacity = layer.appear.map { min(max($0.progress(at: time), 0), 1) } ?? 1
        let drawn = min(max(1 - (layer.draws ? Double(remaining(IslandMotionTiming.easeOut(0.6))) : 0), 0), 1)
        return IslandMotionLayerView(layer: layer, height: h) { icon }
            .mask(alignment: .leading) {
                if layer.draws {
                    Rectangle().frame(width: w * drawn)
                } else {
                    Rectangle().padding(-3 * h)
                }
            }
            .scaleEffect(scale, anchor: layer.anchor)
            .offset(x: (layer.fromOffset.width * offset + layer.fromOffset2.width * offset2) * h,
                    y: (layer.fromOffset.height * offset + layer.fromOffset2.height * offset2) * h)
            .opacity(opacity)
    }
}

#if DEBUG
/// Toutes les icônes, figées à quelques instants de leur animation.
#Preview("Animations des icônes") {
    let icons: [(IslandMotionKind, AnyView)] = [
        (.pulse, AnyView(Image(systemName: "waveform.path.ecg").foregroundStyle(Color(red: 1, green: 0.271, blue: 0.227)))),
        (.variation, AnyView(Image(systemName: "chart.line.uptrend.xyaxis").foregroundStyle(Color(white: 0.56)))),
        (.glucose, AnyView(Text("🩸"))),
        (.burned, AnyView(Image(systemName: "flame.fill").foregroundStyle(Color(red: 1, green: 0.624, blue: 0.039)))),
        (.eaten, AnyView(Text("🍜"))),
        (.insulin, AnyView(Text("💉"))),
        (.meal, AnyView(Text("🍽️"))),
        (.protein, AnyView(Text("🥩"))),
    ]
    return VStack(alignment: .leading, spacing: 18) {
        ForEach(icons, id: \.0) { kind, icon in
            HStack(spacing: 26) {
                ForEach([0.0, 0.1, 0.2, 0.35, 0.5, 0.8, 1.4], id: \.self) { time in
                    IslandMotionFrame(kind, time: time) { icon }
                }
            }
            .font(.system(size: 22, weight: .semibold))
        }
    }
    .padding(30)
    .background(.black)
}
#endif
