# shellcheck shell=bash disable=SC2034  # C_* and V_* are read by the scripts that source this file
# SPDX-License-Identifier: MIT
# Sourced by common.sh: which chip a card is, what this driver does for it, and the verdict for a pair of cards.
#
# Chip of a card: its PCI device id. NVIDIA gives each chip its own block of 0x80 device ids; the blocks below are
# taken from the PCI ID database (pci.ids, 2026-10-31: every display and 3D controller entry of 10de from 1e00 on falls
# in the block of its chip). When nvidia-smi answers, its "Product Architecture" must agree, otherwise the chip counts
# as unknown.
#
# Classes (C_CLASS of a card):
#   verified    a GA102 card with a passing integrity test on this driver (README, Which chips): RTX 3080 10 GB and
#               20 GB (10de:2206), RTX 3080 12 GB (220a), RTX 3080 Ti (2208), 3080 Ti 20GB (2205), RTX 3090 (2204),
#               RTX 3090 Ti (2203); P2P on by default
#   default     every other GA102 card: P2P on by default (the driver arms GA102 itself), but untested until reported
#   opt-in      Turing, other Ampere, Ada: the same driver route, armed only by RMDynBar1P2PEnable=1 for the card,
#               after the --integrity test passed (README, Opt-in)
#   stock       GeForce Blackwell (GB20x): NVIDIA's own driver already offers BAR1 P2P; this driver leaves it stock
#   datacenter  GA100, GH100, GB10x/GB11x/GB12x: not a target of this driver patch
CHIP_BLOCKS="1e00 TU102
1e80 TU104
1f00 TU106
1f80 TU117
2080 GA100
2180 TU116
2200 GA102
2300 GH100
2380 GH100
2400 GA103
2480 GA104
2500 GA106
2580 GA107
2680 AD102
2700 AD103
2780 AD104
2800 AD106
2880 AD107
2900 GB100
2980 GB102
2b00 GB10B
2b80 GB202
2c00 GB203
2d00 GB206
2d80 GB207
2e00 GB20B
2f00 GB205
3180 GB110
3200 GB112
3300 GB120
3400 GB10B"

# chip_of_device <hex device id>: the chip, or nothing.
chip_of_device() {
  local d=$((16#${1#0x})) start chip
  while read -r start chip; do
    [ "$d" -ge $((16#$start)) ] && [ "$d" -lt $((16#$start + 0x80)) ] && { echo "$chip"; return 0; }
  done <<<"$CHIP_BLOCKS"
  return 1
}
chip_arch() {
  case $1 in TU*) echo Turing ;; GA*) echo Ampere ;; AD*) echo "Ada Lovelace" ;; GH*) echo Hopper ;; GB*) echo Blackwell ;; esac
}
chip_class() {
  case $1 in
    GA102) echo default ;;
    TU10[246] | TU11[67] | GA10[3467] | AD10[23467]) echo opt-in ;;
    GB20[23567]) echo stock ;;
    *) echo datacenter ;;
  esac
}
# chip_fw_files <chip>: the GSP firmware files the open driver loads for the chip, from nvidia/<version>/
# (kernel-open/common/inc/nv-firmware.h and src/nvidia/arch/nvalloc/common/inc/nv-firmware-chip-family-select.h):
# family tu10x for Turing and GA100, ga10x for every later chip; GB10B has no ucodes file.
chip_fw_files() {
  case $1 in
    TU* | GA100) echo gsp_tu10x.bin ucodes_tu10x.bin ;;
    GB10B) echo gsp_ga10x.bin ;;
    ?*) echo gsp_ga10x.bin ucodes_ga10x.bin ;;
  esac
}

# rd <file>: one sysfs value, lower case, without 0x.
rd() { local v; v=$(cat "$1" 2>/dev/null) || return 1; v=${v,,}; echo "${v#0x}"; }
# card_ids <address>: vendor:device/subvendor:subdevice, the form geforce-bar1-resize's ids= uses.
card_ids() {
  local d=/sys/bus/pci/devices/$1
  echo "$(rd "$d/vendor"):$(rd "$d/device")/$(rd "$d/subsystem_vendor"):$(rd "$d/subsystem_device")"
}
# Every NVIDIA display or 3D controller function, in address order.
detect_gpus() {
  local d c
  for d in /sys/bus/pci/devices/*; do
    [ "$(rd "$d/vendor")" = 10de ] || continue
    c=$(rd "$d/class"); case $c in 0300* | 0302*) basename "$d" ;; esac
  done
}
# smi_arch <address>: nvidia-smi's Product Architecture of the card, or nothing (no nvidia-smi, driver not loaded).
smi_arch() {
  command -v nvidia-smi >/dev/null || return 0
  nvidia-smi -q -i "$1" 2>/dev/null | awk -F': ' '/^ *Product Architecture/ { print $2; exit }'
}

# chip_check <address>: sets C_IDS, C_CHIP, C_CLASS (verified, default, opt-in, stock, datacenter, unknown) and C_WHY
# (why the chip is unknown).
chip_check() {
  local d=/sys/bus/pci/devices/$1 dev smi
  C_IDS=$(card_ids "$1") C_CHIP="" C_CLASS=unknown C_WHY="" C_NAME=""
  if [ "$(rd "$d/vendor")" != 10de ]; then C_WHY="no NVIDIA device at $1"; return 0; fi
  case $(rd "$d/class") in 0300* | 0302*) ;; *) C_WHY="$1 is not a display or 3D controller"; return 0 ;; esac
  dev=$(rd "$d/device")
  C_CHIP=$(chip_of_device "$dev") || { C_WHY="device id 10de:$dev is in no known chip block"; return 0; }
  smi=$(smi_arch "$1")
  if [ -n "$smi" ] && [ "$smi" != "$(chip_arch "$C_CHIP")" ]; then
    C_WHY="device id 10de:$dev says $C_CHIP ($(chip_arch "$C_CHIP")), nvidia-smi says $smi"; C_CHIP=""; return 0
  fi
  C_CLASS=$(chip_class "$C_CHIP")
  # the GA102 cards with a passing integrity test on this driver: the P2P guide's rigs (2206 at 10 GB, 220a, 2204),
  # upstream's (2206 memory-modded to 20 GB) and the compatibility reports of noon-at-cgn/geforce-dynbar1-p2p (2203,
  # 2204, 2205, 2206, 2208); the list is in the README
  case $dev in 2203 | 2204 | 2205 | 2206 | 2208 | 220a) [ "$C_CHIP" != GA102 ] || C_CLASS=verified ;; esac
  # the card's name for the lines the scripts print (one device id can be two cards: 2206 is the RTX 3080 at 10 or 20 GB)
  [ "$C_CLASS" != verified ] || case $dev in
    2203) C_NAME="RTX 3090 Ti" ;; 2204) C_NAME="RTX 3090" ;; 2205) C_NAME="RTX 3080 Ti 20GB" ;;
    2206) C_NAME="RTX 3080 (10 or 20 GB)" ;; 2208) C_NAME="RTX 3080 Ti" ;; 220a) C_NAME="RTX 3080 12 GB" ;;
  esac
}

# card_key <per-device string> <address> <key>: the value the driver uses (the last one in the card's group), or
# nothing when the key is not set for the card.
card_key() {
  local s v
  [[ $1 == *"pci=$2;"* ]] || return 0
  s=${1#*"pci=$2;"}; s=";${s%%pci=*}"
  [[ $s == *";$3="* ]] || return 0
  v=${s##*";$3="}; echo "${v%%;*}"
}

# bar1_mib <address>: size of BAR1 (resource line 2) in MiB.
bar1_mib() {
  local s e _
  { read -r _; read -r s e _; } <"/sys/bus/pci/devices/$1/resource" 2>/dev/null || return 1
  [ "$((s))" != 0 ] || return 1
  echo $(((e - s + 1) >> 20))
}
# vram_mib <address>: VRAM from nvidia-smi, or nothing.
vram_mib() {
  local v
  command -v nvidia-smi >/dev/null || return 0
  v=$(nvidia-smi -i "$1" --query-gpu=memory.total --format=csv,noheader,nounits 2>/dev/null) || return 0
  [[ $v =~ ^[[:space:]]*([0-9]+)[[:space:]]*$ ]] && echo "${BASH_REMATCH[1]}"
}

# root_port <address>: the PCIe root port above the card (the first device below its host bridge), or nothing.
root_port() {
  local p
  p=$(readlink -f "/sys/bus/pci/devices/$1" 2>/dev/null) || return 0
  [[ $p =~ /pci[0-9a-f]{4}:[0-9a-f]{2}/([0-9a-f]{4}:[0-9a-f]{2}:[0-9a-f]{2}\.[0-7])/ ]] && echo "${BASH_REMATCH[1]}"
}
# ioh_root_port <root port address>: true for the Intel root ports of the driver's I/O hub check (p2p_caps.c, the
# same list): X58/5520 IOH, Sandy Bridge-EP, Ivy Bridge-EP/EX, Haswell-EP/EX, Broadwell-EP/EX. From Sandy Bridge-EP
# on, each CPU socket is one I/O hub with all its root ports on one bus.
ioh_root_port() {
  local d=/sys/bus/pci/devices/$1 id
  [ "$(rd "$d/vendor")" = 8086 ] || return 1
  id=$(rd "$d/device") && [[ $id =~ ^[0-9a-f]{4}$ ]] || return 1
  id=$((16#$id))
  ((id >= 0x3408 && id <= 0x3411 || id >= 0x3c02 && id <= 0x3c0b || id >= 0x0e02 && id <= 0x0e0b ||
    id >= 0x2f01 && id <= 0x2f0b || id >= 0x6f01 && id <= 0x6f0b || id == 0x3420 || id == 0x3421))
}
# ioh_split <address A> <address B>: true when both cards sit under such root ports on different buses (two I/O
# hubs: two CPU sockets), where the driver refuses P2P as NVIDIA's own does (TNS) unless ForceP2P is set; prints the
# two root ports.
ioh_split() {
  local ra rb
  ra=$(root_port "$1") rb=$(root_port "$2")
  [ -n "$ra" ] && [ -n "$rb" ] && ioh_root_port "$ra" && ioh_root_port "$rb" || return 1
  [ "${ra%:*}" != "${rb%:*}" ] || return 1
  echo "$ra and $rb"
}
# Intel client CPUs (Core, and the Xeon E3, E and W-1x00 on the same dies) from Sandy Bridge on, as family:model: the
# driver's list (p2p_caps.c, _p2pIsIntelClientCpu), named as in Linux's arch/x86/include/asm/intel-family.h. Sandy,
# Ivy Bridge; Haswell, -L, -G; Broadwell, -G; Skylake-L, Skylake; Kaby Lake-L, Kaby Lake (with Amber, Coffee, Whiskey
# Lake); Comet Lake, -L; Cannon Lake-L; Ice Lake, -L; Rocket Lake; Tiger Lake-L, Tiger Lake; Lakefield; Alder Lake, -L;
# Raptor Lake, -P, -S; Bartlett Lake; Meteor Lake, -L; Arrow Lake-H, Arrow Lake, -U; Lunar Lake-M; Panther Lake-L;
# Wildcat Lake-L; Nova Lake, -L (family 18). Server dies with their HEDT and workstation parts (X99 with a Xeon E5 v4
# is family 6, model 0x4f), Atom parts and newer models are not in it.
INTEL_CLIENT_CPUS="6:0x2a 6:0x3a 6:0x3c 6:0x45 6:0x46 6:0x3d 6:0x47 6:0x4e 6:0x5e 6:0x8e 6:0x9e 6:0xa5 6:0xa6 6:0x66
6:0x7d 6:0x7e 6:0xa7 6:0x8c 6:0x8d 6:0x8a 6:0x97 6:0x9a 6:0xb7 6:0xba 6:0xbf 6:0xd7 6:0xac 6:0xaa 6:0xc5 6:0xc6 6:0xb5
6:0xbd 6:0xcc 6:0xd5 18:0x01 18:0x03"
# intel_client_cpu: true when /proc/cpuinfo names an Intel CPU of that list; prints "family F, model 0xMM".
intel_client_cpu() {
  local v f m k
  read -r v f m < <(awk -F': *' '$1 ~ /^vendor_id/ { v = $2 } $1 ~ /^cpu family/ { f = $2 }
    $1 ~ /^model[[:space:]]*$/ { m = $2 } /^$/ && v != "" { exit } END { print v, f, m }' /proc/cpuinfo 2>/dev/null)
  [ "$v" = GenuineIntel ] && [[ $f =~ ^[0-9]+$ ]] && [[ $m =~ ^[0-9]+$ ]] || return 1
  printf -v k '%d:0x%02x' "$f" "$m"
  [[ " ${INTEL_CLIENT_CPUS//$'\n'/ } " == *" $k "* ]] || return 1
  echo "family ${k%%:*}, model ${k#*:}"
}
# intel_client_split <address A> <address B>: true when the cards sit below two different Intel root ports (so no PCIe
# switch in common) of an Intel client CPU, which does not route peer reads between its root ports; the driver refuses
# such a pair (TNS) unless ForceP2P is set. Prints the two root ports and the CPU.
intel_client_split() {
  local ra rb cpu
  ra=$(root_port "$1") rb=$(root_port "$2")
  [ -n "$ra" ] && [ -n "$rb" ] && [ "$ra" != "$rb" ] || return 1
  [ "$(rd "/sys/bus/pci/devices/$ra/vendor")" = 8086 ] && [ "$(rd "/sys/bus/pci/devices/$rb/vendor")" = 8086 ] || return 1
  cpu=$(intel_client_cpu) || return 1
  echo "$ra and $rb of an Intel client CPU ($cpu)"
}

# pair_verdict <per-device string> <address A> <address B>: sets V_STATE and V_TEXT. V_STATE:
#   verified    both cards verified GA102 cards (chip_check), P2P on by default
#   default     on by default (GA102) but at least one card is not a verified one: untested
#   opted-in    on: every card that is not GA102 has RMDynBar1P2PEnable=1
#   untested    a card of an opt-in chip lacks RMDynBar1P2PEnable=1, or a card has static BAR1 (no RMForceStaticBar1=0;
#               p2p-enable.sh sets driver_option=on in geforce-bar1-resize's config for it)
#   off         a card has RMDynBar1P2PEnable set to something other than 1
#   stock       GeForce Blackwell: NVIDIA's own BAR1 P2P, left alone
#   unsupported anything else; V_TEXT says why
# The per-device string is the one the driver uses (the running driver's, or the one modprobe reads at the next load).
pair_verdict() {
  local pd=$1 a=$2 b=$3 g k arch="" chips="" need="" off="" why="" st="" bar vram rps
  local -A cls=()
  V_STATE=unsupported V_TEXT=""
  for g in "$a" "$b"; do
    chip_check "$g"
    [ "$C_CLASS" != unknown ] || { V_TEXT="not supported (unknown chip: $C_WHY)"; return 0; }
    [ "$C_CLASS" != datacenter ] || { V_TEXT="not supported ($C_CHIP at $g is a datacenter chip, not a target of this driver patch)"; return 0; }
    cls[$g]=$C_CLASS chips+="${chips:+ + }$C_CHIP"
    if [ -z "$arch" ]; then arch=$(chip_arch "$C_CHIP")
    elif [ "$arch" != "$(chip_arch "$C_CHIP")" ]; then
      V_TEXT="not supported ($chips: CUDA itself refuses peer access between $arch and $(chip_arch "$C_CHIP") GPUs)"; return 0
    fi
  done
  if [ "${cls[$a]}" = stock ] || [ "${cls[$b]}" = stock ]; then
    V_STATE=stock
    V_TEXT="stock ($chips: NVIDIA's own driver offers BAR1 P2P on GB20x, this driver leaves the pair as stock"
    for g in "$a" "$b"; do
      [ "$(card_key "$pd" "$g" RMForceStaticBar1)" != 0 ] || why+=" $g"
    done
    [ -z "$why" ] || V_TEXT+="; stock BAR1 P2P needs static BAR1, which RMForceStaticBar1=0 turns off for$why (driver_option=off for the card in geforce-bar1-resize)"
    V_TEXT+=")"
    return 0
  fi
  if rps=$(ioh_split "$a" "$b"); then
    V_TEXT="not supported ($chips: the cards sit on two Intel CPU sockets, root ports $rps; P2P between them would"
    V_TEXT+=" cross the link between the CPUs, slower than copies through host memory (0.23 GB/s peer writes in a"
    V_TEXT+=" report on a Xeon E7 v4), so the driver refuses it as NVIDIA's own does: TNS in nvidia-smi topo -p2p."
    V_TEXT+=" Put cards that exchange data on one socket)"
    return 0
  fi
  if rps=$(intel_client_split "$a" "$b"); then
    V_TEXT="not supported ($chips: the cards sit on root ports $rps, no PCIe switch in common; such a CPU"
    V_TEXT+=" routes peer writes between its root ports but not peer reads, so CUDA kernels would read wrong data from"
    V_TEXT+=" the peer (NVIDIA: Intel client CPUs only support PCIe P2P writes), and the driver refuses the pair: TNS"
    V_TEXT+=" in nvidia-smi topo -p2p. Cards below one PCIe switch are not refused)"
    return 0
  fi
  for g in "$a" "$b"; do
    k=$(card_key "$pd" "$g" RMDynBar1P2PEnable)
    if [ -n "$k" ] && [ "$k" != 1 ]; then off+=" $g"; continue; fi
    [ "$(card_key "$pd" "$g" RMForceStaticBar1)" = 0 ] || st+=" $g"
    if [ "${cls[$g]}" = opt-in ] && [ "$k" != 1 ] || [[ $st == *" $g" ]]; then need+=" $g"; fi
    if bar=$(bar1_mib "$g") && vram=$(vram_mib "$g") && [ -n "$vram" ] && [ "$bar" -lt "$vram" ]; then
      why+="; BAR1 of $g is $bar MiB, smaller than its $vram MiB of VRAM (geforce-bar1-resize enlarges it)"
    fi
  done
  if [ -n "$off" ]; then V_STATE=off V_TEXT="off ($chips: RMDynBar1P2PEnable is set and not 1 for${off})"; return 0; fi
  if [ -n "$why" ]; then V_TEXT="not supported (${why#; })"; return 0; fi
  if [ -n "$need" ]; then
    V_STATE=untested
    V_TEXT="untested ($chips): run p2p-check.sh --integrity on a trial load (README, Opt-in), then enable with: p2p-enable.sh --yes${need}"
    [ -z "$st" ] || V_TEXT+="; static BAR1 on${st} (no RMForceStaticBar1=0: geforce-bar1-resize sets it by default only for cards it enlarges through 0x610, dynamic BAR1 P2P needs it; p2p-enable.sh also sets driver_option=on for the card)"
    return 0
  fi
  if [ "${cls[$a]}" = verified ] && [ "${cls[$b]}" = verified ]; then V_STATE=verified V_TEXT="verified (on, $chips: both cards have passing integrity-test reports)"
  elif [ "${cls[$a]}" = opt-in ] || [ "${cls[$b]}" = opt-in ]; then
    V_STATE=opted-in V_TEXT="opted in (on, $chips: RMDynBar1P2PEnable=1; not verified yet, please send a compatibility report)"
  else
    V_STATE=default
    V_TEXT="on by default, untested ($chips: not every card is a verified one, README Which chips): run p2p-check.sh --integrity once and please send a compatibility report"
  fi
}
