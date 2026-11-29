import Foundation

/// README.txt de l'export complet : ce qu'il contient, où chaque donnée vit dans Loop, et comment
/// l'import s'en servira le jour du changement de compte Apple.
enum FullBackupReadme {
    static func text(manifest: FullBackup.Manifest) -> String {
        let date = manifest.createdAt.formatted(.dateTime.day().month(.wide).year().hour().minute().locale(Locale(identifier: "fr_FR")))
        let total = manifest.files.reduce(0) { $0 + $1.size }
        let size = ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file)
        let snapshots = manifest.sqliteSnapshots.isEmpty ? "aucune" : manifest.sqliteSnapshots.joined(separator: "\n    ")
        return """
        EXPORT COMPLET DE LOOP ET GLUCIPROTE
        ====================================

        Créé le \(date), par Loop \(manifest.loopVersion)
        App : \(manifest.bundleIdentifier) — App Group : \(manifest.appGroup) — équipe Apple : \(manifest.teamID)
        Pompe : \(manifest.pump)
        Capteur : \(manifest.cgm)
        \(manifest.files.count) fichiers, \(size). Trousseau (mots de passe) : \(manifest.includesKeychain ? "INCLUS, voir trousseau.json" : "non inclus").

        À QUOI SERT CET EXPORT
        ----------------------
        Le passage à un compte Apple payant change l'équipe (Team ID). L'identifiant de Loop
        (com.<équipe>.loopkit.Loop) et son App Group (group.com.<équipe>.loopkit.LoopGroup) changent
        donc aussi : iOS installe une nouvelle app, vide. Cet export contient tout ce que Loop, ses modules
        (pompe, capteur, services) et Gluciprote gardent sur l'iPhone, pour le remettre dans la nouvelle app.

        Import (Gluciprote › Configuration › Connexions et données › Sauvegarde › « Importer un export
        Loop et Gluciprote ») :
          1. Installer le nouveau Loop. À l'écran de bienvenue, appui long sur le logo pour passer la
             configuration (réglages provisoires, remplacés par l'import). Ne configurer NI pompe NI capteur :
             l'import est refusé tant qu'il y en a un.
          2. Envoyer le .zip sur l'iPhone (AirDrop, Fichiers), le choisir, vérifier le résumé, confirmer.
          3. Fermer Loop et le rouvrir : au démarrage, avant d'ouvrir ses bases, Loop remet les fichiers,
             les UserDefaults (noms de l'ancienne équipe traduits vers la nouvelle) et le trousseau.
          4. Vérifier les réglages thérapeutiques (comparer avec reglages-therapeutiques.txt), redonner les
             autorisations Santé, Notifications et Bluetooth (elles appartiennent à l'app, pas aux données).

        SI L'IMPORT ÉCHOUE : tout ressaisir à la main depuis reglages-therapeutiques.txt.

        CONTENU
        -------
        README.txt                     ce fichier
        manifest.json                  description lisible par l'import : version, équipe, empreinte SHA-256
                                       de chaque fichier (vérifiée avant tout import)
        reglages-therapeutiques.txt    tous les réglages en clair, pour les ressaisir au besoin
        userdefaults-standard.plist    UserDefaults de Loop (plist binaire complet)
        userdefaults-appgroup.plist    UserDefaults de l'App Group (plist binaire complet)
        conteneur-app/                 conteneur propre de Loop (Documents, Library), hors caches
        app-group/                     conteneur de l'App Group, hors caches et Préférences
        trousseau.json                 (si inclus) SENSIBLE : mots de passe en clair, voir plus bas

        Bases SQLite copiées par instantané cohérent (VACUUM INTO, en lecture seule, sans bloquer Loop) :
            \(snapshots)

        OÙ LOOP GARDE SES DONNÉES (inventaire)
        --------------------------------------
        Conteneur de Loop (conteneur-app/) :
          Documents/PumpManagerState.plist   état brut de la pompe. Medtrum : numéro de série (pumpSN),
                                             jetons de session (sessionToken, backupSessionToken), patchId,
                                             identifiant Bluetooth, dates d'activation et d'expiration du
                                             patch, programme de basale envoyé, dose en cours, réservoir,
                                             pile, alarmes. C'EST L'APPAIRAGE DU PATCH.
          Documents/CGMManagerState.plist    état du capteur choisi dans Loop (Gluciprote LibreLinkUp,
                                             Nightscout Remote CGM…)
          Documents/Services.plist           services (Nightscout…) et leur état
          Documents/StatefulPlugins.plist    modules à état
          Documents/DeviceLog/Storage.sqlite journal des échanges avec la pompe et le capteur
          Documents/medtrumkit/              journal de MedtrumKit
          Documents/ (le reste)              alertes enregistrées, exports du journal des événements critiques
        UserDefaults de Loop (userdefaults-standard.plist) :
          coupure des alertes (alertMuterConfiguration), notifications de repas oublié, et les réglages
          de Gluciprote propres à Loop (dernier envoi des réglages thérapeutiques glucoprot.loopTherapy.
          lastApplied, état de l'îlot, dernières alertes de prévision, drapeaux de fusion).
        App Group (app-group/) :
          com.loopkit.LoopKit/Model.sqlite   base Core Data de LoopKit : glycémies (CachedGlucoseObject),
                                             glucides (CachedCarbObject), insuline (CachedInsulinDeliveryObject),
                                             événements de pompe et doses (PumpEvent), réservoir (Reservoir),
                                             historique des réglages (SettingsObject : le plus récent est
                                             le réglage en vigueur : basale, ratios, sensibilité, cibles,
                                             maxima, seuil, modèle d'insuline, préréglages, notifications),
                                             décisions de dose (DosingDecisionObject), événements CGM (CgmEvent)
          Library/Application Support/Glucoprot/
                                             données de Gluciprote partagées avec Gluciprote seule :
                                             glucoprot.json (repas, aliments, recettes et repas types,
                                             pesées, cholestérol, glycémies, basales au stylo, réglages dont
                                             Mes îlots et heures des repas), claude-history/ (historique
                                             Claude et ses photos), registre Santé
        UserDefaults de l'App Group (userdefaults-appgroup.plist) :
          historique des préréglages (com.loopkit.overrideHistory), activité en direct / Dynamic Island
          (com.loopkit.Loop.liveActivity), aliments favoris de Loop (com.loopkit.Loop.favoriteFoods),
          alertes « Loop ne tourne plus », dose automatique en cours, état de la configuration initiale,
          et pour Gluciprote : pause LibreLinkUp, liens repas ↔ glucides de Loop, repas supprimés, signe de
          vie Santé, insuline sans repas, journal des prévisions.
        Trousseau de Loop (trousseau.json, si inclus) :
          Gluciprote (service fr.webup.glucoprot) : identifiants LibreLinkUp, clé d'IA (Claude), MyAir ;
          Nightscout (URL et API_SECRET) du service et du capteur Nightscout, le cas échéant.
          Non exportés : les clés cryptographiques (Omnipod), sans objet ici.

        PAS DANS CET EXPORT
          - Gluciprote seule (app séparée fr.webup.glucoprot) : ses repas et réglages sont dans l'App
            Group (donc ici) ; seuls ses propres UserDefaults (MyAir activé, état de son îlot, drapeaux)
            et son trousseau (identifiants qu'elle a saisis elle-même) ne sont pas lisibles par Loop.
            Garder aussi son export habituel (Sauvegarde › Exporter mes données) et ressaisir ses
            identifiants après le changement.
          - Santé (HealthKit) : les données restent dans l'iPhone, il faut seulement réautoriser.

        GARDER LE PATCH MEDTRUM APPAIRÉ APRÈS RÉINSTALLATION
        ----------------------------------------------------
        Il faut Documents/PumpManagerState.plist (recopié octet pour octet), la base LoopKit (doses en
        cours et historique d'insuline, pour l'insuline active) et les réglages (basale identique à celle
        du patch). Au démarrage, Loop recrée le gestionnaire Medtrum depuis cet état et tente de se
        reconnecter au patch par son numéro de série et ses jetons de session.
        Risques :
          - l'identifiant Bluetooth du patch peut différer pour la nouvelle app : MedtrumKit doit alors
            rechercher le patch par son numéro de série ; si la reconnexion échoue, poser un nouveau patch ;
          - un export ancien ne connaît pas les doses délivrées depuis : l'insuline active serait sous-
            estimée. Faire l'export juste avant la réinstallation, et ne rien envoyer entre-temps ;
          - pendant le changement, la basale du patch continue, mais aucune correction automatique ;
          - à faire en journée, jamais avant de dormir, glycémie surveillée, stylo à portée de main.
        """
    }
}
