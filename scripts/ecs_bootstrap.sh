#!/bin/bash
# corot-kernel-proj: ECS 一键部署（English key comments, minimal）
# 目标：从零把一台 Ubuntu 22.04/24.04 ECS 变成可编译 corot 5.15.227 GKI 的机器。
# 幂等：每步可重入；已存在则跳过。日志在 /root/build/logs/。
#
# 用法： bash ecs_bootstrap.sh [--skip-lfs]
# 环境（可在 ecos 上通过 ~/.config/corot.env 覆盖）：
#   WORK=/root/build DIR
#   KSU_FORK=https://git.nya.shirkneko.top:20003/shirkneko/SukiSU  (builtin 分支)
#   WS_REPO=https://github.com/3d5028/GKI_KernelSU_SUSFS.git      (dev 分支，剧本/配置/补丁)
set -u
WORK=${WORK:-/root/build}
LOGS=$WORK/logs
mkdir -p "$LOGS"

log() { echo "[$(date '+%F %T')] $*" | tee -a "$LOGS/bootstrap.log"; }
die() { log "FATAL: $*"; exit 1; }

# ---------------------------------------------------------------- 1. 依赖
apt_install() {
  local pkgs=(bc bison build-essential ccache cpio flex gawk gzip jq libelf-dev \
              libncurses-dev libssl-dev python3 python3-magic unzip zip zstd \
              curl wget git ca-certificates)
  apt-get update -qq >>"$LOGS/apt.log" 2>&1 || true
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${pkgs[@]}" >>"$LOGS/apt.log" 2>&1 \
    || die "apt install failed (see $LOGS/apt.log)"
  log "host deps OK"
}

# ---------------------------------------------------------------- 2. AOSP 源码
fetch_aosp() {
  local KR=$WORK/android13-5.15-227
  if [ -f "$KR/common/Makefile" ] && grep -q '^SUBLEVEL = 227$' "$KR/common/Makefile"; then
    log "aosp source cached (SUBLEVEL=227)"; return
  fi
  mkdir -p "$KR"
  # 说明（踩坑）：官方 googlesource 在这台 ECS 上 TLS 会 reset；可用的两条路：
  #   A) git clone https://github.com/<mirror>/kernel_common (android13-5.15-lts 分支)
  #   B) 从其他机器 tar 过来 ./dl/common.tar.gz，再 `tar xzf -C $KR --strip-components=1`
  # 下面的 tarball URL 是 AOSP gitiles 的 archive 接口（可用国内镜像替换）。
  local dl=$KR/dl-common.tar.gz
  if [ ! -s "$dl" ]; then
    log "downloading kernel common android13-5.15-lts tarball ..."
    for url in \
      "https://android.googlesource.com/kernel/common/+archive/refs/heads/android13-5.15-lts.tar.gz" \
      "https://mirrors.tuna.tsinghua.edu.cn/git/AOSP/kernel/common/+archive/refs/heads/android13-5.15-lts.tar.gz" ; do
      if timeout 600 curl -fsSL --connect-timeout 30 --retry 3 -o "$dl" "$url"; then break; fi
      rm -f "$dl"
    done
  fi
  [ -s "$dl" ] || die "kernel source tarball download failed; see comments above (alternatives A/B)"
  # tarball 顶层就是 common 内容 → 直接解到 $KR/common
  mkdir -p "$KR/common" && tar xzf "$dl" -C "$KR/common" || die "untar failed"
  grep -q '^SUBLEVEL = 227$' "$KR/common/Makefile" || die "SUBLEVEL != 227 after untar"
  log "aosp source OK ($KR/common)"
}

# ---------------------------------------------------------------- 3. 预编译工具链
fetch_prebuilts() {
  local KR=$WORK/android13-5.15-227
  mkdir -p "$KR/prebuilts"
  # Kernel build-tools（build/ 脚本需要）
  if [ ! -e "$KR/prebuilts/build-tools" ]; then
    if [ -d "$WORK/kbt-bfsu" ]; then ln -sfn "$WORK/kbt-bfsu" "$KR/prebuilts/build-tools"
    else git clone --depth 1 https://android.googlesource.com/kernel/prebuilts/build-tools -b android13-5.15 "$WORK/kbt-bfsu" >>"$LOGS/prebuilts.log" 2>&1 \
         || die "build-tools clone failed"; ln -sfn "$WORK/kbt-bfsu" "$KR/prebuilts/build-tools"; fi
  fi
  # NDK r23（BCC/DTB 用）
  if [ ! -e "$KR/prebuilts/ndk-r23" ]; then
    if [ -d "$WORK/prebuilts-ndk-r23" ]; then ln -sfn "$WORK/prebuilts-ndk-r23" "$KR/prebuilts/ndk-r23"
    else git clone --depth 1 https://android.googlesource.com/platform/prebuilts/ndk -b r23 "$WORK/prebuilts-ndk-r23" >>"$LOGS/prebuilts.log" 2>&1 \
         || die "ndk clone failed"; ln -sfn "$WORK/prebuilts-ndk-r23" "$KR/prebuilts/ndk-r23"; fi
  fi
  # 构建脚本：$KR/build 来自 kernel/prebuilts/build 或 kernel/common 的 build/ (repo 中的 build/build.sh)
  if [ ! -e "$KR/build/build.sh" ]; then
    git clone --depth 1 https://android.googlesource.com/kernel/prebuilts/build -b android13-5.15 "$WORK/kernel-build" >>"$LOGS/prebuilts.log" 2>&1 || true
    [ -f "$WORK/kernel-build/build.sh" ] && cp -r "$WORK/kernel-build/." "$KR/build/"
  fi
  # 官方 clang-r450784e（Android 13-5.15 默认）: 优先稀疏克隆并拉 LFS 大文件
  if [ ! -x "$WORK/clang-r450784e/bin/clang" ]; then
    local CL=$WORK/clang-r450784e
    log "fetching official clang-r450784e (sparse + LFS)..."
    git clone --filter=blob:none --sparse -b android13-5.15 \
      https://github.com/LeafOS-experimental/android_prebuilts_clang_kernel_linux-x86_clang-r450784e "$CL" >>"$LOGS/clang.log" 2>&1 || true
    ( cd "$CL" && git sparse-checkout set bin lib64 2>/dev/null || true
      git checkout -b leaf-4.0 origin/leaf-4.0 2>/dev/null || true )
    [ -x "$CL/bin/clang" ] && "$CL/bin/clang" --version | head -2 | tee -a "$LOGS/clang.log"
  fi
  mkdir -p "$KR/prebuilts/clang/host/linux-x86"
  ln -sfn "$WORK/clang-r450784e" "$KR/prebuilts/clang/host/linux-x86/clang-r450784e"
  "$KR/prebuilts/clang/host/linux-x86/clang-r450784e/bin/clang" --version | grep -q '14\.0\.7' \
    || die "clang-r450784e not 14.0.7 (do NOT fall back to system clang)"
  log "prebuilts OK"
  # LFS 大文件（4 个 od|size 固定）用分块下载脚本，可从 https://media.githubusercontent.com/media/...
  if [ "${1:-}" != "--skip-lfs" ] && [ -x "$(dirname "$0")/fetch_lfs_par.py" ]; then
    python3 "$(dirname "$0")/fetch_lfs_par.py" || log "LFS 下载失败（可重跑）"
  fi
}

# ---------------------------------------------------------------- 4. KernelSU + SUSFS + stock 伪装
fetch_ksu() {
  local KR=$WORK/android13-5.15-227 WS=$WORK/GKI_KernelSU_SUSFS
  [ -d "$WS/.git" ] || git clone -b dev https://github.com/3d5028/GKI_KernelSU_SUSFS.git "$WS" >>"$LOGS/ksu.log" 2>&1
  # KernelSU builtin 分支（SukiSU-Nova builtin）
  if [ ! -d "$KR/KernelSU" ]; then
    git clone https://git.nya.shirkneko.top:20003/shirkneko/SukiSU "$KR/KernelSU" >>"$LOGS/ksu.log" 2>&1 \
      || git clone -b builtin https://github.com/SukiSU-Nova/SukiSU-Nova "$KR/KernelSU" >>"$LOGS/ksu.log" 2>&1
    ( cd "$KR/KernelSU" && git checkout builtin ) >>"$LOGS/ksu.log" 2>&1 || true
  fi
  # 挂到 drivers/（$KR/common? build.sh 的 KernelSU hook 在 $KR 顶层，下面用 common 版本）
  local K=$KR/common
  ( cd "$K/drivers" && [ -e kernelsu ] || ln -sfn "$(realpath --relative-to="$K/drivers" "$KR/KernelSU/kernel")" kernelsu
    grep -q kernelsu Makefile || printf '\nobj-$(CONFIG_KSU) += kernelsu/\n' >> Makefile
    grep -q 'drivers/kernelsu/Kconfig' Kconfig || sed -i '/endmenu/i source "drivers/kernelsu/Kconfig"' Kconfig
  ) >>"$LOGS/ksu.log" 2>&1
  # stock 伪装：把 config_data 指向 stock_defconfig（$WS/config/stock_defconfig 或 $WORK/stock_defconfig）
  local stock=$WS/config/stock_defconfig
  [ -f "$stock" ] || stock=$WORK/stock_defconfig
  if [ -f "$stock" ]; then
    cp "$stock" "$K/arch/arm64/configs/stock_defconfig"
    ( cd "$K" && sed -i 's|$(obj)/config_data: $(KCONFIG_CONFIG) FORCE|$(obj)/config_data: arch/arm64/configs/stock_defconfig FORCE|' kernel/Makefile 2>/dev/null || true
      sed -i 's/check_defconfig//' build.config.gki 2>/dev/null || true )
    log "stock_defconfig 伪装已应用 ($(sha256sum "$stock" | cut -c1-16)…)"
  else
    log "WARN: 没有 stock_defconfig, 跳过伪装"
  fi
  # SUSFS 补丁
  if [ ! -d "$WS/susfs4ksu" ]; then
    git clone -b gki-android13-5.15 https://gitlab.com/simonpunk/susfs4ksu.git "$WS/susfs4ksu" >>"$LOGS/ksu.log" 2>&1 || log "WARN susfs clone failed"
  fi
  # SUSFS 补丁（apply.sh 需要的工作目录是 $KR，环境变量也照 CI 传）
  if [ -x "$WS/scripts/susfs_fixes/apply.sh" ]; then
    ( cd "$KR" && ANDROID_VERSION=android13 KERNEL_VERSION=5.15 KSU_VARIANT=SukiSU \
        OS_PATCH_LEVEL=lts SUB_LEVEL=227 KERNEL_ROOT=$KR SUSFS4KSU=$WS/susfs4ksu \
        KERNEL_PATCHES=$WS/kernel_patches ZZH_PATCHES=$WS LEGACY_SUKISU_CONFIG= \
        bash "$WS/scripts/susfs_fixes/apply.sh" ) >>"$LOGS/ksu.log" 2>&1 || log "susfs apply 请检查（日志 $LOGS/ksu.log）"
  fi
  # zram lz4k 接管（$WS/zram/ 与 SukiSU_patch/other/zram 均来自 fork 仓库）
  if [ -d "$WS/zram/lz4" ]; then
    ( cd "$K" && cp -r "$WS/zram/lz4/." "$K/lib/lz4/" && cp -r "$WS/zram/include/linux/." "$K/include/linux/" \
      && bash "$WS/zram/apply_lz4_neon.sh" ) >>"$LOGS/ksu.log" 2>&1 || log "zram lz4 增强请检查"
  fi
  log "KSU/SUSFS/zram OK"
}

# ---------------------------------------------------------------- 5. 证书烘焙（按当前设备同源，值从 $WORK/stock_defconfig 附近的 cert.der）
bake_cert() {
  local KR=$WORK/android13-5.15-227
  local der=$WORK/cert.der
  [ -f "$der" ] || { log "WARN: $der 不存在，跳过证书烘焙（需要你的同编签名证书）"; return; }
  python3 - "$KR" "$der" <<'PY'
import hashlib, pathlib, re, sys
kr, der = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]).read_bytes()
size, sha = len(der), hashlib.sha256(der).hexdigest()
print("cert", size, sha)
for cand in pathlib.Path(kr, "KernelSU", "kernel").rglob("apk_sign.*"):
    txt = cand.read_text()
    m = re.search(r"apk_sign_keys\s*\[\s*\]\s*=\s*\{", txt)
    if m and "aligned-manager" not in txt:
        entry = '    { 0x%x, "%s" }, // aligned-manager\n' % (size, sha)
        cand.write_text(txt[:m.end()] + "\n" + entry + txt[m.end():])
        print("baked", cand); break
PY
  log "证书烘焙完成"
}

# ---------------------------------------------------------------- 6. 预检
preflight_check() {
  local KR=$WORK/android13-5.15-227
  for f in "$KR/build/build.sh" "$KR/build/kernel/build.sh" "$KR/common/build.config.gki.aarch64" "$KR/common/build.config.gki" "$KR/common/kernel/Makefile"; do [ -e "$f" ] || die "missing $f"; done
  [ -f "$KR/common/Makefile" ] || die "$KR/common/Makefile missing"
  grep -q '^SUBLEVEL = 227$' "$KR/common/Makefile" || die "SUBLEVEL != 227"
  [ "$(find "$KR/common" -name '*.rej' 2>/dev/null | wc -l)" = 0 ] || die "存在 .rej 残留"
  [ -x "$WORK/clang-r450784e/bin/clang" ] || die "clang-r450784e missing at $WORK/clang-r450784e"
  "$WORK/clang-r450784e/bin/clang" --version | grep -q '14\.0\.7' || die "clang != 14.0.7"
  grep -q '^# CONFIG_KPM is not set' "$KR/out/android13-5.15/common/.config" 2>/dev/null || true
  for c in ccache zip python3 git curl; do command -v "$c" >/dev/null || die "缺少 $c"; done
  [ -d "$KR/KernelSU" ] || die "KernelSU tree missing"
  grep -rn 'aligned-manager' "$KR/KernelSU/kernel/" >/dev/null 2>&1 || die "cert not baked into KernelSU"
  log "PREFLIGHT PASS"
}

# ---------------------------------------------------------------- 7. 构建
run_build() {
  local KR=$WORK/android13-5.15-227
  local CL=$WORK/clang-r450784e/bin/clang
  export PATH="$(dirname "$CL"):/usr/lib/llvm-18/bin:$PATH"
  mkdir -p "$WORK/ladder/V0-thin-baseline"
  ( cd "$KR" && HERMETIC_TOOLCHAIN=0 LTO=thin BUILD_CONFIG=common/build.config.gki.aarch64 \
      CC="ccache $CL" KBUILD_BUILD_TIMESTAMP="$(date -u '+%a %b %d %T UTC %Y')" KBUILD_BUILD_VERSION=1 \
      bash build/build.sh -j"$(nproc)" ) > "$WORK/ladder/V0-thin-baseline/build.log" 2>&1 \
    || die "build failed; tail: $(tail -3 "$WORK/ladder/V0-thin-baseline/build.log" | tr '\n' ' ')"
  log "BUILD OK → $KR/out/android13-5.15/dist/"
}

main() {
  apt_install
  fetch_aosp
  fetch_prebuilts "${1:-}"
  fetch_ksu
  bake_cert
  preflight_check
  [ "${1:-}" = "--preflight-only" ] && exit 0
  run_build
}
main "$@"
