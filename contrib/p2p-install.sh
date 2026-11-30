#!/bin/bash
# Install the patched build for one kernel ($KVER) so that every later load, including the boot, uses it.
# - Refuses unless every .ko in $OUT matches the SHA256SUMS of your build, the kernel and version 615.71.09, and the
#   GSP firmware of 615.71.09 is where the boot finds it (/lib/firmware/nvidia/615.71.09/, or firmware_class.path=
#   on the kernel command line).
# - Keeps the stock modules where they are: /etc/depmod.d/p2p.conf overrides the five module names for $KVER only,
#   so another kernel still loads its own stock modules, and p2p-fallback.sh returns to stock in one command. Refuses
#   when a depmod.d file read after p2p.conf overrides one of these modules for $KVER (the last override read wins).
# - Writes /etc/modprobe.d/zz-nvidia-p2p.conf with the options below; the per-card RMForceStaticBar1=0 line from
#   geforce-bar1-resize stays where it is and must already be in place.
# - Backs up what it replaces into /var/backups/p2p-modules/<time>/ (RESTORE.txt). Loads and unloads nothing.
# - Warns when installed packages of the driver's branch (615) are not held: an upgrade to a newer 615 user space would
#   leave these modules behind (nvidia-smi: "Driver/library version mismatch"). The guide's procedure holds them first.
# Usage: p2p-install.sh --dry-run | --yes
set -u
# shellcheck source=common.sh
. "$(dirname "$(readlink -f "$0")")/common.sh"
parse_args "" "$@"
BK=$BACKUP_BASE/$(date +%Y%m%d-%H%M%S)
[ ! -e "$BK" ] || die "$BK exists (another run within the same second); run again"

echo "== preflight (read-only)"
preflight_common
preflight_chips
[ -n "$OUT" ] || die "set OUT in $CONFIG"
[ -d "$KDIR/kernel" ] || die "kernel $KVER is not installed"
load_pins "$OUT"
verify_ko "$OUT"
fw_check "$KVER" boot
stock=$(stock_dir)
[ -n "$stock" ] || die "no stock nvidia module for $KVER outside $SUBDIR: there would be no fallback"
echo "stock fallback: $stock"
per_device_configured || die "fix the per-device line in modprobe.d first: zz-geforce-bar1-resize.conf of geforce-bar1-resize (p2p-enable.sh sets driver_option=on and, for opt-in chips, RMDynBar1P2PEnable=1 per card), or zz-nvidia-static-bar1.conf of an older 3080-20gb-rebar install"
late=$(depmod_conflicts)
[ -z "$late" ] || die "these depmod.d lines are read after $DEPMOD_CONF and override the same modules for $KVER; the last
override read wins (depmod.d(5)), so depmod would keep their modules instead of $SUBDIR:
$late
Remove them, or move them to a file whose name sorts before ${DEPMOD_CONF##*/} (a file in /etc/depmod.d replaces one of the
same name in /run, /usr/local/lib, /usr/lib or /lib/depmod.d). Nothing changed."
other=$(find /etc/modprobe.d /run/modprobe.d /usr/local/lib/modprobe.d /usr/lib/modprobe.d /lib/modprobe.d -maxdepth 1 \
          -name '*.conf' ! -path "$P2P_CONF" 2>/dev/null | sort -u |
        xargs -r grep -HnE 'NVreg_RegistryDwords=|NVreg_EnableResizableBar|uvm_disable_hmm|^[[:space:]]*(install|remove)[[:space:]]+nvidia')
[ -z "$other" ] || die "other modprobe.d lines set the options this install owns, or hook nvidia:
$other"
for d in /lib/modules/*/"$SUBDIR"; do
  [ -e "$d" ] && [ "$d" != "$DEST" ] && die "$d exists for another kernel; run p2p-fallback.sh for that kernel first"
done
if ! kre=$(depmod_kver) || ! kver_matches "$kre"; then
  die "kernel version '$KVER': a depmod.d override cannot name it alone (it has a blank, \\, [, ] or ^)"
fi
# this kernel's lines: the kernel field written below, or the bare kernel version an earlier install wrote
if [ -e "$DEPMOD_CONF" ] && awk -v a="$KVER" -v b="$kre" '$1 == "override" && $3 != a && $3 != b { f = 1 } END { exit !f }' "$DEPMOD_CONF"; then
  die "$DEPMOD_CONF has override lines for another kernel; run p2p-fallback.sh for that kernel first"
fi
if command -v lsinitramfs >/dev/null; then initrd=$(lsinitramfs "/boot/initrd.img-$KVER" 2>/dev/null)
elif command -v lsinitrd >/dev/null; then initrd=$(lsinitrd "/boot/initramfs-$KVER.img" 2>/dev/null)
else initrd=; echo "note: no lsinitramfs or lsinitrd; check yourself that the initramfs holds no nvidia module"; fi
! grep -qE '(^|/)nvidia(-drm|-modeset|-uvm|-peermem)?\.ko' <<<"$initrd" ||
  die "the initramfs carries an nvidia module; the driver must load from the root file system, after the BAR1 resize"
# the user space must stay at $VER (the P2P guide's procedure, step 3): installed packages of its branch that apt may
# move. dpkg's own two letters: the second "i" is installed, the first "h" held (apt-mark hold sets it).
if command -v dpkg-query >/dev/null; then
  branch=${VER%%.*}
  # shellcheck disable=SC2016  # dpkg-query's format, not the shell's
  inst=$(dpkg-query -W -f '${db:Status-Abbrev} ${binary:Package}\n' 2>/dev/null | awk -v b="$branch" 'substr($1, 2, 1) == "i" && $2 ~ b')
  loose=$(awk 'substr($1, 1, 1) != "h" { print $2 }' <<<"$inst")
  if [ -n "$loose" ]; then
    echo "WARNING: $(wc -l <<<"$loose") of the $(wc -l <<<"$inst") installed $branch packages are not held; an upgrade to a newer $branch user"
    echo "  space would leave these modules behind (nvidia-smi: Driver/library version mismatch). Hold them first:"
    echo "  dpkg -l | awk '/^ii/ && \$2 ~ /$branch/ {print \$2}' | xargs sudo apt-mark hold"
  elif [ -n "$inst" ]; then echo "the $(wc -l <<<"$inst") installed $branch packages are held"; fi
fi
echo "modules.dep resolves:"; resolution | sed 's/^/  /'

echo "== backup to $BK"
run mkdir -p "$BK/lib/modules/$KVER"
for p in "$DEPMOD_CONF" "$P2P_CONF"; do [ -e "$p" ] && run install -D -m 0644 "$p" "$BK$p"; done
[ -e "$DEST" ] && run cp -a "$DEST" "$BK/lib/modules/$KVER/"
run cp -a "$KDIR"/modules.* "$BK/lib/modules/$KVER/"
[ "$DRY" = 1 ] || cat >"$BK/RESTORE.txt" <<EOF
# State before p2p-install.sh. To put it back (or run p2p-fallback.sh --yes for stock):
rm -rf '$DEST' '$DEPMOD_CONF' '$P2P_CONF'
[ -d '$BK/lib/modules/$KVER/p2p' ] && cp -a '$BK/lib/modules/$KVER/p2p' '$KDIR/updates/'
[ -e '$BK$DEPMOD_CONF' ] && cp -a '$BK$DEPMOD_CONF' '$DEPMOD_CONF'
[ -e '$BK$P2P_CONF' ] && cp -a '$BK$P2P_CONF' '$P2P_CONF'
depmod -a '$KVER'
EOF

echo "== install"
[ -e "$DEST" ] && run rm -rf "$DEST"
for m in "${MODS[@]}"; do run install -D -m 0644 "$OUT/$m.ko" "$DEST/$m.ko"; done
run install -m 0644 "$OUT/SHA256SUMS" "$DEST/SHA256SUMS"
[ "$DRY" = 1 ] || verify_ko "$DEST" >/dev/null
depmod_text="# Written by p2p-install.sh. Kernel $KVER only: load the patched NVIDIA modules from $SUBDIR.
# Names must be the file names (with dashes). The kernel field is a regular expression ([.] and [+] are the characters
# themselves). Remove with p2p-fallback.sh --yes."
for m in "${DEPMOD_MODS[@]}"; do
  [ -f "$OUT/$m.ko" ] && depmod_text+=$'\n'"override $m $kre $SUBDIR"
done
p2p_text="# Written by p2p-install.sh. The per-device line (RMForceStaticBar1=0; RMDynBar1P2PEnable=1 for an opt-in card, =0 for P2P off)
# stays in its own file; no global NVreg_RegistryDwords. Remove with p2p-fallback.sh --yes.
options nvidia NVreg_EnableResizableBar=0
options nvidia_uvm ${UVM_OPTS[*]}"
for pair in "$DEPMOD_CONF|$depmod_text" "$P2P_CONF|$p2p_text"; do
  p=${pair%%|*}; t=${pair#*|}
  echo "+ write $p:"; printf '%s\n' "$t" | sed 's/^/    /'
  [ "$DRY" = 1 ] || { mkdir -p "$(dirname "$p")" && printf '%s\n' "$t" >"$p"; } || die "cannot write $p"
done
run depmod -a "$KVER" || die "depmod failed; restore: sh $BK/RESTORE.txt"

echo "== verify"
[ "$DRY" = 1 ] && { echo "(dry run: nothing changed; end of plan)"; exit 0; }
ok=1
while read -r m f; do
  case $f in "$SUBDIR/$m.ko"|*"/$SUBDIR/$m.ko") echo "  $m -> $f" ;; *) echo "  $m -> $f (WANT $SUBDIR)"; ok=0 ;; esac
done < <(resolution)
deps=$(modprobe -S "$KVER" --show-depends -a nvidia-drm nvidia-uvm 2>&1)
nv=$(grep -m1 -E '^insmod .*/nvidia\.ko' <<<"$deps"); uvm=$(grep -m1 -E '^insmod .*/nvidia-uvm\.ko' <<<"$deps")
printf '  %s\n  %s\n' "$nv" "$uvm"
[[ $nv == *"/$SUBDIR/nvidia.ko"*" NVreg_EnableResizableBar=0"* ]] || { echo "  WANT nvidia.ko from $SUBDIR with NVreg_EnableResizableBar=0"; ok=0; }
[[ $uvm == *"/$SUBDIR/nvidia-uvm.ko"*" uvm_disable_hmm=1"* ]] || { echo "  WANT nvidia-uvm.ko from $SUBDIR with uvm_disable_hmm=1"; ok=0; }
[[ $nv != *"NVreg_RegistryDwords="* ]] || { echo "  UNEXPECTED global NVreg_RegistryDwords"; ok=0; }
per_device_configured || ok=0
[ $ok = 1 ] || die "verification failed; restore: sh $BK/RESTORE.txt (or p2p-fallback.sh --yes)"
echo "INSTALLED for $KVER; the running driver is unchanged. Reboot, then run $HERE/p2p-check.sh"
echo "Back to stock: $HERE/p2p-fallback.sh --yes   (add --live to swap the running driver too)"
