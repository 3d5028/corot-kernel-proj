#!/bin/bash
# corot 5.15.227 GKI —— 拉到仓库就能直接编译的一步到位脚本
#
# 目标：全新 Ubuntu 22.04/24.04 ECS（root）→ 直接出 全功能 + LTO=full 的 Image。
# 用法：
#   bash scripts/one_shot_build.sh            # 全程（环境 + 全功能 + full LTO）
#   bash scripts/one_shot_build.sh preflight   # 只做环境 + 预检
#
# 关键事实（已实测，别再猜）：
#  - 内核源码 5.15.227 镜像：TapasKitchen/kernel_common-android13-5.15-lts 分支 17
#  - KernelSU：SukiSU-Nova 的 builtin 分支（内置 SUSFS，uapi 6，版本 30000+count-4001）
#    ★ 内核 uapi 6，而管理器/main 的 ksud 是 uapi 7 → 开机阶段会被 ksud 报
#      "UAPI version mismatch ... skip on_post_fs_data" 而整段跳过（模块全不生效）。
#     所以 version_spoof 只能改 version，绝对不能改 uapi（改成 7 会加剧不匹配）。
#  - 工具链：apt clang-18 实测可编可启动（full LTO 也已验证）。
#  - 功能全开：BBG + BBRv3/IPSet/Qdisc/WG/CIFS + Re-Kernel + NoMount + KSU/SUSFS + zram
#  - KPM 必须关（内核 # CONFIG_KPM is not set；开着会 bootloop）
set -u

WORK=${WORK:-/root/build}
KR=$WORK/android13-5.15-227
K=$KR/common
WS=$WORK/GKI_KernelSU_SUSFS
LTO=${LTO:-full}
LOGS=$WORK/logs
OUT=${OUT:-$WORK/out}
mkdir -p "$LOGS" "$OUT"

log() { echo "[$(date '+%F %T')] $*"; }
die() { log "FATAL: $*"; exit 1; }

# ---------------------------------------------------------------- 0. apt
apt_install() {
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq >>"$LOGS/apt.log" 2>&1 || true
  apt-get install -y -qq \
    bc bison build-essential ccache cpio flex gawk gzip jq \
    libelf-dev libncurses-dev libssl-dev python3 python3-magic \
    unzip zip zstd curl wget git ca-certificates clang-18 lld-18 \
    >>"$LOGS/apt.log" 2>&1 || die "apt install failed (see $LOGS/apt.log)"
  for c in clang ld.lld ccache zip python3 git curl; do
    command -v "$c" >/dev/null || die "missing host tool: $c"
  done
  log "apt deps OK: $(clang --version | head -1)"
}

# ---------------------------------------------------------------- 1. 内核源码 5.15.227
fetch_source() {
  if [ -f "$K/Makefile" ] && grep -q '^SUBLEVEL = 227$' "$K/Makefile" 2>/dev/null; then
    log "source cached (SUBLEVEL=227)"; return
  fi
  mkdir -p "$K"
  local tgz=$WORK/common-227.tar.gz
  if [ ! -s "$tgz" ]; then
    # GitHub 镜像仓库；走 codeload tarball（raw.githubusercontent 在部分 ECS 被 reset）
    timeout 900 curl -fsSL --connect-timeout 30 --retry 3 -o "$tgz" \
      "https://codeload.github.com/TapasKitchen/kernel_common-android13-5.15-lts/tar.gz/refs/heads/17" \
      || die "kernel source tarball download failed"
  fi
  tar xzf "$tgz" -C "$K" --strip-components=1 || die "untar failed"
  grep -q '^SUBLEVEL = 227$' "$K/Makefile" || die "SUBLEVEL != 227 after untar"
  log "source OK ($K)"
}

# ---------------------------------------------------------------- 2. 构建脚本 + build-tools
fetch_buildsys() {
  if [ ! -f "$KR/build/build.sh" ]; then
    rm -rf "$WORK/kbuild"
    git clone --depth 1 -b master-kernel-build-2022 \
      https://github.com/aosp-mirror-neo/kernel_build "$WORK/kbuild" >>"$LOGS/kbuild.log" 2>&1 \
      || die "kernel_build clone failed"
    mkdir -p "$KR/build"; cp -a "$WORK/kbuild/." "$KR/build/"
  fi
  if [ ! -e "$KR/prebuilts/build-tools" ]; then
    rm -rf "$WORK/kbt"
    git clone --depth 1 -b master-kernel-build-2022 \
      https://github.com/aosp-mirror-neo/kernel_prebuilts_build-tools "$WORK/kbt" >>"$LOGS/kbt.log" 2>&1 \
      || die "build-tools clone failed"
    mkdir -p "$KR/prebuilts"; ln -sfn "$WORK/kbt" "$KR/prebuilts/build-tools"
    ln -sfn "$WORK/kbt" "$KR/prebuilts/kernel-build-tools"
  fi
  # clang-18 直接软链为 build.sh 期望的 clang-r450784e 目录名
  mkdir -p "$KR/prebuilts/clang/host/linux-x86"
  ln -sfn /usr/lib/llvm-18 "$KR/prebuilts/clang/host/linux-x86/clang-r450784e"
  log "build system OK ($(ls -d "$KR/prebuilts/clang/host/linux-x86/clang-r450784e"))"
}

# ---------------------------------------------------------------- 3. KernelSU(builtin) + SUSFS
fetch_ksu() {
  [ -d "$WS/.git" ] || git clone -b dev https://github.com/3d5028/GKI_KernelSU_SUSFS.git "$WS" >>"$LOGS/ksu.log" 2>&1 || die "WS clone failed"
  if [ ! -d "$KR/KernelSU" ]; then
    # builtin：SukiSU-Nova 内置 SUSFS 的那一支（uapi 6）
    git clone -b builtin https://github.com/SukiSU-Nova/SukiSU-Nova.git "$KR/KernelSU" >>"$LOGS/ksu.log" 2>&1 \
      || die "SukiSU-Nova builtin clone failed"
  fi
  ( cd "$K" && mkdir -p drivers && cd drivers \
    && { [ -e kernelsu ] || ln -sfn "$(realpath --relative-to="$K/drivers" "$KR/KernelSU/kernel")" kernelsu; } \
    && { grep -q kernelsu Makefile || printf '\nobj-$(CONFIG_KSU) += kernelsu\n' >> Makefile; } \
    && { grep -q 'drivers/kernelsu/Kconfig' Kconfig || sed -i '/endmenu/i source "drivers/kernelsu/Kconfig"' Kconfig; } ) \
     >>"$LOGS/ksu.log" 2>&1 || true
  if [ ! -d "$WS/susfs4ksu" ]; then
    git clone -b gki-android13-5.15 https://gitlab.com/simonpunk/susfs4ksu.git "$WS/susfs4ksu" >>"$LOGS/ksu.log" 2>&1 \
      || log "WARN: susfs4ksu clone failed (需要时手工补)"
  fi
  if [ -x "$WS/scripts/susfs_fixes/apply.sh" ]; then
    ( cd "$KR" && ANDROID_VERSION=android13 KERNEL_VERSION=5.15 KSU_VARIANT=SukiSU \
        OS_PATCH_LEVEL=lts SUB_LEVEL=227 KERNEL_ROOT=$KR SUSFS4KSU=$WS/susfs4ksu \
        KERNEL_PATCHES=$WS/kernel_patches ZZH_PATCHES=$WS LEGACY_SUKISU_CONFIG= \
        bash "$WS/scripts/susfs_fixes/apply.sh" ) >>"$LOGS/ksu.log" 2>&1 \
      || log "WARN: susfs apply 有问题，检查 $LOGS/ksu.log"
  fi
  log "KSU + SUSFS OK"
}

# ---------------------------------------------------------------- 4. 证书烘焙（可选：CERT=/path/cert.der）
bake_cert() {
  local der=${CERT:-$WORK/cert.der}
  [ -f "$der" ] || { log "WARN: $der 不存在，跳过证书烘焙（自签管理器不会被内核加冕）"; return; }
  python3 - "$KR" "$der" <<'PY'
import hashlib, pathlib, re, sys
kr, der = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]).read_bytes()
size, sha = len(der), hashlib.sha256(der).hexdigest()
for cand in pathlib.Path(kr, "KernelSU").rglob("apk_sign.*"):
    txt = cand.read_text()
    if "aligned-manager" in txt: break
    m = re.search(r"apk_sign_keys\s*\[\s*\]\s*=\s*\{", txt)
    if not m: continue
    entry = '    { 0x%x, "%s" }, // aligned-manager\n' % (size, sha)
    cand.write_text(txt[:m.end()] + "\n" + entry + txt[m.end():])
    print("baked", cand, size, sha[:16]); break
PY
  grep -rqs 'aligned-manager' "$KR/KernelSU/kernel/" && log "cert baked OK" || log "WARN: cert not baked"
}

# ---------------------------------------------------------------- 5. defconfig / build.config
fix_build_cfg() {
  local def=$K/arch/arm64/configs/gki_defconfig
  # 让 build.sh 不再校验我们追加的符号
  sed -i 's/POST_DEFCONFIG_CMDS="check_defconfig"/POST_DEFCONFIG_CMDS=""/' "$K/build.config.gki" 2>/dev/null || true
  sed -i 's/BUILD_SYSTEM_DLKM=1/BUILD_SYSTEM_DLKM=0/' "$K/build.config.gki.aarch64" 2>/dev/null || true
  # NDK_TRIPLE 存在但 ndk 没拉（tarball 无 prebuilts/ndk）会让 build.sh 直接退出
  if [ -f "$K/build.config.aarch64" ]; then sed -i 's/^NDK_TRIPLE=.*/NDK_TRIPLE=/' "$K/build.config.aarch64"; fi
  # KSU 基础
  echo 'CONFIG_KSU=y' >> "$def"
  # KPM 必须关（开着 bootloop）
  sed -i '/^CONFIG_KPM=/d; /^# CONFIG_KPM is not set/d' "$def"
  echo '# CONFIG_KPM is not set' >> "$def"
  log "build.config / defconfig 基础修正 OK"
}

# ---------------------------------------------------------------- 6. 功能全开（逐项）
cfg_set() { # cfg_set CONFIG_X y|"str"
  local k="$1" v="$2" def=$K/arch/arm64/configs/gki_defconfig
  if grep -q "^${k}=" "$def"; then sed -i "s|^${k}=.*|${k}=${v}|" "$def"
  elif grep -q "^# ${k} is not set" "$def"; then sed -i "s|^# ${k} is not set|${k}=${v}|" "$def"
  else echo "${k}=${v}" >> "$def"; fi
}
apply_all_features() {
  log "应用功能全开..."
  # --- BBG (防格机) ---
  local bbg=$WORK/Baseband-guard-main
  if [ ! -d "$bbg" ]; then
    rm -rf "$WORK/bbg"
    git clone --depth 1 https://github.com/vc-teahouse/Baseband-guard.git "$WORK/bbg" >>"$LOGS/feat.log" 2>&1 || log "WARN: BBG clone 失败"
    bbg=$WORK/bbg
  fi
  if [ -f "$bbg/setup.sh" ]; then
    ( cd "$K" && bash "$bbg/setup.sh" ) >>"$LOGS/feat.log" 2>&1 || true
    [ -e "$K/security/baseband-guard" ] || log "WARN: BBG 未进树（检查 setup.sh 输出）"
    # 保证 LSM default 含 baseband_guard
    sed -i '/^config LSM$/,/^help$/{ /^[[:space:]]*default/ { /baseband_guard/! s/selinux/selinux,baseband_guard/ } }' "$K/security/Kconfig"
    cfg_set CONFIG_BBG y
  fi
  # --- 网络增强（BBRv3 / IPSet / Qdisc / WG / CIFS）---
  local wsnet=$WS/kernel_patches/common/bbrv3
  local bp=""
  for cand in "$wsnet/0001-net-tcp-backport-BBRv3-to-android13-5.15-lts.patch" "$wsnet/0001-net-tcp-backport-BBRv3-to-android13-5.15.patch"; do
    [ -f "$cand" ] && { bp=$cand; break; }
  done
  if [ -n "$bp" ]; then
    ( cd "$K" && ( patch -p1 --dry-run < "$bp" >/dev/null 2>&1 && patch -p1 --no-backup-if-mismatch < "$bp" ) ) >>"$LOGS/feat.log" 2>&1 || log "WARN: BBRv3 patch 未应用"
  else
    log "WARN: 未找到 BBRv3 补丁（检查 $wsnet）"
  fi
  for c in IP_SET IP_SET_BITMAP_IP IP_SET_BITMAP_IPMAC IP_SET_BITMAP_PORT \
           IP_SET_HASH_IP IP_SET_HASH_IPMARK IP_SET_HASH_IPPORT IP_SET_HASH_IPPORTIP \
           IP_SET_HASH_IPPORTNET IP_SET_HASH_IPMAC IP_SET_HASH_MAC IP_SET_HASH_NETPORTNET \
           IP_SET_HASH_NET IP_SET_HASH_NETNET IP_SET_HASH_NETPORT IP_SET_HASH_NETIFACE \
           IP_SET_LIST_SET NETFILTER_XT_MATCH_ADDRTYPE NETFILTER_XT_SET NETFILTER_XT_TARGET_LOG \
           NETFILTER_XT_MATCH_RECENT IP6_NF_NAT IP6_NF_TARGET_MASQUERADE IP_NF_TARGET_REJECT \
           IP6_NF_TARGET_REJECT TCP_CONG_ADVANCED TCP_CONG_BBR TCP_CONG_CUBIC TCP_CONG_BIC \
           TCP_CONG_WESTWOOD TCP_CONG_HTCP NET_SCH_FQ NET_SCH_FQ_CODEL NET_SCH_CAKE \
           NET_ACT_CONNMARK IP_NF_TARGET_TTL IP6_NF_TARGET_HL IP6_NF_MATCH_HL WIREGUARD \
           CIFS NETWORK_FILESYSTEMS KEYS CIFS_XATTR CIFS_POSIX; do
    cfg_set "CONFIG_$c" y
  done
  cfg_set CONFIG_IP_SET_MAX 65534
  if grep -q 'config TCP_CONG_BBR3' "$K/net/ipv4/Kconfig" 2>/dev/null; then
    cfg_set CONFIG_TCP_CONG_BBR3 y; cfg_set CONFIG_DEFAULT_BBR3 y; cfg_set CONFIG_DEFAULT_TCP_CONG '"bbr3"'
  else
    cfg_set CONFIG_DEFAULT_BBR y; cfg_set CONFIG_DEFAULT_TCP_CONG '"bbr"'
  fi
  # --- Re-Kernel ---
  rm -rf "$WORK/rekernel"
  if git clone --depth 1 https://github.com/Sakion-Team/Re-Kernel.git "$WORK/rekernel" >>"$LOGS/feat.log" 2>&1; then
    rm -rf "$K/drivers/rekernel"; mkdir -p "$K/drivers/rekernel"
    cp -a "$WORK/rekernel/LKM-Source/." "$K/drivers/rekernel/"
    sed -i 's/^obj-m := rekernel\.o$/obj-$(CONFIG_REKERNEL) += rekernel.o/' "$K/drivers/rekernel/Makefile"
    grep -qF 'ccflags-$(CONFIG_REKERNEL_LEGACY_NETLINK)' "$K/drivers/rekernel/Makefile" || \
      echo 'ccflags-$(CONFIG_REKERNEL_LEGACY_NETLINK) += -DLEGACY_NETLINK' >> "$K/drivers/rekernel/Makefile"
    sed -i '/^[[:space:]]*depends on MODULES[[:space:]]*$/d' "$K/drivers/rekernel/Kconfig"
    grep -qF 'source "drivers/rekernel/Kconfig"' "$K/drivers/Kconfig" || sed -i '/^endmenu$/i source "drivers/rekernel/Kconfig"' "$K/drivers/Kconfig"
    grep -qF 'obj-$(CONFIG_REKERNEL) += rekernel/' "$K/drivers/Makefile" || echo 'obj-$(CONFIG_REKERNEL) += rekernel/' >> "$K/drivers/Makefile"
    cfg_set CONFIG_REKERNEL y; cfg_set CONFIG_REKERNEL_NETWORK y
  else
    log "WARN: Re-Kernel clone 失败"
  fi
  # --- NoMount ---
  if [ ! -d "$K/NoMount/.git" ]; then
    ( cd "$K" && timeout 120 git clone --depth 1 -b dev https://github.com/maxsteeel/nomount NoMount ) >>"$LOGS/feat.log" 2>&1 || log "WARN: NoMount clone 失败"
  fi
  if [ -f "$K/NoMount/kernel/setup.sh" ]; then
    ( cd "$K" && bash "$K/NoMount/kernel/setup.sh" dev ) >>"$LOGS/feat.log" 2>&1 || log "WARN: NoMount setup 失败"
    [ -L "$K/fs/nomount" ] || log "WARN: fs/nomount 软链缺失"
    cfg_set CONFIG_NOMOUNT y
  fi
  # --- SUSFS 配置项 ---
  for s in CONFIG_KSU_SUSFS CONFIG_KSU_SUSFS_SUS_PATH CONFIG_KSU_SUSFS_SUS_MOUNT \
           CONFIG_KSU_SUSFS_SUS_KSTAT CONFIG_KSU_SUSFS_SPOOF_UNAME CONFIG_KSU_SUSFS_ENABLE_LOG \
           CONFIG_KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS CONFIG_KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG \
           CONFIG_KSU_SUSFS_OPEN_REDIRECT CONFIG_KSU_SUSFS_SUS_MAP; do
    cfg_set "$s" y
  done
  log "功能全开完成"
}

# ---------------------------------------------------------------- 7. 预检
preflight() {
  local ok=0
  grep -q '^SUBLEVEL = 227$' "$K/Makefile" || { log "FAIL SUBLEVEL != 227"; ok=1; }
  [ -x "$KR/build/build.sh" ] || [ -f "$KR/build/build.sh" ] || { log "FAIL missing build/build.sh"; ok=1; }
  clang --version | grep -q . || { log "FAIL clang missing"; ok=1; }
  grep -q '^CONFIG_KSU=' "$K/arch/arm64/configs/gki_defconfig" || { log "FAIL CONFIG_KSU not set"; ok=1; }
  grep -rqs 'aligned-manager' "$KR/KernelSU/kernel/" || log "WARN cert not baked (manager 不会被加冕)"
  local rej=$(find "$K" -name '*.rej' 2>/dev/null | wc -l)
  [ "$rej" = 0 ] || log "WARN: $rej 个 .rej 残留"
  [ $ok = 0 ] && log "PREFLIGHT PASS" || { log "PREFLIGHT FAIL"; return 1; }
}

# ---------------------------------------------------------------- 8. 构建（LTO=full）
run_build() {
  local CL=$(readlink -f /usr/lib/llvm-18)/bin/clang
  [ -x "$CL" ] || die "clang-18 not found at $CL"
  export PATH="/usr/lib/llvm-18/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
  local blog=$OUT/build-$LTO.log
  log "开始编译 LTO=$LTO ... (日志 $blog)"
  ( cd "$KR" && HERMETIC_TOOLCHAIN=0 \
      LTO="$LTO" BUILD_CONFIG=common/build.config.gki.aarch64 \
      CC="ccache $CL" \
      KBUILD_BUILD_TIMESTAMP="$(date -u '+%a %b %d %T UTC %Y')" \
      KBUILD_BUILD_VERSION=1 \
      SOURCE_DATE_EPOCH=$(date +%s) \
      bash build/build.sh -j"$(nproc)" ) > "$blog" 2>&1
  local rc=$?
  if [ $rc -ne 0 ]; then
    log "BUILD FAIL rc=$rc；错误摘要："
    grep -nE 'error:|Error [0-9]+|undefined reference|No such file' "$blog" | head -40
    return $rc
  fi
  local dist=$KR/out/android13-5.15/dist
  local res=$OUT/result
  mkdir -p "$res"
  for f in Image Image.gz Image.lz4 vmlinux; do
    [ -f "$dist/$f" ] && cp -v "$dist/$f" "$res/"
  done
  [ -f "$KR/out/android13-5.15/common/.config" ] && \
    grep -E '^CONFIG_(LTO_CLANG_FULL|LTO_CLANG_THIN|KSU|KSU_SUSFS|BBG|REKERNEL|NOMOUNT|TCP_CONG_BBR3|DEFAULT_TCP_CONG|KPM)' \
      "$KR/out/android13-5.15/common/.config" > "$res/config-key.txt"
  ( cd "$res" && sha256sum Image Image.gz Image.lz4 > SHA256SUMS.txt 2>/dev/null )
  strings "$res/Image" 2>/dev/null | grep -m1 'Linux version' > "$res/version.txt"
  log "BUILD OK（LTO=$LTO）产物在 $res"
}

main() {
  log "=== one_shot_build $(date -Is)  LTO=$LTO ==="
  apt_install
  fetch_source
  fetch_buildsys
  fetch_ksu
  bake_cert
  fix_build_cfg
  apply_all_features
  preflight || exit 2
  [ "${1:-}" = "preflight" ] && exit 0
  run_build
}
main "$@"
