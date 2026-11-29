#!/usr/bin/env python3
"""Rapport hebdomadaire du fantôme de Loop v4 (cahier des charges § 11, § 11 bis, § 4 quater).

Lit les fichiers écrits par Loop v4 (journal du fantôme, débriefs, réglages, propositions de basale,
vacances) et le fichier de Gluciprote, et produit une page HTML unique (SVG en ligne, aucun script
externe), lisible sur téléphone. Bibliothèque standard uniquement. Lecture seule : rien n'est envoyé
à l'iPhone ni à la pompe. Prénom seulement (facultatif), aucune autre donnée d'identité.

Formats : encodage JSON par défaut de Swift, donc toute date est un nombre de secondes depuis le
1er janvier 2001 UTC (sauf `day`, `start` et `end`, qui sont des textes « AAAA-MM-JJ »).

Journal borné en taille (revue finale, I2) : `ghost-journal.json` ne garde que les décisions d'hier et
d'aujourd'hui ; les jours précédents sont dans `ghost-decisions-AAAA-MM-JJ.json` (30 jours), puis résumés dans
`ghost-summaries.json` (un résumé par jour : doses, glycémies, détections, repas saisis). Le rapport réunit les
trois ; un ancien journal complet (un seul fichier) reste lu tel quel.

Usage :
    python3 rapport_fantome.py --recuperer --sortie rapport.html     # copie depuis l'iPhone puis rapport
    python3 rapport_fantome.py --dossier ./journal --sortie rapport.html
"""
import argparse
import os
import html
import json
import subprocess
import sys
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

# --- Constantes tirées du code Swift (GhostJournal, GhostDayReport) et du cahier des charges --------------
REFERENCE = datetime(2001, 1, 1, tzinfo=timezone.utc)
FUSEAU_DEFAUT = "Europe/Paris"
FENETRE_APPARIEMENT_MIN = 60.0     # repas saisi ↔ détection (GhostJournal.matchMinutes)
MEME_DETECTION_MIN = 90.0          # deux détections plus proches : le même repas
VERROU_AVANT_MIN = 45.0            # verrous cherchés autour d'un repas (GhostDayReport)
VERROU_APRES_MIN = 60.0
SAISIES_HEURES_AVANT = 6.0         # fenêtre des repas recopiés dans chaque décision (GhostEngine)
SAISIES_HEURES_APRES = 1.0
SEUIL_HYPO = 70.0
BORNE_HAUTE = 180.0

# Critères d'activation du fermé fin janvier (§ 11, validés le 1er novembre)
CRITERE_TAUX_DETECTION = 0.90
CRITERE_DELAI_MIN = 20.0
CRITERE_FAUSSES_PAR_SEMAINE = 1.0
CRITERE_JOURS_HYPO = 90
# Le § 11 ne donne pas de minimum pour les critères 1 et 2 : choix de prudence.
MIN_JOURS_PROPRES = 14
MIN_REPAS_DETECTABLES = 30
COUVERTURE_MIN = 0.90
BOUCLES_PAR_JOUR = 288

# Réglés par l'environnement : rien de personnel n'est écrit dans le code.
#   GLUCIPROTE_PRENOM     prénom affiché dans le titre du rapport (facultatif)
#   GLUCIPROTE_APPAREIL   identifiant de l'iPhone (`xcrun devicectl list devices`), pour --recuperer
#   GLUCIPROTE_APP_GROUP  App Group de Loop, de la forme group.com.<équipe Apple>.loopkit.LoopGroup, pour --recuperer
PRENOM = os.environ.get("GLUCIPROTE_PRENOM", "")
APPAREIL = os.environ.get("GLUCIPROTE_APPAREIL", "")
APP_GROUP = os.environ.get("GLUCIPROTE_APP_GROUP", "")
DOSSIER_LOOP = "Library/Application Support/LoopV4/"
FICHIERS_LOOP = ["ghost-journal.json", "debriefs.json", "algorithm-settings.json",
                 "temp-basal-proposals.json", "vacations.json"]
FICHIER_GLUCOPROT = "Library/Application Support/Glucoprot/glucoprot.json"
# Fichiers facultatifs : absents tant que Loop v4 n'a pas 2 jours (archives) ou 30 jours (résumés).
FICHIER_RESUMES = "ghost-summaries.json"
PREFIXE_ARCHIVE = "ghost-decisions-"
JOURS_ARCHIVES = 31

LIBELLES_VERROUS = {
    "V1": "glycémie sous 120", "V2": "glycémie prévue sous 90", "V3": "glycémie en baisse rapide",
    "V4": "insuline active élevée", "V5": "mesure trop ancienne", "V6": "capteur peu fiable",
    "V7": "pompe incertaine", "V8": "activité physique", "V9": "nuit (0 h – 6 h)", "V10": "alcool",
}
LIBELLES_MOMENTS = {
    "breakfast": "petit-déjeuner", "morningSnack": "collation du matin", "lunch": "déjeuner",
    "afternoonSnack": "goûter", "dinner": "dîner", "eveningSnack": "collation du soir",
}
LIBELLES_ISSUES = {
    "proposed": "proposée", "accepted": "acceptée", "applied": "appliquée", "failed": "échec d'envoi",
    "refused": "refusée", "expired": "expirée", "cancelled": "annulée",
    "declared": "notée (à faire sur le PDM)",
}
JOURS = ["lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi", "dimanche"]


# --- Lecture des données ------------------------------------------------------------------------------
def en_datetime(secondes):
    """Date Swift (secondes depuis 2001, UTC) -> datetime conscient du fuseau."""
    return REFERENCE + timedelta(seconds=float(secondes))


def _lire_json(chemin):
    """Contenu JSON d'un fichier, ou None s'il manque ou s'il est illisible."""
    try:
        return json.loads(Path(chemin).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None


def fusionner_archives(journal, dossier):
    """Journal complet : fichier vivant + fichiers par jour (sans doublon) + résumés des jours plus anciens.

    Rend None si aucun de ces fichiers n'existe. Un fichier de jour illisible est ignoré (signalé dans
    `archivesIllisibles`)."""
    d = Path(dossier)
    fichiers = sorted(f for f in d.glob(PREFIXE_ARCHIVE + "*.json") if ".corrupt-" not in f.name)
    resumes = _lire_json(d / FICHIER_RESUMES)
    if journal is None and not fichiers and resumes is None:
        return None
    resultat = dict(journal) if isinstance(journal, dict) else {}
    decisions = list(resultat.get("decisions", []))
    vues = {(x.get("sequence"), x.get("date")) for x in decisions}
    illisibles = []
    for f in fichiers:
        contenu = _lire_json(f)
        if not isinstance(contenu, dict) or not isinstance(contenu.get("decisions"), list):
            illisibles.append(f.name)
            continue
        for x in contenu["decisions"]:
            cle = (x.get("sequence"), x.get("date"))
            if cle not in vues:
                vues.add(cle)
                decisions.append(x)
    resultat["decisions"] = decisions
    resultat["summaries"] = (resumes or {}).get("days", []) if isinstance(resumes, dict) else []
    if illisibles:
        resultat["archivesIllisibles"] = illisibles
    return resultat


def charger_dossier(dossier):
    """Lit les fichiers d'un dossier copié depuis l'iPhone ; chaque fichier absent donne None / liste vide."""
    d = Path(dossier)
    reglages = _lire_json(d / "algorithm-settings.json") or {}
    return {
        "journal": fusionner_archives(_lire_json(d / "ghost-journal.json"), d),
        "debriefs": _lire_json(d / "debriefs.json") or [],
        "reglages": reglages,
        "propositions": _lire_json(d / "temp-basal-proposals.json") or [],
        "vacances": _lire_json(d / "vacations.json") or [],
        "repas": repas_depuis_glucoprot(d / "glucoprot.json"),
    }


def repas_depuis_glucoprot(chemin):
    """Repas saisis dans Gluciprote : [{date, carbs, moment}], ou None si le fichier manque."""
    donnees = _lire_json(chemin)
    if not isinstance(donnees, dict):
        return None
    resultat = []
    for m in donnees.get("meals", []):
        try:
            glucides = sum(float(i.get("carbs", 0)) for i in m.get("items", []))
            resultat.append({"date": en_datetime(m["date"]), "carbs": glucides,
                             "moment": m.get("moment") or "", "id": m.get("id")})
        except (KeyError, TypeError, ValueError):
            continue
    return resultat


def fichiers_facultatifs(aujourd_hui):
    """Résumés et fichiers par jour des 31 derniers jours (noms à essayer, absents sans erreur)."""
    noms = [FICHIER_RESUMES]
    for n in range(JOURS_ARCHIVES + 1):
        noms.append(f"{PREFIXE_ARCHIVE}{(aujourd_hui - timedelta(days=n)).isoformat()}.json")
    return noms


def recuperer(destination, appareil=None, executer=subprocess.run, aujourd_hui=None):
    """Copie les fichiers de Loop v4 et de Gluciprote de l'iPhone vers `destination` (lecture seule).

    Un fichier absent (Loop v4 pas encore installé) ou une commande en échec ne plante jamais : on rend
    (copies, manquants, message). Les archives par jour et les résumés sont facultatifs : leur absence n'est
    jamais signalée. `executer` est remplaçable dans les tests.
    """
    appareil = appareil or APPAREIL
    if not appareil or not APP_GROUP:
        return {"copies": [], "manquants": [], "message":
                "Renseigne GLUCIPROTE_APPAREIL (identifiant de l'iPhone) et GLUCIPROTE_APP_GROUP (App Group de Loop)."}
    cible = Path(destination)
    cible.mkdir(parents=True, exist_ok=True)
    sources = [(DOSSIER_LOOP + nom, nom) for nom in FICHIERS_LOOP] + [(FICHIER_GLUCOPROT, "glucoprot.json")]
    jour = aujourd_hui or datetime.now(ZoneInfo(FUSEAU_DEFAUT)).date()
    facultatifs = fichiers_facultatifs(jour)
    copies, manquants, erreurs = [], [], []
    for source, nom in sources + [(DOSSIER_LOOP + nom, nom) for nom in facultatifs]:
        commande = ["xcrun", "devicectl", "device", "copy", "from", "--device", appareil,
                    "--domain-type", "appGroupDataContainer", "--domain-identifier", APP_GROUP,
                    "--source", source, "--destination", str(cible / nom)]
        try:
            res = executer(commande, capture_output=True, text=True, timeout=120)
            code = res.returncode
            sortie = (res.stderr or res.stdout or "").strip().splitlines()
        except (OSError, subprocess.SubprocessError) as e:
            code, sortie = 1, [str(e)]
        if code == 0 and (cible / nom).exists():
            copies.append(nom)
        elif nom in facultatifs:
            continue
        else:
            manquants.append(nom)
            if sortie:
                erreurs.append(sortie[-1])
    if not copies:
        message = ("Aucun fichier récupéré : Loop v4 n'est peut-être pas encore installé sur l'iPhone d'André, "
                   "ou l'iPhone est verrouillé / non connecté.")
    elif manquants:
        message = "Fichiers absents sur l'iPhone : " + ", ".join(manquants) + "."
    else:
        message = "Tous les fichiers ont été récupérés."
    return {"copies": copies, "manquants": manquants, "erreurs": erreurs, "message": message}


# --- Analyse -----------------------------------------------------------------------------------------
class Analyse:
    """Calculs sur le journal : tout est fait une fois, le HTML ne fait que l'afficher."""

    def __init__(self, journal, repas, vacances, fuseau):
        self.tz = ZoneInfo(fuseau)
        self.vacances = [(v.get("start", ""), v.get("end", "")) for v in vacances or []]
        decisions = (journal or {}).get("decisions", []) if isinstance(journal, dict) else []
        self.decisions = sorted(
            ({**d, "_dt": en_datetime(d["date"])} for d in decisions if "date" in d),
            key=lambda d: (d["_dt"], d.get("sequence", 0)))
        self.illisible_depuis = None
        if isinstance(journal, dict) and journal.get("unreadableSince") is not None:
            self.illisible_depuis = en_datetime(journal["unreadableSince"]).astimezone(self.tz)
        self.non_sauvegarde_depuis = None
        if isinstance(journal, dict) and journal.get("unsavedSince") is not None:
            self.non_sauvegarde_depuis = en_datetime(journal["unsavedSince"]).astimezone(self.tz)
        # Jours résumés (plus de 30 jours) : seulement ceux sans décision détaillée.
        jours_detailles = {self.jour(d["_dt"]) for d in self.decisions}
        self.resumes = {}
        for r in ((journal or {}).get("summaries", []) if isinstance(journal, dict) else []):
            try:
                jour = date.fromisoformat(r["day"])
            except (KeyError, TypeError, ValueError):
                continue
            if jour not in jours_detailles:
                self.resumes[jour] = r
        self.repas = self._normaliser_repas(repas) if repas is not None else self._repas_du_journal()

    def jour(self, dt):
        return dt.astimezone(self.tz).date()

    def en_vacances(self, jour):
        texte = jour.isoformat()
        return any(debut <= texte <= fin for debut, fin in self.vacances)

    def petit_dej_manuel(self, repas):
        """Samedi, dimanche ou vacances : le petit-déjeuner n'est jamais automatique (§ 4 quater)."""
        if repas["moment"] != "breakfast":
            return None
        jour = self.jour(repas["date"])
        if self.en_vacances(jour):
            return "vacances : petit-déjeuner manuel"
        if jour.weekday() >= 5:
            return "petit-déjeuner manuel le week-end"
        return None

    def _normaliser_repas(self, repas):
        sortie = []
        for r in repas:
            quand = r["date"] if isinstance(r["date"], datetime) else en_datetime(r["date"])
            if quand.tzinfo is None:
                quand = quand.replace(tzinfo=self.tz)
            glucides = float(r.get("carbs", 0))
            if glucides > 0:
                sortie.append({"date": quand, "carbs": glucides, "moment": r.get("moment") or "", "id": r.get("id")})
        return sorted(sortie, key=lambda r: r["date"])

    def _repas_du_journal(self):
        """Repas saisis reconstitués des instantanés des décisions (même règle que GhostJournal.enteredMeals)."""
        par_id, par_date = {}, {}
        for d in self.decisions:
            debut = d["_dt"] - timedelta(hours=SAISIES_HEURES_AVANT)
            fin = d["_dt"] + timedelta(hours=SAISIES_HEURES_APRES)
            presents = {m["id"] for m in d.get("enteredMeals", []) if m.get("id")}
            for ident in [i for i, m in par_id.items()
                          if i not in presents and debut <= m["date"] <= fin]:
                del par_id[ident]
            for m in d.get("enteredMeals", []):
                brut = {"date": en_datetime(m["date"]), "carbs": m.get("carbs", 0),
                        "moment": m.get("moment", ""), "id": m.get("id")}
                if m.get("id"):
                    par_id[m["id"]] = brut
                else:
                    par_date[m["date"]] = brut
        for r in self.resumes.values():
            for m in r.get("enteredMeals", []):
                brut = {"date": en_datetime(m["date"]), "carbs": m.get("carbs", 0),
                        "moment": m.get("moment", ""), "id": m.get("id")}
                if m.get("id"):
                    par_id.setdefault(m["id"], brut)
                else:
                    par_date.setdefault(m["date"], brut)
        return self._normaliser_repas(list(par_id.values()) + list(par_date.values()))

    # --- détections et appariement (même règle que GhostJournal.comparison) ---
    def detections_du_jour(self, jour):
        if jour in self.resumes:
            brutes = self.resumes[jour].get("detections", [])
        else:
            brutes = [d["detectedMeal"] for d in self.decisions
                      if d.get("detectedMeal") and self.jour(d["_dt"]) == jour]
        detections = []
        for m in brutes:
            debut = en_datetime(m["start"])
            if detections and (debut - detections[-1]["debut"]).total_seconds() < MEME_DETECTION_MIN * 60:
                continue
            detections.append({"debut": debut, "glucides": float(m.get("estimatedCarbs", 0))})
        return detections

    def jour_complet(self, jour):
        decisions = [d for d in self.decisions if self.jour(d["_dt"]) == jour]
        resume = self.resumes.get(jour)
        if resume:
            reel = float(resume.get("realUnits", 0) or 0)
            fantome = float(resume.get("ghostUnits", 0) or 0)
        else:
            reel = sum(float(d.get("realBolusUnits", 0) or 0) for d in decisions)
            fantome = sum(float(d.get("correctionUnits", 0) or 0) + float(d.get("mealUnits", 0) or 0)
                          for d in decisions)
        saisis = [r for r in self.repas if self.jour(r["date"]) == jour]
        manuels = [r for r in saisis if self.petit_dej_manuel(r)]
        auto = [r for r in saisis if not self.petit_dej_manuel(r)]
        detections = self.detections_du_jour(jour)

        paires = sorted(
            ((abs((det["debut"] - r["date"]).total_seconds()), i, j)
             for i, r in enumerate(auto) for j, det in enumerate(detections)
             if abs((det["debut"] - r["date"]).total_seconds()) <= FENETRE_APPARIEMENT_MIN * 60))
        appariement, utilisees = {}, set()
        for _, i, j in paires:
            if i not in appariement and j not in utilisees:
                appariement[i] = j
                utilisees.add(j)

        lignes = []
        for i, r in enumerate(auto):
            ligne = {"repas": r, "manuel": None, "retard": None, "ecart_glucides": None,
                     "verrous": self.verrous_autour(r["date"]), "doses_reel": 0.0, "doses_fantome": 0.0}
            if i in appariement:
                det = detections[appariement[i]]
                ligne["retard"] = (det["debut"] - r["date"]).total_seconds() / 60
                ligne["ecart_glucides"] = det["glucides"] - r["carbs"]
            ligne["doses_reel"], ligne["doses_fantome"] = self.doses_autour(r["date"])
            lignes.append(ligne)
        for r in manuels:
            lignes.append({"repas": r, "manuel": self.petit_dej_manuel(r), "retard": None,
                           "ecart_glucides": None, "verrous": self.verrous_autour(r["date"]),
                           "doses_reel": self.doses_autour(r["date"])[0], "doses_fantome": 0.0})
        lignes.sort(key=lambda l: l["repas"]["date"])
        fausses = [det for j, det in enumerate(detections) if j not in utilisees]
        hypos_reelles = sum(1 for d in decisions if d.get("glucose") is not None and d["glucose"] < SEUIL_HYPO)
        nombre_decisions = len(decisions)
        valider = sum(1 for d in decisions if d.get("needsValidation"))
        # Décisions reconstituées après coup (« Reconstitution » des 14 jours d'avant l'installation).
        reconstitue = sum(1 for d in decisions if d.get("reconstructed") is True)
        if resume:
            # Jour résumé : chiffres du résumé (verrous et doses autour de chaque repas ne sont plus connus).
            hypos_reelles = int(resume.get("glucoseBelow70", 0) or 0)
            nombre_decisions = int(resume.get("decisions", 0) or 0)
            valider = int(resume.get("validationsRequested", 0) or 0)
            reconstitue = int(resume.get("reconstructedDecisions", 0) or 0)
        return {"reconstitue": reconstitue,
                "reconstitue_tout": bool(reconstitue) and reconstitue >= nombre_decisions,
                "jour": jour, "decisions": nombre_decisions, "reel": reel, "fantome": fantome,
                "lignes": lignes, "saisis": len(auto), "detectes": len(appariement), "manuels": len(manuels),
                "fausses": fausses, "valider": valider, "hypos_reelles": hypos_reelles, "resume": bool(resume)}

    def verrous_autour(self, quand):
        """Verrous actifs de 45 min avant à 60 min après le repas : {code: nombre de boucles}."""
        compte = {}
        for d in self.decisions:
            ecart = (d["_dt"] - quand).total_seconds() / 60
            if -VERROU_AVANT_MIN <= ecart <= VERROU_APRES_MIN:
                for v in d.get("locks", []):
                    compte[v] = compte.get(v, 0) + 1
        return compte

    def doses_autour(self, quand):
        """Doses réelles et fantôme de 30 min avant à 4 h après le repas."""
        debut, fin = quand - timedelta(minutes=30), quand + timedelta(hours=4)
        reel = fantome = 0.0
        for d in self.decisions:
            if debut <= d["_dt"] < fin:
                reel += float(d.get("realBolusUnits", 0) or 0)
                fantome += float(d.get("correctionUnits", 0) or 0) + float(d.get("mealUnits", 0) or 0)
        return reel, fantome

    def jours_avec_donnees(self):
        return sorted({self.jour(d["_dt"]) for d in self.decisions} | set(self.resumes))


def hypos_reelles(analyse, jusqu_a):
    """Nombre de boucles à moins de 70 mg/dL réels : information seulement, pas une estimation du fermé."""
    detail = sum(1 for d in analyse.decisions
                 if d["_dt"] <= jusqu_a and d.get("glucose") is not None and d["glucose"] < SEUIL_HYPO)
    dernier = (jusqu_a - timedelta(seconds=1)).astimezone(analyse.tz).date()
    return detail + sum(int(r.get("glucoseBelow70", 0) or 0) for j, r in analyse.resumes.items() if j <= dernier)


def temps_reel_dans_la_cible(analyse, jusqu_a):
    """Part des glycémies réelles entre 70 et 180 (décisions détaillées et jours résumés), ou None."""
    valeurs = [d["glucose"] for d in analyse.decisions if d["_dt"] <= jusqu_a and d.get("glucose") is not None]
    dedans = sum(1 for v in valeurs if SEUIL_HYPO <= v <= BORNE_HAUTE)
    total = len(valeurs)
    dernier = (jusqu_a - timedelta(seconds=1)).astimezone(analyse.tz).date()
    for j, r in analyse.resumes.items():
        if j <= dernier:
            dedans += int(r.get("glucoseInRange", 0) or 0)
            total += int(r.get("glucoseCount", 0) or 0)
    return dedans / total if total else None


def calculer_criteres(analyse, jours_calcules, reglages, jusqu_a):
    """Les 4 critères d'activation du § 11, avec les chiffres. Chaque critère : nom, atteint, detail.

    Le § 11 ne fixe ni durée ni volume minimal pour les critères 1 et 2 : on exige au moins
    MIN_JOURS_PROPRES jours complets (couverture du journal >= 90 % des boucles) et MIN_REPAS_DETECTABLES repas
    sur ces jours. Les jours à trous ne comptent pas. Les critères 3 et 4 restent « pas encore » tant que le
    journal ne contient pas de glycémie simulée du mode fermé (aucun rejeu du fermé n'existe aujourd'hui).
    """
    # Jours reconstitués après coup (prévision de Loop estimée) : jamais comptés pour activer le fermé.
    reconstitues = [j for j in jours_calcules if j.get("reconstitue")]
    directs = [j for j in jours_calcules if not j.get("reconstitue")]
    propres = [j for j in directs if j["decisions"] >= COUVERTURE_MIN * BOUCLES_PAR_JOUR]
    incomplets = len(directs) - len(propres)
    saisis = sum(j["saisis"] for j in propres)
    detectes = sum(j["detectes"] for j in propres)
    dans_delai = sum(1 for j in propres for l in j["lignes"]
                     if not l["manuel"] and l["retard"] is not None and l["retard"] <= CRITERE_DELAI_MIN)
    fausses = sum(len(j["fausses"]) for j in propres)
    par_semaine = fausses / (len(propres) / 7) if propres else None
    taux = detectes / saisis if saisis else None
    taux_delai = dans_delai / saisis if saisis else None

    blocage = []
    if analyse.illisible_depuis:
        blocage.append("journal illisible depuis le " + analyse.illisible_depuis.strftime("%d/%m %H:%M"))
    if analyse.non_sauvegarde_depuis:
        blocage.append("écriture du journal ratée depuis le " + analyse.non_sauvegarde_depuis.strftime("%d/%m %H:%M"))
    suffisant = len(propres) >= MIN_JOURS_PROPRES and saisis >= MIN_REPAS_DETECTABLES
    volume = (f"{len(propres)} jour(s) complets sur {MIN_JOURS_PROPRES} requis ({incomplets} jour(s) à trous ignorés"
              + (f", {len(reconstitues)} jour(s) reconstitués ignorés" if reconstitues else "")
              + f"), {saisis} repas sur {MIN_REPAS_DETECTABLES} requis")

    c1 = {"nom": "90 % des repas détectés, dans les 20 min", "atteint": False}
    c1["detail"] = ("aucun repas saisi" if taux is None else
                    f"{detectes} repas détectés sur {saisis} ({pct(taux)}), dont {dans_delai} dans les 20 min "
                    f"({pct(taux_delai)}) ; objectif {pct(CRITERE_TAUX_DETECTION)}") + " ; " + volume
    c1["atteint"] = bool(suffisant and taux_delai is not None and taux_delai >= CRITERE_TAUX_DETECTION)
    c2 = {"nom": "moins d'une fausse détection par semaine", "atteint": False}
    c2["detail"] = ("aucun jour complet" if par_semaine is None else
                    f"{fausses} fausse(s) détection(s) en {len(propres)} jour(s) complet(s), soit "
                    f"{nombre(par_semaine, 1)} par semaine ; objectif moins de 1") + " ; " + volume
    c2["atteint"] = bool(suffisant and par_semaine is not None and par_semaine < CRITERE_FAUSSES_PAR_SEMAINE)

    c3 = {"nom": "aucune hypo (< 70) estimée causée par une dose du fermé sur 90 jours", "atteint": False,
          "detail": "pas encore mesurable : le journal ne contient pas de glycémie simulée du fermé ; "
                    f"information : {hypos_reelles(analyse, jusqu_a)} boucle(s) à moins de 70 mg/dL réels"}
    reel = temps_reel_dans_la_cible(analyse, jusqu_a)
    c4 = {"nom": "temps entre 70 et 180 estimé au moins égal au réel", "atteint": False,
          "detail": "aucun rejeu du mode fermé ; information : temps réel entre 70 et 180 "
                    + (pct(reel) if reel is not None else "inconnu")}
    criteres = [c1, c2, c3, c4]
    if blocage:
        for c in criteres:
            c["atteint"] = False
            c["detail"] += " ; bloqué : " + ", ".join(blocage)
    return criteres


# --- Mise en forme -----------------------------------------------------------------------------------
def nombre(x, decimales=1):
    return f"{x:.{decimales}f}".replace(".", ",")


def pct(x):
    return f"{nombre(x * 100, 0)} %"


def e(texte):
    return html.escape(str(texte), quote=True)


def libelle_jour(j):
    return f"{JOURS[j.weekday()]} {j.day:02d}/{j.month:02d}"


def heure(dt, tz):
    return dt.astimezone(tz).strftime("%H:%M")


def graphique_doses(jours):
    """Barres par jour : U réelles et U du fantôme (SVG en ligne)."""
    largeur, hauteur, marge_bas, marge_haut = 360, 190, 34, 14
    maximum = max([1.0] + [max(j["reel"], j["fantome"]) for j in jours])
    zone = hauteur - marge_bas - marge_haut
    pas = (largeur - 20) / max(len(jours), 1)
    morceaux = [f'<svg viewBox="0 0 {largeur} {hauteur}" role="img" aria-label="Unités par jour, réel et fantôme" '
                f'class="graphique">']
    for i, j in enumerate(jours):
        x = 10 + i * pas
        for k, (cle, classe) in enumerate((("reel", "c-reel"), ("fantome", "c-fantome"))):
            h = zone * j[cle] / maximum
            bx = x + pas * 0.12 + k * pas * 0.38
            morceaux.append(f'<rect class="{classe}" x="{bx:.1f}" y="{hauteur - marge_bas - h:.1f}" '
                            f'width="{pas * 0.36:.1f}" height="{max(h, 0.5):.1f}"/>')
            morceaux.append(f'<text class="val" x="{bx + pas * 0.18:.1f}" y="{hauteur - marge_bas - h - 3:.1f}" '
                            f'text-anchor="middle">{nombre(j[cle], 0)}</text>')
        morceaux.append(f'<text class="axe" x="{x + pas / 2:.1f}" y="{hauteur - 18}" text-anchor="middle">'
                        f'{JOURS[j["jour"].weekday()][:3]}</text>')
        morceaux.append(f'<text class="axe" x="{x + pas / 2:.1f}" y="{hauteur - 6}" text-anchor="middle">'
                        f'{j["jour"].day:02d}/{j["jour"].month:02d}</text>')
    morceaux.append("</svg>")
    return "".join(morceaux)


def graphique_glycemie(analyse, debut, fin):
    """Glycémie de la période avec la zone 70-180, repas saisis (trait plein), détections (pointillé)."""
    largeur, hauteur, mb, mh = 360, 190, 24, 10
    t0 = datetime.combine(debut, datetime.min.time(), tzinfo=analyse.tz)
    t1 = datetime.combine(fin + timedelta(days=1), datetime.min.time(), tzinfo=analyse.tz)
    duree = (t1 - t0).total_seconds()
    mini, maxi = 40.0, 300.0

    def px(dt):
        return 8 + (largeur - 16) * (dt - t0).total_seconds() / duree

    def py(v):
        v = min(max(v, mini), maxi)
        return mh + (hauteur - mb - mh) * (1 - (v - mini) / (maxi - mini))

    points = [(d["_dt"], d["glucose"]) for d in analyse.decisions if d.get("glucose") is not None and t0 <= d["_dt"] < t1]
    morceaux = [f'<svg viewBox="0 0 {largeur} {hauteur}" role="img" aria-label="Glycémie de la période" class="graphique">',
                f'<rect class="cible" x="8" y="{py(BORNE_HAUTE):.1f}" width="{largeur - 16}" '
                f'height="{py(SEUIL_HYPO) - py(BORNE_HAUTE):.1f}"/>',
                f'<text class="axe" x="10" y="{py(BORNE_HAUTE) - 2:.1f}">180</text>',
                f'<text class="axe" x="10" y="{py(SEUIL_HYPO) + 9:.1f}">70</text>']
    jour = debut
    while jour <= fin:
        x = px(datetime.combine(jour, datetime.min.time(), tzinfo=analyse.tz))
        morceaux.append(f'<line class="sep" x1="{x:.1f}" x2="{x:.1f}" y1="{mh}" y2="{hauteur - mb}"/>')
        morceaux.append(f'<text class="axe" x="{x + 2:.1f}" y="{hauteur - 8}">{JOURS[jour.weekday()][:3]} {jour.day}</text>')
        jour += timedelta(days=1)
    pas_echantillon = max(1, len(points) // 700)
    if points:
        trace = " ".join(f"{px(t):.1f},{py(v):.1f}" for t, v in points[::pas_echantillon])
        morceaux.append(f'<polyline class="courbe" points="{trace}"/>')
    for r in analyse.repas:
        if t0 <= r["date"] < t1:
            classe = "repas-manuel" if analyse.petit_dej_manuel(r) else "repas"
            morceaux.append(f'<line class="{classe}" x1="{px(r["date"]):.1f}" x2="{px(r["date"]):.1f}" '
                            f'y1="{mh}" y2="{hauteur - mb}"/>')
    jour = debut
    while jour <= fin:
        for det in analyse.detections_du_jour(jour):
            morceaux.append(f'<line class="detection" x1="{px(det["debut"]):.1f}" x2="{px(det["debut"]):.1f}" '
                            f'y1="{mh}" y2="{hauteur - mb}"/>')
        jour += timedelta(days=1)
    morceaux.append("</svg>")
    return "".join(morceaux)


CSS = """
:root{--fond:#f7f6f2;--carte:#fff;--texte:#1c1b19;--doux:#6b675f;--trait:#dcd8cf;--reel:#2f6f9f;--fantome:#c2692a;
--ok:#1f7a4d;--non:#a8322d;--cible:#dcebdc;--courbe:#3a3a38}
@media (prefers-color-scheme:dark){:root{--fond:#161614;--carte:#201f1d;--texte:#ecebe6;--doux:#a19d93;--trait:#3a3835;
--reel:#6fb0e0;--fantome:#e8955a;--ok:#5cc08a;--non:#ee7b75;--cible:#26382a;--courbe:#d6d4cc}}
*{box-sizing:border-box}
body{margin:0;background:var(--fond);color:var(--texte);font:16px/1.45 -apple-system,system-ui,"Segoe UI",sans-serif}
main{max-width:760px;margin:0 auto;padding:16px}
h1{font-size:1.4rem;margin:.2em 0}h2{font-size:1.15rem;margin:1.6em 0 .5em}h3{font-size:1rem;margin:.8em 0 .3em}
.sous{color:var(--doux);margin:0}
.carte{background:var(--carte);border:1px solid var(--trait);border-radius:12px;padding:12px 14px;margin:10px 0}
.critere{display:flex;gap:10px;align-items:flex-start}
.badge{flex:none;font-weight:600;font-size:.85rem;padding:2px 9px;border-radius:99px;border:1.5px solid}
.atteint{color:var(--ok)}.pas-encore{color:var(--non)}
.critere b{display:block}.critere span.d{color:var(--doux);font-size:.92rem}
table{width:100%;border-collapse:collapse;font-size:.92rem}
th,td{text-align:left;padding:5px 6px;border-bottom:1px solid var(--trait);vertical-align:top}
th{color:var(--doux);font-weight:600}td.n,th.n{text-align:right;white-space:nowrap}
.tableau{overflow-x:auto}
.graphique{width:100%;height:auto;display:block}
.c-reel{fill:var(--reel)}.c-fantome{fill:var(--fantome)}
.val{font-size:9px;fill:var(--texte)}.axe{font-size:9px;fill:var(--doux)}
.cible{fill:var(--cible)}.sep{stroke:var(--trait);stroke-width:.6}
.courbe{fill:none;stroke:var(--courbe);stroke-width:1}
.repas{stroke:var(--texte);stroke-width:1.4}.repas-manuel{stroke:var(--doux);stroke-width:1.4;stroke-dasharray:1 3}
.detection{stroke:var(--fantome);stroke-width:1.4;stroke-dasharray:5 3}
.legende{font-size:.85rem;color:var(--doux);display:flex;flex-wrap:wrap;gap:4px 14px;margin:4px 0}
.leg-reel::before,.leg-fantome::before{content:"";display:inline-block;width:10px;height:10px;margin-right:5px}
.leg-reel::before{background:var(--reel)}.leg-fantome::before{background:var(--fantome)}
.tag{display:inline-block;font-size:.78rem;border:1px solid var(--doux);border-radius:6px;padding:0 6px;color:var(--doux)}
.note{color:var(--doux);font-size:.88rem}
details summary{cursor:pointer;font-weight:600;padding:4px 0}
.texte-debrief{white-space:pre-wrap;margin:.3em 0}
.alerte{border-color:var(--non)}
"""


def tableau(entetes, lignes, classes=None):
    classes = classes or [""] * len(entetes)
    tete = "".join(f'<th class="{c}">{e(h)}</th>' for h, c in zip(entetes, classes))
    corps = "".join("<tr>" + "".join(f'<td class="{c}">{cell}</td>' for cell, c in zip(ligne, classes)) + "</tr>"
                    for ligne in lignes)
    return f'<div class="tableau"><table><thead><tr>{tete}</tr></thead><tbody>{corps}</tbody></table></div>'


def etiquette_reconstitue(j):
    """Étiquette d'un jour reconstitué après coup (vide pour un jour pris en direct)."""
    if not j.get("reconstitue"):
        return ""
    return ' <span class="tag">' + ("reconstitué" if j.get("reconstitue_tout") else "reconstitué en partie") + "</span>"


def section_jours(analyse, jours):
    tz = analyse.tz
    lignes = []
    for j in jours:
        taux = f'{j["detectes"]}/{j["saisis"]}' if j["saisis"] else "—"
        manuel = f' + {j["manuels"]} manuel' if j["manuels"] else ""
        lignes.append([e(libelle_jour(j["jour"])) + etiquette_reconstitue(j), nombre(j["reel"]), nombre(j["fantome"]),
                       e(taux + manuel), str(len(j["fausses"]))])
    html_parts = [tableau(["Jour", "U réelles", "U fantôme", "Repas détectés", "Fausses"], lignes,
                          ["", "n", "n", "", "n"])]
    for j in jours:
        if not j["lignes"] and not j["fausses"]:
            continue
        rows = []
        for l in j["lignes"]:
            r = l["repas"]
            nom = LIBELLES_MOMENTS.get(r["moment"], r["moment"] or "repas")
            if l["manuel"]:
                detection = f'<span class="tag">manuel</span> <span class="note">{e(l["manuel"])}</span>'
            elif l["retard"] is None:
                detection = '<b class="pas-encore">manqué</b>'
            else:
                detection = (f'détecté, retard {nombre(l["retard"], 0)} min, glucides '
                             f'{"+" if l["ecart_glucides"] >= 0 else ""}{nombre(l["ecart_glucides"], 0)} g')
            verrous = ", ".join(f'{e(v)} ({e(LIBELLES_VERROUS.get(v, v))}) ×{n}' for v, n in sorted(l["verrous"].items())) or "aucun"
            rows.append([f'{heure(r["date"], tz)} {e(nom)}<br><span class="note">{nombre(r["carbs"], 0)} g</span>',
                         detection, f'{nombre(l["doses_reel"])} / {nombre(l["doses_fantome"])}',
                         f'<span class="note">{verrous}</span>'])
        for det in j["fausses"]:
            rows.append([f'{heure(det["debut"], tz)} détection', '<b class="pas-encore">fausse détection</b>',
                         "—", f'<span class="note">{nombre(det["glucides"], 0)} g estimés</span>'])
        html_parts.append(f'<details><summary>{e(libelle_jour(j["jour"]))}{etiquette_reconstitue(j)}, repas par repas</summary>'
                          + tableau(["Repas", "Détection", "U réel / fantôme", "Verrous (±)"], rows, ["", "", "n", ""])
                          + '<p class="note">U sur la fenêtre du repas : 30 min avant à 4 h après.</p></details>')
    return "".join(html_parts)


def section_propositions(analyse, propositions, debut, fin):
    """Basale temporaire proposée : une ligne par proposition, avec son issue finale."""
    par_id = {}
    for entree in propositions or []:
        p = entree.get("proposal", {})
        ident = p.get("id")
        if ident is None:
            continue
        bloc = par_id.setdefault(ident, {"proposal": p, "kinds": [], "detail": ""})
        bloc["kinds"].append(entree.get("kind"))
        if entree.get("detail"):
            bloc["detail"] = entree["detail"]
    lignes = []
    for bloc in sorted(par_id.values(), key=lambda b: b["proposal"].get("date", 0)):
        p = bloc["proposal"]
        quand = en_datetime(p.get("date", 0))
        if not (debut <= analyse.jour(quand) <= fin):
            continue
        issue = [k for k in bloc["kinds"] if k != "proposed"]
        final = LIBELLES_ISSUES.get(issue[-1], issue[-1]) if issue else "sans réponse"
        lignes.append([e(f'{libelle_jour(analyse.jour(quand))} {heure(quand, analyse.tz)}'),
                       f'{nombre(p.get("rate", 0), 2)} U/h (prévu {nombre(p.get("scheduled", 0), 2)})',
                       e(f'{nombre(p["glucose"], 0)} mg/dL, {p.get("trend", "")}' if p.get("glucose") is not None else "—"),
                       e(final + (f' ({bloc["detail"]})' if bloc["detail"] else ""))])
    if not lignes:
        return '<p class="note">Aucune proposition de basale cette semaine.</p>'
    return tableau(["Quand", "Basale proposée", "Glycémie", "Issue"], lignes)


def description_changement(c):
    return f'{c.get("parameter", "?")} : {c.get("from", "?")} → {c.get("to", "?")}'


def section_debriefs(analyse, debriefs, reglages, debut, fin):
    morceaux = []
    ids_debrief = set()
    for d in sorted(debriefs or [], key=lambda d: d.get("day", "")):
        if not (debut.isoformat() <= d.get("day", "") <= fin.isoformat()):
            continue
        bloc = [f'<div class="carte"><h3>Débrief de 22 h du {e(d["day"])}</h3>']
        if d.get("error"):
            bloc.append(f'<p class="pas-encore">Envoi raté : {e(d["error"])}</p>')
        bloc.append(f'<p class="texte-debrief">{e(d.get("text", ""))}</p>')
        for p in d.get("proposals", []):
            ids_debrief.add(p.get("id"))
            bloc.append(proposition_html(p))
        bloc.append("</div>")
        morceaux.append("".join(bloc))
    if not morceaux:
        morceaux.append('<p class="note">Aucun débrief du soir sur la période.</p>')
    courant = (reglages or {}).get("current")
    historique = [h for h in (reglages or {}).get("history", [])
                  if h.get("id") not in ids_debrief and debut <= analyse.jour(en_datetime(h.get("date", 0))) <= fin]
    if historique:
        morceaux.append("<h3>Autres changements de réglages</h3>")
        morceaux.extend(f'<div class="carte">{proposition_html(h)}</div>' for h in historique)
    if courant:
        morceaux.append(f'<p class="note">Réglages en vigueur : version {e(courant.get("version", "?"))}.</p>')
    return "".join(morceaux)


def proposition_html(p):
    accepte = p.get("accepted")
    etat = '<span class="badge atteint">adoptée</span>' if accepte else '<span class="badge pas-encore">non adoptée</span>'
    changements = "; ".join(e(description_changement(c)) + (f' ({e(c["reason"])})' if c.get("reason") else "")
                            for c in p.get("changes", []))
    verdict = e(p.get("verdict", ""))
    if p.get("rollbackTarget") is not None:
        changements = f'retour à la version {e(p["rollbackTarget"])} ; ' + changements
    texte = f'<p>{etat} {changements}</p><p class="note">Rejeu : {verdict}'
    if p.get("currentTimeInRange") is not None and p.get("candidateTimeInRange") is not None:
        texte += (f' · temps dans la cible {pct(p["currentTimeInRange"])} → {pct(p["candidateTimeInRange"])}')
    if p.get("rejected"):
        texte += " · refusé avant rejeu : " + "; ".join(e(description_changement(c)) for c in p["rejected"])
    return texte + "</p>"


def construire_rapport(journal, repas, debut, fin, propositions=None, debriefs=None, reglages=None,
                       vacances=None, fuseau=FUSEAU_DEFAUT, genere_le=None):
    """Page HTML du rapport pour les jours locaux `debut` à `fin` inclus.

    - journal : contenu de ghost-journal.json (dict). `repas` : liste de repas saisis
      [{date, carbs, moment}] (par ex. de Gluciprote), ou None pour les reconstituer du journal.
    - Les critères d'activation sont calculés sur tout l'historique jusqu'à `fin`.
    """
    analyse = Analyse(journal, repas, vacances, fuseau)
    jours, jour = [], debut
    while jour <= fin:
        jours.append(analyse.jour_complet(jour))
        jour += timedelta(days=1)
    jusqu_a = datetime.combine(fin + timedelta(days=1), datetime.min.time(), tzinfo=analyse.tz)
    tous = [analyse.jour_complet(j) for j in analyse.jours_avec_donnees() if j <= fin]
    criteres = calculer_criteres(analyse, tous, reglages, jusqu_a)

    genere = (genere_le or datetime.now(analyse.tz)).astimezone(analyse.tz)
    total_reel = sum(j["reel"] for j in jours)
    total_fantome = sum(j["fantome"] for j in jours)
    saisis = sum(j["saisis"] for j in jours)
    detectes = sum(j["detectes"] for j in jours)
    fausses = sum(len(j["fausses"]) for j in jours)
    retards = [l["retard"] for j in jours for l in j["lignes"] if l["retard"] is not None and not l["manuel"]]
    manuels = sum(j["manuels"] for j in jours)

    p = [f'<!doctype html><html lang="fr"><head><meta charset="utf-8">'
         f'<meta name="viewport" content="width=device-width,initial-scale=1">'
         f'<title>Rapport du fantôme</title><style>{CSS}</style></head><body><main>',
         f'<h1>Rapport du fantôme{", " + e(PRENOM) if PRENOM else ""}</h1>',
         f'<p class="sous">Du {e(libelle_jour(debut))} au {e(libelle_jour(fin))} · généré le '
         f'{genere.strftime("%d/%m/%Y à %H:%M")}</p>',
         '<p class="note">Le fantôme est une simulation : il n\'injecte jamais. Les unités « fantôme » sont ce que le '
         'fermé aurait donné ; la glycémie qu\'il aurait produite n\'est qu\'une estimation.</p>']

    if analyse.illisible_depuis:
        p.append(f'<div class="carte alerte"><b>Journal illisible depuis le '
                 f'{analyse.illisible_depuis.strftime("%d/%m %H:%M")}</b> : le fantôme a suspendu ses doses de repas '
                 f'(6 h) ; les chiffres avant cette date peuvent manquer.</div>')
    if analyse.non_sauvegarde_depuis:
        p.append(f'<div class="carte alerte"><b>Écriture du journal ratée depuis le '
                 f'{analyse.non_sauvegarde_depuis.strftime("%d/%m %H:%M")}</b> : aucun critère ne peut être atteint.</div>')
    if not analyse.decisions:
        p.append('<div class="carte alerte"><b>Aucune décision dans le journal.</b> Loop v4 n\'est peut-être pas '
                 'encore installé, ou le journal n\'a pas été récupéré.</div>')

    if any(j.get("reconstitue") for j in jours):
        p.append('<div class="carte"><b>Jours reconstitués</b> : le fantôme a refait après coup les 14 jours d\'avant '
                 'son installation (prévision de Loop estimée, réglages actuels). Ils sont marqués « reconstitué » '
                 'et ne comptent pas pour les critères.</div>')
    p.append('<h2>Critères pour activer le fermé</h2>')
    for c in criteres:
        etat, classe = ("atteint", "atteint") if c["atteint"] else ("pas encore", "pas-encore")
        p.append(f'<div class="carte critere"><span class="badge {classe}">{etat}</span>'
                 f'<div><b>{e(c["nom"])}</b><span class="d">{e(c["detail"])}</span></div></div>')
    p.append('<p class="note">Calculés sur tout l\'historique disponible. Hypos et temps dans la cible du fermé : '
             'estimations (voir le rejeu dans Loop).</p>')

    p.append('<h2>La semaine en chiffres</h2>')
    resume = [["Unités réelles", nombre(total_reel)], ["Unités fantôme", nombre(total_fantome)],
              ["Repas détectés", f'{detectes} sur {saisis}' + (f' (+ {manuels} manuel)' if manuels else '')],
              ["Retard moyen de détection", (nombre(sum(retards) / len(retards), 0) + " min") if retards else "—"],
              ["Fausses détections", str(fausses)]]
    p.append(tableau(["", "Total"], [[a, b] for a, b in resume], ["", "n"]))

    p.append('<h2>Unités par jour</h2>' + graphique_doses(jours))
    p.append('<div class="legende"><span class="leg-reel">réel (Loop)</span>'
             '<span class="leg-fantome">fantôme (simulé)</span></div>')
    p.append('<h2>Glycémie réelle</h2>' + graphique_glycemie(analyse, debut, fin))
    p.append('<div class="legende"><span>trait plein : repas saisi</span><span>pointillé long : détection du fantôme</span>'
             '<span>pointillé court : petit-déjeuner manuel</span></div>')

    p.append('<h2>Jour par jour</h2>' + section_jours(analyse, jours))
    p.append('<h2>Basale temporaire proposée</h2>' + section_propositions(analyse, propositions, debut, fin))
    p.append('<h2>Débriefs et réglages</h2>' + section_debriefs(analyse, debriefs, reglages, debut, fin))
    p.append('</main></body></html>')
    return "".join(p)


# --- Ligne de commande -------------------------------------------------------------------------------
def principal(argv=None):
    parser = argparse.ArgumentParser(description="Rapport hebdomadaire du fantôme de Loop v4")
    parser.add_argument("--dossier", default="journal-fantome", help="dossier des fichiers copiés")
    parser.add_argument("--recuperer", action="store_true", help="copier d'abord les fichiers depuis l'iPhone")
    parser.add_argument("--debut", help="premier jour AAAA-MM-JJ (défaut : 7 jours avant la fin)")
    parser.add_argument("--fin", help="dernier jour AAAA-MM-JJ (défaut : dernier jour du journal)")
    parser.add_argument("--fuseau", default=FUSEAU_DEFAUT)
    parser.add_argument("--sortie", default="rapport-fantome.html")
    args = parser.parse_args(argv)

    if args.recuperer:
        bilan = recuperer(args.dossier)
        print(bilan["message"])
        if not bilan["copies"]:
            return 1
    donnees = charger_dossier(args.dossier)
    if donnees["journal"] is None:
        print(f"Pas de ghost-journal.json lisible dans {args.dossier} : Loop v4 est-il installé sur l'iPhone ?")
        return 1
    analyse = Analyse(donnees["journal"], None, [], args.fuseau)
    jours = analyse.jours_avec_donnees()
    if args.fin:
        fin = date.fromisoformat(args.fin)
    else:
        fin = jours[-1] if jours else datetime.now(analyse.tz).date()
    debut = date.fromisoformat(args.debut) if args.debut else fin - timedelta(days=6)
    page = construire_rapport(donnees["journal"], donnees["repas"], debut, fin,
                              propositions=donnees["propositions"], debriefs=donnees["debriefs"],
                              reglages=donnees["reglages"], vacances=donnees["vacances"], fuseau=args.fuseau)
    Path(args.sortie).write_text(page, encoding="utf-8")
    print(f"Rapport écrit : {args.sortie}")
    return 0


if __name__ == "__main__":
    sys.exit(principal())
