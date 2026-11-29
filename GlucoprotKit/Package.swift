// swift-tools-version: 5.9

// Écrans et données de Glucoprot (repas, protéines, suivi), intégrés à l'app Loop.
// Le calcul et l'envoi du bolus restent ceux de Loop : voir GlucoprotLoopBridge.

import PackageDescription

let package = Package(
    name: "GlucoprotKit",
    defaultLocalization: "fr",
    platforms: [
        .iOS("17.0")
    ],
    products: [
        .library(name: "GlucoprotKit", targets: ["GlucoprotKit"])
    ],
    targets: [
        // Catalogue des aliments frais (Ciqual), cherché par FreshFoods.catalogURL().
        .target(name: "GlucoprotKit", resources: [.copy("ciqual-frais.json")])
    ]
)
