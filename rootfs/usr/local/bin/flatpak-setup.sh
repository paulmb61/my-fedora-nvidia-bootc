#!/usr/bin/bash
set -euo pipefail

PROTO="https://"
FLATHUB_REPO="${PROTO}dl.flathub.org/repo/flathub.flatpakrepo"

# Aggiungi Flathub
flatpak remote-add --if-not-exists --system flathub "$FLATHUB_REPO"

# Rimuovi eventuali app installate dal remote 'fedora' per evitare conflitti di origine
if flatpak remotes --system | grep -q "^fedora\b"; then
    for app in $(flatpak list --system --app --columns=application,origin | awk '$2=="fedora" {print $1}'); do
        flatpak uninstall --system --noninteractive -y "$app" || true
    done
    flatpak remote-delete --system --force fedora || true
fi

APPS=(
    org.gnome.seahorse.Application
    org.gnome.Papers
    org.mozilla.firefox
    io.github.kolunmi.Bazaar
    com.ranfdev.DistroShelf
    com.github.tchx84.Flatseal
    org.videolan.VLC
    org.avidemux.Avidemux
    org.gimp.GIMP
    ca.desrt.dconf-editor
    io.gitlab.adhami3310.Impression
    com.mattjakeman.ExtensionManager
    org.gnome.Boxes
    org.libreoffice.LibreOffice
)

# Installa una per una per evitare che un singolo errore blocchi l'intero setup
for app in "${APPS[@]}"; do
    flatpak install --system --noninteractive --or-update flathub "$app" || echo "Errore installazione: $app"
done

gtk4-update-icon-cache -f -t /var/lib/flatpak/exports/share/icons/hicolor 2>/dev/null || true
update-desktop-database /var/lib/flatpak/exports/share/applications 2>/dev/null || true
