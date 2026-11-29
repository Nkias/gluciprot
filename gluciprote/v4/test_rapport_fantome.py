"""Tests du rapport hebdomadaire du fantôme : journal d'exemple sur 2 jours (Europe/Paris)."""
import html
import json
import re
import subprocess
import sys
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

sys.path.insert(0, str(Path(__file__).parent))
import rapport_fantome as rf  # noqa: E402

PARIS = ZoneInfo("Europe/Paris")


def secondes(annee, mois, jour, h, m=0):
    """Date locale Paris -> secondes depuis 2001 (format Swift)."""
    return (datetime(annee, mois, jour, h, m, tzinfo=PARIS) - rf.REFERENCE).total_seconds()


def decision(seq, quand, reel=0.0, repas=0.0, correction=0.0, verrous=(), detecte=None, glucose=120, saisis=()):
    d = {"sequence": seq, "date": quand, "realBolusUnits": reel, "mealUnits": repas, "correctionUnits": correction,
         "locks": list(verrous), "glucose": glucose, "reason": "", "needsValidation": False,
         "insulinOnBoard": 0, "algorithmVersion": "v4-1", "insufficientHistory": False,
         "enteredMeals": list(saisis)}
    if detecte:
        d["detectedMeal"] = {"start": detecte[0], "estimatedCarbs": detecte[1], "knownMeals": 10,
                             "insufficientHistory": False}
    return d


def journal_exemple():
    """Mardi 27/10/2026 (semaine) et samedi 31/10 (week-end).
    Mardi : déjeuner 12:30 détecté à 12:40 (+10 min), dîner 19:30 manqué, une fausse détection à 16:00.
    Samedi : petit-déjeuner 09:00 (manuel), déjeuner 13:00 détecté à 13:30 (+30 min)."""
    dej = {"date": secondes(2026, 10, 27, 12, 30), "moment": "lunch", "carbs": 60, "id": "A"}
    din = {"date": secondes(2026, 10, 27, 19, 30), "moment": "dinner", "carbs": 70, "id": "B"}
    pdj = {"date": secondes(2026, 10, 31, 9, 0), "moment": "breakfast", "carbs": 40, "id": "C"}
    dej2 = {"date": secondes(2026, 10, 31, 13, 0), "moment": "lunch", "carbs": 55, "id": "D"}
    d = [
        decision(0, secondes(2026, 10, 27, 12, 35), reel=0, saisis=[dej]),
        decision(1, secondes(2026, 10, 27, 12, 40), reel=6.0, repas=3.0, detecte=(secondes(2026, 10, 27, 12, 40), 50),
                 saisis=[dej]),
        decision(2, secondes(2026, 10, 27, 16, 0), correction=0.5, detecte=(secondes(2026, 10, 27, 16, 0), 15), saisis=[dej]),
        decision(3, secondes(2026, 10, 27, 19, 35), reel=7.0, verrous=["V1", "V2"], saisis=[din]),
        decision(4, secondes(2026, 10, 27, 19, 40), reel=0, verrous=["V1"], saisis=[din]),
        decision(5, secondes(2026, 10, 31, 9, 5), reel=5.0, saisis=[pdj], glucose=65),
        decision(6, secondes(2026, 10, 31, 13, 30), reel=7.0, repas=4.0, correction=1.0,
                 detecte=(secondes(2026, 10, 31, 13, 30), 45), saisis=[pdj, dej2], glucose=200),
    ]
    return {"format": 1, "nextSequence": len(d), "decisions": d}


def rapport(**kw):
    return rf.construire_rapport(journal_exemple(), None, date(2026, 10, 27), date(2026, 10, 31),
                                 genere_le=datetime(2026, 11, 1, 8, 0, tzinfo=PARIS), **kw)


def texte(page):
    page = re.sub(r"<style>.*?</style>|<svg.*?</svg>", " ", page, flags=re.S)
    return re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", " ", page)))


def test_totaux_par_jour_reel_et_fantome():
    t = texte(rapport())
    # mardi : réel 6 + 7 = 13,0 ; fantôme 3 + 0,5 = 3,5
    assert "mardi 27/10 13,0 3,5" in t
    # samedi : réel 5 + 7 = 12,0 ; fantôme 4 + 1 = 5,0
    assert "samedi 31/10 12,0 5,0" in t


def test_taux_de_detection_et_fausses_detections():
    t = texte(rapport())
    # mardi : 1 détecté / 2 ; samedi : 1 / 1 (le petit-déjeuner est manuel) ; 1 fausse détection
    assert "mardi 27/10 13,0 3,5 1/2 1" in t
    assert "samedi 31/10 12,0 5,0 1/1 + 1 manuel 0" in t
    assert "Repas détectés 2 sur 3 (+ 1 manuel)" in t
    assert "Fausses détections 1" in t
    assert "retard 10 min" in t and "retard 30 min" in t
    assert "manqué" in t and "fausse détection" in t


def test_petit_dejeuner_du_week_end_et_des_vacances_est_manuel():
    page = rapport()
    assert "manuel" in texte(page) and "petit-déjeuner manuel le week-end" in texte(page)
    # même repas un jour de semaine en vacances
    semaine = {"date": secondes(2026, 10, 28, 8, 0), "moment": "breakfast", "carbs": 30}
    a = rf.Analyse({"decisions": []}, [semaine], [{"start": "2026-10-26", "end": "2026-10-30"}], "Europe/Paris")
    assert a.petit_dej_manuel(a.repas[0]) == "vacances : petit-déjeuner manuel"
    b = rf.Analyse({"decisions": []}, [semaine], [], "Europe/Paris")
    assert b.petit_dej_manuel(b.repas[0]) is None


def test_verrous_bloquants_par_repas():
    t = texte(rapport())
    assert "V1 (glycémie sous 120) ×2" in t and "V2 (glycémie prévue sous 90) ×1" in t


def test_quatre_criteres_affiches_et_pas_encore_avec_peu_de_donnees():
    t = texte(rapport())
    for nom in ("90 % des repas détectés", "moins d'une fausse détection par semaine",
                "aucune hypo", "temps entre 70 et 180"):
        assert nom in t
    assert "badge atteint" not in rapport()
    assert t.count("pas encore") >= 4
    assert "0 jour(s) complets sur 14 requis" in t


def journal_volumineux(jours=14, par_jour=288, repas_par_jour=3, glucose=120, fausses=False):
    """Journal complet : `jours` jours de `par_jour` boucles, chaque repas détecté 5 min après sa saisie."""
    toutes = []
    for n in range(jours):
        jour = date(2026, 9, 1) + timedelta(days=n)
        for h, m in ((12, "lunch"), (15, "afternoonSnack"), (19, "dinner"))[:repas_par_jour]:
            toutes.append({"date": secondes(jour.year, jour.month, jour.day, h), "moment": m, "carbs": 50,
                           "id": f"{n}-{h}"})
    detections = {sa["date"] + 300 for sa in toutes}
    decisions, seq = [], 0
    for n in range(jours):
        jour = date(2026, 9, 1) + timedelta(days=n)
        for i in range(par_jour):
            quand = secondes(jour.year, jour.month, jour.day, 0) + i * 300
            detecte = (quand, 50) if quand in detections else ((quand, 20) if fausses and i == 100 else None)
            visibles = [sa for sa in toutes if -3600 <= quand - sa["date"] <= 6 * 3600]
            decisions.append(decision(seq, quand, detecte=detecte, saisis=visibles, glucose=glucose))
            seq += 1
    return {"format": 1, "nextSequence": seq, "decisions": decisions}


def page_volumineuse(journal, jours=14, **kw):
    fin = date(2026, 9, 1) + timedelta(days=jours - 1)
    return rf.construire_rapport(journal, None, fin - timedelta(days=6), fin, **kw)


def etats(page):
    return re.findall(r'badge (atteint|pas-encore)">[^<]+</span><div><b>([^<]+)</b>', page)


def test_criteres_1_et_2_atteints_seulement_avec_volume_suffisant():
    page = page_volumineuse(journal_volumineux())
    e_ = etats(page)
    assert [x[0] for x in e_[:2]] == ["atteint", "atteint"]
    # trop peu de jours : jamais atteint
    court = page_volumineuse(journal_volumineux(jours=5), jours=5)
    assert [x[0] for x in etats(court)[:2]] == ["pas-encore", "pas-encore"]
    # trop peu de repas
    peu = page_volumineuse(journal_volumineux(repas_par_jour=1))
    assert etats(peu)[0][0] == "pas-encore"


def test_jours_a_trous_ne_comptent_pas():
    page = page_volumineuse(journal_volumineux(par_jour=200))
    assert [x[0] for x in etats(page)[:2]] == ["pas-encore", "pas-encore"]
    assert "0 jour(s) complets sur 14 requis" in texte(page)


def test_fausses_detections_empechent_le_critere_2():
    page = page_volumineuse(journal_volumineux(fausses=True))
    assert [x[0] for x in etats(page)[:2]] == ["atteint", "pas-encore"]


def test_criteres_3_et_4_jamais_atteints_avec_les_donnees_actuelles():
    reglages = {"current": {"version": 2}, "history": [
        {"id": "H", "date": secondes(2026, 9, 10, 22), "accepted": True, "currentTimeInRange": 0.95,
         "candidateTimeInRange": 0.97, "changes": [], "rejected": [], "verdict": "ok"}]}
    page = page_volumineuse(journal_volumineux(jours=100), jours=100, reglages=reglages)
    e_ = etats(page)
    assert e_[2][0] == "pas-encore" and e_[3][0] == "pas-encore"
    assert "aucun rejeu du mode fermé" in texte(page)


def test_journal_illisible_ou_non_sauvegarde_bloque_tous_les_criteres():
    for cle in ("unreadableSince", "unsavedSince"):
        j = journal_volumineux()
        j[cle] = secondes(2026, 9, 5, 8)
        page = page_volumineuse(j)
        assert [x[0] for x in etats(page)] == ["pas-encore"] * 4
        assert 'class="carte alerte"' in page


def test_code_de_verrou_inconnu_echappe():
    j = journal_exemple()
    j["decisions"][3]["locks"] = ["<img src=x onerror=alert(1)>"]
    page = rf.construire_rapport(j, None, date(2026, 10, 27), date(2026, 10, 27))
    assert "<img src=x" not in page and "&lt;img src=x" in page


def test_repas_de_gluciprote_prioritaires_sur_le_journal():
    repas = [{"date": datetime(2026, 10, 27, 12, 30, tzinfo=PARIS), "carbs": 60, "moment": "lunch"}]
    page = rf.construire_rapport(journal_exemple(), repas, date(2026, 10, 27), date(2026, 10, 27))
    assert "Repas détectés 1 sur 1" in texte(page)


def test_debriefs_reglages_et_propositions():
    debriefs = [{"day": "2026-10-27", "createdAt": secondes(2026, 10, 27, 22), "source": "pasted",
                 "text": "Le dîner a monté trop haut.", "id": "X",
                 "proposals": [{"id": "P1", "accepted": False, "verdict": "hypo simulée : 53,9 mg/dL au lieu de 54",
                                "changes": [{"parameter": "preBolusShare", "from": 0.3, "to": 0.4, "reason": "pic"}],
                                "rejected": []}]}]
    props = [{"date": secondes(2026, 10, 27, 14), "kind": "proposed",
              "proposal": {"id": "T1", "date": secondes(2026, 10, 27, 14), "rate": 0.4, "scheduled": 0.9,
                           "glucose": 92, "trend": "en baisse"}},
             {"date": secondes(2026, 10, 27, 14), "kind": "refused",
              "proposal": {"id": "T1", "date": secondes(2026, 10, 27, 14), "rate": 0.4, "scheduled": 0.9,
                           "glucose": 92, "trend": "en baisse"}}]
    t = texte(rapport(debriefs=debriefs, propositions=props, reglages={"current": {"version": 2}, "history": []}))
    assert "Le dîner a monté trop haut." in t
    assert "preBolusShare : 0.3 → 0.4" in t and "non adoptée" in t and "hypo simulée" in t
    assert "0,40 U/h (prévu 0,90)" in t and "refusée" in t
    assert "version 2" in t


def test_page_autonome_et_prenom_seulement():
    page = rapport()
    assert "<svg" in page and "<script" not in page and "http://" not in page.replace("http://www.w3.org", "")
    assert "Camille" in page
    assert not re.search(r"https?://", re.sub(r'xmlns="[^"]+"', "", page))


def test_journal_vide_ne_plante_pas():
    page = rf.construire_rapport({"decisions": []}, None, date(2026, 10, 27), date(2026, 10, 27))
    assert "Aucune décision dans le journal" in page


def test_dates_swift_en_secondes_depuis_2001():
    assert rf.en_datetime(814489448).year == 2026


def test_recuperer_fichiers_absents_message_clair(tmp_path):
    def echec(cmd, **kw):
        return subprocess.CompletedProcess(cmd, 1, "", "Error: file not found")
    bilan = rf.recuperer(tmp_path, executer=echec)
    assert bilan["copies"] == [] and "pas encore installé" in bilan["message"]


def test_recuperer_commande_lecture_seule_et_erreur_xcrun(tmp_path):
    vues = []

    def faux(cmd, **kw):
        vues.append(cmd)
        Path(cmd[cmd.index("--destination") + 1]).write_text("{}")
        return subprocess.CompletedProcess(cmd, 0, "", "")
    bilan = rf.recuperer(tmp_path, executer=faux)
    assert "glucoprot.json" in bilan["copies"] and bilan["manquants"] == []
    cmd = vues[0]
    assert cmd[:5] == ["xcrun", "devicectl", "device", "copy", "from"]
    assert cmd[cmd.index("--device") + 1] == "00000000-0000000000000000"
    assert cmd[cmd.index("--domain-identifier") + 1] == "group.com.ABCDE12345.loopkit.LoopGroup"
    assert "to" not in cmd  # jamais de copie vers l'iPhone

    def absent(cmd, **kw):
        raise FileNotFoundError("xcrun")
    assert rf.recuperer(tmp_path / "b", executer=absent)["copies"] == []


def test_dossier_sans_fichiers(tmp_path):
    d = rf.charger_dossier(tmp_path)
    assert d["journal"] is None and d["repas"] is None
    assert rf.principal(["--dossier", str(tmp_path), "--sortie", str(tmp_path / "r.html")]) == 1


# --- Journal borné en taille : fichier vivant, fichiers par jour, résumés (revue finale, I2) -------------------
def resume_de(jour, decisions, repas):
    """Résumé d'un jour, comme GhostDaySummary côté Swift."""
    gly = [d["glucose"] for d in decisions if d.get("glucose") is not None]
    return {"day": jour.isoformat(), "decisions": len(decisions),
            "realUnits": sum(d["realBolusUnits"] for d in decisions),
            "ghostUnits": sum(d["correctionUnits"] + d["mealUnits"] for d in decisions),
            "validationsRequested": 0, "glucoseCount": len(gly),
            "glucoseInRange": sum(1 for g in gly if 70 <= g <= 180), "glucoseBelow70": sum(1 for g in gly if g < 70),
            "lockCounts": {}, "detections": [d["detectedMeal"] for d in decisions if d.get("detectedMeal")],
            "enteredMeals": repas}


def decoupe(journal, jours_resumes, jours_archives):
    """Découpe un journal complet comme Loop v4 : `jours_resumes` premiers jours en résumés, les
    `jours_archives` suivants en fichiers par jour, le reste dans le fichier vivant."""
    par_jour = {}
    for d in journal["decisions"]:
        par_jour.setdefault(rf.en_datetime(d["date"]).astimezone(PARIS).date(), []).append(d)
    jours = sorted(par_jour)
    resumes, archives, vivant = [], {}, []
    for i, j in enumerate(jours):
        if i < jours_resumes:
            repas = {m["id"]: m for d in par_jour[j] for m in d["enteredMeals"]
                     if rf.en_datetime(m["date"]).astimezone(PARIS).date() == j}
            resumes.append(resume_de(j, par_jour[j], sorted(repas.values(), key=lambda m: m["date"])))
        elif i < jours_resumes + jours_archives:
            archives[j] = par_jour[j]
        else:
            vivant += par_jour[j]
    return {"format": 1, "decisions": vivant}, archives, {"format": 1, "days": resumes}


def ecrire_dossier(tmp_path, journal, archives, resumes):
    (tmp_path / "ghost-journal.json").write_text(json.dumps(journal))
    for j, ds in archives.items():
        (tmp_path / f"ghost-decisions-{j.isoformat()}.json").write_text(json.dumps({"format": 1, "day": j.isoformat(),
                                                                                    "decisions": ds}))
    (tmp_path / "ghost-summaries.json").write_text(json.dumps(resumes))


def test_criteres_identiques_avec_archives_et_resumes(tmp_path):
    complet = journal_volumineux()
    vivant, archives, resumes = decoupe(complet, jours_resumes=8, jours_archives=4)
    # Une décision recopiée dans le fichier vivant et dans son archive (arrêt entre deux écritures) : une fois.
    premier_archive = sorted(archives)[0]
    vivant["decisions"].append(archives[premier_archive][0])
    ecrire_dossier(tmp_path, vivant, archives, resumes)
    donnees = rf.charger_dossier(tmp_path)
    assert len(donnees["journal"]["decisions"]) == 6 * 288
    assert len(donnees["journal"]["summaries"]) == 8
    page = page_volumineuse(donnees["journal"])
    assert etats(page)[:2] == etats(page_volumineuse(complet))[:2]
    assert [x[0] for x in etats(page)[:2]] == ["atteint", "atteint"]
    assert "14 jour(s) complets sur 14 requis" in texte(page)


def test_jour_resume_dans_les_totaux_et_les_hypos(tmp_path):
    complet = journal_volumineux(jours=3, glucose=60)
    vivant, archives, resumes = decoupe(complet, jours_resumes=1, jours_archives=1)
    ecrire_dossier(tmp_path, vivant, archives, resumes)
    journal = rf.charger_dossier(tmp_path)["journal"]
    analyse = rf.Analyse(journal, None, [], "Europe/Paris")
    jour = analyse.jour_complet(date(2026, 9, 1))
    assert jour["resume"] and jour["decisions"] == 288 and jour["hypos_reelles"] == 288
    assert jour["saisis"] == 3 and jour["detectes"] == 3
    t = texte(rf.construire_rapport(journal, None, date(2026, 9, 1), date(2026, 9, 3)))
    assert "864 boucle(s) à moins de 70 mg/dL réels" in t
    assert "temps réel entre 70 et 180 0 %" in t


def test_ancien_journal_complet_toujours_lu(tmp_path):
    (tmp_path / "ghost-journal.json").write_text(json.dumps(journal_exemple()))
    journal = rf.charger_dossier(tmp_path)["journal"]
    assert len(journal["decisions"]) == 7 and journal["summaries"] == []


def test_archive_illisible_ignoree(tmp_path):
    (tmp_path / "ghost-journal.json").write_text(json.dumps(journal_exemple()))
    (tmp_path / "ghost-decisions-2026-10-01.json").write_text("{pas du json")
    journal = rf.charger_dossier(tmp_path)["journal"]
    assert journal["archivesIllisibles"] == ["ghost-decisions-2026-10-01.json"]
    assert len(journal["decisions"]) == 7


def test_recuperer_archives_facultatives(tmp_path):
    vues = []

    def faux(cmd, **kw):
        source = cmd[cmd.index("--source") + 1]
        vues.append(source)
        if "ghost-decisions-" in source or "ghost-summaries" in source:
            return subprocess.CompletedProcess(cmd, 1, "", "Error: file not found")
        Path(cmd[cmd.index("--destination") + 1]).write_text("{}")
        return subprocess.CompletedProcess(cmd, 0, "", "")
    bilan = rf.recuperer(tmp_path, executer=faux, aujourd_hui=date(2026, 11, 2))
    assert bilan["manquants"] == [] and bilan["message"] == "Tous les fichiers ont été récupérés."
    assert "Library/Application Support/LoopV4/ghost-decisions-2026-11-02.json" in vues
    assert "Library/Application Support/LoopV4/ghost-decisions-2026-10-02.json" in vues
    assert "Library/Application Support/LoopV4/ghost-summaries.json" in vues


def marquer_reconstitues(journal, jusqu_au_jour):
    """Marque `reconstructed` les décisions des jours avant `jusqu_au_jour` (numéros négatifs, comme Loop)."""
    for d in journal["decisions"]:
        if rf.en_datetime(d["date"]).astimezone(PARIS).date() < jusqu_au_jour:
            d["reconstructed"] = True
            d["sequence"] = d["sequence"] - 100000
    return journal


def test_jours_reconstitues_marques_et_hors_criteres():
    journal = marquer_reconstitues(journal_volumineux(), date(2026, 9, 10))
    page = page_volumineuse(journal)
    t = texte(page)
    # 7 derniers jours affichés : 8 et 9 septembre reconstitués, le reste en direct.
    assert page.count('<span class="tag">reconstitué</span>') >= 2
    assert "Jours reconstitués" in t
    assert "9 jour(s) reconstitués ignorés" in t
    assert "5 jour(s) complets sur 14 requis" in t
    assert [x[0] for x in etats(page)[:2]] == ["pas-encore", "pas-encore"]
    # Sans marque : les mêmes jours comptent (critères atteints).
    assert [x[0] for x in etats(page_volumineuse(journal_volumineux()))[:2]] == ["atteint", "atteint"]


def test_jour_reconstitue_en_partie_et_resume_reconstitue(tmp_path):
    journal = journal_volumineux(jours=3)
    # Jour de l'installation : la première heure reconstituée seulement.
    debut_3 = secondes(2026, 9, 3, 0)
    for d in journal["decisions"]:
        if d["date"] < debut_3 + 3600:
            d["reconstructed"] = True
    analyse = rf.Analyse(journal, None, [], "Europe/Paris")
    assert analyse.jour_complet(date(2026, 9, 1))["reconstitue_tout"]
    partiel = analyse.jour_complet(date(2026, 9, 3))
    assert partiel["reconstitue"] == 12 and not partiel["reconstitue_tout"]
    page = rf.construire_rapport(journal, None, date(2026, 9, 1), date(2026, 9, 3))
    assert "reconstitué en partie" in page
    # Résumé (plus de 30 jours) : le nombre de décisions reconstituées est gardé.
    vivant, archives, resumes = decoupe(journal, jours_resumes=1, jours_archives=1)
    resumes["days"][0]["reconstructedDecisions"] = resumes["days"][0]["decisions"]
    ecrire_dossier(tmp_path, vivant, archives, resumes)
    j = rf.charger_dossier(tmp_path)["journal"]
    jour = rf.Analyse(j, None, [], "Europe/Paris").jour_complet(date(2026, 9, 1))
    assert jour["resume"] and jour["reconstitue_tout"]


import pytest


@pytest.fixture(autouse=True)
def identifiants_de_test(monkeypatch):
    """Identifiants factices : le code lit les vrais dans l'environnement."""
    monkeypatch.setattr(rf, "PRENOM", "Camille")
    monkeypatch.setattr(rf, "APPAREIL", "00000000-0000000000000000")
    monkeypatch.setattr(rf, "APP_GROUP", "group.com.ABCDE12345.loopkit.LoopGroup")


def test_recuperer_sans_identifiants_explique_quoi_regler(tmp_path, monkeypatch):
    monkeypatch.setattr(rf, "APPAREIL", "")
    bilan = rf.recuperer(tmp_path)
    assert bilan["copies"] == [] and "GLUCIPROTE_APPAREIL" in bilan["message"]
