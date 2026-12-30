# ECS full-LTO 全功能构建记录（2026-12-29 深夜，8核 61G ECS）

> 目标：corot / Redmi K60 Ultra（23078RKD5C，Android 16，slot `_a`）
> 5.15.227 GKI，**LTO=full**，功能全开（BBG + BBRv3/IPSet/Qdisc/WireGuard/CIFS +
> Re-Kernel + NoMount + KSU/SUSFS + zram），**KPM 关闭**（沿用 builtin 分支 Kconfig 默认 n；
> 并非实测致启动失败，而是本机无 KernelPatch、开了也用不上 —— 见 docs/upstream-sync.md §6.6）。
> 与 CI 的区别：CI 跑不了 full LTO（runner 内存/时长不够），所以 full 只能在 ECS 上编。

## 1. 这次踩到并解决的 6 个硬点（ECS 与 CI 环境不同）

| # | 现象 | 根因 | 解决（本次实测生效） |
|---|---|---|---|
| 1 | `git clone https://android.googlesource.com/...` 超时/000 | **ECS 访问 googlesource 不通**（TLS reset / 连不上），github / gitlab / gitee / ghproxy 通 | 全部改走 GitHub 镜像（见下表）|
| 2 | `ERROR: NDK_TRIPLE set, but unable to find prebuilts/ndk.` | 源码 tarball 不含 `prebuilts/ndk`；AOSP 的 `prebuilts/ndk` 在 googlesource | 把 `common/build.config.aarch64` 里的 `NDK_TRIPLE=` 置空即可（内核编译本不需要 NDK sysroot）；或挂镜像 `aosp-mirror-neo/toolchain_prebuilts_ndk_r23` → `prebuilts/ndk-r23` |
| 3 | `fatal: not a git repository` / `Missing build/build.sh` | `$KR/build` 需要 manifest 里 `kernel/build` 项目，tarball 没有 | `git clone -b master-kernel-build-2022 https://github.com/aosp-mirror-neo/kernel_build $KR/build`（此分支才有 build.sh，与 manifest `<default revision="master-kernel-build-2022">` 一致）|
| 4 | `DTC`/`bison` 找不到、构建脚本报缺 build-tools | 需要的是 **kernel build-tools**（带 `dtc`/`pahole`/`mkbootimg`），不是普通 Lineage build-tools | `git clone -b master-kernel-build-2022 https://github.com/aosp-mirror-neo/kernel_prebuilts_build-tools` → 软链为 `$KR/prebuilts/build-tools` |
| 5 | `error: environment variable 'SOURCE_DATE_EPOCH' ('') must be a non-negative decimal integer` | build.sh 需要时间戳 | 同时传 `KBUILD_BUILD_TIMESTAMP="$(date -u '+%a %b %d %T UTC %Y')"` **和** `SOURCE_DATE_EPOCH=$(date +%s)` |
| 6 | `ERROR: savedefconfig does not match common/arch/arm64/configs/gki_defconfig` | 我们往 defconfig 追加了 CI 也会追加的符号（BBRv3/IPSet 等），`check_defconfig` 校验会报 | `sed -i 's/POST_DEFCONFIG_CMDS="check_defconfig"/POST_DEFCONFIG_CMDS=""/' $KR/common/build.config.gki` |
| 7 | `Baseband-guard: BBG not enable in CONFIG_LSM, but CONFIG_BBG is y, abort...` | BBG 的 setup.sh 只改了注释，真正要让 `security/Kconfig` 的 LSM default 含 `baseband_guard`（CI 的对应步骤）| `sed -i '/^config LSM$/,/^help$/{ /^[[:space:]]*default/ { /baseband_guard/! s/selinux/selinux,baseband_guard/ } }' common/security/Kconfig`，并删旧 `.config` 重新生成 |

## 2. 工具链来源（本 ECS 无 googlesource 时）

| 项 | 镜像（github）| 落地路径 |
|---|---|---|
| build.sh / build_utils | `aosp-mirror-neo/kernel_build` 分支 `master-kernel-build-2022` | `$KR/build/` |
| kernel build-tools（dtc/pahole/mkbootimg…）| `aosp-mirror-neo/kernel_prebuilts_build-tools` 分支 `master-kernel-build-2022` | `$KR/prebuilts/build-tools` |
| NDK r23（可不用，见上表 #2）| `aosp-mirror-neo/toolchain_prebuilts_ndk_r23` | `$KR/prebuilts/ndk-r23` |
| clang | **apt `clang-18`（Ubuntu 18.1.3）**，`/usr/lib/llvm-18/bin/clang`，软链为 `$KR/prebuilts/clang/host/linux-x86/clang-r450784e` | — |

> 注：手机端 stage5 full LTO 包就是用 Ubuntu clang-18 编的并**已实测可启动**（见 ladder-results.md），
> 所以 ECS 上用 clang-18 是已验证路径；官方 clang-r450784e 走 github 稀疏克隆太慢（~5 min 仅 64M）且要额外拉 LFS。

## 3. 完整命令序列（ECS 上，root）

```bash
KR=/root/build/android13-5.15-227; K=$KR/common; WS=/root/WS

# 0) 依赖 + clang-18（注意本机 pahole 来自 dwarves，缺它 BTF 生成必挂；
#    Ubuntu 24.04 的 clang-18 没有 /usr/bin/clang，one_shot_build.sh 已自动软链到 /usr/local/bin/clang）
apt-get install -y bc bison build-essential ccache cpio dwarves flex gawk gzip jq libelf-dev \
  libncurses-dev libssl-dev python3 python3-magic unzip zip zstd curl wget git ca-certificates clang-18 lld-18

# 1) 工具链（镜像）
mkdir -p /root/build/pre; cd /root/build/pre
git clone -b master-kernel-build-2022 https://github.com/aosp-mirror-neo/kernel_build kbuild
git clone -b master-kernel-build-2022 https://github.com/aosp-mirror-neo/kernel_prebuilts_build-tools bt2
cp -a kbuild/. $KR/build/
mkdir -p $KR/prebuilts; ln -sfn /root/build/pre/bt2 $KR/prebuilts/build-tools
mkdir -p $KR/prebuilts/clang/host/linux-x86
ln -sfn /usr/lib/llvm-18 $KR/prebuilts/clang/host/linux-x86/clang-r450784e

# 2) 源码：/root/build/common-227.tar.gz（tarball，SUBLEVEL=227）→ $K
# 3) KernelSU（builtin）+ 挂 drivers/kernelsu + Kconfig/Makefile
# 4) SUSFS（simonpunk gki-android13-5.15）+ WS/scripts/susfs_fixes/apply.sh
#    env: ANDROID_VERSION=android13 KERNEL_VERSION=5.15 KSU_VARIANT=SukiSU \
#         OS_PATCH_LEVEL=lts SUB_LEVEL=227 KERNEL_ROOT=$KR SUSFS4KSU=$WS/susfs4ksu \
#         KERNEL_PATCHES=$WS/kp ZZH_PATCHES=$WS LEGACY_SUKISU_CONFIG=
# 5) 写入签名证书（711B / 392b8056…b8c3）
# 6) 功能补丁：BBG(setup.sh in $K) / BBRv3 patch / Re-Kernel(built-in) / NoMount(setup.sh dev)
# 7) defconfig 与 LSM default（见上表 #6 #7）
# 8) build.config 调整
BC=$K/build.config.gki.aarch64
sed -i 's/BUILD_SYSTEM_DLKM=1/BUILD_SYSTEM_DLKM=0/' $BC
sed -i '/MODULES_ORDER=android\/gki_aarch64_modules/d' $BC
sed -i '/KMI_SYMBOL_LIST_STRICT_MODE/d' $BC
sed -i 's/^NDK_TRIPLE=.*/NDK_TRIPLE=/' $K/build.config.aarch64
sed -i 's/POST_DEFCONFIG_CMDS="check_defconfig"/POST_DEFCONFIG_CMDS=""/' $K/build.config.gki

# 9) 构建（LTO=full）
cd $KR
HERMETIC_TOOLCHAIN=0 LTO=full BUILD_CONFIG=common/build.config.gki.aarch64 \
  CC="/usr/bin/ccache /usr/lib/llvm-18/bin/clang" \
  KBUILD_BUILD_TIMESTAMP="$(date -u '+%a %b %d %T UTC %Y')" KBUILD_BUILD_VERSION=1 \
  SOURCE_DATE_EPOCH=$(date +%s) \
  bash build/build.sh -j$(nproc) > /root/build/final-full/build.log 2>&1
# 产物：$KR/out/android13-5.15/dist/{Image,Image.gz,Image.lz4}
```

## 4. 配置验收（.config 实测）

`CONFIG_LTO_CLANG_FULL=y`、`CONFIG_KSU=y`、`CONFIG_KSU_SUSFS=y`、`CONFIG_BBG=y`、
`CONFIG_REKERNEL=y`、`CONFIG_REKERNEL_NETWORK=y`、`CONFIG_NOMOUNT=y`、
`CONFIG_TCP_CONG_BBR3=y`、`CONFIG_DEFAULT_TCP_CONG="bbr3"`、`# CONFIG_KPM is not set`、
`CONFIG_LSM` 含 `baseband_guard`。

## 4.1 本次实测产物（2026-12-30 00:15 UTC，LTO=full 全功能）

| 文件 | 大小 | sha256 |
|---|---|---|
| `Image` | 48 MB | `20117384c78d05a5cc9288243581d5e64c94f2e448557c36edc3a49f224d9f57` |
| `Image.gz` | 22 MB | `ec7f851501934a27cd894cebd7d635563c3ff00042f040ec4f9e900a0dd17bb8` |
| `Image.lz4` | 25 MB | `3d95c2fc7c5ec5109c0ed322a77dff959d0b1233bc882dbf5b49045798924156` |
| `vmlinux` | 491 MB | — |
| `zram.ko` / `zsmalloc.ko` | 727K / 725K | — |

已回传本地：`corot-kernel-work/artifacts/Image-full-lto`、
`corot-kernel-work/artifacts/corot-5.15.227-fullLTO-all-AnyKernel3.zip`（26 MB，复用 V4 的 AnyKernel3 模板，仅换 Image）。

**参考：thin LTO 的 Image 是 41–43 MB；full LTO 48 MB，体积差即 LTO 全量内联/优化的直接体现。**

## 4.2 内存实测（回答「64 GB 是否多余」）

| 阶段 | 峰值 |
|---|---|
| 编译（8 核 -j8，全部 .o） | 整机 used ≈ 8–12 GB |
| **Full LTO 链接（`ld.lld` 单进程）** | **RSS 21.5 GB**（最终 19.8 GB 时完成） |
| 整机峰值 used | **约 21 GB / 61 GB（剩余 40 GB 空闲）** |

→ **64 GB 确实是富余**：full LTO 链接的实际下限约 **24–32 GB**（留 20–30% 余量），
32 GB 机器足够且更省钱；16 GB 会 OOM（ld.lld 21.5 GB + 内核页缓存/其它进程）。
8 核 CPU 是真正瓶颈（单版 wall time：full LTO ≈ 17 min（含链接 8 min）；thin 9–15 min）。
若想再省：vCPU 降到 4 会把 wall time 翻倍（按时计费总价未必更便宜），**建议 8C32G**。

## 4.3 其它踩坑（本轮新增）

| # | 现象 | 解决 |
|---|---|---|
| 8 | `BTF: .tmp_vmlinux.btf: pahole is not available` | `$KR/build/kernel/build-tools/path/linux-x86` 需指向 kernel-build-tools 的 bin（含 pahole/dtc） |
| 9 | `tar: .../prebuilts/kernel-build-tools/linux-x86: Cannot open` | 软链 `$KR/prebuilts/kernel-build-tools` → kernel-build-tools（与 build-tools 同一份） |
| 10 | 改 `.config` 相关（LSM）不生效 | 删 `out/.../common/.config` 后重跑，否则 make 复用旧 config |
| 11 | 用 **apt clang-18**（18.1.3）代替官方 clang-r450784e | 已验证：手机端 stage5 full LTO 包即是 clang-18 编的，能正常启动 |

## 5. 铁律（不变）

1. ECS 出任何 Image，**先 scp 回本地 + sha256sum 校验**，再释放实例。
2. 释放前 `pgrep -af "build/build.sh"` 必须为空（避免空烧计费）。
3. full LTO 单次编译在 8 核下明显慢于 thin（thin 9–15 min），需要给足时间。
