FROM quay.io/fedora/fedora-silverblue:45

# 1. Personalizza os-release e imposta lingua, tastiera e fuso orario italiani
RUN sed -i 's/^PRETTY_NAME=.*/PRETTY_NAME="Silverblue Mod Nvidia (bootc)"/' /usr/lib/os-release && \
    dnf install -y glibc-langpack-it && \
    echo 'LANG="it_IT.UTF-8"' > /etc/locale.conf && \
    echo 'KEYMAP="it"' > /etc/vconsole.conf && \
    ln -sf /usr/share/zoneinfo/Europe/Rome /etc/localtime && \
    dnf clean all && rm -rf /var/cache/dnf/*

# 2. Copia i file di sistema, certificato MOK, kargs Nvidia e script Flatpak in /
RUN dnf install -y gnome-text-editor gnome-calculator loupe showtime && dnf clean all && rm -rf /var/cache/dnf/*

COPY rootfs/ /
RUN chmod +x /usr/local/bin/flatpak-setup.sh && \
    systemctl enable flatpak-setup.service && \
    systemctl mask rpm-ostreed-automatic.timer bootc-fetch-apply-updates.timer

# 3. Abilita Negativo17 (multimedia) e COPR LACT
RUN PROTO="https://" && \
    dnf config-manager addrepo --from-repofile="${PROTO}negativo17.org/repos/fedora-multimedia.repo" && \
    dnf copr enable -y ilyaz/LACT

# 4. Sostituisci i pacchetti multimedia (Mesa, VA-API, FFmpeg) con Negativo17
RUN dnf swap -y --from-repo=fedora-multimedia ffmpeg-free ffmpeg && \
    dnf swap -y --from-repo=fedora-multimedia libfdk-aac-free libfdk-aac || true && \
    dnf swap -y --from-repo=fedora-multimedia libavcodec-free libavcodec || true && \
    dnf swap -y OpenCL-ICD-Loader ocl-icd || true && \
    dnf install -y --repo=fedora-multimedia --allowerasing --skip-unavailable \
        libva mesa-dri-drivers mesa-filesystem mesa-libEGL mesa-libGL mesa-libgbm \
        mesa-va-drivers mesa-vulkan-drivers libheif intel-vaapi-driver \
        libva-intel-media-driver intel-gmmlib intel-mediasdk libva-utils \
        pipewire-libs-extra heif-pixbuf-loader ffmpeg-libs

# 5. Installa tutti i pacchetti RPM richiesti (senza amule)
RUN dnf install -y \
        --exclude=google-noto-sans-cjk-vf-fonts \
        --exclude=default-fonts-cjk-sans \
        --exclude=totem-video-thumbnailer \
        --exclude=gnome-software-rpm-ostree \
        libopenjph bootc fedora-repos-archive zstd sbsign \
        alsa-firmware apr apr-util distrobox ffmpegthumbnailer flatpak-spawn \
        fuse fzf grub2-tools-extra google-noto-sans-balinese-fonts \
        google-noto-sans-cjk-fonts google-noto-sans-javanese-fonts \
        google-noto-sans-sundanese-fonts htop just libcamera libcamera-tools \
        libcamera-gstreamer libcamera-ipa libimobiledevice-utils libratbag-ratbagd \
        lshw net-tools nvme-cli nvtop openssl \
        pam-u2f pam_yubico pamu2fcfg pipewire-plugin-libcamera powerstat \
        smartmontools squashfs-tools symlinks tcpdump tmux \
        traceroute usbmuxd vim wireguard-tools wl-clipboard xhost \
        xorg-x11-xauth yubikey-manager openssh-askpass gvfs-fuse gvfs-smb \
        gvfs-nfs gvfs-mtp adw-gtk3-theme ibus-unikey ibus-mozc \
        lact gparted gnome-tweaks yaru-theme jq unzip

# 6. Installa driver Nvidia + firma moduli kernel con MOK + configurazioni modprobe/dracut
COPY scripts/ /tmp/scripts/
RUN --mount=type=secret,id=mok_key,target=/tmp/certs/private_key.priv \
    PUBLIC_KEY_DER_PATH=/etc/pki/akmods/certs/akmods-blue-build.der \
    bash -c 'cd /tmp/scripts && ./installnvidia.sh' && \
    cp /usr/lib/modprobe.d/nvidia-modeset.conf /etc/modprobe.d/nvidia-modeset.conf && \
    printf '%s\n' \
        '# Nvidia drivers included in the initramfs.' \
        '# The image regenerates the initramfs at build time (step 9).' \
        'force_drivers+=" amdgpu nvidia nvidia_drm nvidia_modeset nvidia_uvm "' \
        '' \
        '# i915 (Intel) not present; nouveau is already blacklisted.' \
        'omit_drivers+=" i915 nouveau "' \
        > /usr/lib/dracut/dracut.conf.d/99-nvidia.conf && \
    grep -q 'force_drivers.*nvidia_uvm' /usr/lib/dracut/dracut.conf.d/99-nvidia.conf && \
    rm -rf /tmp/scripts

# 7. Rimuovi i pacchetti indesiderati e pulisci i repo temporanei
RUN dnf remove -y --noautoremove \
        gnome-software gnome-software-rpm-ostree firefox firefox-langpacks \
        totem-video-thumbnailer fedora-flathub-remote fedora-third-party \
        fedora-workstation-repositories && \
    rm -f /etc/yum.repos.d/fedora-multimedia.repo && \
    dnf clean all

# 8. Installa le estensioni GNOME (307=Dash to Dock, 5263=DING, 7535=Accent Icons) + permessi + schemi glib + CoreOS sulogin generator
RUN PROTO="https://" && \
    EXT_HOST="extensions.gnome.org" && \
    SHELL_VER=$(gnome-shell --version | awk '{print $3}' | cut -d. -f1) && \
    mkdir -p /usr/share/gnome-shell/extensions && \
    for EXT_ID in 307 5263 7535; do \
        INFO_JSON=$(curl -fsSL "${PROTO}${EXT_HOST}/extension-info/?pk=${EXT_ID}&shell_version=${SHELL_VER}") && \
        EXT_UUID=$(echo "$INFO_JSON" | jq -r '.uuid') && \
        DL_URL=$(echo "$INFO_JSON" | jq -r '.download_url') && \
        if [ -z "$DL_URL" ] || [ "$DL_URL" = "null" ]; then \
            INFO_JSON=$(curl -fsSL "${PROTO}${EXT_HOST}/extension-info/?pk=${EXT_ID}") && \
            DL_URL=$(echo "$INFO_JSON" | jq -r '.shell_version_map | to_entries | max_by(.key | tonumber) | .value.pk as $vpk | "/download-extension/\($EXT_UUID).shell-extension.zip?version_tag=\($vpk)"'); \
        fi && \
        curl -fsSL "${PROTO}${EXT_HOST}${DL_URL}" -o /tmp/ext.zip && \
        mkdir -p "/usr/share/gnome-shell/extensions/${EXT_UUID}" && \
        unzip -qo /tmp/ext.zip -d "/usr/share/gnome-shell/extensions/${EXT_UUID}" && \
        if [ -d "/usr/share/gnome-shell/extensions/${EXT_UUID}/schemas" ]; then \
            glib-compile-schemas "/usr/share/gnome-shell/extensions/${EXT_UUID}/schemas"; \
        fi && \
        chmod -R a+rX "/usr/share/gnome-shell/extensions/${EXT_UUID}" && \
        rm -f /tmp/ext.zip; \
    done && \
    chmod 755 /usr/share/gnome-shell/extensions/*ding*/app/adw-ding.js && \
    CSFG="/usr/lib/systemd/system-generators/coreos-sulogin-force-generator" && \
    GH_SUB="raw." && \
    GH_DOM="githubusercontent.com" && \
    curl -fsSLo "${CSFG}" "${PROTO}${GH_SUB}${GH_DOM}/coreos/fedora-coreos-config/refs/heads/stable/overlay.d/05core/usr/lib/systemd/system-generators/coreos-sulogin-force-generator" && \
    chmod +x "${CSFG}"

# 9. Rigenera initramfs
RUN set -e; \
    KVER=$(rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' kernel-core 2>/dev/null | sort -V | tail -1); \
    if [ -z "$KVER" ]; then echo "ERRORE: kernel-core non installato" >&2; exit 1; fi; \
    if [ ! -d "/usr/lib/modules/$KVER" ]; then echo "ERRORE: /usr/lib/modules/$KVER non esiste" >&2; exit 1; fi; \
    echo ">>> Initramfs per kernel: $KVER"; \
    DRACUT_NO_XATTR=1 dracut --no-hostonly --kver "$KVER" --reproducible --zstd -v --add ostree -f "/usr/lib/modules/$KVER/initramfs.img"; \
    lsinitrd "/usr/lib/modules/$KVER/initramfs.img" | grep -Eq 'nvidia.*\.ko' \
        || { echo "ERRORE: moduli nvidia NON presenti nell'initramfs di $KVER" >&2; exit 1; }; \
    echo ">>> OK: initramfs contiene i moduli nvidia"

# 9b. Diagnosi initramfs (temporaneo)
RUN KVER=$(rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' kernel-core 2>/dev/null | sort -V | tail -1); \
    IMG="/usr/lib/modules/${KVER}/initramfs.img"; \
    echo "===== DIAG 1: chi menziona /root nelle config dracut ====="; \
    grep -rns "/root" /etc/dracut.conf.d/ /usr/lib/dracut/dracut.conf.d/ 2>/dev/null | head -20; \
    echo "===== DIAG 2: config dracut presenti ====="; \
    ls -la /etc/dracut.conf.d/ 2>/dev/null; ls -la /usr/lib/dracut/dracut.conf.d/ 2>/dev/null; \
    echo "===== DIAG 3: /root DENTRO l'initramfs? ====="; \
    lsinitrd "${IMG}" 2>/dev/null | grep -E "^root(/|$)" | head -5; \
    echo "===== DIAG 4: moduli nvidia dentro l'initramfs ====="; \
    lsinitrd "${IMG}" 2>/dev/null | grep -E "nvidia.*\.ko"; \
    echo "===== DIAG 5: SELinux ====="; \
    semodule -l 2>/dev/null | grep -i nvidia; \
    echo "===== DIAG 6: chi richiede nvidia-driver-selinux ====="; \
    rpm -q --whatrequires nvidia-driver-selinux 2>/dev/null; \
    echo "===== FINE DIAG ====="

# 10. Verifica finale bootc
RUN bootc container lint
