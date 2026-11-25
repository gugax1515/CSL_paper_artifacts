#!/bin/bash
# Build the two kernels of the experiments, out of tree, from one base .config.
#   vanilla: the mainline base of the HCBS stack (K-vanilla, profiles S0 and S1)
#   hcbs:    HCBS commit b68e26104 plus patch 0002 (K-hcbs, profiles S2 and S3)
#
# usage: CONFIRM_BUILD=1 ./build_hcbs.sh <vanilla|hcbs|all>
#
# A build takes 25 minutes or more. The script refuses to run without CONFIRM_BUILD=1 and on any host other than dell-1
# (override with BUILD_HOST=<name> or ALLOW_ANY_HOST=1).
#
# Environment (defaults in brackets):
#   SRC          git checkout with the HCBS sources      [../repositories/HCBS-patch-rt-cgroups-b68e261]
#   CONFIG       base .config                            [config-base next to this script]
#   OUT          build folder                            [$HOME/kbuilds]
#   JOBS         make -j                                 [4]
#   KERNELS_DIR  where the .info and config copies go    [kernels/ of this repository]
#   HCBS_REF     commit of the HCBS kernel               [b68e26104]
#   PATCH        patch applied on top of HCBS_REF        [0002-*.patch next to this script]
#   VANILLA_REF  commit of the vanilla kernel            [df2908090cda..., mainline Linux 7.3-rc2, the parent of the
#                HCBS stack; fetch it into SRC first]
#   VANILLA_RT_GROUP_SCHED  y-off | n | y                [y-off]
#                y-off: RT_GROUP_SCHED compiled in but disabled at boot (same config as HCBS, behaves like a stock
#                       kernel); stops before the build if the commit lacks RT_GROUP_SCHED_DEFAULT_DISABLED
#                n:     not compiled in (stock distribution build)
#                y:     active at boot, so a container could not run a FIFO task; do not use
#
# Output in $OUT/<name>/: bzImage, .config and <name>.info (commits, patch hash, config hash, key options).
# The name is the kernel version suffix: uname -r gives 7.3.0-rc2-hcbs or 7.3.0-rc2-vanilla.
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)                # csl-workshop/tools/kernel
ROOT=$(cd "$HERE/../.." && pwd)                    # csl-workshop
VAULT=$(cd "$ROOT/.." && pwd)
SRC=${SRC:-$VAULT/repositories/HCBS-patch-rt-cgroups-b68e261}
OUT=${OUT:-$HOME/kbuilds}
JOBS=${JOBS:-4}
KERNELS_DIR=${KERNELS_DIR:-$ROOT/kernels}
HCBS_REF=${HCBS_REF:-b68e26104}
CONFIG=${CONFIG:-$HERE/config-base}
PATCH=${PATCH:-$(ls "$HERE"/0002-*.patch 2>/dev/null | head -1)}
VANILLA_REF=${VANILLA_REF:-df2908090cda368b01ff43709f51890076c56157}
VANILLA_RT_GROUP_SCHED=${VANILLA_RT_GROUP_SCHED:-y-off}

what=${1:?usage: CONFIRM_BUILD=1 build_hcbs.sh <vanilla|hcbs|all>}
case $what in vanilla|hcbs|all) ;; *) echo "argument must be vanilla, hcbs or all" >&2; exit 1 ;; esac
[ "$(hostname)" = "${BUILD_HOST:-dell-1}" ] || [ "${ALLOW_ANY_HOST:-}" = 1 ] || { echo "refusing to build on $(hostname): builds go on ${BUILD_HOST:-dell-1} (BUILD_HOST=<name> to change it)" >&2; exit 1; }
[ "${CONFIRM_BUILD:-}" = 1 ] || { echo "refusing to build: set CONFIRM_BUILD=1 (on the Dell, host $(hostname), $(nproc) CPUs)" >&2; exit 1; }
[ -f "$CONFIG" ] || { echo "base config not found: $CONFIG (put it next to the script as config-base, or set CONFIG)" >&2; exit 1; }
[ -d "$SRC/.git" ] || [ -f "$SRC/.git" ] || { echo "SRC is not a git checkout: $SRC" >&2; exit 1; }
mkdir -p "$OUT"

# build <name> <ref> <patch or empty> <rt_group_sched y|n>
build() {
  local name=$1 ref=$2 patch=$3 rtg=$4
  local src=$OUT/src-$name dir=$OUT/$name
  local commit
  commit=$(git -C "$SRC" rev-parse --verify "$ref^{commit}") || { echo "$name: commit $ref not in $SRC" >&2; exit 1; }

  rm -rf "$src" "$dir"; mkdir -p "$src" "$dir"
  git -C "$SRC" archive "$commit" | tar -x -C "$src"        # clean export: the repository is not touched
  if [ -n "$patch" ]; then
    patch -p1 -d "$src" --dry-run < "$patch" > /dev/null || { echo "$name: patch does not apply to $commit" >&2; exit 1; }
    patch -p1 -d "$src" < "$patch" > /dev/null
  fi

  cp "$CONFIG" "$dir/.config"
  local opts=(--enable EXPERT --enable PREEMPT_RT --enable CGROUP_SCHED
              --set-str LOCALVERSION "-$name"
              --disable SYSTEM_TRUSTED_KEYS --disable SYSTEM_REVOCATION_KEYS
              --disable DEBUG_INFO_BTF --disable DEBUG_INFO_DWARF5 --enable DEBUG_INFO_NONE)
  case $rtg in
    y)     opts+=(--enable RT_GROUP_SCHED --disable RT_GROUP_SCHED_DEFAULT_DISABLED) ;;     # active at boot (HCBS)
    y-off) grep -q 'config RT_GROUP_SCHED_DEFAULT_DISABLED' "$src/init/Kconfig" \
             || { echo "$name: $commit has no RT_GROUP_SCHED_DEFAULT_DISABLED; use VANILLA_RT_GROUP_SCHED=n" >&2; exit 1; }
           opts+=(--enable RT_GROUP_SCHED --enable RT_GROUP_SCHED_DEFAULT_DISABLED) ;;      # compiled in, off at boot
    n)     opts+=(--disable RT_GROUP_SCHED) ;;
    *)     echo "RT_GROUP_SCHED setting must be y, y-off or n (got $rtg)" >&2; exit 1 ;;
  esac
  "$src/scripts/config" --file "$dir/.config" "${opts[@]}"
  make -C "$src" O="$dir" olddefconfig > "$dir/config.log" 2>&1

  # olddefconfig can silently drop an option whose dependencies are not met: check what we asked for
  grep -q '^CONFIG_PREEMPT_RT=y' "$dir/.config" || { echo "$name: PREEMPT_RT is not on after olddefconfig" >&2; exit 1; }
  case $rtg in
    y)     grep -q '^CONFIG_RT_GROUP_SCHED=y' "$dir/.config" && ! grep -q '^CONFIG_RT_GROUP_SCHED_DEFAULT_DISABLED=y' "$dir/.config" ;;
    y-off) grep -q '^CONFIG_RT_GROUP_SCHED=y' "$dir/.config" && grep -q '^CONFIG_RT_GROUP_SCHED_DEFAULT_DISABLED=y' "$dir/.config" ;;
    n)     ! grep -q '^CONFIG_RT_GROUP_SCHED=y' "$dir/.config" ;;
  esac || { echo "$name: RT_GROUP_SCHED is not $rtg after olddefconfig" >&2; exit 1; }

  echo "$name: building $commit (-j$JOBS), log $dir/build.log"
  nice -n 10 make -C "$src" O="$dir" -j"$JOBS" bzImage > "$dir/build.log" 2>&1
  cp "$dir/arch/x86/boot/bzImage" "$dir/bzImage"

  {
    echo "name=$name"; echo "commit=$commit"; echo "ref=$ref"
    echo "patch=${patch:-none} $( [ -n "$patch" ] && sha256sum "$patch" | cut -d' ' -f1 )"
    echo "base_config=$CONFIG $(sha256sum "$CONFIG" | cut -d' ' -f1)"
    echo "final_config_sha256=$(sha256sum "$dir/.config" | cut -d' ' -f1)"
    echo "bzImage_sha256=$(sha256sum "$dir/bzImage" | cut -d' ' -f1)"
    echo "gcc=$(gcc --version | head -1)"; echo "built=$(date -u +%FT%TZ) on $(hostname)"
    grep -E '^(# )?CONFIG_(PREEMPT_RT|PREEMPT_DYNAMIC|RT_GROUP_SCHED|RT_GROUP_SCHED_DEFAULT_DISABLED|CGROUP_SCHED|CPUSETS|HZ_[0-9]+|NO_HZ_FULL|RCU_BOOST|PSI)[ =]' "$dir/.config"
  } > "$dir/$name.info"
  mkdir -p "$KERNELS_DIR"
  cp "$dir/$name.info" "$KERNELS_DIR/$name.info"        # small text files are kept in the repository; the images stay out
  cp "$dir/.config" "$KERNELS_DIR/config-$name"
  echo "$name done: $dir/bzImage"
}

if [ "$what" = hcbs ] || [ "$what" = all ]; then
  [ -f "$PATCH" ] || { echo "patch file not found: $PATCH" >&2; exit 1; }
  build hcbs "$HCBS_REF" "$PATCH" y
fi
if [ "$what" = vanilla ] || [ "$what" = all ]; then
  build vanilla "$VANILLA_REF" "" "$VANILLA_RT_GROUP_SCHED"
fi
