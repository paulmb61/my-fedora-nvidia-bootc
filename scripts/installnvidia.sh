#!/usr/bin/env bash


set -oue pipefail

mkdir -p /var/tmp
chmod 1777 /var/tmp

##################################
# Repository setup
##################################
nvidia_repo='fedora-nvidia'

# --- Kernel target: UNICA fonte di verità, più nuovo installato ---
# `kernel` è un metapacchetto: con kernel multipli la query torna multilinea.
# `kernel-core` è il pacchetto che definisce l'ABI su cui si compila il kmod.
# NB: mai `uname -r` qui -> nel container è il kernel dell'host CI.
mapfile -t _kernels < <(rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' kernel-core 2>/dev/null | sort -V)
[[ ${#_kernels[@]} -gt 0 ]] || { echo "ERRORE: kernel-core non installato nell'immagine" >&2; exit 1; }

KERNEL_VERSION="${_kernels[-1]}"
[[ "$KERNEL_VERSION" == *.x86_64 ]] || { echo "ERRORE: arch inatteso in '$KERNEL_VERSION'" >&2; exit 1; }

# --- Parsing NVR: i separatori sono misti (- tra version/release, . tra release/arch) ---
KVER="${KERNEL_VERSION%%-*}"            # 7.3.11
_rest="${KERNEL_VERSION#*-}"            # 300.fc45.x86_64
KARCH="${_rest##*.}"                    # x86_64
KREL="${_rest%"$KARCH"}"; KREL="${KREL%.}"   # 300.fc45

[[ -n "$KVER" && -n "$KREL" && -n "$KARCH" ]] || {
    echo "ERRORE: parsing kernel fallito da '$KERNEL_VERSION'" \
         "(KVER='$KVER' KREL='$KREL' KARCH='$KARCH')" >&2
    exit 1
}

echo "Kernel target: ${KERNEL_VERSION}  (KVER=${KVER} KREL=${KREL} KARCH=${KARCH})"

curl -fLsS --retry 5 --retry-delay 2 \
    -o "/etc/yum.repos.d/${nvidia_repo}.repo" \
    "https://negativo17.org/repos/${nvidia_repo}.repo"

# Guardrail coerente con gli altri due download: deve essere un repo file, non HTML/404
head -1 "/etc/yum.repos.d/${nvidia_repo}.repo" | grep -q '^\[' || {
    echo "ERRORE: ${nvidia_repo}.repo non valido (HTML o 404 scaricato)" >&2
    head -3 "/etc/yum.repos.d/${nvidia_repo}.repo" >&2
    exit 1
}

dnf install -y --setopt=install_weak_deps=False akmods gcc-c++

cp /usr/sbin/akmodsbuild /usr/sbin/akmodsbuild.backup

# TODO remove this when fixed upstream
sed -i '/if \[\[ -w \/var \]\] ; then/,/fi/d' /usr/sbin/akmodsbuild

dnf install -y --setopt=install_weak_deps=False \
    --enable-repo="${nvidia_repo}" \
    nvidia-kmod-common nvidia-modprobe

echo "Installing kmod..."
akmods --force --kernels "${KERNEL_VERSION}" --kmod "nvidia"

mv /usr/sbin/akmodsbuild.backup /usr/sbin/akmodsbuild

##################################
# Verifica moduli akmods
##################################
MODDIR="/usr/lib/modules/${KERNEL_VERSION}"

# Trova un modulo a qualunque estensione (.ko / .ko.xz / .ko.zst / .ko.gz)
# e in qualunque cartella (extra/, updates/, kernel/drivers/video/, ...)
find_kmod() {
    local n p
    for n in "$1" "${1//-/_}" "${1//_/-}"; do
        p=$(find "${MODDIR}" -type f \
                \( -name "${n}.ko" -o -name "${n}.ko.xz" \
                   -o -name "${n}.ko.zst" -o -name "${n}.ko.gz" \) \
                -print -quit 2>/dev/null) || p=""
        if [ -n "$p" ]; then
            printf '%s\n' "$p"
            return 0
        fi
    done
    return 1
}

REQUIRED_MODS="nvidia nvidia_modeset nvidia_uvm nvidia_drm"
OPTIONAL_MODS="nvidia_peermem"

MODPATHS=()
for m in $REQUIRED_MODS; do
    if ! p=$(find_kmod "$m"); then
        echo "ERRORE: modulo OBBLIGATORIO '$m' non trovato in ${MODDIR}" >&2
        echo "--- contenuto di ${MODDIR}/extra ---" >&2
        ls -R "${MODDIR}/extra" 2>&1 >&2 || true
        echo "--- log di build akmods ---" >&2
        cat /var/cache/akmods/nvidia/*.failed.log 2>/dev/null >&2 || true
        exit 1
    fi
    MODPATHS+=("$p")
done

for m in $OPTIONAL_MODS; do
    if p=$(find_kmod "$m"); then
        MODPATHS+=("$p")
        echo "Modulo opzionale presente: $m -> $p"
    else
        echo "ATTENZIONE: modulo opzionale '$m' assente, proseguo senza" >&2
    fi
done

echo "--- moduli nvidia per ${KERNEL_VERSION} ---"
printf '  %s\n' "${MODPATHS[@]}"

# License info: informativa, non deve bloccare la build
modinfo -l "${MODPATHS[@]}"

chmod +x ./signmodules.sh
./signmodules.sh "nvidia"

##################################
# Extra packages
##################################
nvidia_packages_list=(\
    'nvidia-driver-selinux' \
    'nvidia-driver' \
    'nvidia-persistenced' \
    'nvidia-settings' \
    'nvidia-driver-cuda' \
    'nvidia-container-toolkit' \
    'libnvidia-fbc' \
    'libva-nvidia-driver' \
)

curl -fLsS --retry 5 --retry-delay 2 \
    "https://nvidia.github.io/libnvidia-container/stable/rpm/nvidia-container-toolkit.repo" \
    -o /etc/yum.repos.d/nvidia-container-toolkit.repo

# Verifica: il file deve iniziare con un'intestazione di repo, non con HTML
head -1 /etc/yum.repos.d/nvidia-container-toolkit.repo | grep -q '^\[' || {
    echo "ERRORE: nvidia-container-toolkit.repo non valido"
    exit 1
}

sed -i 's/^gpgcheck=0/gpgcheck=1/' /etc/yum.repos.d/nvidia-container-toolkit.repo

if ! [ -f /etc/pki/tls/certs/ca-bundle.crt ]; then
    ln /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem /etc/pki/tls/certs/ca-bundle.crt
fi

dnf -y --setopt=install_weak_deps=False install \
    --enable-repo='nvidia-container-toolkit' \
    --enable-repo="${nvidia_repo}" \
    "${nvidia_packages_list[@]}"

kmod_name=$(rpm -qa "kmod-nvidia-${KERNEL_VERSION}" 2>/dev/null | head -1)

if [[ -z "$kmod_name" ]]; then
    echo "ERRORE: nessun kmod-nvidia per il kernel target ${KERNEL_VERSION}"
    echo "kmod-nvidia effettivamente installati:"
    rpm -qa | grep -E '^kmod-nvidia-' | sort
    exit 1
fi

kmod_version=$(rpm -q --qf '%{VERSION}' "$kmod_name")
negativo_version=$(rpm -q --qf '%{VERSION}' nvidia-modprobe 2>/dev/null || true)

echo "kmod pacchetto:     ${kmod_name}"
echo "kmod_version:       ${kmod_version:-<vuoto>}"
echo "negativo_version:   ${negativo_version:-<vuoto>}"

if [[ -z "$kmod_version" || -z "$negativo_version" ]]; then
    echo "ERRORE: impossibile determinare le versioni"
    exit 1
fi

if [[ "$kmod_version" != "$negativo_version" ]]; then
    echo "ERRORE: version mismatch tra ${kmod_name} (${kmod_version}) e nvidia-modprobe (${negativo_version})"
    exit 1
fi

echo "OK: versioni allineate a ${kmod_version}"

##################################
# SELinux policy
##################################
if ! rpm -q nvidia-driver-selinux >/dev/null 2>&1; then
    echo "ERRORE: nvidia-driver-selinux non installato, policy SELinux NVIDIA assente" >&2
    exit 1
fi

echo "--- files di nvidia-driver-selinux ---"
rpm -ql nvidia-driver-selinux

# Verifica DETERMINISTICA: il file .pp deve esserci nell'immagine.
# Questo vale sempre, in build e a runtime.
PP_PATH=$(rpm -ql nvidia-driver-selinux | grep -E '/selinux/packages/.*nvidia.*\.pp(\.(bz2|gz|xz))?$' | head -1)
if [[ -z "$PP_PATH" ]]; then
    echo "ERRORE: nvidia-driver-selinux installato ma senza file .pp" >&2
    rpm -ql nvidia-driver-selinux >&2
    exit 1
fi
echo "Policy file: ${PP_PATH}"

# Info sul modulo caricato: in build lo store potrebbe non essere popolato.
# Qui è solo informativo, NON è un gate.
echo "--- moduli SELinux attivi (nvidia) ---"
semodule -l 2>/dev/null | grep -i nvidia \
    || echo "NOTA: modulo non visibile nello store di build (normale in container), verificato sul file .pp"

semodule -B 2>/dev/null || echo "NOTA: semodule -B non eseguibile in build, saltato"

##################################
# Cleanup
##################################
dnf -y remove akmod-nvidia akmods kernel-devel kernel-headers

rm -f /etc/yum.repos.d/nvidia-container-toolkit.repo
rm -f "/etc/yum.repos.d/${nvidia_repo}.repo"
