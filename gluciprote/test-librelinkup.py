#!/usr/bin/env python3
"""Test de connexion LibreLinkUp, avec les mêmes en-têtes que Gluciprote.

Un seul essai de connexion (Abbott verrouille le compte après 3 échecs).
Le mot de passe est saisi sans être affiché, et rien de secret n'est écrit à l'écran.
Usage : python3 andre/test-librelinkup.py
"""
import getpass
import hashlib
import json
import urllib.error
import urllib.request

VERSION = "4.16.0"


def appel(base, chemin, corps=None, jeton=None, compte=None):
    en_tetes = {
        "Content-Type": "application/json",
        "product": "llu.ios",
        "version": VERSION,
        "Cache-Control": "no-cache",
    }
    if jeton:
        en_tetes["Authorization"] = f"Bearer {jeton}"
    if compte:
        en_tetes["Account-Id"] = compte
    donnees = json.dumps(corps).encode() if corps is not None else None
    requete = urllib.request.Request(f"{base}/{chemin}", data=donnees, headers=en_tetes)
    try:
        with urllib.request.urlopen(requete, timeout=20) as reponse:
            return reponse.status, json.loads(reponse.read() or b"{}")
    except urllib.error.HTTPError as erreur:
        try:
            return erreur.code, json.loads(erreur.read() or b"{}")
        except ValueError:
            return erreur.code, {}


def main():
    email = input("E-mail du compte : ").strip()
    mot_de_passe = getpass.getpass("Mot de passe (rien ne s'affiche pendant la frappe) : ")

    # Indices sur la saisie, sans rien révéler du mot de passe
    print(f"\nLongueur du mot de passe saisi : {len(mot_de_passe)} caractères")
    if mot_de_passe != mot_de_passe.strip():
        print("ATTENTION : espace au début ou à la fin du mot de passe")
    speciaux = sorted({c for c in mot_de_passe if not c.isalnum()})
    non_ascii = [c for c in mot_de_passe if ord(c) > 127]
    print(f"Caractères spéciaux présents : {len(speciaux)} sorte(s), dont hors ASCII : {len(non_ascii)}")

    base = "https://api-eu.libreview.io"
    corps = {"email": email, "password": mot_de_passe}
    code, reponse = appel(base, "llu/auth/login", corps)
    donnees = reponse.get("data") or {}

    if donnees.get("redirect") and donnees.get("region"):
        region = donnees["region"]
        print(f"Région du compte : {region}")
        base = f"https://api-{region}.libreview.io"
        code, reponse = appel(base, "llu/auth/login", corps)
        donnees = reponse.get("data") or {}

    statut = reponse.get("status")
    message = (reponse.get("error") or {}).get("message")
    print(f"Réponse d'Abbott : code HTTP {code}, statut {statut}, message : {message}")

    if statut == 2:
        print("=> REFUSÉ : pour LibreLinkUp, ce mot de passe n'est pas le bon pour ce compte.")
        return
    if statut == 4:
        etape = (donnees.get("step") or {}).get("type")
        print(f"=> Mot de passe accepté, mais une étape reste à valider dans l'app LibreLinkUp : {etape}")
        return
    if code == 429 or statut == 429:
        duree = (donnees.get("lockout") or (reponse.get("data") or {}).get("data", {}).get("lockout"))
        print(f"=> COMPTE VERROUILLÉ par Abbott (durée annoncée : {duree} s). Ne plus rien essayer avant la fin.")
        return
    if statut != 0:
        print("=> Refus d'une autre nature : copie cette ligne « Réponse d'Abbott » à Claude.")
        return

    print("=> CONNEXION ACCEPTÉE par LibreLinkUp.")
    jeton = (donnees.get("authTicket") or {}).get("token")
    identifiant = (donnees.get("user") or {}).get("id") or ""
    compte = hashlib.sha256(identifiant.encode()).hexdigest()
    code, liaisons = appel(base, "llu/connections", jeton=jeton, compte=compte)
    capteurs = liaisons.get("data") or []
    print(f"Capteurs partagés avec ce compte : {len(capteurs)} (code HTTP {code})")
    if not capteurs:
        print("=> Aucun capteur suivi : il faut refaire l'invitation depuis l'app FreeStyle Libre.")


if __name__ == "__main__":
    main()
