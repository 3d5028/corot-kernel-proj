# corot 5.15.227 编译手册（RUNBOOK）

> 2026-12-29 实操沉淀。环境：Ubuntu 22.04/24.04 ECS（8 核 / 200G 盘 / 需 root），官方 clang-r450784e。

## 0. 一句话

云端 CI（GitHub Actions，thin）→ 日常验证；ECS 自建 → 阶梯全功能（V0→V4）或需要完整产物/快速迭代时。
**GitHub 托管 runner 是免费的，能用 CI 就别开付费 ECS。**

## 1. 一次性前置（ECS）

1. 依赖（apt）：`bc bison build-essential ccache cpio flex gawk gzip jq libelf-dev libncurses-dev libssl-dev python3 python3-magic unzip zip zstd curl wget git ca-certificates`（不要装 `gcc-13` 以外的弯路）。
2. 内核源码：`android13-5.15-lts`，`SUBLEVEL=227`。获取方式按可靠性排序：
   - **A. tarball**：`kernel/common/+archive/refs/heads/android13-5.15-lts.tar.gz`（~200MB，最快；解到 `$KR/common`）
   - **B. git clone**（github 镜像或 googlesource）：慢、易断
   - **C. repo init + sync**：易限流；CI 用这个（`--retry-fetches=3 --no-clone-bundle`）。
3. 预编译工具链：
   - `build-tools`：`kernel/prebuilts/build-tools`，挂到 `$KR/prebuilts/build-tools`
   - `ndk-r23`：挂到 `$KR/prebuilts/ndk-r23`
   - **clang**：官方 `clang-r450784e`（14.0.7），稀疏克隆 `LeafOS-experimental/android_prebuilts_clang_kernel_linux-x86_clang-r450784e` 的 `bin`+`lib64`，**4 个 Git LFS 大文件**要单独拉（见下）。
4. KernelSU：SukiSU-Nova **builtin** 分支（`git.nya.shirkneko.top:20003/shirkneko/SukiSU`），`drivers/kernelsu` 软链。
5. SUSFS：`gitlab.com/simonpunk/susfs4ksu`（`gki-android13-5.15`）+ `$WS/scripts/susfs_fixes/apply.sh`。
6. 写入签名证书：把自签证书（711B / `392b8056…`）写进 `KernelSU/kernel/**/apk_sign.*`（`aligned-manager`），否则管理器不会被认证。
7. **stock 伪装**：`config/stock_defconfig` → `$KR/common/arch/arm64/configs/stock_defconfig`，并把 `kernel/Makefile` 的 `config_data` 规则改指它（让 `/proc/config.gz` 呈 OTA 原版形状），并 `sed -i 's/check_defconfig//' build.config.gki`。
8. 构建命令（thin）：
   ```
   HERMETIC_TOOLCHAIN=0 LTO=thin BUILD_CONFIG=common/build.config.gki.aarch64 \
   CC="ccache $CLANG/bin/clang" KBUILD_BUILD_TIMESTAMP="..." KBUILD_BUILD_VERSION=1 \
   bash build/build.sh -j$(nproc)
   ```
   产物：`out/android13-5.15/dist/{Image,Image.gz,Image.lz4}`。

## 2. 踩坑清单（每条都真实踩过，别再犯）

| # | 现象 | 根因 | 修法 |
|---|---|---|---|
| 1 | 4 个 LFS 文件下不完（30 分钟只到 71MB） | `curl --max-time` 超时后分块从 0 重下，白跑 | 按已下载字节 **续传**（Range 从 `start+have`），脚本 `fetch_lfs_par.py` |
| 2 | `clang --version` 显示 14.0.7 但实际没下 | 镜像把版本串伪装成 stock 口径 | 看 `.config` / 实拍 `clang --version`，不要只看 IKCFG |
| 3 | **V1 的 BBG 没生效** | `setup.sh` 在 `$KR` 顶层跑 → `$KR` 顶层是另一份 5.15.195 的树；`$KR/common` 一点没变 | 必须在 **`$KR/common`** 下跑；验收 `security/baseband-guard` 存在且 `CONFIG_BBG=y` |
| 4 | **V4 NoMount 失败** | ECS 访问 `raw.githubusercontent.com` 被 reset；`curl -fsSL \| bash` 拿到空 | 用 `git clone -b dev` + 仓库内 `kernel/setup.sh`，或 codeload tarball（`scripts/ladder_build.sh` 已改） |
| 5 | 构建脚本在 `$KR` 报 `bison not found` | `build-tools` 未挂 | 把 `prebuilts/build-tools` 正确链接；别用系统 bison |
| 6 | 构建失败 `scripts/kconfig` 错误 | 源码树是 tarball 直解，缺 `build/` 脚本 | `$KR/build/` 来自 `kernel/prebuilts/build`（或 repo 的 build/） |
| 7 | 升级编译器到 clang-18 想当然 | 内核代码 99% -O2 已吃饱，换编译器主要改 **CFI/LTO/BTI 与内联策略**，收益不显、风险隐 | 固定 clang14；clang18 只作对照实验，不做默认 |
| 8 | `.config` 里没有 `CONFIG_BBG` | 改名/未应用 | 每次构建后跑 `scripts/verify_artifacts.sh` |

## 3. 阶梯 V0→V4（每版 thin，单变量）

| 版本 | 叠加 | 验收点 |
|---|---|---|
| V0-thin-baseline | 仅 KSU+SUSFS | 能启、`lsmod≈418`、无 `Unknown symbol` |
| V1-plus-bbg | + BBG 防格机 | `CONFIG_BBG=y`、`security/baseband-guard`、写 modem 被拒并记日志 |
| V2-plus-network | + BBRv3/IPSet/Qdisc/WG/CIFS | `tcp_available` 含 `bbr3`、默认 `bbr3` |
| V3-plus-rekernel | + Re-Kernel 内置 | `/proc` 或模块接口可见 |
| V4-all-features-thin | + NoMount | `CONFIG_NOMOUNT=y`、`fs/nomount` 软链 |

耗时（8 核 ECS 实测）：单版 ~9–12 分钟；V0..V4 约 50–60 分钟（不含工具链下载）。

## 4. 上机验收（刷之前先备份！）

```bash
# 备份当前 boot_a
su -c 'dd if=/dev/block/by-name/boot_a of=/sdcard/Download/boot_a-current.img bs=4M'
# 刷
su -c 'dd if=.../Image of=/dev/block/by-name/boot_a bs=4M'  # 或 AnyKernel3 zip
```
刷后：`uname -r` 应为标准 KMI 串 `5.15.227-android13-8-g<基线SHA前12位>`（ECS 由 `one_shot_build.sh` 写 `$K/.scmversion` 生成；CI 侧 `version` 留空、由 kleaf 从真实 git 树产出同格式。出现自创后缀说明流程被绕过，见 docs/upstream-sync.md §6.9）、`dmesg | grep -i 'Unknown symbol\|disagree\|CFI'` 空、`lsmod | wc -l ≈ 418`、`su -c id` = `u:r:ksu:s0`、WiFi/BT/GPS、`cat /sys/block/zram0/comp_algorithm`。
