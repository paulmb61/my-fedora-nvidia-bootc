#!/usr/bin/env bash

# Copyright 2025 Universal Blue
# Copyright 2025 The Secureblue Authors
# Copyright 2025 The BlueBuild Authors
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software distributed under the License is
# distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and limitations under the License.

set -oue pipefail

mkdir -p /var/tmp
chmod 1777 /var/tmp

##################################
# Repository setup
##################################
nvidia_repo='fedora-nvidia'

KERNEL_VERSION="$(rpm -q "kernel" --queryformat '%{VERSION}-%{RELEASE}.%{ARCH}')"
RELEASE="$(rpm -E '%fedora.%_arch')"

curl -fLsS --retry 5 -o "/etc/yum.repos.d/${nvidia_repo}.repo" "https://negativo17.org/repos/${nvidia_repo}.repo"

#################################
# Kernel module
#################################
KVER="$(rpm -q 'kernel' --queryformat '%{VERSION}')"
KREL="$(rpm -q 'kernel' --queryformat '%{RELEASE}')"
KARCH="$(rpm -q 'kernel' --queryformat '%{ARCH}')"

if ! dnf install -y --setopt=install_weak_deps=False "kernel-devel-matched-${KVER}"; then
    echo "kernel-devel-matched-${KVER} non trovato nei repo standard, scarico da Koji..."
    KOJI_HOST="kojipkgs.fedoraproject.org"
    KOJI_DIR="packages/kernel/${KVER}/${KREL}/${KARCH}"
    dnf install -y --setopt=install_weak_deps=False \
        "https://${KOJI_HOST}/${KOJI_DIR}/kernel-devel-${KVER}-${KREL}.${KARCH}.rpm" \
        "https://${KOJI_HOST}/${KOJI_DIR}/kernel-devel-matched-${KVER}-${KREL}.${KARCH}.rpm"
fi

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

# Depends on word splitting
# shellcheck disable=SC2086
modinfo /usr/lib/modules/${KERNEL_VERSION}/extra/nvidia/nvidia{,-drm,-modeset,-peermem,-uvm}.ko.xz > /dev/null || \
    (cat "/var/cache/akmods/nvidia/*.failed.log" && exit 1)

# View license information
# Depends on word splitting
# shellcheck disable=SC2086
modinfo -l /usr/lib/modules/${KERNEL_VERSION}/extra/nvidia/nvidia{,-drm,-modeset,-peermem,-uvm}.ko.xz

chmod +x ./signmodules.sh
./signmodules.sh "nvidia"

##################################
# Extra packages
##################################
nvidia_packages_list=(\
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

# akmods battezza il kmod con la versione del kernel NEL NOME:
#   kmod-nvidia-7.3.11-300.fc45.x86_64-620.85.02-3.fc45.x86_64
#   ^^^ nome ^^^^^^^^^^^^^^^^^^^^^^^  ^^^ versione ^^^ ^release^.^arch
# Quindi il glob è obbligatorio: non esiste un pacchetto "kmod-nvidia" semplice.
kmod_name=$(rpm -qa | grep -E '^kmod-nvidia-' | sort | head -1)

if [[ -z "$kmod_name" ]]; then
    echo "ERRORE: nessun pacchetto kmod-nvidia-* installato (akmods non ha prodotto il kmod?)"
    rpm -qa | grep -i nvidia | sort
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

curl -fLsS --retry 5 --retry-delay 2 \
    "https://raw.githubusercontent.com/NVIDIA/dgx-selinux/master/bin/RHEL9/nvidia-container.pp" \
    -o nvidia-container.pp

# Verifica: deve essere un file binario, non HTML
if head -c 200 nvidia-container.pp | grep -qi '<html\|<!doctype'; then
    echo "ERRORE: nvidia-container.pp non valido (HTML scaricato)"
    exit 1
fi

semodule -i nvidia-container.pp

##################################
# Cleanup
##################################
dnf -y remove akmod-nvidia akmods kernel-devel kernel-headers

rm -f nvidia-container.pp
rm -f /etc/yum.repos.d/nvidia-container-toolkit.repo
rm -f "/etc/yum.repos.d/${nvidia_repo}.repo"
