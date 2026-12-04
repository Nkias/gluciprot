#!/bin/bash
# Pour les mainteneurs : réécrit les trois patchs à partir des modifications en cours dans les sous-modules
# Loop, LoopKit et NightscoutRemoteCGM (après les avoir appliqués avec appliquer-patchs.sh puis modifiés).
# Les patchs sont comparés à la version officielle enregistrée dans ce dépôt, fichiers nouveaux compris.
set -euo pipefail
cd "$(dirname "$0")/.."

regenerer() {
  local dossier="$1" patch="$PWD/gluciprote/patches/$2"
  git -C "$dossier" add -N .
  git -C "$dossier" diff --binary --full-index HEAD > "$patch"
  echo "$2 : $(grep -c '^diff --git' "$patch") fichiers"
}

regenerer Loop loop.patch
regenerer LoopKit loopkit.patch
regenerer NightscoutRemoteCGM nightscout-remote-cgm.patch
regenerer MedtrumKit medtrumkit.patch
