#!/usr/bin/env bash
# RTSS@Work 2026 demo: take a clean host to a working booth host (docs/setup.md).
#
# Two hosts, one script; each step installs one thing, checks it first, and is
# skipped when its check passes:
#
#   orin    AGX Orin, JetPack 6.2 (L4T R36, arm64): Autoware 2.1.0 + 1.5.0, rmw_zenohd
#           :7447, the island gateway (serial), takeover nodes, RViz, the MR-CANHUBK344
#           tooling (pyocd flash, ttyUSB0 link, Zephyr).
#   laptop  Ubuntu 22.04 x86_64 + NVIDIA GPU: CARLA 1.0 + 0.9.16, scensim (scenario side,
#           Cyclone domain 9), acb_bridge + acb_agent (rmw_zenoh domain 10 against the
#           Orin's router), the chase view.
#
#   ./setup.sh laptop             install every missing step (run on the laptop FIRST)
#   ./setup.sh orin               install every missing step (then on the Orin)
#   ./setup.sh orin --check       report only: each step ok/missing + link/ssh/display/board
#                                 (exit 0 = all set, 1 = something missing)
#   ./setup.sh orin --list        the steps for that host, in order
#   ./setup.sh orin rust ros      run only these steps (when missing)
#   ./setup.sh orin --force host-ws    run named steps even if their check passes
#
# The host argument must match the CPU (aarch64 = orin, x86_64 = laptop); without it
# the CPU decides. Older forms still work: ./setup.sh (= --check), --run, --role.
# sudo is asked for when a step needs it. A step that only applies after a reboot
# (groups, rtprio, desktop, orin-power) says so; reboot once after the first full run.
# AUTOWARE_VERSION=1.5.0|2.1.0 narrows the Autoware steps to one release (default both).
# nano-ros and scensim are NOT vendored: they are cloned to ~/nano-ros, ~/scensim and
# ~/scensim-carla10 (fixes go to PRs there).
set -euo pipefail

REPO="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
ISLAND="$REPO/third-party/safety-island"

# ---- pins ---------------------------------------------------------------------
ROS_DISTRO=humble
# Autoware: both releases, side by side in /opt/autoware/<ver> (2.1.0 the platform, 1.5.0
# the fallback, BOOTH_PROFILE=legacy; 1.5.0 also serves its packaged models, RViz theme and
# the scensim builds on both hosts). AUTOWARE_VERSION=<ver> narrows the per-release steps
# (autoware, host-ws, autoware-engines) to one.
AUTOWARE_VERSIONS="${AUTOWARE_VERSION:-1.5.0 2.1.0}"
# aw_pins <ver>: the localrepo deb and the package of one release.
aw_pins() {
  case "$1" in
    1.5.0)
      AUTOWARE_LOCALREPO_URL=https://github.com/NEWSLabNTU/autoware-localrepo/releases/download/1.5.0-2
      AUTOWARE_DEB_AMD64=autoware-localrepo-1-5-0_1.5.0-2ubuntu2204_all.deb
      AUTOWARE_SHA_AMD64=f8e2d1d2f43d7a7186b7fbcd391b473783d1ef9cd131a12bfea898255d450acb
      AUTOWARE_DEB_ARM64=autoware-localrepo-1-5-0_1.5.0-2jetpack62_all.deb
      AUTOWARE_SHA_ARM64=e3187ca5a7e175aaabd239b5056d7ec1fb6eba92f6c232f8be67ee9958a6a064 ;;
    2.1.0)
      AUTOWARE_LOCALREPO_URL=https://github.com/NEWSLabNTU/autoware-localrepo/releases/download/2.1.0-humble-2
      AUTOWARE_DEB_AMD64=autoware-localrepo-2-1-0_2.1.0-2ubuntu2204_all.deb
      AUTOWARE_SHA_AMD64=d795d6385adbadb808d9a17f1a0952baed338f874d24a3eb08e17fd83811e8ba
      AUTOWARE_DEB_ARM64=autoware-localrepo-2-1-0_2.1.0-2jetpack62_all.deb
      AUTOWARE_SHA_ARM64=5843118688cebc18d61819db089e0844c4a3ff4a093140ae52b7a750fbe38630 ;;
    *) echo "setup: AUTOWARE_VERSION is 1.5.0 or 2.1.0, not $1" >&2; exit 1 ;;
  esac
  AUTOWARE_PREFIX=/opt/autoware/$1
  AUTOWARE_PKG=autoware-full-${1//./-}
}
for v in $AUTOWARE_VERSIONS; do aw_pins "$v"; done
# just l3 host-ws's overlay for a release (just/common.just L3_HOST_WS)
host_ws_dir() { if [ "$1" = 1.5.0 ]; then echo build/l3-host-ws; else echo "build/l3-host-ws-$1"; fi; }
# rmw_zenoh_cpp + zenoh_cpp_vendor: 0.1.11 from ROS main, held. It bundles
# zenohc 1.10.1, the same zenoh as nano-ros's zenoh-pico (protocol 0x09), and
# carries the 0.1.10 wakeup fix (ros2/rmw_zenoh#1032). Build dates differ by arch.
RMW_ZENOH_VERSION=0.1.11
SCENSIM_REPO=https://github.com/NEWSLabNTU/scensim.git
SCENSIM_REF="${SCENSIM_REF:-v0.2.1}"
SCENSIM_DIR="${SCENSIM_DIR:-$HOME/scensim}"
NANO_ROS_REPO=https://github.com/NEWSLabNTU/nano-ros.git
NANO_ROS_DIR="${NANO_ROS_DIR:-$HOME/nano-ros}"
CARLA_URL=https://carla-releases.s3.us-east-005.backblazeb2.com/Linux/CARLA_0.9.16.tar.gz
CARLA_SIZE=8346095504
CARLA_SHA256=09e3ebb28df17962f0c997e66f4b914ad5ea6f1d6a6dbbf13c9f87eb38346d57  # a lab download, size = server Content-Length; CARLA publishes none
CARLA_DIR="${CARLA_DIR:-$HOME/carla-0.9.16}"
# CARLA 1.0 (UE 5.8; the CARLA 1.0 + Autoware 2.1.0 demo, BOOTH_PROFILE=carla10) beside
# 0.9.16: the server and the AdditionalMaps pack (Town01_Opt), CARLA's own release links.
# Sizes = server Content-Length; sha256 of a lab download (CARLA publishes none).
CARLA10_DIR="${CARLA10_DIR:-$HOME/carla-1.0}"
CARLA10_URL=https://downloads.carlasim.com/Linux/CARLA_1.0.tar.gz
CARLA10_SIZE=14097432298
CARLA10_SHA256=01581e8c6ef48b10094ed564129c74028ba65c10f7cd048da78d8e022881be0c
CARLA10_MAPS_URL=https://downloads.carlasim.com/Linux/AdditionalMaps_1.0.tar.gz
CARLA10_MAPS_SIZE=6830970279
CARLA10_MAPS_SHA256=5ecf56da4652c664aa9fc2a0bdd21ee0bcb931a84d4f7175559af36234ae55a4
# scensim for CARLA 1.0 on the laptop: main (the Orin's scensim-main ref), its CARLA crates
# built with carla-10, in ~/scensim-carla10 beside the booth's ~/scensim (v0.2.1, 0.9.16).
SCENSIM10_DIR="${SCENSIM10_DIR:-$HOME/scensim-carla10}"
SCENSIM10_REF="${SCENSIM10_REF:-3294cddc}"
# main needs colcon-cargo-ros2 >= 0.5.5 (its issue 187), v0.2.1's tree builds with the 0.5.4 in
# ~/.local: 0.5.5 goes to a user base of its own, used only for this tree's builds.
SCENSIM10_PYBASE="$HOME/.local-scensim-carla10"
# The direct Ethernet link between the two hosts: a NetworkManager connection "rtss",
# static, no gateway. The Orin's port is eno1; the laptop's is its one wired NIC
# (LINK_IFACE overrides either).
LAPTOP_IP=192.168.71.1
ORIN_IP=192.168.71.2
LINK_NET=192.168.71.0/24
LINK_CON=rtss
# How the Orin reaches the laptop (booth.sh: BOOTH_LAPTOP, the same default).
LAPTOP_SSH="${BOOTH_LAPTOP:-user@$LAPTOP_IP}"
LAPTOP_REPO="${BOOTH_LAPTOP_REPO:-2026-rtss-work-demo}"   # relative to the laptop's home

# ---- helpers ------------------------------------------------------------------
c_ok=$'\e[32m'; c_no=$'\e[33m'; c_err=$'\e[31m'; c_off=$'\e[0m'
[ -t 1 ] || { c_ok=; c_no=; c_err=; c_off=; }
say()  { printf '%s\n' "$*"; }
die()  { printf '%ssetup: %s%s\n' "$c_err" "$*" "$c_off" >&2; exit 1; }
SUDO=sudo; [ "$(id -u)" -eq 0 ] && SUDO=
have() { command -v "$1" >/dev/null 2>&1; }
pkg_ok() { dpkg-query -W -f '${Status}' "$1" 2>/dev/null | grep -qE '^(install|hold) ok installed$'; }
apt_install() { $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$@"; }
export PATH="$HOME/.local/bin:$HOME/.cargo/bin:$PATH"

arch=$(uname -m)
case "$arch" in
  aarch64) ROLE=orin ;;
  x86_64)  ROLE=laptop ;;
  *) ROLE=unknown ;;
esac

# The version of <pkg> in apt that starts with <prefix>-.
apt_version() { apt-cache madison "$1" 2>/dev/null | awk -v p="$2-" 'index($3, p) == 1 {print $3; exit}'; }

# ---- steps --------------------------------------------------------------------
# libstdc++-12-dev: clang 14 (bindgen in carla-sys) picks the newest GCC (12,
# pulled in by CUDA) and finds no C++ headers without it ("'memory' file not found").
# Each step: STEP_<name>_roles, desc_<name>, check_<name>, run_<name>.
STEPS=()
step() { STEPS+=("$1"); eval "roles_${1//-/_}='$2'"; eval "desc_${1//-/_}=\"\$3\""; }

# Steps that only apply after a reboot or a new login add themselves here when they run;
# the driver then accepts their check failing until then.
REBOOT_PENDING=()

step link "orin laptop" "the direct Ethernet link: NM connection '$LINK_CON', static ($LAPTOP_IP laptop / $ORIN_IP Orin), no gateway"
link_ip() { if [ "$ROLE" = laptop ]; then echo "$LAPTOP_IP"; else echo "$ORIN_IP"; fi; }
link_iface() {
  [ -z "${LINK_IFACE:-}" ] || { echo "$LINK_IFACE"; return; }
  [ "$ROLE" = orin ] && { echo eno1; return; }
  local ifs; ifs=$(nmcli -t -f DEVICE,TYPE device 2>/dev/null | awk -F: '$2 == "ethernet" {print $1}')
  [ "$(echo "$ifs" | grep -c .)" = 1 ] || die "link: wired NICs '${ifs//$'\n'/ }': pick one with LINK_IFACE=<dev>"
  echo "$ifs"
}
check_link() {
  [ "$(nmcli -g ipv4.method con show "$LINK_CON" 2>/dev/null)" = manual ] &&
  [ "$(nmcli -g ipv4.addresses con show "$LINK_CON" 2>/dev/null)" = "$(link_ip)/24" ]
}
run_link() {
  have nmcli || die "link: no nmcli (NetworkManager); give $(link_ip)/24 to the link port by hand"
  local ifc; ifc=$(link_iface)
  if nmcli -g connection.id con show "$LINK_CON" >/dev/null 2>&1; then
    $SUDO nmcli con modify "$LINK_CON" connection.interface-name "$ifc" ipv4.method manual ipv4.addresses "$(link_ip)/24" \
      ipv4.gateway "" ipv4.never-default yes connection.autoconnect yes
  else
    $SUDO nmcli con add type ethernet con-name "$LINK_CON" ifname "$ifc" ipv4.method manual ipv4.addresses "$(link_ip)/24" \
      ipv4.never-default yes ipv6.method ignore connection.autoconnect yes
  fi
  $SUDO nmcli con up "$LINK_CON" >/dev/null 2>&1 || say "  $ifc: no carrier yet; '$LINK_CON' comes up when the cable is in"
}

# The laptop's extras: the chase view's python modules (just carla view uses apt's, the
# system python3.10) and sshd (the Orin drives the laptop over ssh).
step apt-base "orin laptop" "apt: git curl aria2 python3-venv/pip/serial/yaml parallel chrony build tools; laptop: + pygame/numpy/zmq, openssh-server"
APT_BASE=(git curl aria2 jq rsync iperf3 python3-venv python3-pip python3-serial python3-yaml parallel chrony build-essential cmake libclang-dev libstdc++-12-dev)
APT_LAPTOP=(python3-pygame python3-numpy python3-zmq openssh-server)
apt_base_pkgs() { echo "${APT_BASE[@]}"; [ "$ROLE" != laptop ] || echo "${APT_LAPTOP[@]}"; }
check_apt_base() {
  for p in $(apt_base_pkgs); do pkg_ok "$p" || return 1; done
  [ "$ROLE" != laptop ] || systemctl is-enabled --quiet ssh
}
run_apt_base() {
  $SUDO apt-get update -qq; apt_install $(apt_base_pkgs)
  [ "$ROLE" != laptop ] || $SUDO systemctl enable --now ssh
}

# JetPack's CUDA + TensorRT: Autoware's GPU nodes, and the prebuilt engines (autoware-engines)
# load only on the TensorRT they were built with (10.3.0.30, JetPack 6.2's).
TRT_VERSION=10.3.0.30
step jetpack "orin" "JetPack 6.2 runtime: L4T R36, CUDA 12.6, TensorRT $TRT_VERSION (apt nvidia-jetpack)"
check_jetpack() {
  grep -q '^# R36 ' /etc/nv_tegra_release 2>/dev/null && [ -x /usr/local/cuda/bin/nvcc ] &&
  dpkg-query -W -f '${Version}' libnvinfer10 2>/dev/null | grep -q "^$TRT_VERSION-"
}
run_jetpack() {
  grep -q '^# R36 ' /etc/nv_tegra_release 2>/dev/null || die "jetpack: not L4T R36 ($(head -1 /etc/nv_tegra_release 2>/dev/null)): flash JetPack 6.2 (SDK Manager)"
  $SUDO apt-get update -qq; apt_install nvidia-jetpack
  dpkg-query -W -f '${Version}' libnvinfer10 2>/dev/null | grep -q "^$TRT_VERSION-" ||
    die "jetpack: TensorRT $(dpkg-query -W -f '${Version}' libnvinfer10 2>/dev/null), not $TRT_VERSION: the release engines will not load (tools/models/build-engines.sh builds this host's own)"
}

# MAXN: the power mode the booth's timings were measured in.
step orin-power "orin" "nvpmodel MAXN (mode 0; may apply only after a reboot)"
check_orin_power() { nvpmodel -q 2>/dev/null | grep -q 'NV Power Mode: MAXN'; }
run_orin_power() {
  # nvpmodel asks to reboot when the mode needs one: answer no, reboot later
  echo no | $SUDO nvpmodel -m 0 || true
  check_orin_power || { REBOOT_PENDING+=(orin-power); say "  MAXN applies after a reboot"; }
}

# RViz (Orin) and the chase view (laptop) run on display :1 = the desktop user's Xorg
# session under GDM (the greeter holds :0); a Wayland session has no :1 they can open.
step desktop "orin laptop" "GDM on Xorg (WaylandEnable=false): the desktop session is X display :1 (RViz / chase view)"
GDM_CONF=/etc/gdm3/custom.conf
check_desktop() { [ ! -f $GDM_CONF ] || grep -qE '^[[:space:]]*WaylandEnable[[:space:]]*=[[:space:]]*false' $GDM_CONF; }
run_desktop() {
  if grep -qE '^[#[:space:]]*WaylandEnable[[:space:]]*=' $GDM_CONF; then
    $SUDO sed -i -E 's/^[#[:space:]]*WaylandEnable[[:space:]]*=.*/WaylandEnable=false/' $GDM_CONF
  else
    $SUDO sed -i '/^\[daemon\]/a WaylandEnable=false' $GDM_CONF
  fi
  say "  applies at the next login (reboot); then log in on the desktop: that session is :1"
}

# CARLA (0.9.16: Vulkan; 1.0: UE 5, Vulkan) renders offscreen on the NVIDIA card. The driver
# itself is the operator's choice (docs/setup.md): this step installs the Vulkan loader and
# checks the driver's ICD.
step nvidia "laptop" "NVIDIA driver loaded (nvidia-smi) + Vulkan loader and NVIDIA ICD (CARLA)"
check_nvidia() {
  nvidia-smi -L >/dev/null 2>&1 && pkg_ok libvulkan1 && pkg_ok vulkan-tools &&
  nvidia_icd
}
nvidia_icd() { [ -f /usr/share/vulkan/icd.d/nvidia_icd.json ] || [ -f /etc/vulkan/icd.d/nvidia_icd.json ]; }
run_nvidia() {
  pkg_ok libvulkan1 && pkg_ok vulkan-tools || { $SUDO apt-get update -qq; apt_install libvulkan1 vulkan-tools; }
  nvidia-smi -L >/dev/null 2>&1 || die "nvidia: no NVIDIA driver loaded: install one (sudo ubuntu-drivers install, or apt install nvidia-driver-<ver>; booth tested on 595), reboot, run again"
  nvidia_icd ||
    die "nvidia: no NVIDIA Vulkan ICD: install libnvidia-gl-<driver ver> (it comes with nvidia-driver-<ver>)"
}

step rust "orin laptop" "rustup + stable cargo (nros CLI, scensim)"
check_rust() { have rustup && have cargo; }
run_rust() { curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y; }

step tools "orin laptop" "uv and just in ~/.local/bin (pip --user / uv tool)"
# just outside /snap: the recipes run under `env -i` with a PATH that has no /snap/bin.
check_tools() { have uv && [ -x "$HOME/.local/bin/just" ]; }
run_tools() {
  have uv || python3 -m pip install --user -q uv
  [ -x "$HOME/.local/bin/just" ] || uv tool install rust-just
}

# GitHub CLI from GitHub's apt repo (jammy's gh 2.4 has no `release download --clobber`),
# logged in: the engine releases (autoware-engines) belong to this repo, which is private.
step gh "orin" "GitHub CLI (cli.github.com apt repo), logged in (gh auth login): the engine releases"
gh_new() { have gh && gh release download --help 2>&1 | grep -q -- --clobber; }
check_gh() { gh_new && gh auth status >/dev/null 2>&1; }
run_gh() {
  if ! gh_new; then
    curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg | $SUDO dd of=/usr/share/keyrings/githubcli-archive-keyring.gpg status=none
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
      | $SUDO tee /etc/apt/sources.list.d/github-cli.list >/dev/null
    $SUDO apt-get update -qq; apt_install gh
  fi
  gh auth status >/dev/null 2>&1 && return
  [ -t 0 ] || die "gh: not logged in: run gh auth login (an account with read access to $ENGINES_REPO)"
  gh auth login -h github.com -p https
}

# The Orin drives the laptop over ssh without a password (booth.sh; scensim-orin's map copy).
# The key is made here; putting it on the laptop is the operator's (ssh-copy-id, once).
step ssh-laptop "orin" "passwordless ssh to the laptop ($LAPTOP_SSH): a key here, ssh-copy-id by hand"
check_ssh_laptop() { ssh -o BatchMode=yes -o ConnectTimeout=5 "$LAPTOP_SSH" true 2>/dev/null; }
run_ssh_laptop() {
  [ -f "$HOME/.ssh/id_ed25519" ] || [ -f "$HOME/.ssh/id_rsa" ] || ssh-keygen -q -t ed25519 -N '' -f "$HOME/.ssh/id_ed25519"
  check_ssh_laptop && return
  die "ssh-laptop: the laptop does not take this key yet. Run once (asks the laptop password, accepts its host key):
    ssh-copy-id $LAPTOP_SSH
then ./setup.sh orin again"
}

step ros "orin laptop" "ROS 2 Humble base + colcon + rosdep (apt, packages.ros.org)"
check_ros() { [ -f /opt/ros/$ROS_DISTRO/setup.bash ] && pkg_ok python3-colcon-common-extensions && pkg_ok python3-rosdep; }
run_ros() {
  if [ ! -f /etc/apt/sources.list.d/ros2.list ] && ! ls /etc/apt/sources.list.d/ | grep -q ros2; then
    $SUDO curl -sSL https://raw.githubusercontent.com/ros/rosdistro/master/ros.key -o /usr/share/keyrings/ros-archive-keyring.gpg
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/ros-archive-keyring.gpg] http://packages.ros.org/ros2/ubuntu $(. /etc/os-release && echo "$UBUNTU_CODENAME") main" \
      | $SUDO tee /etc/apt/sources.list.d/ros2.list >/dev/null
  fi
  $SUDO apt-get update -qq
  apt_install ros-$ROS_DISTRO-ros-base python3-colcon-common-extensions python3-rosdep
  [ -f /etc/ros/rosdep/sources.list.d/20-default.list ] || $SUDO rosdep init
  rosdep update
}

step autoware "orin laptop" "Autoware $AUTOWARE_VERSIONS side by side in /opt/autoware/<ver>, from the NEWSLabNTU localrepo debs (amd64 / JetPack 6.2)"
check_autoware() { local v; for v in $AUTOWARE_VERSIONS; do [ -f /opt/autoware/$v/setup.bash ] || return 1; done; }
run_autoware() {
  local v
  for v in $AUTOWARE_VERSIONS; do
    [ -f /opt/autoware/$v/setup.bash ] && continue
    aw_pins "$v"; say "  Autoware $v"; autoware_one
  done
}
autoware_one() {
  local deb sha
  if [ "$arch" = aarch64 ]; then deb=$AUTOWARE_DEB_ARM64; sha=$AUTOWARE_SHA_ARM64; else deb=$AUTOWARE_DEB_AMD64; sha=$AUTOWARE_SHA_AMD64; fi
  local dir="$HOME/.cache/rtss-setup"; mkdir -p "$dir"
  if ! echo "$sha  $dir/$deb" | sha256sum -c --status 2>/dev/null; then
    aria2c -x 10 -s 10 -k 1M --checksum=sha-256="$sha" --dir="$dir" --out="$deb" "$AUTOWARE_LOCALREPO_URL/$deb"
  fi
  $SUDO apt-get update -qq
  apt_install "$dir/$deb"
  if [ -f /usr/share/autoware/setup-prerequisites.sh ]; then
    local nv=--no-nvidia
    # JetPack's nvcc is in /usr/local/cuda/bin, not on PATH
    { { have nvcc || [ -x /usr/local/cuda/bin/nvcc ]; } && ls /usr/lib/*-linux-gnu/libnvinfer.so* >/dev/null 2>&1; } || nv=--all-nvidia
    yes | $SUDO /usr/share/autoware/setup-prerequisites.sh --no-ros "$nv"
  fi
  $SUDO apt-get update -qq
  apt_install $AUTOWARE_PKG
}

step rmw-zenoh "orin laptop" "rmw_zenoh_cpp + zenoh_cpp_vendor $RMW_ZENOH_VERSION, apt-mark hold"
RMW_PKGS=(ros-$ROS_DISTRO-rmw-zenoh-cpp ros-$ROS_DISTRO-zenoh-cpp-vendor)
check_rmw_zenoh() {
  for p in "${RMW_PKGS[@]}"; do
    pkg_ok "$p" || return 1
    dpkg-query -W -f '${Version}' "$p" | grep -q "^$RMW_ZENOH_VERSION-" || return 1
    apt-mark showhold | grep -x "$p" >/dev/null || return 1
  done
}
run_rmw_zenoh() {
  $SUDO apt-get update -qq
  local args=() v p
  for p in "${RMW_PKGS[@]}"; do
    v=$(apt_version "$p" "$RMW_ZENOH_VERSION") || true
    [ -n "$v" ] || die "$p $RMW_ZENOH_VERSION is not in apt (apt-cache madison $p)"
    args+=("$p=$v")
  done
  $SUDO apt-mark unhold "${RMW_PKGS[@]}" >/dev/null 2>&1 || true
  apt_install --allow-downgrades "${args[@]}"
  $SUDO apt-mark hold "${RMW_PKGS[@]}"
}

step groups "orin laptop" "user in dialout (Orin: FTDI link) and docker (if docker is installed)"
want_groups() { local g=(); [ "$ROLE" = orin ] && g+=(dialout); getent group docker >/dev/null && g+=(docker); echo "${g[@]}"; }
check_groups() { for g in $(want_groups); do id -nG "$USER" | tr ' ' '\n' | grep -x "$g" >/dev/null || return 1; done; }
run_groups() {
  for g in $(want_groups); do $SUDO usermod -aG "$g" "$USER"; done
  say "  groups added; they apply after you log out and back in"
}

step chrony "orin laptop" "time sync on the link: laptop serves $LINK_NET, Orin follows $LAPTOP_IP"
CHRONY_CONF=/etc/chrony/conf.d/rtss-demo.conf
chrony_text() {
  if [ "$ROLE" = laptop ]; then printf 'allow %s\nlocal stratum 10\n' "$LINK_NET"
  else printf 'server %s iburst prefer\n' "$LAPTOP_IP"; fi
}
check_chrony() { [ "$(cat $CHRONY_CONF 2>/dev/null)" = "$(chrony_text)" ]; }
run_chrony() {
  $SUDO mkdir -p /etc/chrony/conf.d
  grep -q '^confdir /etc/chrony/conf.d' /etc/chrony/chrony.conf || echo 'confdir /etc/chrony/conf.d' | $SUDO tee -a /etc/chrony/chrony.conf >/dev/null
  chrony_text | $SUDO tee $CHRONY_CONF >/dev/null
  $SUDO systemctl restart chrony
}

step udev-mculink "orin" "udev: MCU-LINK (1fc9) usb + hidraw world-rw, for pyocd"
UDEV_RULE=/etc/udev/rules.d/50-cmsis-dap.rules
udev_text() {
  cat <<'EOF'
SUBSYSTEM=="usb", ATTR{idVendor}=="1fc9", MODE="0666", TAG+="uaccess"
KERNEL=="hidraw*", ATTRS{idVendor}=="1fc9", MODE="0666", TAG+="uaccess"
EOF
}
check_udev_mculink() { [ "$(cat $UDEV_RULE 2>/dev/null)" = "$(udev_text)" ]; }
run_udev_mculink() {
  udev_text | $SUDO tee $UDEV_RULE >/dev/null
  $SUDO udevadm control --reload-rules && $SUDO udevadm trigger
}

step island "orin" "the safety-island submodule checked out"
check_island() { [ -f "$ISLAND/justfile" ]; }
run_island() { git -C "$REPO" submodule update --init third-party/safety-island; }

# The nano-ros commit the island pins (nros-toolchain.toml); empty on an island
# that still vendors nano-ros as a submodule.
nros_rev() { sed -n 's/^rev *= *"\([0-9a-f]*\)".*/\1/p' "$ISLAND/nros-toolchain.toml" 2>/dev/null | head -1; }
step nros-cli "orin" "nros CLI at the island's pinned nano-ros rev, ~/nano-ros clone, ~/.local/bin/nros"
check_nros_cli() {
  local rev; rev=$(nros_rev); [ -n "$rev" ] || return 0
  [ -x "$HOME/.local/bin/nros" ] && [ "$(readlink -f "$HOME/.local/bin/nros")" = "$(readlink -f "$NANO_ROS_DIR-${rev:0:10}/packages/cli/target/release/nros")" ]
}
run_nros_cli() {
  local rev; rev=$(nros_rev)
  [ -n "$rev" ] || { say "  island has no nros-toolchain.toml (vendors nano-ros): nothing to do"; return; }
  [ -d "$NANO_ROS_DIR/.git" ] || git clone "$NANO_ROS_REPO" "$NANO_ROS_DIR"
  local wt="$NANO_ROS_DIR-${rev:0:10}"
  if [ ! -d "$wt" ]; then
    git -C "$NANO_ROS_DIR" cat-file -e "$rev^{commit}" 2>/dev/null || git -C "$NANO_ROS_DIR" fetch origin
    git -C "$NANO_ROS_DIR" worktree add --detach "$wt" "$rev"
  fi
  git -C "$wt" submodule update --init packages/cli/third-party/play_launch
  # bootstrap.sh builds the CLI and its launch resolver from one source stamp;
  # `just doctor` refuses a CLI whose stamp is stale.
  (cd "$wt" && scripts/bootstrap.sh --no-prompt)
  mkdir -p "$HOME/.local/bin"
  ln -sf "$wt/packages/cli/target/release/nros" "$HOME/.local/bin/nros"
  say "  nros: $(nros --version 2>/dev/null)"
}

# play_launch: the latest release on PyPI by default. The island's justfile
# (PLAY_LAUNCH_MIN) needs >= 0.36.0 and scensim >= 0.30.0, so the latest release
# satisfies both. To pin a version, set PLAY_LAUNCH_VERSION=X.Y.Z.
PLAY_LAUNCH_VERSION="${PLAY_LAUNCH_VERSION:-latest}"
# The version to install: PLAY_LAUNCH_VERSION itself, or PyPI's newest for "latest"
# (empty when PyPI cannot be reached).
play_launch_target() {
  if [ "$PLAY_LAUNCH_VERSION" != latest ]; then echo "$PLAY_LAUNCH_VERSION"; return; fi
  python3 -m pip index versions play_launch 2>/dev/null | sed -n 's/^play_launch (\(.*\))$/\1/p' | head -1
}
step play-launch "orin laptop" "play_launch $PLAY_LAUNCH_VERSION (pip --user, PyPI)"
check_play_launch() {
  local have want; have=$(play_launch --version 2>/dev/null | awk '{print $2}')
  [ -n "$have" ] || return 1
  want=$(play_launch_target)
  # Offline: an installed play_launch counts as current.
  [ -z "$want" ] || [ "$have" = "$want" ]
}
run_play_launch() {
  local want; want=$(play_launch_target)
  [ -n "$want" ] || die "play_launch: cannot reach PyPI to find the latest version (or set PLAY_LAUNCH_VERSION)"
  python3 -m pip install --user -q --upgrade "play_launch==$want"
}

# Autoware 2.1.0's fix overlay: scensim's four 1.5.0 fixes (pose_instability_detector's
# empty twist range, blind_spot right turns, NDT step reversal, localization_util pop_old)
# ported to universe 0.53.0 / core 1.10.0, on branches of the NEWSLabNTU forks.
# just carla ego-orin sources it on 2.1.0 (AW_FIX_OVERLAY, default ~/aw21-fixes/install).
AW21_FIXES="$HOME/aw21-fixes"
step autoware-fixes "orin" "Autoware 2.1.0 fix overlay in ~/aw21-fixes (4 packages from NEWSLabNTU forks, ~6 min build)"
check_autoware_fixes() {
  local p
  for p in pose_instability_detector ndt_scan_matcher localization_util behavior_velocity_blind_spot_module; do
    [ -f "$AW21_FIXES/install/lib/libautoware_$p.so" ] || return 1
  done
}
run_autoware_fixes() {
  [ -d /opt/autoware/2.1.0 ] || die "autoware-fixes: no /opt/autoware/2.1.0"
  local r b paths
  for r in "autoware_universe csb/rtss-fixes-0.53.0 /planning/behavior_velocity_planner/autoware_behavior_velocity_blind_spot_module/ /localization/autoware_pose_instability_detector/" \
           "autoware_core csb/rtss-fixes-1.10.0 /localization/autoware_ndt_scan_matcher/ /localization/autoware_localization_util/"; do
    set -- $r; local repo=$1 br=$2; shift 2
    if [ ! -d "$AW21_FIXES/src/$repo/.git" ]; then
      git clone -q --filter=blob:none --no-checkout -b "$br" "https://github.com/NEWSLabNTU/$repo.git" "$AW21_FIXES/src/$repo"
      git -C "$AW21_FIXES/src/$repo" sparse-checkout set --no-cone "$@"
      git -C "$AW21_FIXES/src/$repo" checkout -q "$br"
    else
      git -C "$AW21_FIXES/src/$repo" fetch -q origin "$br" && git -C "$AW21_FIXES/src/$repo" checkout -q "$br" \
        && git -C "$AW21_FIXES/src/$repo" merge -q --ff-only "origin/$br"
    fi
  done
  (cd "$AW21_FIXES" && env -i HOME="$HOME" USER="$USER" PATH=/usr/bin:/bin:$HOME/.local/bin bash -c \
    'source /opt/ros/humble/setup.bash && source /opt/autoware/2.1.0/setup.bash >/dev/null 2>&1 && \
     nice -n 10 colcon build --merge-install --base-paths src --cmake-args -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=OFF')
}

# Autoware's RViz look: /opt/autoware/1.5.0/theme holds a qt5ct.conf template whose
# `stylesheets=autoware_stylesheet_path` names autoware.qss, and autoware-env sets
# QT_QPA_PLATFORMTHEME=qt5ct; Autoware's ansible installs the template into
# ~/.config/qt5ct with the path filled in, plus the Roboto font it names.
AW_THEME=/opt/autoware/1.5.0/theme
QT5CT_CONF="$HOME/.config/qt5ct/qt5ct.conf"
AW_QSS="$HOME/.config/qt5ct/autoware.qss"  # autoware.qss with its icons_path filled in
step autoware-theme "orin" "Autoware's RViz theme: qt5ct + Roboto, ~/.config/qt5ct from $AW_THEME; wmctrl (the booth maximizes RViz)"
check_autoware_theme() {
  pkg_ok qt5ct && pkg_ok fonts-roboto && pkg_ok wmctrl && grep -qF "stylesheets=$AW_QSS" "$QT5CT_CONF" 2>/dev/null \
    && [ -f "$AW_QSS" ] && ! grep -q '/icons_path/' "$AW_QSS"
}
run_autoware_theme() {
  pkg_ok qt5ct && pkg_ok fonts-roboto && pkg_ok wmctrl || apt_install qt5ct fonts-roboto wmctrl
  mkdir -p "$(dirname "$QT5CT_CONF")"
  [ -f "$QT5CT_CONF" ] && ! grep -qF "$AW_QSS" "$QT5CT_CONF" && cp "$QT5CT_CONF" "$QT5CT_CONF.bak"
  sed "s|/icons_path/|$AW_THEME/autoware-rviz-icons/|g" "$AW_THEME/autoware.qss" > "$AW_QSS"
  sed "s|autoware_stylesheet_path|$AW_QSS|" "$AW_THEME/qt5ct.conf" > "$QT5CT_CONF"
}

# The booth runs takeover_demo under play_launch --sched, which applies the gate's
# SCHED_FIFO 20 through play_launch's RT helper. A file capability is bound to the
# binary's contents, so every play_launch install or upgrade needs this step again.
step play-launch-caps "orin" "CAP_SYS_NICE on play_launch's RT helper (the gate's SCHED_FIFO 20; again after each play_launch install)"
rt_helper() { echo "$(python3 -c 'import os, play_launch; print(os.path.dirname(play_launch.__file__))' 2>/dev/null)/dist/humble/bin/play_launch_rt_helper"; }
check_play_launch_caps() { /usr/sbin/getcap "$(rt_helper)" 2>/dev/null | grep -q cap_sys_nice; }
run_play_launch_caps() { PATH="$PATH:/usr/sbin:/sbin" play_launch setcap; }

step rtprio "orin" "rtprio 20 + unlimited memlock for $USER (the availability gate's SCHED_FIFO 20)"
RT_CONF=/etc/security/limits.d/rtss-demo.conf
rt_text() { printf '%s - rtprio 20\n%s - memlock unlimited\n' "$USER" "$USER"; }
check_rtprio() { [ "$(cat $RT_CONF 2>/dev/null)" = "$(rt_text)" ]; }
run_rtprio() { rt_text | $SUDO tee $RT_CONF >/dev/null; say "  applies after you log out and back in"; }

step board-venv "orin" "pyocd 0.44.0 + pyelftools 0.32 in the island's .venv-board (uv)"
check_board_venv() { "$ISLAND/.venv-board/bin/python" -c 'import pyocd, elftools; assert pyocd.__version__ == "0.44.0"' 2>/dev/null; }
run_board_venv() {
  rm -rf "$ISLAND/.venv-board"
  uv venv -q --system-site-packages --seed "$ISLAND/.venv-board"
  "$ISLAND/.venv-board/bin/python" -m pip install -q --disable-pip-version-check --ignore-installed "pyocd==0.44.0" "pyelftools==0.32"
}

# scripts/ienv.sh (the island's clean env) puts only ~/.nros/bin, ~/.cargo/bin
# and system dirs on PATH, so nros and pyocd are linked there too.
step nros-path "orin" "nros + pyocd linked into ~/.nros/bin (the island's ienv PATH)"
check_nros_path() { [ -x "$HOME/.nros/bin/nros" ] && [ -x "$HOME/.nros/bin/pyocd" ]; }
run_nros_path() {
  mkdir -p "$HOME/.nros/bin"
  ln -sf "$(readlink -f "$HOME/.local/bin/nros")" "$HOME/.nros/bin/nros"
  ln -sf "$ISLAND/.venv-board/bin/pyocd" "$HOME/.nros/bin/pyocd"
}

step zephyr "orin" "Zephyr 4.4 workspace + SDK + hal_nxp in ~/.nros (island: just board-setup, ~3 GB)"
check_zephyr() { [ -d "$HOME/.nros/workspaces/zephyr/4.4/modules/hal/nxp/.git" ] && [ -d "$HOME/.nros/workspaces/zephyr/4.4/zephyr" ]; }
run_zephyr() { "$ISLAND/scripts/ienv.sh" 'just board-setup'; }

step rclcpp-patch "orin" "patched librclcpp for the native ego (just carla rclcpp)"
check_rclcpp_patch() { [ -f "$REPO/build/l3-host-rclcpp/install/rclcpp/lib/librclcpp.so" ]; }
run_rclcpp_patch() { (cd "$REPO" && just carla rclcpp); }

step host-ws "orin laptop" "demo overlay + takeover_demo per Autoware release (just l3 host-ws; _carla-env needs it on both)"
# On the Orin (aarch64), a 2.1.0 overlay also needs the GPU NDT (just l3 cuda-ndt).
cuda_ndt_missing() { [ "$1" != 1.5.0 ] && [ "$(uname -m)" = aarch64 ] && [ ! -f "$REPO/third-party/cuda_ndt_matcher/install-$1/setup.bash" ]; }
check_host_ws() { local v; for v in $AUTOWARE_VERSIONS; do [ -f "$REPO/$(host_ws_dir $v)/install/setup.bash" ] && ! cuda_ndt_missing $v || return 1; done; }
run_host_ws() {
  local v
  for v in $AUTOWARE_VERSIONS; do
    [ -f "$REPO/$(host_ws_dir $v)/install/setup.bash" ] && ! cuda_ndt_missing $v && continue
    (cd "$REPO" && AUTOWARE_VERSION=$v just l3 host-ws)
  done
}

step scensim "laptop" "scensim $SCENSIM_REF at ~/scensim: just setup, build, download-maps"
check_scensim() { (cd "$REPO" && CARLA_VERSION=0.9.16 just carla check >/dev/null 2>&1) || \
  { [ -f "$SCENSIM_DIR/install/scensim_launch/share/scensim_launch/launch/carla.launch.xml" ] && [ -f "$SCENSIM_DIR/data/carla-autoware-bridge/Town01/lanelet2_map.osm" ]; }; }
run_scensim() {
  [ -d "$SCENSIM_DIR/.git" ] || git clone "$SCENSIM_REPO" "$SCENSIM_DIR"
  git -C "$SCENSIM_DIR" fetch --tags origin
  git -C "$SCENSIM_DIR" -c advice.detachedHead=false checkout "$SCENSIM_REF"
  git -C "$SCENSIM_DIR" submodule update --init --recursive
  # rosdep would install huggingface_hub with pip as root; a --user copy satisfies it.
  python3 -m pip install --user -q huggingface_hub
  (cd "$SCENSIM_DIR" && just setup && just build && just download-maps)
}

# The Orin runs only the Autoware half of scensim's ego (just carla ego-orin): the
# profile and vehicle packages, scensim's Autoware fix overlay, and a copy of the
# laptop's Town01 map. acb_bridge and the CARLA crates have no arm64 build.
# Built over Autoware 1.5.0 whatever AUTOWARE_VERSION says: the profile packages are launch
# files and scripts and serve 2.1.0 too (autoware_release:=2.1.0; just carla ego-orin then
# sources only their local_setup.bash), and scensim's fix overlay exists for 1.5.0 only.
# CARLA 1.0's body has its own Autoware vehicle model, tesla_model3_carla_1_0 (scensim
# after v0.2.1): its packages are added when the checkout has them.
SCENSIM_ORIN_PKGS=(autoware_sim_profile sim_vehicle_spec tesla_model3_launch tesla_model3_description tesla_model3_sensor_kit_launch tesla_model3_sensor_kit_description)
SCENSIM_MAP="data/carla-autoware-bridge/Town01"
step scensim-orin "orin" "scensim $SCENSIM_REF Autoware-profile packages + fix overlay + Town01 map (rsync from $LAPTOP_IP)"
check_scensim_orin() {
  [ -f "$SCENSIM_DIR/install/autoware_sim_profile/share/autoware_sim_profile/launch/autoware.launch.xml" ] &&
  [ -f "$SCENSIM_DIR/$SCENSIM_MAP/lanelet2_map.osm" ] && [ -f "$SCENSIM_DIR/$SCENSIM_MAP/pointcloud_map.pcd" ] &&
  [ -f "$SCENSIM_DIR/third_party/autoware_overlay/install/setup.bash" ]
}
run_scensim_orin() {
  [ -d "$SCENSIM_DIR/.git" ] || git clone "$SCENSIM_REPO" "$SCENSIM_DIR"
  git -C "$SCENSIM_DIR" fetch --tags origin
  git -C "$SCENSIM_DIR" -c advice.detachedHead=false checkout "$SCENSIM_REF"
  git -C "$SCENSIM_DIR" submodule update --init --recursive
  (cd "$SCENSIM_DIR" && env -i HOME="$HOME" USER="$USER" PATH=/usr/bin:/bin:$HOME/.cargo/bin:$HOME/.local/bin bash -c \
    "source /opt/ros/$ROS_DISTRO/setup.bash && source /opt/autoware/1.5.0/setup.bash >/dev/null 2>&1 && \
     CMAKE_POLICY_VERSION_MINIMUM=3.5 colcon build --base-paths src --symlink-install \
       --packages-select ${SCENSIM_ORIN_PKGS[*]} \$(grep -rhoE '<name>tesla_model3_carla_1_0_[a-z]+</name>' --include=package.xml src 2>/dev/null | sed 's/<[^>]*>//g' | sort -u) \
       --cmake-args -DBUILD_TESTING=OFF")
  (cd "$SCENSIM_DIR" && just build-autoware-overlay)
  mkdir -p "$SCENSIM_DIR/$SCENSIM_MAP"
  rsync -aL "$LAPTOP_SSH:scensim/$SCENSIM_MAP/" "$SCENSIM_DIR/$SCENSIM_MAP/" ||
    die "scensim-orin: no Town01 map from $LAPTOP_SSH:scensim/$SCENSIM_MAP (run ./setup.sh laptop there first)"
}

# The CARLA 1.0 + Autoware 2.1.0 demo (booth.sh BOOTH_PROFILE=carla10) needs scensim after
# v0.2.1 on the Orin too: CARLA 1.0's vehicle model (tesla_model3_carla_1_0) and the profile,
# in ~/scensim-main beside the booth's ~/scensim. Same build as scensim-orin, another dir/ref.
SCENSIM_MAIN_DIR="$HOME/scensim-carla10" SCENSIM_MAIN_REF="${SCENSIM_MAIN_REF:-3294cddc}"
step scensim-main "orin" "scensim $SCENSIM_MAIN_REF in ~/scensim-carla10 (CARLA 1.0's vehicle model; the default profile)"
check_scensim_main() {
  [ -f "$SCENSIM_MAIN_DIR/install/tesla_model3_carla_1_0_description/share/tesla_model3_carla_1_0_description/config/vehicle_info.param.yaml" ] &&
  SCENSIM_DIR="$SCENSIM_MAIN_DIR" check_scensim_orin
}
run_scensim_main() { SCENSIM_DIR="$SCENSIM_MAIN_DIR" SCENSIM_REF="$SCENSIM_MAIN_REF" run_scensim_orin; }

step autoware-data "orin" "~/autoware_data: Autoware 1.5.0's packaged models mirrored writable (TensorRT engines land there)"
check_autoware_data() { [ -d "$HOME/autoware_data/lidar_centerpoint" ]; }
run_autoware_data() { "$SCENSIM_DIR/install/autoware_sim_profile/lib/autoware_sim_profile/setup_autoware_data" /opt/autoware/1.5.0/data "$HOME/autoware_data"; }

# Prebuilt TensorRT engines (tools/models/build-engines.sh on this Orin: TensorRT 10.3.0.30,
# L4T R36.5), one GitHub release per Autoware version. A node loads an engine that exists
# next to its onnx instead of compiling one (minutes to hours). The release's MANIFEST says
# where each asset goes under data_path (column 5) and its sha256 (column 6). The models
# themselves come from the release's autoware-download-models.
ENGINES_REPO=NEWSLabNTU/2026-rtss-work-demo
# engines_vars <ver>: the release, its data_path and the download cache. data_path: 1.5.0
# ~/autoware_data (step autoware-data; just carla ego-orin's), 2.x ~/autoware_data/ml_models
# (the downloader's default); AUTOWARE_DATA overrides 2.x's, as for just carla ego-orin.
engines_vars() {
  ENGINES_TAG="engines-orin-jp62-aw$1"; AUTOWARE_PREFIX=/opt/autoware/$1
  if [ "$1" = 1.5.0 ]; then ENGINES_DATA="$HOME/autoware_data"
  else ENGINES_DATA="${AUTOWARE_DATA:-$HOME/autoware_data/ml_models}"; fi
  ENGINES_CACHE="$HOME/.cache/rtss-setup/$ENGINES_TAG"
}
step autoware-engines "orin" "models + prebuilt TensorRT engines per Autoware release (releases engines-orin-jp62-aw<ver>) in ~/autoware_data"
check_autoware_engines() { local v; for v in $AUTOWARE_VERSIONS; do engines_vars "$v"; engines_ok || return 1; done; }
engines_ok() {
  local m="$ENGINES_CACHE/MANIFEST" rel sum
  [ -f "$m" ] || return 1
  "$AUTOWARE_PREFIX/bin/autoware-download-models" --verify --dir "$ENGINES_DATA" >/dev/null 2>&1 || return 1
  while IFS=$'\t' read -r _ _ _ _ rel sum _; do
    [ "$(sha256sum "$ENGINES_DATA/$rel" 2>/dev/null | cut -d' ' -f1)" = "$sum" ] || return 1
  done < <(grep -v '^#' "$m")
}
run_autoware_engines() {
  check_gh || die "autoware-engines needs gh, logged in (./setup.sh orin gh)"
  local v
  for v in $AUTOWARE_VERSIONS; do
    engines_vars "$v"; engines_ok && continue
    say "  $ENGINES_TAG -> $ENGINES_DATA"; engines_one
  done
}
engines_one() {
  # The models: only if they don't verify yet, and from the installed autoware-data
  # tree when this release ships one (1.5.0: /opt/autoware/1.5.0/data, offline links).
  # A download replaces a model the mirror linked and deletes the engine beside it
  # (the downloader's stale-engine rule), so never download over a verified tree.
  local dl="$AUTOWARE_PREFIX/bin/autoware-download-models"
  if ! "$dl" --verify --dir "$ENGINES_DATA" >/dev/null 2>&1; then
    if [ -d "$AUTOWARE_PREFIX/data" ]; then "$dl" --dir "$ENGINES_DATA" --link-from "$AUTOWARE_PREFIX/data"
    else "$dl" --dir "$ENGINES_DATA"; fi
  fi
  mkdir -p "$ENGINES_CACHE"
  gh release download "$ENGINES_TAG" -R "$ENGINES_REPO" -D "$ENGINES_CACHE" --clobber
  (cd "$ENGINES_CACHE" && sha256sum -c --quiet SHA256SUMS) || die "$ENGINES_TAG: SHA256SUMS mismatch"
  local asset rel
  while IFS=$'\t' read -r _ _ _ asset rel _; do
    install -m 0644 -D "$ENGINES_CACHE/$asset" "$ENGINES_DATA/$rel"
  done < <(grep -v '^#' "$ENGINES_CACHE/MANIFEST")
}

# The planning sample map: just l3 _host (RViz) fetches it at start; fetched here so the
# booth's first start needs no internet.
step sample-map "orin" "Autoware's sample-map-planning in demo/map (demo/fetch-map.sh, 29 MB)"
check_sample_map() { [ -f "$REPO/demo/map/sample-map-planning/lanelet2_map.osm" ] && [ -f "$REPO/demo/map/sample-map-planning/pointcloud_map.pcd" ]; }
run_sample_map() { "$REPO/demo/fetch-map.sh"; }

step linger "orin laptop" "systemd user linger, so the booth's rtss-* units run without a desktop login"
check_linger() { loginctl show-user "$USER" -p Linger 2>/dev/null | grep -qx 'Linger=yes'; }
run_linger() { $SUDO loginctl enable-linger "$USER"; }

step carla "laptop" "CARLA 0.9.16 unpacked at $CARLA_DIR"
# The marker is written only after a full, verified unpack: a tar cut short
# still leaves CarlaUE4.sh behind.
# Plus the PythonAPI wheel for the system python3: scensim's carla_health.py imports
# `carla`, and without it carla_up.sh takes CARLA for down.
check_carla() { [ -x "$CARLA_DIR/CarlaUE4.sh" ] && [ -f "$CARLA_DIR/.rtss-complete" ] && python3 -c 'import carla' 2>/dev/null; }
run_carla() {
  [ -f "$CARLA_DIR/.rtss-complete" ] && { carla_wheel; return; }
  local dir="$HOME/.cache/rtss-setup" f=CARLA_0.9.16.tar.gz; mkdir -p "$dir"
  if [ "$(stat -c %s "$dir/$f" 2>/dev/null || echo 0)" != "$CARLA_SIZE" ]; then
    aria2c -x 10 -s 10 -k 1M -c --dir="$dir" --out="$f" "$CARLA_URL"
  fi
  [ "$(stat -c %s "$dir/$f")" = "$CARLA_SIZE" ] || die "$f is not $CARLA_SIZE bytes"
  [ -z "$CARLA_SHA256" ] || echo "$CARLA_SHA256  $dir/$f" | sha256sum -c --status || die "$f: sha256 mismatch"
  rm -rf "$CARLA_DIR.part"; mkdir -p "$CARLA_DIR.part"
  tar -xzf "$dir/$f" -C "$CARLA_DIR.part"
  [ ! -e "$CARLA_DIR" ] || mv "$CARLA_DIR" "$CARLA_DIR.old.$(date +%s)"
  mv "$CARLA_DIR.part" "$CARLA_DIR"
  echo "$CARLA_SHA256  $f" > "$CARLA_DIR/.rtss-complete"
  carla_wheel
}
carla_wheel() { python3 -c 'import carla' 2>/dev/null || python3 -m pip install --user -q "$CARLA_DIR"/PythonAPI/carla/dist/carla-0.9.16-cp310-cp310-manylinux_2_31_x86_64.whl; }

step carla10 "laptop" "CARLA 1.0 + the AdditionalMaps pack (Town01_Opt) at $CARLA10_DIR (~21 GB download, 22 GB)"
# The marker is written only after a full, verified unpack and the pack's install.
check_carla10() { [ -x "$CARLA10_DIR/CarlaUnreal.sh" ] && [ -f "$CARLA10_DIR/.rtss-complete" ] && \
  [ -f "$CARLA10_DIR/CarlaUnreal/Packs/AdditionalMaps/AdditionalMaps.uplugin" ]; }
fetch_checked() {  # <url> <file> <size> <sha256>: into ~/.cache/rtss-setup, resumed, verified
  local dir="$HOME/.cache/rtss-setup"; mkdir -p "$dir"
  [ "$(stat -c %s "$dir/$2" 2>/dev/null || echo 0)" = "$3" ] || aria2c -x 10 -s 10 -k 1M -c --dir="$dir" --out="$2" "$1"
  [ "$(stat -c %s "$dir/$2")" = "$3" ] || die "$2 is not $3 bytes"
  echo "$4  $dir/$2" | sha256sum -c --status || die "$2: sha256 mismatch"
}
run_carla10() {
  local dir="$HOME/.cache/rtss-setup"
  fetch_checked "$CARLA10_URL" CARLA_1.0.tar.gz "$CARLA10_SIZE" "$CARLA10_SHA256"
  fetch_checked "$CARLA10_MAPS_URL" AdditionalMaps_1.0.tar.gz "$CARLA10_MAPS_SIZE" "$CARLA10_MAPS_SHA256"
  rm -rf "$CARLA10_DIR.part"; mkdir -p "$CARLA10_DIR.part"
  # the tarball has one top directory, Carla-1.0-Linux-Shipping/
  tar -xzf "$dir/CARLA_1.0.tar.gz" -C "$CARLA10_DIR.part" --strip-components=1
  # CARLA's own pack tool: verifies the pack against its manifest, installs into CarlaUnreal/Packs/
  python3 "$CARLA10_DIR.part/Tools/carla_pack.py" install --server "$CARLA10_DIR.part" "$dir/AdditionalMaps_1.0.tar.gz"
  [ ! -e "$CARLA10_DIR" ] || mv "$CARLA10_DIR" "$CARLA10_DIR.old.$(date +%s)"
  mv "$CARLA10_DIR.part" "$CARLA10_DIR"
  echo "$CARLA10_SHA256  CARLA_1.0.tar.gz + $CARLA10_MAPS_SHA256  AdditionalMaps_1.0.tar.gz" > "$CARLA10_DIR/.rtss-complete"
}

step scensim-carla10 "laptop" "scensim $SCENSIM10_REF at $SCENSIM10_DIR, its CARLA crates built for CARLA 1.0 (carla-10)"
# After the `scensim` step (its `just setup` installed the dependencies; the Town01 maps are
# linked from there). Built: both CARLA binaries link libcarla_client 1.0.
scensim10_bin() { echo "$SCENSIM10_DIR/install/$1/lib/$1/$1"; }
check_scensim_carla10() {
  local b; for b in scensim_carla_world acb_bridge; do
    # grep -c reads to the end: grep -q would stop early, and strings' SIGPIPE fails the pipe (pipefail)
    [ -e "$(scensim10_bin $b)" ] && strings "$(readlink -f "$(scensim10_bin $b)")" | grep -c 'libcarla_client\.1\.0' >/dev/null || return 1
  done
  [ -f "$SCENSIM10_DIR/data/carla-autoware-bridge/Town01/lanelet2_map.osm" ]
}
run_scensim_carla10() {
  [ -d "$SCENSIM10_DIR/.git" ] || git clone "$SCENSIM_REPO" "$SCENSIM10_DIR"
  git -C "$SCENSIM10_DIR" fetch origin
  git -C "$SCENSIM10_DIR" -c advice.detachedHead=false checkout "$SCENSIM10_REF"
  git -C "$SCENSIM10_DIR" submodule update --init --recursive
  [ -e "$SCENSIM10_DIR/data/carla-autoware-bridge" ] || ln -s "$SCENSIM_DIR/data/carla-autoware-bridge" "$SCENSIM10_DIR/data/carla-autoware-bridge"
  PYTHONUSERBASE="$SCENSIM10_PYBASE" python3 -m pip install --user -q 'colcon-cargo-ros2>=0.5.5'
  ( cd "$SCENSIM10_DIR"
    export PYTHONUSERBASE="$SCENSIM10_PYBASE" PATH="$SCENSIM10_PYBASE/bin:$PATH"
    unset CARLA_DIR CARLA_VERSION
    just build      # every package, the CARLA crates with their default (0.9.16)
    # then the CARLA crates again for 1.0: acb_bridge needs Autoware's messages (tier4_*)
    set +u; source /opt/ros/$ROS_DISTRO/setup.bash; source /opt/autoware/1.5.0/setup.bash; set -u
    CMAKE_POLICY_VERSION_MINIMUM=3.5 colcon build --base-paths src --symlink-install \
      --packages-select scensim_carla_world acb_bridge carla_manual_control carla_pcd_gen \
      --cargo-args --profile dev-release --no-default-features --features carla-10 )
}

step carla10-view "laptop" "the CARLA 1.0 client venv for the chase view and the probe (build/carla-view-venv-1.0)"
check_carla10_view() { PYGAME_HIDE_SUPPORT_PROMPT=1 "$REPO/build/carla-view-venv-1.0/bin/python" -c 'import carla, pygame, numpy, zmq' 2>/dev/null; }
# just carla view makes it on first use; --help leaves before any CARLA connection
run_carla10_view() { (cd "$REPO" && CARLA_VERSION=1.0 just carla view --help >/dev/null); }

step carla-view "laptop" "the CARLA 0.9.16 client venv for the chase view (build/carla-view-venv; BOOTH_PROFILE=legacy)"
check_carla_view() { PYGAME_HIDE_SUPPORT_PROMPT=1 "$REPO/build/carla-view-venv/bin/python" -c 'import carla, pygame, numpy, zmq' 2>/dev/null; }
run_carla_view() { (cd "$REPO" && CARLA_VERSION=0.9.16 just carla view --help >/dev/null); }

# ---- driver -------------------------------------------------------------------
fn() { echo "${1}_${2//-/_}"; }
roles_of() { local v; v="roles_${1//-/_}"; echo "${!v}"; }
desc_of() { local v; v="desc_${1//-/_}"; echo "${!v}"; }
applies() { [[ " $(roles_of "$1") " == *" $ROLE "* ]]; }

# The live side of a booth host, beside the steps (--check): nothing a step can install.
runtime_checks() {
  local peer; peer=$([ "$ROLE" = orin ] && echo "$LAPTOP_IP" || echo "$ORIN_IP")
  note() { if eval "$2" >/dev/null 2>&1; then printf '  %sok%s       %s\n' "$c_ok" "$c_off" "$1"; else printf '  %sno%s       %-14s %s\n' "$c_no" "$c_off" "$1" "$3"; fi; }
  say "live (not installable; docs/setup.md):"
  note link "ping -c1 -W2 $peer" "no answer from $peer: the Ethernet cable, the other host up, its link step"
  note display "[ -S /tmp/.X11-unix/X1 ]" "no X display :1: log in on the desktop (Xorg session, after the desktop step and a reboot)"
  if [ "$ROLE" = orin ]; then
    note laptop-ssh check_ssh_laptop "no passwordless ssh to $LAPTOP_SSH (step ssh-laptop)"
    note laptop-repo "ssh -o BatchMode=yes -o ConnectTimeout=5 $LAPTOP_SSH '[ -f $LAPTOP_REPO/tools/booth/booth.sh ]'" \
      "no ~/$LAPTOP_REPO checkout on the laptop (clone it there, same commit as here)"
    note board-serial "[ -e /dev/ttyUSB0 ]" "no /dev/ttyUSB0: the FT232R lead on the board's P6 (docs/booth.md, Cables)"
    note board-probe "ls /dev/serial/by-id/ | grep -qi mcu-link || grep -qsl 1fc9 /sys/bus/usb/devices/*/idVendor" \
      "no MCU-LINK (1fc9) on USB: the probe lead on the board's P6"
  fi
}

host_arg=""; mode=""; force=0; sel=()
while [ $# -gt 0 ]; do
  case "$1" in
    orin|laptop) [ -z "$host_arg" ] && [ ${#sel[@]} = 0 ] || die "the host comes first: ./setup.sh $1 ..."; host_arg="$1" ;;
    --list) mode=list ;;
    --check|--status) mode=status ;;
    --run) mode=run ;;
    --force) mode=run; force=1 ;;
    --role) shift; ROLE="${1:-}" ;;
    -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d'; exit 0 ;;
    -*) die "unknown option $1 (--help)" ;;
    *) sel+=("$1") ;;
  esac
  shift
done
if [ -n "$host_arg" ]; then
  # the host argument names this machine: a mismatch is a wrong terminal, not an override
  [ "$host_arg" = "$ROLE" ] || die "this is $arch (role $ROLE), not the $host_arg: run ./setup.sh $host_arg on the $host_arg (--role overrides)"
  # ./setup.sh <host> [steps]: install; ./setup.sh alone: report
  [ -n "$mode" ] || mode=run
fi
[ -n "$mode" ] || mode=status
[ "$ROLE" = orin ] || [ "$ROLE" = laptop ] || die "role '$ROLE': pass --role orin|laptop"
for s in "${sel[@]}"; do [[ " ${STEPS[*]} " == *" $s "* ]] || die "no step '$s' (--list)"; done
[ $force = 0 ] || [ ${#sel[@]} -gt 0 ] || die "--force needs step names (--list)"
all=0; [ ${#sel[@]} -gt 0 ] || { sel=("${STEPS[@]}"); all=1; }

case $mode in
  list)
    for s in "${STEPS[@]}"; do
      [ -z "$host_arg" ] || applies "$s" || continue
      printf '%-17s %-12s %s\n' "$s" "$(roles_of "$s")" "$(desc_of "$s")"
    done ;;
  status)
    say "role: $ROLE ($arch)"; missing=0
    for s in "${sel[@]}"; do
      applies "$s" || continue
      if "$(fn check "$s")"; then printf '  %sok%s       %s\n' "$c_ok" "$c_off" "$s"
      else printf '  %smissing%s  %-17s %s\n' "$c_no" "$c_off" "$s" "$(desc_of "$s")"; missing=1; fi
    done
    [ $all = 0 ] || runtime_checks
    if [ $missing = 0 ]; then say "all set"; else say "run: ./setup.sh $ROLE"; exit 1; fi ;;
  run)
    say "role: $ROLE ($arch)"; ran=0
    for s in "${sel[@]}"; do
      applies "$s" || { [ $all = 0 ] && say "skip $s (not for $ROLE)"; continue; }
      if [ $force = 0 ] && "$(fn check "$s")"; then say "ok   $s"; continue; fi
      say "==== $s: $(desc_of "$s")"; ran=1
      "$(fn run "$s")"
      if ! "$(fn check "$s")"; then
        [[ " ${REBOOT_PENDING[*]} " == *" $s "* ]] || die "$s: ran, but its check still fails"
        say "pending $s (after a reboot)"; continue
      fi
      say "done $s"
    done
    say "setup done for the $ROLE.${REBOOT_PENDING[*]:+ After a reboot: ${REBOOT_PENDING[*]}.}"
    [ $ran = 0 ] || say "First run? Reboot (groups, rtprio, desktop apply at login), log in on the desktop, then: ./setup.sh $ROLE --check" ;;
esac
