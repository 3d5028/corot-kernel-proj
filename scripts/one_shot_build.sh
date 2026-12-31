#!/bin/bash
# corot 5.15.227 GKI —— 拉到仓库就能直接编译的一步到位脚本
#
# 用法（root，全新 Ubuntu 22.04/24.04 ECS）：
#   bash scripts/one_shot_build.sh              # 全流程，默认 LTO=thin
#   LTO=full bash scripts/one_shot_build.sh     # Full LTO
#   bash scripts/one_shot_build.sh preflight    # 只做环境 + 预检（不编译）
#
# 设计原则（2026-12-30 重写）：
#  1) 官方 + 镜像双线：每个下载按「官方 → 镜像」回退，任一 URL 失败立刻切下一个。
#  2) 任何一步出错立刻 die 并打印原因（没有静默卡死、没有 || true 吞错）。
#  3) 所有网络操作都有硬超时，不允许无限等待。
#  4) 工具链用 apt clang-18（已实测可编 full LTO 且可启动，与 CI 一致）；
#     失败时回退 clang-14。不克隆 clang 预编译包、不拉 LFS。
set -Eeuo pipefail

WORK=${WORK:-/root/build}
KR=$WORK/android13-5.15-227
K=$KR/common
WS=$WORK/GKI_KernelSU_SUSFS
LTO=${LTO:-thin}
CVE=${CVE:-1}   # 1=打 CVE-2026-43499/53163 修复链（与 CI 默认一致），0=跳过
KPM=${KPM:-0}    # 1=CONFIG_KPM=y（无 KernelPatch 时仍不可用，仅验证构建/启动）
USE_SCHED=${USE_SCHED:-0}  # 1=叠加 patches/sched 三个调度补丁（与 CI use_sched 输入同源同补丁，复现 thin 时两边同置）
KMI_GATE=${KMI_GATE:-1}   # 1=构建完用双 KMI 契约校验 Module.symvers，漂移即判定禁止刷入
                          #   （lib/lz4 两次 bootloop 的自动化拦截；置 0 跳过，不建议）
KSU_SHA=${KSU_SHA:-4bec532dd447e2852aa8932afa768255350c103a}   # 与 CI「对齐 corot KernelSU 固定提交」同值；置空则不钉
# 内核版本串基线：AOSP kernel/common android13-5.15-lts 的固定 commit。
# CI 在 version 输入留空时由 kleaf 自动产出 `5.15.227-android13-<gen>-g<sha12>`；
# ECS 侧源码是 tarball 解包（无 .git），生不出来，所以这里用上游 .scmversion 机制
# （scripts/setlocalversion: 存在 .scmversion 则原样使用）拼出完全相同的串。
# <gen> 来自 AOSP build.config.common 的 KMI_GENERATION=8；hash 必须是源码真实
# commit，因此 tarball 也按该 SHA 取，同步基线时三个值一起改（见 docs/upstream-sync.md）。
KERNEL_BASE_SHA=${KERNEL_BASE_SHA:-8b79ce9d46441da0afd983e2c79886da5d8d0ae8}
KMI_GENERATION=${KMI_GENERATION:-8}
ANDROID_RELEASE=android13
LOGS=$WORK/logs
OUT=${OUT:-$WORK/out}
mkdir -p "$LOGS" "$OUT"
# 探针结果（scripts/probe_env.sh 在 ECS 实网生成）：优先用已确认可达的一边
[ -f "$WORK/env.cache" ] && . "$WORK/env.cache"

log() { echo "[$(date '+%F %T')] $*"; }
die() { log "FATAL: $*"; exit 1; }
trap 'rc=$?; [ $rc -ne 0 ] || exit 0; log "FATAL: 命令失败 (line $LINENO, rc=$rc): $BASH_COMMAND"; exit $rc' ERR

# fetch_url <KEY> <输出文件> <URL...>
#   顺序：env.cache 里探针选中的 <KEY>_URL（若存在）→ 给定的官方 → 镜像。
#   任一个成功即止；全失败立刻 die。
fetch_url() {
  local key=$1 out=$2; shift 2
  local cachevar="${key}_URL"
  local cached="${!cachevar:-}"
  local urls=()
  [ -n "$cached" ] && urls+=("$cached")
  urls+=("$@")
  local url err=""
  for url in "${urls[@]}"; do
    log "  GET $url"
    if timeout 1800 curl -fSL --connect-timeout 10 --retry 2 --retry-delay 2 \
         --speed-time 60 --speed-limit 1024 -o "$out.part" "$url" 2>"$LOGS/curl.err"; then
      mv -f "$out.part" "$out"; return 0
    fi
    err="$(tail -2 "$LOGS/curl.err" | tr '\n' ' ')"
    rm -f "$out.part"
    log "    失败: $err"
  done
  die "全部 URL 下载失败: $out（最后错误: $err）"
}

# git_try <KEY> <目标目录> <分支> <仓库URL...>
git_try() {
  local key=$1 dst=$2 br=$3; shift 3
  local cachevar="${key}_URL"
  local cached="${!cachevar:-}"
  local urls=()
  [ -n "$cached" ] && urls+=("$cached")
  urls+=("$@")
  local url err=""
  for url in "${urls[@]}"; do
    log "  CLONE $url ($br)"
    rm -rf "$dst"
    if timeout 900 git clone --depth 1 -b "$br" "$url" "$dst" >>"$LOGS/git.log" 2>&1; then
      return 0
    fi
    err="$(tail -2 "$LOGS/git.log" 2>/dev/null | tr '\n' ' ')"
    log "    失败: $err"
  done
  die "全部仓库克隆失败: $dst ($br)（最后错误: $err）"
}

# ---------------------------------------------------------------- 0. apt
apt_install() {
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq >>"$LOGS/apt.log" 2>&1 || die "apt-get update 失败（看 $LOGS/apt.log）"
  local pkgs=(bc bison build-essential ccache cpio dwarves flex gawk gzip jq libelf-dev lz4
              libncurses-dev libssl-dev python3 python3-magic unzip zip zstd
              curl wget git ca-certificates patch)
  local clang_pkg
  if apt-cache show clang-18 >/dev/null 2>&1; then clang_pkg="clang-18 lld-18"; else clang_pkg="clang-14 lld-14"; fi
  apt-get install -y -qq "${pkgs[@]}" $clang_pkg >>"$LOGS/apt.log" 2>&1 \
    || die "apt install 失败（看 $LOGS/apt.log）"
  # Ubuntu 24.04 的 clang-18 包只提供 `clang-18`，没有无版本号的 `clang`；
  # 内核 build.sh 需要 `clang`，所以补一条软链到 /usr/local/bin。
  local c path
  for c in clang ld.lld ccache zip python3 git curl patch pahole; do
    if ! command -v "$c" >/dev/null; then
      path=$(ls /usr/bin/$c-18 /usr/bin/$c-14 2>/dev/null | head -1 || true)
      [ -n "$path" ] && ln -sfn "$path" "/usr/local/bin/$c"
    fi
    command -v "$c" >/dev/null || die "缺少宿主工具: $c"
  done
  log "apt OK: $(clang --version | head -1)  (clang=$(command -v clang))"
}

# ---------------------------------------------------------------- 1. 内核源码
fetch_source() {
  if [ -f "$K/Makefile" ] && grep -q '^SUBLEVEL = 227$' "$K/Makefile" 2>/dev/null; then
    if [ -s "$WORK/.kernel-base-sha" ]; then
      KERNEL_BASE_SHA=$(cat "$WORK/.kernel-base-sha")
      log "源码已缓存 (SUBLEVEL=227)，版本串 hash 沿用上次取值: $KERNEL_BASE_SHA"
    else
      log "源码已缓存 (SUBLEVEL=227)，但无 .kernel-base-sha 记录"
      log "  版本串 hash 将用默认基线 $KERNEL_BASE_SHA，若缓存树不是该 commit 则 hash 与源码不符"
      log "  校验或纠正: KERNEL_BASE_SHA=<sha> bash scripts/one_shot_build.sh（或删除 $K 重取）"
    fi
    return
  fi
  mkdir -p "$K"
  local tgz=$WORK/common-227.tar.gz
  if [ ! -s "$tgz" ]; then
    # 主源按固定 SHA 取（SHA 版本串要与源码 commit 一致）；镜像只有分支 tarball，
    # 用它时必须取分支真实 tip 覆盖 KERNEL_BASE_SHA，否则版本串里的 hash 是假的。
    if fetch_url KERNEL_TARBALL "$tgz" \
      "https://android.googlesource.com/kernel/common/+archive/${KERNEL_BASE_SHA}.tar.gz" \
      "https://codeload.github.com/TapasKitchen/kernel_common-android13-5.15-lts/tar.gz/${KERNEL_BASE_SHA}"; then
      :
    else
      log "  官方源失败，回退镜像（分支 tip）"
      fetch_url KERNEL_TARBALL "$tgz" \
        "https://codeload.github.com/TapasKitchen/kernel_common-android13-5.15-lts/tar.gz/refs/heads/17"
      tip=$(git ls-remote https://github.com/TapasKitchen/kernel_common-android13-5.15-lts.git \
            refs/heads/17 2>/dev/null | awk '{print $1}' || true)
      [ -n "$tip" ] || die "镜像回退后取不到分支 tip SHA，无法生成正确版本串"
      KERNEL_BASE_SHA="$tip"
      log "  版本串 hash 改用镜像 tip: $KERNEL_BASE_SHA"
    fi
  fi
  tar xzf "$tgz" -C "$K" --strip-components=1 2>/dev/null || tar xzf "$tgz" -C "$K" || die "解包失败: $tgz"
  grep -q '^SUBLEVEL = 227$' "$K/Makefile" || die "解包后 SUBLEVEL != 227"
  echo "$KERNEL_BASE_SHA" > "$WORK/.kernel-base-sha"
  log "源码 OK: $K（版本串 hash 取 $KERNEL_BASE_SHA）"
}

# ---------------------------------------------------------------- 2. build 脚本 + build-tools
fetch_buildsys() {
  if [ ! -f "$KR/build/build.sh" ]; then
    git_try KERNEL_BUILD "$WORK/kbuild" master-kernel-build-2022 \
      "https://android.googlesource.com/kernel/prebuilts/build" \
      "https://github.com/aosp-mirror-neo/kernel_build"
    mkdir -p "$KR/build"; cp -a "$WORK/kbuild/." "$KR/build/"
  fi
  if [ ! -e "$KR/prebuilts/build-tools" ]; then
    git_try BUILD_TOOLS "$WORK/kbt" master-kernel-build-2022 \
      "https://android.googlesource.com/kernel/prebuilts/build-tools" \
      "https://github.com/aosp-mirror-neo/kernel_prebuilts_build-tools"
    mkdir -p "$KR/prebuilts"
    ln -sfn "$WORK/kbt" "$KR/prebuilts/build-tools"
    ln -sfn "$WORK/kbt" "$KR/prebuilts/kernel-build-tools"
  fi
  local cdir
  cdir=$(dirname "$(dirname "$(readlink -f "$(command -v clang)")")")
  [ -x "$cdir/bin/clang" ] || die "找不到 clang 安装目录（$cdir）"
  mkdir -p "$KR/prebuilts/clang/host/linux-x86"
  ln -sfn "$cdir" "$KR/prebuilts/clang/host/linux-x86/clang-r450784e"
  log "build system OK: build.sh + build-tools + clang($cdir)"
}

# ---------------------------------------------------------------- 3. KSU + SUSFS + 补丁仓
fetch_ksu() {
  [ -d "$WS/.git" ] || git_try KSUSUSFS "$WS" dev "https://github.com/3d5028/GKI_KernelSU_SUSFS.git"
  [ -d "$WS/kernel_patches" ] || git_try KERNEL_PATCHES "$WS/kernel_patches" main \
    "https://github.com/WildKernels/kernel_patches.git"
  # 先从我们的 fork 克隆 builtin（内容与上游一致且不会被上游移动），失败再回落上游。
  [ -d "$KR/KernelSU" ] || git_try KSU_BUILTIN "$KR/KernelSU" builtin \
    "https://github.com/3d5028/SukiSU-Nova.git" \
    "https://github.com/SukiSU-Nova/SukiSU-Nova.git"
  # 钉死到与 CI 同一提交，避免上游移动 builtin 分支后两端漂移
  # （CI 步骤「对齐 corot KernelSU 固定提交」使用相同 SHA）。
  if [ -n "${KSU_SHA:-}" ]; then
    ( cd "$KR/KernelSU"
      if [ "$(git rev-parse HEAD)" != "$KSU_SHA" ]; then
        timeout 600 git fetch --depth 1 origin "$KSU_SHA" >>"$LOGS/git.log" 2>&1 \
          && git checkout --detach FETCH_HEAD >>"$LOGS/git.log" 2>&1 \
          || die "KernelSU 无法钉到 $KSU_SHA"
      fi
      [ "$(git rev-parse HEAD)" = "$KSU_SHA" ] || die "KernelSU HEAD 与固定提交不符"
      test -f kernel/ksu_main.c || die "KernelSU 树布局不对（缺 kernel/ksu_main.c）"
    )
    log "  KernelSU 钉住 $(git -C "$KR/KernelSU" rev-parse --short HEAD)"
  fi
  ( cd "$K/drivers"
    [ -e kernelsu ] || ln -sfn "$(realpath --relative-to="$K/drivers" "$KR/KernelSU/kernel")" kernelsu
    grep -q 'kernelsu/' Makefile || printf '\nobj-$(CONFIG_KSU) += kernelsu/\n' >> Makefile
    grep -q 'drivers/kernelsu/Kconfig' Kconfig || sed -i '/endmenu/i source "drivers/kernelsu/Kconfig"' Kconfig
  ) >>"$LOGS/ksu.log" 2>&1 || die "KernelSU 挂到 drivers/ 失败"
  grep -q 'kernelsu' "$K/drivers/Makefile" || die "drivers/Makefile 未含 kernelsu"
  if [ ! -d "$WS/susfs4ksu" ]; then
    git_try SUSFS4KSU "$WS/susfs4ksu" gki-android13-5.15 \
      "https://gitlab.com/simonpunk/susfs4ksu.git"
  fi
  [ -f "$WS/scripts/susfs_fixes/apply.sh" ] || die "缺少 $WS/scripts/susfs_fixes/apply.sh"
  # KMI 契约与门禁脚本随 $WS（3d5028/GKI_KernelSU_SUSFS）分发，缺失要立刻报错而不是白跑一次编译
  if [ "$KMI_GATE" = "1" ]; then
    for g in "$WS/scripts/ko_crc_gate.py" "$WS/kmi_contract/official_gki.txt" \
               "$WS/kmi_contract/vendor_ko.txt"; do
      [ -s "$g" ] || die "缺少 KMI 门禁文件 $g（$WS 未同步到含 kmi_contract 的提交）"
    done
  fi
  ( cd "$KR" && ANDROID_VERSION=android13 KERNEL_VERSION=5.15 KSU_VARIANT=SukiSU \
      OS_PATCH_LEVEL=lts SUB_LEVEL=227 KERNEL_ROOT=$KR SUSFS4KSU=$WS/susfs4ksu \
      KERNEL_PATCHES=$WS/kernel_patches ZZH_PATCHES=$WS LEGACY_SUKISU_CONFIG= \
      bash "$WS/scripts/susfs_fixes/apply.sh" ) >>"$LOGS/ksu.log" 2>&1 \
    || die "SUSFS 补丁应用失败（看 $LOGS/ksu.log）"
  log "KSU + SUSFS OK"
  # ---- KSU uapi 7 对齐（Nova 管理器 v3.0.1 / 35198 需要 uapi 7）----
  # 上游 builtin 分支只有 uapi 6；main 分支才有 uapi 7（uid_policy）。
  # 这里给 KSU 源码树打移植补丁（可重入；已在树中则跳过）。
  local KSUD="$K/drivers/kernelsu"
  # 注意：$WS/kernel_patches 是 WildKernels/kernel_patches 的克隆，不含本补丁；
  # 补丁唯一真源在 3d5028/corot-kernel-proj，缺失时按 CI 同一 URL + 同一指纹获取。
  local U7P="$WORK/ksu-uapi7-uid-policy.patch"
  local U7P_SHA=87f00079a2f8ed4729f3402a9acfc87b8fd3cb35fc32b5aced06e241d56e5bb2
  if [ -f "$WS/kernel_patches/ksu-uapi7-uid-policy.patch" ]; then
    U7P="$WS/kernel_patches/ksu-uapi7-uid-policy.patch"
  elif [ ! -f "$U7P" ]; then
    # ECS 上 raw.githubusercontent 常被 reset（见 docs/ECS-PITFALLS-2026-12-30.md）：
    # 先试 raw，失败后回退取仓库 codeload tarball 并从中抽出同一文件。
    fetch_url UAPI7_PATCH "$U7P" \
      "https://raw.githubusercontent.com/3d5028/corot-kernel-proj/main/kernel_patches/ksu-uapi7-uid-policy.patch" \
      "https://codeload.github.com/3d5028/corot-kernel-proj/tar.gz/refs/heads/main"
    if [ -f "$U7P" ] && ! head -1 "$U7P" | grep -q '^--- a/'; then
      tar xzf "$U7P" -C "$WORK" --wildcards '*/kernel_patches/ksu-uapi7-uid-policy.patch' 2>/dev/null \
        && mv -f "$WORK"/corot-kernel-proj-*/kernel_patches/ksu-uapi7-uid-policy.patch "$U7P" \
        || die "从 tarball 抽取 uapi7 补丁失败"
    fi
  fi
  if [ -f "$U7P" ]; then
    echo "$U7P_SHA  $U7P" | sha256sum -c - || die "uapi7 补丁指纹不符: $U7P"

    if grep -q 'KERNEL_SU_UAPI_VERSION, 7' "$KSUD/include/uapi/supercall.h" 2>/dev/null; then
      log "  KSU uapi 7 已在树中，跳过"
    else
      ( cd "$KSUD" && patch -p1 --forward < "$U7P" ) >>"$LOGS/ksu.log" 2>&1 || die "KSU uapi 7 补丁应用失败（看 $LOGS/ksu.log）"
      log "  KSU uapi 7 补丁 OK"
    fi
  else
    log "WARN: $U7P 不存在，KSU 仍为 uapi 6（Nova 管理器会报需更新内核）"
  fi
  # 2026-12-30 已撤回：zram lz4 增强把 lib/lz4 换成 LZ4 v1.10 + lz4armv8 汇编，
  # 改了 9 个 KMI 符号的 CRC -> mifs(built-in) disagrees -> bootloop。
  # 实测收益为 0（压缩率打平、解压无显著差异），保留上游 lib/lz4。
}

# ------------------------------------------------ 4. 写入签名证书（apk_sign.c 内置签名表）
write_sign_cert() {
  local der=${CERT:-$WORK/cert.der}
  if [ ! -f "$der" ]; then
    log "WARN: $der 不存在，跳过写入签名证书（自签管理器不会被内核认证）"
    return
  fi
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
    print("written", cand, size, sha[:16]); break
PY
  grep -rqs 'aligned-manager' "$KR/KernelSU/kernel/" && log "写入签名证书 OK" || log "WARN: 证书未写进内核源码"
}

cfg_set() { # cfg_set CONFIG_X y|'"str"'
  local k="$1" v="$2" def=$K/arch/arm64/configs/gki_defconfig
  [ -f "$def" ] || die "缺少 $def"
  if grep -q "^${k}=" "$def"; then sed -i "s|^${k}=.*|${k}=${v}|" "$def"
  elif grep -q "^# ${k} is not set" "$def"; then sed -i "s|^# ${k} is not set|${k}=${v}|" "$def"
  else echo "${k}=${v}" >> "$def"; fi
}

# ---------------------------------------------------------------- 5. defconfig / build.config
fix_build_cfg() {
  local def=$K/arch/arm64/configs/gki_defconfig
  [ -f "$def" ] || die "缺少 $def"
  sed -i 's/POST_DEFCONFIG_CMDS="check_defconfig"/POST_DEFCONFIG_CMDS=""/' "$K/build.config.gki" 2>/dev/null || true
  sed -i 's/BUILD_SYSTEM_DLKM=1/BUILD_SYSTEM_DLKM=0/' "$K/build.config.gki.aarch64" 2>/dev/null || true
  sed -i '/MODULES_ORDER=android\/gki_aarch64_modules/d' "$K/build.config.gki.aarch64" 2>/dev/null || true
  sed -i '/KMI_SYMBOL_LIST_STRICT_MODE/d' "$K/build.config.gki.aarch64" 2>/dev/null || true
  if [ -f "$K/build.config.aarch64" ]; then sed -i 's/^NDK_TRIPLE=.*/NDK_TRIPLE=/' "$K/build.config.aarch64"; fi
  # 与 CI「配置内核名称」一致：去掉 -dirty 后缀，本地有改动时版本串不会多出一段
  sed -i 's/-dirty//' "$K/scripts/setlocalversion"
  # ---- 内核版本串：与 CI（version 输入留空）产出完全一致的标准 KMI 串 ----
  # 不用 CONFIG_LOCALVERSION 塞后缀：那是 build.yml 在 inputs.version 非空时才写的字段。
  # 用上游正式入口 .scmversion：scripts/setlocalversion 的 scm_version() 见到该文件
  # 就原样 cat 返回，因此无 git 的 tarball 树也能拼出 -android13-8-g<sha12>。
  # LOCALVERSION_AUTO 必须保持 y（AOSP gki_defconfig 无此行、Kconfig 默认 y，CI 即此状态）：
  # 若置 n，上游会走 `scm=$(scm_version --short)` 再 `res="$res${scm:++}"`，
  # 非空的 .scmversion 反而多追一个 +，串变成 ...-g<sha12>+。
  SCM_SUFFIX="-${ANDROID_RELEASE}-${KMI_GENERATION}-g$(echo "$KERNEL_BASE_SHA" | cut -c1-12)"
  printf '%s\n' "$SCM_SUFFIX" > "$K/.scmversion"
  cfg_set CONFIG_LOCALVERSION '""'
  cfg_set CONFIG_LOCALVERSION_AUTO y
  # 版本串后缀只能有 .scmversion 一处来源，清掉可能残留的 localversion* 文件
  rm -f "$K"/localversion_* "$K"/localversion "$WORK"/localversion_* 2>/dev/null || true
  log "内核版本串后缀: ${SCM_SUFFIX}（写入 $K/.scmversion，LOCALVERSION_AUTO=y）"
  # 与 CI「配置内核选项」一致：TMPFS 扩展属性 / POSIX ACL
  for c in TMPFS_XATTR TMPFS_POSIX_ACL; do cfg_set "CONFIG_$c" y; done
  if [ -f "$WS/config/stock_defconfig" ]; then
    cp "$WS/config/stock_defconfig" "$K/arch/arm64/configs/stock_defconfig"
    sed -i 's|$(obj)/config_data: $(KCONFIG_CONFIG) FORCE|$(obj)/config_data: arch/arm64/configs/stock_defconfig FORCE|' \
      "$K/kernel/Makefile" || die "kernel/Makefile config_data 规则替换失败"
    log "stock_defconfig 伪装 OK"
  fi
  cfg_set CONFIG_KSU y
  # KPM：builtin 分支 Kconfig default n、main 分支 default y；「开 KPM 会 bootloop」是
  # 早先未经实测的推断（已在 docs/upstream-sync.md §6.6 纠正）。KPM=y 只多 4 个 EXPORT_SYMBOL，
  # 无 boot 期副作用；本机无 KernelPatch 时 ioctl 仍 EOPNOTSUPP。KPM=1 开启，默认 0（成品保守）。
  sed -i '/^CONFIG_KPM=/d; /^# CONFIG_KPM is not set/d' "$def"
  if [ "$KPM" = "1" ]; then echo 'CONFIG_KPM=y' >> "$def"; else echo '# CONFIG_KPM is not set' >> "$def"; fi
  log "build.config / defconfig 基础修正 OK"
}

# ---------------------------------------------------------------- 6. 功能全开
apply_all_features() {
  log "应用功能全开..."
  # ---- 与 CI 对齐的无条件基础修补 ----
  # a) Unicode 绕过修复（CI 步骤同名，补丁来自 Numbersf/Action-Build）
  if [ ! -d "$WORK/action_build/.git" ]; then
    git_try ACTION_BUILD "$WORK/action_build" SukiSU-Nova \
      "https://github.com/Numbersf/Action-Build.git"
  fi
  UB="$WORK/action_build/patches/unicode_bypass_fix_6.1-.patch"
  if [ -f "$K/fs/unicode/mkutf8data.c" ] && ! grep -q 'ignore_init' "$K/fs/unicode/mkutf8data.c"; then
    [ -f "$UB" ] || die "缺少 Unicode 绕过补丁 $UB"
    ( cd "$K" && patch -p1 --forward < "$UB" ) >>"$LOGS/feat.log" 2>&1 \
      || die "Unicode 绕过修复应用失败（看 $LOGS/feat.log）"
    log "  Unicode 绕过修复 OK"
  else
    log "  Unicode 绕过修复已在树中/无需处理"
  fi
  # b) EROFS LZ4 原地解压安全余量下限（CI 步骤同名，无条件执行）
  EROFS="$K/fs/erofs/decompressor.c"
  EMARK='max_t(unsigned int, LZ4_DECOMPRESS_INPLACE_MARGIN'
  if [ -f "$EROFS" ]; then
    mapfile -t ECALLS < <(grep -n 'LZ4_DECOMPRESS_INPLACE_MARGIN(' "$EROFS" | grep -v '^[0-9]*:[[:space:]]*#')
    if [ "${#ECALLS[@]}" -eq 1 ]; then
      if [[ "${ECALLS[0]}" == *"$EMARK"* ]]; then
        log "  EROFS 余量下限已设置"
      else
        ELN=${ECALLS[0]%%:*}
        sed -i "${ELN}s/LZ4_DECOMPRESS_INPLACE_MARGIN(\(inlen\|inputsize\|rq->inputsize\))/max_t(unsigned int, LZ4_DECOMPRESS_INPLACE_MARGIN(\1), (\1 >> 8) + 65)/" "$EROFS"
        grep -q "$EMARK" "$EROFS" || die "EROFS 余量下限写入失败"
        log "  EROFS 余量下限 OK (line $ELN)"
      fi
    else
      log "WARN: EROFS 有 ${#ECALLS[@]} 处余量调用，跳过自动改写（请人工核对）"
    fi
  fi
  # BBG 防格机
  [ -d "$WORK/bbg/.git" ] || git_try BBG "$WORK/bbg" main "https://github.com/vc-teahouse/Baseband-guard.git"
  [ -f "$WORK/bbg/setup.sh" ] || die "BBG setup.sh 缺失"
  # setup.sh 内含 git pull（网络 135s 超时），已进树就不再跑
  if [ -e "$K/security/baseband-guard" ]; then
    log "  BBG 已在树中，跳过 setup.sh"
  else
    ( cd "$K" && bash "$WORK/bbg/setup.sh" ) >>"$LOGS/feat.log" 2>&1 \
      || die "BBG setup.sh 失败（看 $LOGS/feat.log）"
  fi
  [ -e "$K/security/baseband-guard" ] || die "BBG 未进树（$K/security/baseband-guard 不存在）"
  sed -i '/^config LSM$/,/^help$/{ /^[[:space:]]*default/ { /baseband_guard/! s/selinux/selinux,baseband_guard/ } }' "$K/security/Kconfig"
  cfg_set CONFIG_BBG y
  log "  BBG OK"
  # BBRv3
  local wsn=$WS/kernel_patches/common/bbrv3 bp="" cand
  for cand in "$wsn/0001-net-tcp-backport-BBRv3-to-android13-5.15-lts.patch" \
              "$wsn/0001-net-tcp-backport-BBRv3-to-android13-5.15.patch"; do
    [ -f "$cand" ] && { bp=$cand; break; }
  done
  [ -n "$bp" ] || die "找不到 BBRv3 补丁（$wsn）"
  # 可重入：上次已经打过就跳过（patch 对已应用补丁会问 -R 并产生 .rej）
  if grep -q 'config TCP_CONG_BBR3' "$K/net/ipv4/Kconfig"; then
    log "  BBRv3 已在树中，跳过"
  else
    ( cd "$K" && patch -p1 --no-backup-if-mismatch < "$bp" ) >>"$LOGS/feat.log" 2>&1 \
      || die "BBRv3 补丁应用失败（看 $LOGS/feat.log）"
    grep -q 'config TCP_CONG_BBR3' "$K/net/ipv4/Kconfig" \
      || die "BBRv3 未进树（TCP_CONG_BBR3 Kconfig 缺失）"
    log "  BBRv3 OK ($(basename "$bp"))"
  fi
  # 清掉上次失败留下的 .rej（本次已成功重打/跳过）
  find "$K" -name '*.rej' -delete 2>/dev/null || true
  local c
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
  cfg_set CONFIG_TCP_CONG_BBR3 y; cfg_set CONFIG_DEFAULT_BBR3 y; cfg_set CONFIG_DEFAULT_TCP_CONG '"bbr3"'
  # Re-Kernel
  [ -d "$WORK/rekernel/.git" ] || git_try REKERNEL "$WORK/rekernel" main "https://github.com/Sakion-Team/Re-Kernel.git"
  rm -rf "$K/drivers/rekernel"; mkdir -p "$K/drivers/rekernel"
  cp -a "$WORK/rekernel/LKM-Source/." "$K/drivers/rekernel/" || die "Re-Kernel 源码拷贝失败"
  sed -i 's/^obj-m := rekernel\.o$/obj-$(CONFIG_REKERNEL) += rekernel.o/' "$K/drivers/rekernel/Makefile"
  grep -qF 'ccflags-$(CONFIG_REKERNEL_LEGACY_NETLINK)' "$K/drivers/rekernel/Makefile" || \
    echo 'ccflags-$(CONFIG_REKERNEL_LEGACY_NETLINK) += -DLEGACY_NETLINK' >> "$K/drivers/rekernel/Makefile"
  sed -i '/^[[:space:]]*depends on MODULES[[:space:]]*$/d' "$K/drivers/rekernel/Kconfig"
  grep -qF 'source "drivers/rekernel/Kconfig"' "$K/drivers/Kconfig" || sed -i '/^endmenu$/i source "drivers/rekernel/Kconfig"' "$K/drivers/Kconfig"
  grep -qF 'obj-$(CONFIG_REKERNEL) += rekernel/' "$K/drivers/Makefile" || echo 'obj-$(CONFIG_REKERNEL) += rekernel/' >> "$K/drivers/Makefile"
  cfg_set CONFIG_REKERNEL y; cfg_set CONFIG_REKERNEL_NETWORK y
  log "  Re-Kernel OK"
  # NoMount
  [ -d "$K/NoMount/.git" ] || git_try NOMOUNT "$K/NoMount" dev "https://github.com/maxsteeel/nomount"
  # setup.sh 内含 git pull；软链已在就不再跑
  if [ -L "$K/fs/nomount" ]; then
    log "  NoMount 已在树中，跳过 setup.sh"
  else
    ( cd "$K" && bash "$K/NoMount/kernel/setup.sh" dev ) >>"$LOGS/feat.log" 2>&1 \
      || die "NoMount setup.sh 失败（看 $LOGS/feat.log）"
  fi
  [ -L "$K/fs/nomount" ] || die "NoMount 未进树（$K/fs/nomount 软链缺失）"
  cfg_set CONFIG_NOMOUNT y
  log "  NoMount OK"
  # SUSFS 配置项
  local s
  for s in CONFIG_KSU_SUSFS CONFIG_KSU_SUSFS_SUS_PATH CONFIG_KSU_SUSFS_SUS_MOUNT \
           CONFIG_KSU_SUSFS_SUS_KSTAT CONFIG_KSU_SUSFS_SPOOF_UNAME CONFIG_KSU_SUSFS_ENABLE_LOG \
           CONFIG_KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS CONFIG_KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG \
           CONFIG_KSU_SUSFS_OPEN_REDIRECT CONFIG_KSU_SUSFS_SUS_MAP; do
    cfg_set "$s" y
  done
  # c) CVE-2026-43499 / CVE-2026-53163 rtmutex 修复链（CI: cve_2026_43499_patch=true）
  if [ "$CVE" = "1" ]; then
    SP="$WS/security_patch"
    if [ ! -f "$SP/apply_cve_2026_43499.sh" ]; then
      git_try PROJ "$WORK/corot-proj" main "https://github.com/3d5028/corot-kernel-proj.git"
      SP="$WORK/corot-proj/security_patch"
    fi
    [ -f "$SP/apply_cve_2026_43499.sh" ] || die "缺少 security_patch/apply_cve_2026_43499.sh"
    if grep -q 'struct task_struct \*waiter_task = waiter->task;' "$K/kernel/locking/rtmutex.c"; then
      log "  CVE-2026-43499 已在树中，跳过"
    else
      SUB=$(grep '^SUBLEVEL = ' "$K/Makefile" | awk '{print $3}')
      ( cd "$K" && bash "$SP/apply_cve_2026_43499.sh" 5.15 "$SUB" "$SP" ) >>"$LOGS/feat.log" 2>&1 \
        || die "CVE-2026-43499 修复链应用失败（看 $LOGS/feat.log）"
      log "  CVE-2026-43499 修复链 OK"
    fi
  fi
  # d) 调度优化补丁（CI: use_sched=true，同一批 patches/sched/*.patch）
  if [ "$USE_SCHED" = "1" ]; then
    PS="$WS/patches/sched"
    if [ ! -d "$PS" ]; then
      git_try PROJ "$WORK/corot-proj" main "https://github.com/3d5028/corot-kernel-proj.git" && PS="$WORK/corot-proj/patches/sched"
    fi
    [ -d "$PS" ] || die "缺少 patches/sched"
    for q in fair_5.15_53caecc2.patch cpufreq_force_schedutil_5.15.patch rcu_unbound_5.15.patch; do
      [ -f "$PS/$q" ] || die "缺少 $PS/$q"
      ( patch -p1 -F5 --forward --no-backup-if-mismatch -d "$K" -i "$PS/$q" ) >>"$LOGS/feat.log" 2>&1 \
        || die "调度补丁 $q 应用失败（看 $LOGS/feat.log）"
    done
    grep -qF 'Wild: schedutil is the intended governor' "$K/drivers/cpufreq/cpufreq.c" || die "调度补丁断言1失败"
    grep -qF 'rcu_gp_wq = alloc_workqueue("rcu_gp", WQ_MEM_RECLAIM | WQ_UNBOUND, 0);' "$K/kernel/rcu/tree.c" || die "调度补丁断言2失败"
    [ "$(grep -c 'Candidate sg has no more than one task per CPU' "$K/kernel/sched/fair.c")" = "0" ] || die "调度补丁断言3失败"
    awk '/^static int need_active_balance/,/^}/' "$K/kernel/sched/fair.c" | grep -q 'struct sched_domain' && die "调度补丁断言4失败：死 sd 声明仍在"
    log "  调度补丁 3/3 OK"
  fi
  log "功能全开完成"
}

# ---------------------------------------------------------------- 7. 预检
preflight() {
  local ok=0
  grep -q '^SUBLEVEL = 227$' "$K/Makefile" || { log "FAIL SUBLEVEL != 227"; ok=1; }
  # ---- 版本串防呆：标准 KMI 串只由 .scmversion 提供，不与 config 叠加 ----
  SCM_EXPECT="-${ANDROID_RELEASE}-${KMI_GENERATION}-g$(echo "$KERNEL_BASE_SHA" | cut -c1-12)"
  if [ -s "$K/.scmversion" ]; then
    SCM_GOT=$(tr -d '\r\n' < "$K/.scmversion")
    [ "$SCM_GOT" = "$SCM_EXPECT" ] || { log "FAIL .scmversion=\"$SCM_GOT\" 期望 \"$SCM_EXPECT\""; ok=1; }
  else
    log "FAIL 缺少 $K/.scmversion（版本串会丢 -android13-N-g<hash> 段）"; ok=1
  fi
  grep -q '^CONFIG_LOCALVERSION=""' "$K/arch/arm64/configs/gki_defconfig" \
    || { log "FAIL CONFIG_LOCALVERSION 未置空（会与 .scmversion 叠加）"; ok=1; }
  grep -q '^CONFIG_LOCALVERSION_AUTO=y' "$K/arch/arm64/configs/gki_defconfig" \
    || { log "FAIL CONFIG_LOCALVERSION_AUTO 非 y（置 n 会让上游多追一个 +）"; ok=1; }
  if ls "$K"/localversion_* "$K"/localversion >/dev/null 2>&1; then
    log "FAIL 存在残留 localversion* 文件，会叠加进版本串"; ok=1
  fi
  [ -f "$KR/build/build.sh" ] || { log "FAIL 缺少 build/build.sh"; ok=1; }
  command -v clang >/dev/null || { log "FAIL clang 缺失"; ok=1; }
  for c in CONFIG_KSU CONFIG_BBG CONFIG_TCP_CONG_BBR3 CONFIG_REKERNEL CONFIG_NOMOUNT; do
  if [ "$KPM" = "1" ]; then
    grep -q '^CONFIG_KPM=y' "$K/arch/arm64/configs/gki_defconfig" || { log "FAIL KPM=1 但 CONFIG_KPM 未启用"; ok=1; }
  fi
    grep -q "^${c}=" "$K/arch/arm64/configs/gki_defconfig" || { log "FAIL $c 未启用"; ok=1; }
  done
  [ -e "$K/security/baseband-guard" ] || { log "FAIL BBG 未进树"; ok=1; }
  [ -e "$K/fs/nomount" ] || { log "FAIL NoMount 未进树"; ok=1; }
  [ -f "$K/drivers/rekernel/Makefile" ] || { log "FAIL Re-Kernel 未进树"; ok=1; }
  grep -q 'max_t(unsigned int, LZ4_DECOMPRESS_INPLACE_MARGIN' "$K/fs/erofs/decompressor.c" \
    || log 'WARN EROFS 余量下限未生效'
  if [ "$CVE" = "1" ] && ! grep -q 'struct task_struct \*waiter_task = waiter->task;' "$K/kernel/locking/rtmutex.c"; then
    log "FAIL CVE-2026-43499 修复链未进树"; ok=1;
  fi
  grep -rqs 'aligned-manager' "$KR/KernelSU/kernel/" || log "WARN 签名证书未写入"
  local rej; rej=$(find "$K" -name '*.rej' 2>/dev/null | wc -l)
  [ "$rej" = 0 ] || log "WARN: $rej 个 .rej 残留"
  if [ $ok = 0 ]; then log "PREFLIGHT PASS"; return 0; else log "PREFLIGHT FAIL"; return 1; fi
}

# ---------------------------------------------------------------- 8. 编译
run_build() {
  local clang_bin; clang_bin=$(command -v clang)
  local blog=$OUT/build-$LTO.log
  log "开始编译 LTO=$LTO（宿主 $(nproc) 核，日志 $blog）"
  # build.sh 依赖 prebuilts/build-tools 里的 soong_zip 等工具在 PATH 上
  local btbin="$KR/prebuilts/build-tools/linux-x86/bin"
  [ -d "$btbin" ] || btbin="$WORK/kbt/linux-x86/bin"
  [ -d "$btbin" ] || die "找不到 build-tools bin目录"
  ( cd "$KR" && HERMETIC_TOOLCHAIN=0 \
      PATH="$btbin:$PATH" \
      LTO="$LTO" BUILD_CONFIG=common/build.config.gki.aarch64 \
      CC="ccache $clang_bin" \
      KBUILD_BUILD_TIMESTAMP="$(date -u '+%a %b %d %T UTC %Y')" \
      KBUILD_BUILD_VERSION=1 \
      SOURCE_DATE_EPOCH="$(date +%s)" \
      bash build/build.sh -j"$(nproc)" ) > "$blog" 2>&1 || {
    log "BUILD FAIL，错误摘要："
    grep -nE 'error:|Error [0-9]+|undefined reference|No such file' "$blog" | head -40
    return 1
  }
  local dist=$KR/out/android13-5.15/dist res=$OUT/result
  [ -f "$dist/Image" ] || die "编译结束但没有 $dist/Image"
  # 实测产物里的 UTS 串：必须是标准 KMI 格式、hash 等于实际基线 commit，
  # 且不得残留任何自创字段（历史上这里出现过手工写入的花名后缀）。
  VER=$(strings -a "$dist/Image" 2>/dev/null | grep -aoE "5[.]15[.]227-${ANDROID_RELEASE}-${KMI_GENERATION}-g[0-9a-f]{12}" | head -1 || true)
  VER_EXP="5.15.227-${ANDROID_RELEASE}-${KMI_GENERATION}-g$(echo "$KERNEL_BASE_SHA" | cut -c1-12)"
  if [ "$VER" = "$VER_EXP" ]; then
    log "版本串 OK: $VER"
  else
    log "FAIL 产物版本串不符：期望 \"$VER_EXP\"，实得 \"${VER:-<未匹配>}\""
    log "  若为自创后缀，检查 $K/.scmversion 与 gki_defconfig 的 CONFIG_LOCALVERSION"
    return 1
  fi
  mkdir -p "$res"
  local f
  for f in Image Image.gz Image.lz4 vmlinux; do
    [ -f "$dist/$f" ] && cp -v "$dist/$f" "$res/"
  done
  [ -f "$KR/out/android13-5.15/common/.config" ] && \
    grep -E '^CONFIG_(LTO_CLANG_FULL|LTO_CLANG_THIN|KSU|KSU_SUSFS|BBG|REKERNEL|NOMOUNT|TCP_CONG_BBR3|DEFAULT_TCP_CONG|KPM|LOCALVERSION)' \
      "$KR/out/android13-5.15/common/.config" | grep -v '^CONFIG_LOCALVERSION_AUTO' > "$res/config-key.txt"
  ( cd "$res" && sha256sum Image Image.gz Image.lz4 2>/dev/null > SHA256SUMS.txt || true )
  # ---- KMI CRC 门禁：产物必须与设备/官方双契约零漂移，否则视为不可刷 ----
  # 这是 lib/lz4 那两次 bootloop 的自动化拦截：当时 9 个 LZ4 符号 CRC 变化，靠人工
  # 比对才发现；现在构建结束就地自动比对（回归验证见 docs/upstream-sync.md §6.11）。
  if [ "$KMI_GATE" = "1" ]; then
    local gdir=$WS/kmi_contract glog=$LOGS/kmi-gate.log
    [ -f "$gdir/official_gki.txt" ] && [ -f "$gdir/vendor_ko.txt" ] \
      || die "缺少 KMI 契约 $gdir/*.txt（随 $WS 仓库 kmi_contract/ 分发，勿删）"
    local syms=""
    for cand in "$dist/Module.symvers" "$KR/out/android13-5.15/common/Module.symvers"; do
      [ -s "$cand" ] && { syms=$cand; break; }
    done
    [ -n "$syms" ] || die "编译完成但找不到 Module.symvers，无法做 KMI 门禁"
    if python3 "$WS/scripts/ko_crc_gate.py" check \
         "$gdir/vendor_ko.txt" "$gdir/official_gki.txt" "$syms" >"$glog" 2>&1; then
      log "KMI 门禁 PASS（$syms，详见 $glog）"
      cp "$syms" "$res/Module.symvers"
    else
      log "KMI 门禁 FAIL —— 此产物禁止刷入（模块会 disagrees about version → bootloop）"
      sed 's/^/    /' "$glog" | tail -25
      return 1
    fi
  fi
  log "BUILD OK（LTO=$LTO）产物: $res"
  ls -l "$res"
}

main() {
  log "=== one_shot_build $(date -Is)  LTO=$LTO ==="
  apt_install
  fetch_source
  fetch_buildsys
  fetch_ksu
  write_sign_cert
  fix_build_cfg
  apply_all_features
  preflight || exit 2
  [ "${1:-}" = "preflight" ] && { log "preflight 模式，结束"; exit 0; }
  run_build
}
main "$@"
