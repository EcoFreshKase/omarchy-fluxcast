#!/bin/bash
set -euo pipefail

echo "==> Installing Omarchy FluxCast Plugin & Dependencies..."

# 1. Install dependencies if missing
if ! command -v wf-recorder &>/dev/null; then
  echo "--> Installing wf-recorder..."
  omarchy pkg add wf-recorder 2>/dev/null || sudo pacman -S --noconfirm wf-recorder
fi

if ! command -v fluxcast &>/dev/null; then
  echo "--> Installing fluxcast-git..."
  if command -v yay &>/dev/null; then
    yay -S --noconfirm fluxcast-git
  elif command -v paru &>/dev/null; then
    paru -S --noconfirm fluxcast-git
  else
    echo "⚠ Warning: Neither yay nor paru found. Please install fluxcast manually (yay -S fluxcast-git)."
  fi
fi

# 2. Add plugin to Omarchy
echo "--> Registering syntaxboybe.fluxcast with Omarchy..."
omarchy plugin add https://github.com/syntaxboybe/omarchy-fluxcast --enable --yes

echo "--> Restarting Omarchy shell..."
omarchy restart shell

echo "✅ FluxCast plugin successfully installed!"
