#!/usr/bin/bash
set -euo pipefail

PROTO="https://"
FLATHUB_REPO="${PROTO}dl.flathub.org/repo/flathub.flatpakrepo"

flatpak remote-add --if-not-exists --system flathub "$FLATHUB_REPO"

flatpak install --system --noninteractive --or-update flathub \
    org.gnome.seahorse.Application \
    org.gnome.TextEditor \
    org.gnome.Calculator \
    org.gnome.Loupe \
    org.gnome.Showtime \
    org.gnome.Papers \
    org.mozilla.firefox \
    io.github.kolunmi.Bazaar \
    com.ranfdev.DistroShelf \
    com.github.tchx84.Flatseal \
    org.videolan.VLC \
    org.avidemux.Avidemux \
    org.gimp.GIMP \
    ca.desrt.dconf-editor \
    io.gitlab.adhami3310.Impression \
    com.mattjakeman.ExtensionManager \
    org.gnome.Boxes \
    org.libreoffice.LibreOffice

