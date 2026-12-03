# Setting up the booth from clean machines

`setup.sh` takes each host from a clean OS to a working booth host. You run it once per
host: the **laptop first**, then the **Orin**. After that, `just booth up` on the Orin
starts the whole demo. The script is idempotent. Each step checks first and skips work
that is already done, so you can run it again after any failure.

## Interface

```sh
./setup.sh laptop                 # on the laptop: install every missing step
./setup.sh orin                   # on the Orin: install every missing step
./setup.sh <host> --check         # report only: each step ok/missing, plus the live checks
                                  #   (link, display :1, ssh to the laptop, board); exit 0 = all set
./setup.sh <host> --list          # the steps for that host, in run order
./setup.sh <host> <step>...       # run only these steps (when their check fails)
./setup.sh <host> --force <step>  # run a step even if its check passes
```

- `<host>` must match the machine: `orin` on aarch64, `laptop` on x86_64. On a mismatch the
  script stops (`--role` overrides).
- `AUTOWARE_VERSION=1.5.0` or `2.1.0` limits the per-release steps (`autoware`,
  `host-ws`, `autoware-engines`) to that one release. By default they install both.
- The script asks for sudo when a step needs it. Steps that clone or build run as your user.

## What the script cannot do (do these first)

| | laptop | Orin |
| --- | --- | --- |
| OS | Ubuntu 22.04 x86_64 desktop (GDM) | JetPack 6.2 (L4T R36.4/36.5) via SDK Manager, with the desktop (GDM) |
| storage | **≥ 150 GB free** in `$HOME` (about 100 GB installed, plus about 29 GB of CARLA tarballs in `~/.cache/rtss-setup`, which you can delete afterwards) | **≥ 60 GB free**; NVMe recommended (the 64 GB eMMC is too small) |
| GPU | NVIDIA, **≥ 8 GB** (tested: RTX 4070 Laptop, 8 GB). Install the driver yourself: `sudo ubuntu-drivers install` or `sudo apt install nvidia-driver-<ver>`, then reboot. Tested with 595.99. With Secure Boot on, enroll the MOK when asked. | part of JetPack |
| user | any name. The booth expects `user` (`BOOTH_LAPTOP=<user>@192.168.71.1` overrides) | any name |
| BIOS | turn off sleep and suspend on lid close or idle, so the booth stays up | none |
| GitHub | read access to `NEWSLabNTU/2026-rtss-work-demo` (a private repo) for the clone | the same; `gh auth login` (the `gh` step asks for it) for the engine releases |
| network | internet for setup (apt, GitHub, PyPI, CARLA's CDN) | internet for setup |
| cabling | direct Ethernet cable laptop to Orin (Orin port `eno1`) | NXP MR-CANHUBK344: power on **P27**; **P6 (DCD-LZ)** to the Orin, both leads: FT232R serial and MCU-LINK (docs/booth.md, Cables) |

The script sets up the link itself (a NetworkManager connection `rtss`: laptop
`192.168.71.1/24`, Orin `192.168.71.2/24`, no gateway). If the laptop has more than one wired
NIC, choose one with `LINK_IFACE=<dev> ./setup.sh laptop link`.

## Commands, in order

**1. Laptop** (in a desktop terminal; the clone must be in `~`):

```sh
sudo apt-get install -y git gh && gh auth login        # or any git credential for the private repo
gh repo clone NEWSLabNTU/2026-rtss-work-demo ~/2026-rtss-work-demo
cd ~/2026-rtss-work-demo
./setup.sh laptop          # stops at `nvidia` if no driver is loaded: install one, reboot, run again
sudo reboot                # groups, desktop (Xorg) apply at login
# log in on the desktop (this session is display :1), then:
./setup.sh laptop --check
```

**2. Orin** (after the laptop's `scensim` step: the Orin copies the Town01 map from it):

```sh
sudo apt-get install -y git gh && gh auth login
gh repo clone NEWSLabNTU/2026-rtss-work-demo ~/2026-rtss-work-demo
cd ~/2026-rtss-work-demo
./setup.sh orin            # stops at `ssh-laptop` once, with the command to run:
ssh-copy-id user@192.168.71.1     # asks for the laptop password once, then accepts its host key
./setup.sh orin            # continues from where it stopped
sudo reboot                # dialout, rtprio, desktop (Xorg), MAXN apply after it
# log in on the desktop (this session is display :1), then:
./setup.sh orin --check
just booth island-flash    # once: flash the safety island onto the board (asks first)
```

The script never puts keys on the other host. It only creates `~/.ssh/id_ed25519` on the Orin
when no key exists. Both checkouts must be at the same commit: the booth uses scenario paths
that exist in both.

## Durations and disk (rough, on a fast connection)

| host | longest steps | total |
| --- | --- | --- |
| laptop | `carla10` (21 GB download, 22 GB unpacked), `carla` (8.3 GB, 19 GB), `scensim` + `scensim-carla10` (two full scensim builds, about 24 GB each), `autoware` (two releases, plus CUDA/TensorRT from Autoware's prerequisites) | about 2 to 3 h, about 100 GB |
| Orin | `autoware` (two releases), `nros-cli` (Rust build), `zephyr` (about 3 GB), `scensim-orin` + `scensim-main`, `autoware-fixes` (about 6 min), `autoware-engines` (both engine releases, no TensorRT build) | about 1.5 to 2.5 h, about 40 GB |

These figures are estimates from the installed sizes on the booth hosts. They were not timed
on a clean install.

## Verify

```sh
./setup.sh laptop --check         # on the laptop: every step ok, link + display ok
./setup.sh orin --check           # on the Orin: every step ok, plus link, display :1,
                                  #   laptop-ssh, laptop-repo, board-serial, board-probe
just booth up                     # on the Orin: CARLA 1.0 + Autoware 2.1.0 + CenterPoint
just booth scenario               # act a (town01_island_takeover)
just booth down
BOOTH_PROFILE=legacy just booth up   # the fallback: CARLA 0.9.16 + Autoware 1.5.0
```

`just booth up` waits for each part. On a failure it prints the part's log tail
(`just booth logs <part>`). docs/booth.md lists the symptoms and their fixes.

## The display assumption

RViz (Orin) and the chase view (laptop) open X display `:1`. That display is the desktop
user's Xorg session under GDM, where the login screen holds `:0`. The `desktop` step sets
`WaylandEnable=false` so this session runs on Xorg. A person must log in on the desktop of
each host after every boot. With GDM **autologin**, the session can come up as `:0` instead.
The recipes read `VNC_DISPLAY` (RViz) and `VIEW_DISPLAY` (chase view), and they ignore
booth.sh's `BOOTH_DISPLAY_*`. The booth's units do not inherit your shell, so set the
variable in the user manager of that host:
`systemctl --user set-environment VNC_DISPLAY=:0` on the Orin, or
`systemctl --user set-environment VIEW_DISPLAY=:0` on the laptop.

## Steps (`./setup.sh <host> --list`)

Orin: link, apt-base, jetpack, orin-power, desktop, rust, tools, gh, ssh-laptop, ros,
autoware (1.5.0 + 2.1.0), rmw-zenoh, groups, chrony, udev-mculink, island, nros-cli,
play-launch, autoware-fixes, autoware-theme, play-launch-caps, rtprio, board-venv,
nros-path, zephyr, rclcpp-patch, host-ws (both releases), scensim-orin, scensim-main,
autoware-data, autoware-engines (both releases), sample-map, linger.

Laptop: link, apt-base (+ pygame/numpy/zmq, openssh-server), desktop, nvidia, rust, tools,
ros, autoware (1.5.0 + 2.1.0), rmw-zenoh, groups, chrony, play-launch, host-ws (both
releases), scensim, linger, carla, carla10, scensim-carla10, carla10-view, carla-view.
