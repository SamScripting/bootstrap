#version=DEVEL
# Fedora 43 KDE Plasma Desktop - Unattended Installation Kickstart
# Generated from live system on 2026-06-11
#
# This kickstart is baked into the installer ISO. To build:
#   mkksiso --ks unattend.ks Fedora-Everything-netinstall-x86_64-43.iso fedora43-kde.iso
#
# Before building: run build-iso.sh — it prompts for the fileshare credentials
# and the sam user password, then injects them before passing this file to mkksiso.

###############################################################################
# Installation source
###############################################################################

url --mirrorlist=https://mirrors.fedoraproject.org/mirrorlist?repo=fedora-$releasever&arch=$basearch
repo --name=updates --mirrorlist=https://mirrors.fedoraproject.org/mirrorlist?repo=updates-released-f$releasever&arch=$basearch

###############################################################################
# System settings
###############################################################################

lang en_US.UTF-8
keyboard --vckeymap=us --xlayouts=us
timezone America/Los_Angeles --utc
selinux --enforcing
firewall --enabled --service=ssh

###############################################################################
# Network
###############################################################################

network --bootproto=dhcp --hostname=fedora --onboot=yes --activate

###############################################################################
# Authentication
###############################################################################

# Root account locked - use sudo via sam
rootpw --lock

# Password hash is injected by build-iso.sh at build time.
user --name=sam --groups=wheel --iscrypted \
     --password=CHANGEME_HASH \
     --gecos="sam"

###############################################################################
# Bootloader (UEFI)
###############################################################################

bootloader --timeout=5

###############################################################################
# Disk partitioning
# Target disk is auto-detected in %pre and written to /tmp/disk-setup.ks.
# Layout:
#   - 600 MB  EFI (vfat)
#   - 2 GB    /boot (ext4)
#   - rest    btrfs with 'root' and 'home' subvolumes (zstd:1 compression)
#   - swap    via zram (no dedicated swap partition)
###############################################################################

%include /tmp/disk-setup.ks

###############################################################################
# Packages
###############################################################################

%packages

# KDE Plasma desktop environment
@^kde-desktop-environment

# Browser
chromium

# Dev / CLI tools
gh
git
nodejs
nodejs-npm
podman
podman-compose
podman-docker
rclone

# Filesystem tools
btrfs-progs

# zram swap
zram-generator-defaults

# RPM Fusion repos installed in %post via versioned URL

%end

###############################################################################
# Pre-install: detect target disk and write partition directives
###############################################################################

%pre --interpreter=/usr/bin/bash --log=/tmp/ks-pre.log

set -euo pipefail

DISK=$(lsblk -dpno NAME,TYPE | awk '$2=="disk" && $1 !~ /zram/ { print $1; exit }')
DISK_SHORT=$(basename "$DISK")

echo "Detected target disk: $DISK_SHORT" >> /tmp/ks-pre.log

cat > /tmp/disk-setup.ks << EOF
ignoredisk --only-use=${DISK_SHORT}
clearpart --all --initlabel --drives=${DISK_SHORT}

part /boot/efi --fstype=efi --size=600 --fsoptions="umask=0077,shortname=winnt" --ondisk=${DISK_SHORT}
part /boot     --fstype=ext4 --size=2048 --ondisk=${DISK_SHORT}
part btrfs.01  --fstype=btrfs --grow --ondisk=${DISK_SHORT}

btrfs none  --label=fedora btrfs.01
btrfs /     --subvol --name=root --mountoptions="compress=zstd:1" LABEL=fedora
btrfs /home --subvol --name=home --mountoptions="compress=zstd:1" LABEL=fedora
EOF

%end

###############################################################################
# Post-install (inside chroot)
###############################################################################

%post --log=/var/log/ks-post.log

set -euo pipefail

# ---------------------------------------------------------------------------
# RPM Fusion repos
# ---------------------------------------------------------------------------
dnf install -y \
    https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-$(rpm -E %fedora).noarch.rpm \
    https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-$(rpm -E %fedora).noarch.rpm

# ---------------------------------------------------------------------------
# RPM Fusion multimedia packages / video codecs
# ---------------------------------------------------------------------------
dnf swap -y ffmpeg-free ffmpeg --allowerasing
dnf update -y @multimedia --setopt="install_weak_deps=False" --exclude=PackageKit-gstreamer-plugin
dnf groupupdate -y sound-and-video

# ---------------------------------------------------------------------------
# Hardware acceleration (VA-API / Vulkan / mesa freeworld)
# ---------------------------------------------------------------------------
dnf install -y ffmpeg-libs libva libva-utils
dnf install -y mesa-vulkan-drivers vulkan-loader mesa-libGLU

GPU_VENDOR=$(lspci 2>/dev/null | grep -iE 'VGA|3D|Display' | grep -ioE 'AMD|NVIDIA|Intel' | head -1 | tr '[:upper:]' '[:lower:]')
echo "Detected GPU vendor: ${GPU_VENDOR:-unknown}" | tee -a /var/log/ks-post.log

case "$GPU_VENDOR" in
    amd)
        dnf swap -y mesa-va-drivers mesa-va-drivers-freeworld
        dnf swap -y mesa-vdpau-drivers mesa-vdpau-drivers-freeworld
        ;;
    intel)
        dnf swap -y mesa-va-drivers mesa-va-drivers-freeworld
        dnf swap -y mesa-vdpau-drivers mesa-vdpau-drivers-freeworld
        # intel-media-driver covers 5th Gen (Broadwell)+; swap for libva-intel-driver on older hardware
        dnf install -y intel-media-driver
        ;;
    nvidia)
        dnf install -y libva-nvidia-driver
        dnf install -y \
            kernel-devel kernel-headers gcc make dkms acpid \
            libglvnd-glx libglvnd-opengl libglvnd-devel pkgconfig
        # RTX 4000+ GPUs use the open kernel module
        GPU_MODEL=$(lspci 2>/dev/null | grep -iE 'VGA|3D|Display' | grep -i nvidia | head -1)
        if echo "$GPU_MODEL" | grep -iqE 'RTX\s+4[0-9]{3}'; then
            sh -c 'echo "%_with_kmod_nvidia_open 1" > /etc/rpm/macros.nvidia-kmod'
        fi
        dnf install -y akmod-nvidia xorg-x11-drv-nvidia-cuda
        ;;
    *)
        echo "No discrete GPU detected or running in VM — skipping driver-specific HW accel packages" | tee -a /var/log/ks-post.log
        ;;
esac

# ---------------------------------------------------------------------------
# Firefox video fix (H.264 via Cisco OpenH264)
# ---------------------------------------------------------------------------
dnf install -y openh264 gstreamer1-plugin-openh264 mozilla-openh264
dnf config-manager --set-enabled fedora-cisco-openh264

# ---------------------------------------------------------------------------
# Docker CE
# ---------------------------------------------------------------------------
curl -fsSL https://download.docker.com/linux/fedora/docker-ce.repo \
    -o /etc/yum.repos.d/docker-ce.repo

dnf install -y \
    docker-ce \
    docker-ce-cli \
    containerd.io \
    docker-buildx-plugin \
    docker-compose-plugin

usermod -aG docker sam
systemctl enable docker.service

# ---------------------------------------------------------------------------
# Visual Studio Code
# ---------------------------------------------------------------------------
rpm --import https://packages.microsoft.com/keys/microsoft.asc

cat > /etc/yum.repos.d/vscode.repo << 'REPO'
[code]
name=Visual Studio Code
baseurl=https://packages.microsoft.com/yumrepos/vscode
enabled=1
gpgcheck=1
gpgkey=https://packages.microsoft.com/keys/microsoft.asc
REPO

dnf install -y code

for ext in \
    anthropic.claude-code \
    github.github-vscode-theme \
    google.geminicodeassist \
    mermaidchart.vscode-mermaid-chart \
    ms-python.debugpy \
    ms-python.python \
    ms-python.vscode-pylance \
    ms-python.vscode-python-envs \
    ms-vscode.powershell \
    redhat.vscode-yaml; do
    sudo -u sam code --install-extension "$ext"
done

# ---------------------------------------------------------------------------
# PowerShell
# ---------------------------------------------------------------------------
cat > /etc/yum.repos.d/microsoft.repo << 'REPO'
[packages-microsoft-com-prod]
name=Microsoft Production
baseurl=https://packages.microsoft.com/rhel/7/prod/
enabled=1
gpgcheck=1
repo_gpgcheck=1
gpgkey=https://packages.microsoft.com/keys/microsoft.asc
sslverify=1
REPO

dnf install -y powershell

# ---------------------------------------------------------------------------
# Claude Code and Gemini CLI (via npm)
# ---------------------------------------------------------------------------
npm install -g @anthropic-ai/claude-code
npm install -g @google/gemini-cli

# ---------------------------------------------------------------------------
# Flatpak: replace limited Fedora remote with full Flathub
# ---------------------------------------------------------------------------
flatpak remote-delete --force fedora 2>/dev/null || true
flatpak remote-add --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo

# ---------------------------------------------------------------------------
# AppImage support
# ---------------------------------------------------------------------------
dnf install -y fuse fuse-libs
flatpak install -y flathub it.mijorus.gearlever

# ---------------------------------------------------------------------------
# Backup files from https://github.com/SamScripting/linux-backup
# ---------------------------------------------------------------------------
git clone https://github.com/SamScripting/linux-backup.git /home/sam/backup
chown -R sam:sam /home/sam/backup

# SSH directory
mkdir -p /home/sam/.ssh
chmod 700 /home/sam/.ssh
chown sam:sam /home/sam/.ssh

# SSH keys from files.lipson.io
# Credentials are injected by build-iso.sh at build time.
KS_USER="CHANGEME"
KS_PASS="CHANGEME"
KS_BASE="https://${KS_USER}:${KS_PASS}@files.lipson.io"

for key in fedora fedora.pub github github.pub opnbackup opnbackup.pub; do
    curl -fsSL "${KS_BASE}/${key}" -o "/home/sam/.ssh/${key}"
done

chmod 600 /home/sam/.ssh/fedora /home/sam/.ssh/github /home/sam/.ssh/opnbackup
chmod 644 /home/sam/.ssh/fedora.pub /home/sam/.ssh/github.pub /home/sam/.ssh/opnbackup.pub
chown -R sam:sam /home/sam/.ssh

# SSH files must not be world-readable
chmod 600 /home/sam/backup/files/config
chmod 600 /home/sam/backup/files/known_hosts
chown sam:sam /home/sam/backup/files/config /home/sam/backup/files/known_hosts

# Symlinks: dotfiles, and SSH config
ln -sf /home/sam/backup/files/.bashrc      /home/sam/.bashrc
ln -sf /home/sam/backup/files/config       /home/sam/.ssh/config
ln -sf /home/sam/backup/files/known_hosts  /home/sam/.ssh/known_hosts

# Symlinks: config files 
for f in plasma-org.kde.plasma.desktop-appletsrc plasmashellrc kdeglobals kwinrc; do
    ln -sf /home/sam/backup/kde/$f /home/sam/.config/$f
done

# Symlinks: Logitech udev rule
ln -sf /home/sam/backup/udev-rules/logitech-receiver.rules /etc/udev/rules.d/logitech-receiver.rules
udevadm control --reload-rules

# ---------------------------------------------------------------------------
# Final update + cleanup
# ---------------------------------------------------------------------------
dnf update -y
dnf clean all
dnf autoremove -y

%end

###############################################################################
# Post-install (outside chroot) - Flatpak app installs
###############################################################################

%post --nochroot --log=/mnt/sysimage/var/log/ks-post-nochroot.log

flatpak install --noninteractive --system flathub org.telegram.desktop
flatpak install --noninteractive --system flathub us.zoom.Zoom

%end
