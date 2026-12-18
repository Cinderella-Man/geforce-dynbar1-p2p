#!/bin/bash
# SPDX-License-Identifier: MIT
# Build p2p-integrity (the --integrity test of p2p-check.sh) from p2p-integrity.cu with nvcc. No root needed.
# nvcc: $NVCC, else the newest of nvcc on PATH, /usr/local/cuda/bin and /usr/local/cuda-*/bin that the installed
# driver runs (its CUDA version from nvidia-smi; all of them when nvidia-smi says none). Looking in /usr/local/cuda*
# as well matters under sudo, whose PATH drops /usr/local/cuda/bin and finds an older /usr/bin/nvcc (Ubuntu's
# nvidia-cuda-toolkit) instead. Code for Turing to Ada (sm_75, sm_80,
# sm_86, sm_89, as far as this nvcc knows them) plus PTX, so a newer GPU still runs it. The CUDA runtime is linked
# statically; libcuda.so.1 comes from the installed driver at run time.
# Usage: build.sh [OUTPUT]   (default: p2p-integrity next to this script). Prints the binary's path on the last line.
set -u
export LC_ALL=C
here=$(dirname "$(readlink -f "$0")")
src=$here/p2p-integrity.cu
out=${1:-$here/p2p-integrity}

# cuda_ver <nvcc>: its CUDA release as "MAJOR.MINOR" ("release 13.5," in nvcc --version), empty if unknown.
cuda_ver() { "$1" --version 2>/dev/null | sed -n 's/.*release \([0-9][0-9]*\.[0-9][0-9]*\).*/\1/p' | tail -1; }
# newer <a> <b>: version a is newer than b (MAJOR.MINOR).
newer() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" = "$1" ]; }

find_nvcc() {
  local c r v best='' bestv='' drv seen=' ' cands=()
  if [ -n "${NVCC:-}" ]; then [ -x "$NVCC" ] && { echo "$NVCC"; return 0; }; echo "NVCC=$NVCC is not executable" >&2; return 1; fi
  c=$(command -v nvcc 2>/dev/null) && cands+=("$c")
  cands+=(/usr/local/cuda/bin/nvcc /usr/local/cuda-*/bin/nvcc)
  drv=$(nvidia-smi 2>/dev/null | sed -n 's/.*CUDA Version: *\([0-9][0-9]*\.[0-9][0-9]*\).*/\1/p' | head -1)
  for c in "${cands[@]}"; do
    [ -x "$c" ] || continue
    r=$(readlink -f "$c"); [[ $seen == *" $r "* ]] && continue; seen+="$r "
    v=$(cuda_ver "$c")
    echo "nvcc found: $c (CUDA ${v:-unknown})" >&2
    if [ -n "$drv" ] && [ -n "$v" ] && newer "$v" "$drv"; then
      echo "  skipped: newer than the driver's CUDA $drv, its program would not start" >&2; continue
    fi
    if [ -z "$best" ] || { [ -n "$v" ] && { [ -z "$bestv" ] || newer "$v" "$bestv"; }; }; then best=$c bestv=$v; fi
  done
  [ -n "$best" ] || { [ "$seen" = ' ' ] && return 1; return 3; }
  echo "$best"
}

nvcc=$(find_nvcc); rc=$?
case $rc in
  0) ;;
  3) echo "every nvcc found is newer than the driver's CUDA (above): install a CUDA toolkit this driver supports, or set" \
       "NVCC=/path/to/nvcc" >&2
     exit 2 ;;
  *) echo "nvcc not found: install the CUDA toolkit (any version that supports your GPU and driver 620.73.04), or set" \
       "NVCC=/path/to/nvcc" >&2
     exit 2 ;;
esac
known=$("$nvcc" --list-gpu-arch 2>/dev/null)
gen=() low=
for a in 75 80 86 89; do
  if [ -z "$known" ] || grep -qx "compute_$a" <<<"$known"; then
    gen+=(-gencode "arch=compute_$a,code=sm_$a"); low=${low:-$a}
  fi
done
[ -n "$low" ] || { echo "$nvcc knows none of sm_75 sm_80 sm_86 sm_89" >&2; exit 2; }
gen+=(-gencode "arch=compute_$low,code=compute_$low")
echo "$("$nvcc" --version | tail -1) ($nvcc)"
echo "+ $nvcc -O2 -std=c++17 ${gen[*]} -o $out $src -ldl"
"$nvcc" -O2 -std=c++17 "${gen[@]}" -o "$out" "$src" -ldl || { echo "build failed" >&2; exit 1; }
"$out" --selftest >/dev/null || { echo "$out --selftest failed" >&2; exit 1; }
echo "$out"
