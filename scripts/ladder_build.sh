#!/bin/bash
# corot 5.15.227 ladder builder（修正版 2026-12-29）
# V0 baseline(thin) -> V1 +BBG -> V2 +network(BBRv3) -> V3 +ReKernel -> V4 +NoMount
# 顺序执行、遇错即停。每版日志在 /root/build/ladder/<variant>/。
#
# 与 2026-12-29 首次 ECS 跑法的两处硬修正（那次两处都失败了）：
#   1) BBG: setup.sh 必须在 $KR/common 下执行（在 $KR 顶层执行会改到另一份 5.15.195 树，
#      common 树完全没变 → CONFIG_BBG 不生效）。且 ECS 访问不了 raw.githubusercontent.com，
#      必须用 codeload tarball 里的 setup.sh，或 git clone 后执行。
#   2) NoMount: 同理 raw.githubusercontent 不通，改用 `git clone -b dev` + 本地 setup.sh。
set -u

KR=${KR:-/root/build/android13-5.15-227}
COMMON=$KR/common
WS=${WS:-/root/GKI_KernelSU_SUSFS}
LOGROOT=${LOGROOT:-/root/build/ladder}
CERT=${CERT:-/root/cert.der}
DEFCONFIG=$COMMON/arch/arm64/configs/gki_defconfig
# 工具链：优先用 one_shot_build.sh 建的软链（指向 apt clang），否则直接用系统 clang 目录
if [ -z "${CLANG_DIR:-}" ]; then
  for c in /root/build/android13-5.15-227/prebuilts/clang/host/linux-x86/clang-r450784e; do
    [ -x "$c/bin/clang" ] && { CLANG_DIR=$(readlink -f "$c"); break; }
  done
fi
if [ -z "${CLANG_DIR:-}" ] && command -v clang >/dev/null; then
  CLANG_DIR=$(dirname "$(dirname "$(readlink -f "$(command -v clang)")")")
fi
CLANG_DIR=${CLANG_DIR:-/usr/lib/llvm-18}
mkdir -p "$LOGROOT"

log() { echo "[$(date +%T)] $*" | tee -a "$LOGROOT/ladder.log"; }
die() { log "FATAL: $*"; exit 1; }

# 可靠的 GitHub 下载：raw 被墙/被 reset 时退到 codeload tarball
gh_tarball() { # gh_tarball <owner/repo> <branch> <outdir>  → 打印解压根目录
  local repo=$1 br=$2 out=$3
  mkdir -p "$out"
  local tgz="$out/.src.tar.gz"
  timeout 120 curl -fsSL --connect-timeout 20 -o "$tgz" \
    "https://codeload.github.com/$repo/tar.gz/refs/heads/$br" || return 1
  tar xzf "$tgz" -C "$out" || return 1
  ls -d "$out"/*/ | head -1
}

preflight() {
  local logf="$LOGROOT/preflight.log"
  {
    echo "=== preflight $(date -Is) ==="
    echo "hostname: $(hostname)"; df -h / | tail -1; free -h | head -2
    [ -d "$COMMON" ] || { echo "PREFLIGHT-FAIL missing $COMMON"; exit 2; }
    grep -q '^SUBLEVEL = 227$' "$COMMON/Makefile" || { echo "PREFLIGHT-FAIL SUBLEVEL!=227"; exit 2; }
    [ -f "$CERT" ] || { echo "PREFLIGHT-FAIL missing $CERT"; exit 2; }
    sha256sum "$CERT"
    [ "$(wc -c < "$CERT")" = "711" ] || { echo "PREFLIGHT-FAIL cert size !=711"; exit 2; }
    # 注：kernel_build 仓只有 build.sh（没有 kernel/build.sh），2026-12-30 纠正。
    for f in "$KR/build/build.sh" \
             "$COMMON/build.config.gki.aarch64" "$COMMON/build.config.gki" \
             "$DEFCONFIG" "$COMMON/kernel/Makefile"; do
      [ -e "$f" ] || { echo "PREFLIGHT-FAIL missing $f"; exit 2; }
    done
    echo "required files OK"
    [ -z "$(find "$COMMON" -name '*.rej' 2>/dev/null | head -20)" ] || { echo "PREFLIGHT-FAIL leftover .rej"; exit 2; }
    echo "no .rej leftovers"
    [ -d "$KR/KernelSU/kernel" ] || { echo "PREFLIGHT-FAIL KernelSU tree missing"; exit 2; }
    echo "KernelSU: $(git -C "$KR/KernelSU" rev-parse --short HEAD 2>/dev/null) branch=$(git -C "$KR/KernelSU" branch --show-current 2>/dev/null)"
    grep -rn 'aligned-manager' "$KR/KernelSU/kernel/" >/dev/null 2>&1 \
      || { echo "PREFLIGHT-FAIL 签名证书未写入 KernelSU（需要先写 apk_sign.c）"; exit 2; }
    echo "签名证书写入 OK"
    [ -x "$CLANG_DIR/bin/clang" ] || { echo "PREFLIGHT-FAIL clang NOT FOUND at $CLANG_DIR"; exit 2; }
    "$CLANG_DIR/bin/clang" --version | head -2
    echo "clang at $CLANG_DIR（不硬校验版本号）"
    for t in ld.lld llvm-ar llvm-nm llvm-objcopy llvm-strip; do
      [ -e "$CLANG_DIR/bin/$t" ] || { echo "PREFLIGHT-FAIL missing $t"; exit 2; }
    done
    for c in ccache zip python3; do command -v "$c" >/dev/null || { echo "PREFLIGHT-FAIL missing $c"; exit 2; }; done
    echo "host tools OK"
    echo "PREFLIGHT PASS"
  } 2>&1 | tee "$logf"
  return ${PIPESTATUS[0]}
}

build_variant() {
  local name="$1" lto="${2:-thin}"
  local dir="$LOGROOT/$name"; mkdir -p "$dir"
  log "=== BUILD $name LTO=$lto $(date -Is) ==="
  [ -x "$CLANG_DIR/bin/clang" ] || die "clang missing before $name"
  export PATH="$CLANG_DIR/bin:/usr/lib/llvm-18/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
  ( cd "$KR" && HERMETIC_TOOLCHAIN=0 LTO="$lto" BUILD_CONFIG=common/build.config.gki.aarch64 \
      CC="ccache $CLANG_DIR/bin/clang" KBUILD_BUILD_TIMESTAMP="$(date -u '+%a %b %d %T UTC %Y')" KBUILD_BUILD_VERSION=1 \
      bash build/build.sh -j"$(nproc)" ) > "$dir/build.log" 2>&1
  local rc=$?
  grep -n -E 'error:|Error [0-9]+|undefined reference|No such file or directory' "$dir/build.log" | head -80 > "$dir/ERRORS.txt" || true
  if [ "$rc" -ne 0 ]; then
    log "FAIL $name rc=$rc log=$dir/build.log errors=$dir/ERRORS.txt"
    head -40 "$dir/ERRORS.txt" || true
    return "$rc"
  fi
  local dist="$KR/out/android13-5.15/dist"
  for f in Image Image.lz4 Image.gz; do [ -f "$dist/$f" ] || die "$name missing dist/$f"; cp -v "$dist/$f" "$dir/"; done
  ( cd "$dir" && sha256sum Image Image.lz4 Image.gz > SHA256SUMS.txt )
  strings "$dir/Image" | grep -m1 'Linux version' > "$dir/version.txt" || true
  grep -E '^CONFIG_(LTO_CLANG_FULL|LTO_CLANG_THIN|KSU|KSU_SUSFS|BBG|REKERNEL|NOMOUNT|TCP_CONG_BBR3|DEFAULT_TCP_CONG)=' \
    "$KR/out/android13-5.15/common/.config" > "$dir/config-key.txt" || true
  log "OK $name: $(cat "$dir/version.txt")"
  cat "$dir/SHA256SUMS.txt"
}

cfg_set() { # cfg_set CONFIG_X y|n|"str"
  local k="$1" v="$2"
  if grep -q "^${k}=" "$DEFCONFIG"; then sed -i "s|^${k}=.*|${k}=${v}|" "$DEFCONFIG";
  elif grep -q "^# ${k} is not set" "$DEFCONFIG"; then sed -i "s|^# ${k} is not set|${k}=${v}|" "$DEFCONFIG";
  else echo "${k}=${v}" >> "$DEFCONFIG"; fi
}

apply_bbg() {
  log "apply BBG (in $COMMON)"
  local tmp=/tmp/bbg_src
  rm -rf "$tmp"; mkdir -p "$tmp"
  local src_root
  if [ -d /root/Baseband-guard-main ] && [ -f /root/Baseband-guard-main/setup.sh ]; then
    src_root=/root
  else
    # raw.githubusercontent 在 ECS 上被 reset → 走 codeload tarball
    gh_tarball vc-teahouse/Baseband-guard main "$tmp" >>"$LOGROOT/ladder.log" 2>&1 || return 1
    src_root="$tmp"
  fi
  local setup
  setup=$(ls -d "$src_root"/Baseband-guard*/setup.sh 2>/dev/null | head -1)
  [ -x "$setup" ] || [ -f "$setup" ] || { log "BBG setup.sh 找不到"; return 1; }
  # 关键修正：必须在 common 顶层跑 setup.sh（第一次跑错到了 $KR，common 未变）
  ( cd "$COMMON" && bash "$setup" ) >> "$LOGROOT/ladder.log" 2>&1 || return 1
  # setup.sh 会往 LSM default 里插 baseband_guard；去重并确保 CONFIG_BBG
  sed -i 's/baseband_guard,smack,tomoyo,apparmor,bpf,baseband_guard/baseband_guard,smack,tomoyo,apparmor,bpf/' "$COMMON/security/Kconfig"
  cfg_set CONFIG_BBG y
  # 验证真进树（第一次失败时根本不在这里）
  [ -e "$COMMON/security/baseband-guard" ] || { log "BBG 未进树：security/baseband-guard 不存在"; return 1; }
  grep -q 'source "security/baseband-guard/Kconfig"' "$COMMON/security/Kconfig" || { log "BBG Kconfig 未挂钩"; return 1; }
  log "BBG applied OK"
}

apply_networking() {
  log "apply networking (BBRv3 w/ fallback + IPSet/Qdisc/WireGuard/CIFS configs)"
  local bp="$WS/kernel_patches/common/bbrv3/0001-net-tcp-backport-BBRv3-to-android13-5.15-lts.patch"
  [ -f "$bp" ] || bp="$WS/kernel_patches/common/bbrv3/0001-net-tcp-backport-BBRv3-to-android13-5.15.patch"
  [ -f "$bp" ] || { log "BBRv3 补丁不存在: $bp"; return 1; }
  ( cd "$COMMON" && if patch -p1 --dry-run < "$bp" >/dev/null 2>&1; then patch -p1 --no-backup-if-mismatch < "$bp"; echo "BBRv3 applied"; else echo "BBRv3 patch drift -> fallback BBRv1"; fi ) >> "$LOGROOT/ladder.log" 2>&1
  for c in IP_SET IP_SET_BITMAP_IP IP_SET_BITMAP_IPMAC IP_SET_BITMAP_PORT IP_SET_HASH_IP IP_SET_HASH_IPMARK IP_SET_HASH_IPPORT IP_SET_HASH_IPPORTIP IP_SET_HASH_IPPORTNET IP_SET_HASH_IPMAC IP_SET_HASH_MAC IP_SET_HASH_NETPORTNET IP_SET_HASH_NET IP_SET_HASH_NETNET IP_SET_HASH_NETPORT IP_SET_HASH_NETIFACE IP_SET_LIST_SET NETFILTER_XT_MATCH_ADDRTYPE NETFILTER_XT_SET NETFILTER_XT_TARGET_LOG NETFILTER_XT_MATCH_RECENT IP6_NF_NAT IP6_NF_TARGET_MASQUERADE IP_NF_TARGET_REJECT IP6_NF_TARGET_REJECT TCP_CONG_ADVANCED TCP_CONG_BBR TCP_CONG_CUBIC TCP_CONG_BIC TCP_CONG_WESTWOOD TCP_CONG_HTCP NET_SCH_FQ NET_SCH_FQ_CODEL NET_SCH_CAKE NET_ACT_CONNMARK IP_NF_TARGET_TTL IP6_NF_TARGET_HL IP6_NF_MATCH_HL WIREGUARD CIFS NETWORK_FILESYSTEMS KEYS CIFS_XATTR CIFS_POSIX; do
    cfg_set "CONFIG_$c" y
  done
  cfg_set CONFIG_IP_SET_MAX 65534
  if grep -q 'config TCP_CONG_BBR3' "$COMMON/net/ipv4/Kconfig" 2>/dev/null; then
    cfg_set CONFIG_TCP_CONG_BBR3 y; cfg_set CONFIG_DEFAULT_BBR3 y; cfg_set CONFIG_DEFAULT_TCP_CONG '"bbr3"'
  else
    cfg_set CONFIG_DEFAULT_BBR y; cfg_set CONFIG_DEFAULT_TCP_CONG '"bbr"'
  fi
}

apply_rekernel() {
  log "apply Re-Kernel (built-in)"
  local tmp=/tmp/rekernel
  rm -rf "$tmp"
  if ! git clone --depth 1 https://github.com/Sakion-Team/Re-Kernel.git "$tmp" >> "$LOGROOT/ladder.log" 2>&1; then
    log "Re-Kernel clone 失败"; return 1
  fi
  rm -rf "$COMMON/drivers/rekernel"; mkdir -p "$COMMON/drivers/rekernel"
  cp -a "$tmp/LKM-Source/." "$COMMON/drivers/rekernel/"
  sed -i 's/^obj-m := rekernel\.o$/obj-$(CONFIG_REKERNEL) += rekernel.o/' "$COMMON/drivers/rekernel/Makefile"
  grep -qF 'ccflags-$(CONFIG_REKERNEL_LEGACY_NETLINK) += -DLEGACY_NETLINK' "$COMMON/drivers/rekernel/Makefile" || echo 'ccflags-$(CONFIG_REKERNEL_LEGACY_NETLINK) += -DLEGACY_NETLINK' >> "$COMMON/drivers/rekernel/Makefile"
  sed -i '/^[[:space:]]*depends on MODULES[[:space:]]*$/d' "$COMMON/drivers/rekernel/Kconfig"
  grep -qF 'source "drivers/rekernel/Kconfig"' "$COMMON/drivers/Kconfig" || sed -i '/^endmenu$/i source "drivers/rekernel/Kconfig"' "$COMMON/drivers/Kconfig"
  grep -qF 'obj-$(CONFIG_REKERNEL) += rekernel/' "$COMMON/drivers/Makefile" || echo 'obj-$(CONFIG_REKERNEL) += rekernel/' >> "$COMMON/drivers/Makefile"
  cfg_set CONFIG_REKERNEL y; cfg_set CONFIG_REKERNEL_NETWORK y
}

apply_nomount() {
  log "apply NoMount"
  # 修正：raw.githubusercontent 在 ECS 不通 → 直接 git clone dev 后用仓库内 setup.sh
  if [ ! -d "$COMMON/NoMount/.git" ]; then
    ( cd "$COMMON" && timeout 90 git clone --depth 1 -b dev https://github.com/maxsteeel/nomount NoMount ) >> "$LOGROOT/ladder.log" 2>&1 || { log "NoMount clone 失败"; return 1; }
  fi
  ( cd "$COMMON" && bash "$COMMON/NoMount/kernel/setup.sh" dev ) >> "$LOGROOT/ladder.log" 2>&1 || return 1
  [ -L "$COMMON/fs/nomount" ] || { log "NoMount fs/nomount symlink missing"; return 1; }
  cfg_set CONFIG_NOMOUNT y
  log "NoMount applied OK"
}

main() {
  if [ "${1:-}" = "preflight" ]; then preflight; exit $?; fi
  preflight || exit $?
  build_variant V0-thin-baseline thin || exit $?
  apply_bbg || die "BBG apply failed (see $LOGROOT/ladder.log)"
  build_variant V1-plus-bbg thin || exit $?
  apply_networking || die "networking apply failed"
  build_variant V2-plus-network thin || exit $?
  apply_rekernel || die "ReKernel apply failed"
  build_variant V3-plus-rekernel thin || exit $?
  apply_nomount || die "NoMount apply failed"
  build_variant V4-all-features-thin thin || exit $?
  log "LADDER DONE: V0..V4 artifacts under $LOGROOT"
}
main "$@"
