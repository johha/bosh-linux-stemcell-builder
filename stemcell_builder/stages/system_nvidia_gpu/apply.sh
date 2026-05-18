#!/usr/bin/env bash
set -e

base_dir=$(readlink -nf $(dirname $0)/../..)
source $base_dir/lib/prelude_apply.bash

# Versions — update these when building for a newer stemcell.
# 595 is the current NVIDIA data center *Production Branch* (595.84 as of 2026-07),
# the recommended stable branch for Tesla T4 (g4dn). Do NOT bump to 610 without
# reason: 610 is the *New Feature Branch* (shorter support, less battle-tested).
# See https://www.nvidia.com/en-us/drivers/unix/ for the current branch classification.
NVIDIA_DRIVER_VERSION="595"
CUDA_VERSION="12-9"
CUDA_KEYRING_VERSION="1.1-1"   # check https://developer.download.nvidia.com/compute/cuda/repos/ for updates

# Derive Ubuntu codename from the chroot (e.g. "noble" -> "ubuntu2404", "oracular" -> "ubuntu2410")
DISTRIB_RELEASE=$(grep DISTRIB_RELEASE $chroot/etc/lsb-release | cut -d= -f2 | tr -d '.')
CUDA_REPO="ubuntu${DISTRIB_RELEASE}"

# Determine the kernel version already present in the chroot from the OS image build.
# linux-generic was installed by system_kernel; /lib/modules/<version> is already populated.
KERNEL_VERSION=$(ls $chroot/lib/modules | sort -V | tail -1)
if [ -z "${KERNEL_VERSION}" ]; then
  echo "ERROR: No kernel found in $chroot/lib/modules"
  ls $chroot/lib/modules
  exit 1
fi
echo "Target kernel version: ${KERNEL_VERSION}"

# Install matching kernel headers into the chroot for DKMS
run_in_chroot $chroot "
  DEBIAN_FRONTEND=noninteractive apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y linux-headers-${KERNEL_VERSION}
"

# Add NVIDIA CUDA APT repository using the cuda-keyring package (handles key rotation)
run_in_chroot $chroot "
  curl -fsSL https://developer.download.nvidia.com/compute/cuda/repos/${CUDA_REPO}/x86_64/cuda-keyring_${CUDA_KEYRING_VERSION}_all.deb -o /tmp/cuda-keyring.deb
  dpkg -i /tmp/cuda-keyring.deb
  rm /tmp/cuda-keyring.deb
"

# Add nvidia-container-toolkit APT repository
run_in_chroot $chroot "
  curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey \
    | gpg --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
"
cat > $chroot/etc/apt/sources.list.d/nvidia-container-toolkit.list <<'EOF'
deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://nvidia.github.io/libnvidia-container/stable/deb/amd64 /
EOF

# Update and install everything in a single run_in_chroot so apt cache is shared
run_in_chroot $chroot "
  DEBIAN_FRONTEND=noninteractive apt-get update
  DEBIAN_FRONTEND=noninteractive apt-get install -y \
    nvidia-headless-${NVIDIA_DRIVER_VERSION} \
    nvidia-utils-${NVIDIA_DRIVER_VERSION} \
    nvidia-dkms-${NVIDIA_DRIVER_VERSION} \
    cuda-libraries-${CUDA_VERSION} \
    cuda-minimal-build-${CUDA_VERSION} \
    nvidia-container-toolkit
"

# Generate CDI spec on first boot (hardware not present at build time)
mkdir -p $chroot/etc/cdi
cp "$(dirname "$0")/assets/nvidia-cdi-generate.service" "$chroot/lib/systemd/system/nvidia-cdi-generate.service"
run_in_chroot $chroot "systemctl enable nvidia-cdi-generate.service"

# Remove nvidia-persistenced user/group — created as a side effect of nvidia-headless
# but not needed on a BOSH stemcell (no persistence daemon) and would break the
# strict /etc/passwd and /etc/group assertions in the OS image spec.
run_in_chroot $chroot "
  userdel nvidia-persistenced 2>/dev/null || true
  groupdel nvidia-persistenced 2>/dev/null || true
"

# /sys is needed by DKMS to build the kernel module inside the chroot
mount --bind /sys "$chroot/sys"
add_on_exit "umount $chroot/sys"

# Build the NVIDIA kernel module via DKMS against the chroot kernel
run_in_chroot $chroot "
  echo \"Building NVIDIA DKMS module for kernel: ${KERNEL_VERSION}\"
  dkms autoinstall -k \"${KERNEL_VERSION}\"
"

# Rebuild initramfs so the nvidia module is present at boot
run_in_chroot $chroot "update-initramfs -u -k all"
