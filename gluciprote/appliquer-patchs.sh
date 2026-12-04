#!/bin/bash
# Applique les modifications de Gluciprote sur les trois sous-modules officiels :
#   Loop, LoopKit et NightscoutRemoteCGM (versions exactes enregistrées dans ce dépôt).
# À lancer une seule fois après le clonage, avant d'ouvrir LoopWorkspace dans Xcode.
# Sans risque si on le relance : un patch déjà appliqué est reconnu et ignoré.
set -euo pipefail
cd "$(dirname "$0")/.."

git submodule update --init --recursive

appliquer() {
  local dossier="$1" patch="$PWD/gluciprote/patches/$2"
  if git -C "$dossier" apply --check "$patch" 2>/dev/null; then
    git -C "$dossier" apply "$patch"
    echo "Appliqué : $2 (sur $dossier)"
  elif git -C "$dossier" apply --check --reverse "$patch" 2>/dev/null; then
    echo "Déjà appliqué : $2"
  else
    echo "ERREUR : $2 ne s'applique pas sur $dossier. Le sous-module n'est pas à la version enregistrée," >&2
    echo "ou des fichiers y ont été modifiés. Voir : git -C $dossier status" >&2
    exit 1
  fi
}

appliquer Loop loop.patch
appliquer LoopKit loopkit.patch
appliquer NightscoutRemoteCGM nightscout-remote-cgm.patch
appliquer MedtrumKit medtrumkit.patch

echo "Terminé. Renseigne ensuite ton Team ID dans LoopConfigOverride.xcconfig (LOOP_DEVELOPMENT_TEAM)."
