# 阶梯编译实测结果（2026-12-29，ECS 8核）

> 环境：Ubuntu 22.04 ECS（阿里云），8 核，官方 **clang-r450784e (14.0.7)**，源码 `android13-5.15-lts / SUBLEVEL=227`，KernelSU=SukiSU(builtin) + SUSFS v2.4.0 + 写入签名证书。

## 已完成的版本

| 版本 | 开始 | 结束 | 耗时 | 产物 | 关键 config |
|---|---|---|---|---|---|
| V0-thin-baseline | 19:07:41 | 19:18:21 | 10.7 min | Image 41M / Image.gz 19M / Image.lz4 22M | `CONFIG_LTO_CLANG_THIN=y` `CONFIG_DEFAULT_TCP_CONG="cubic"` `CONFIG_KSU=y` `CONFIG_KSU_SUSFS=y` |
| V1-plus-bbg | 19:18:22 | 19:27:24 | 9.0 min | 同上 | 同上（**⚠️ 见下，BBG 当时其实没进去**） |
| V2-plus-network | 19:27:24 | 19:41:59 | 14.6 min | 同上 | `CONFIG_TCP_CONG_BBR3=y` `CONFIG_DEFAULT_TCP_CONG="bbr3"`（BBRv3 补丁 hunk 全中） |
| V3-plus-rekernel | 19:42:01 | 19:52:52 | 10.8 min | 同上 | `CONFIG_REKERNEL=y` `CONFIG_REKERNEL_NETWORK=y` |
| V4-all-features-thin | 19:53 失败 → 20:05 修复后重启 | 20:16:24 | 11 min | Image 43M / Image.gz 19M / Image.lz4 22M | `CONFIG_BBG=y` `CONFIG_NOMOUNT=y` `CONFIG_REKERNEL=y` `CONFIG_TCP_CONG_BBR3=y` `CONFIG_DEFAULT_TCP_CONG="bbr3"` `CONFIG_LTO_CLANG_THIN=y` |

**V4 是唯一一版 BBG + NoMount + Re-Kernel + BBRv3 + KSU/SUSFS 全都进 build（`out/.../common/.config` 实测 8 项全中）的包**；V0~V3 的 BBG 在 V1 以后虽然名义改了 defconfig，但因 setup.sh 跑错树，V1/V2/V3 的 Image 实际不含 BBG（`config-key.txt` 无 `CONFIG_BBG`）。
V4 的 sha256：`Image` = `11dde6410008e404f149f09423fa669769a379bb436b7767269c7c88a70f6c1a`。

V0 sha256：`Image` = `606db58c…`；V1 `034a1851…`；V2 `a22571d4…`（完整在 ECS `/root/build/ladder/V*/SHA256SUMS.txt`）。

## 当晚两处真实失败（已修，脚本已改）

1. **V1 的 BBG 名义“应用”了，实际没进内核**
   - `setup.sh` 在 `$KR` 顶层执行；`$KR` 顶层是另一份 5.15.195 的树，`$KR/common` 完全没改。
   - 证据：`common/security/` 无 `baseband-guard`、`common/.config` 无 `CONFIG_BBG`；但 `gki_defconfig` 有 `CONFIG_BBG=y`（只改 defconfig 不够，Kconfig 没 source 它）。
   - 修复：在 **`$KR/common`** 下执行 setup.sh；去重 LSM default 里重复的 `baseband_guard`；验收 `COMMON/security/baseband-guard` 软链 + `source "security/baseband-guard/Kconfig"` 行。
2. **V4 的 NoMount 第一步就失败**
   - ECS 访问 `raw.githubusercontent.com` 被 reset；`curl -fsSL ... | bash` 拿到空脚本，报 `fs/nomount symlink missing`。
   - 修复：`git clone --depth 1 -b dev https://github.com/maxsteeel/nomount` → `bash NoMount/kernel/setup.sh dev`；并 `cfg_set CONFIG_NOMOUNT y`。
   - 同样的坑对 BBG 也成立 → 脚本改用 codeload tarball 里的 setup.sh（不依赖 raw）。

## 观察

- 8 核下 thin LTO 单版 9–15 分钟；阶梯全部 ~50–60 分钟（不含工具链下载）。
- `strings Image | grep 'Linux version'` 抓到的是 `Linux version %s (%s)`（mkcompile 模板串），**不要**拿它当版本号；用 `dmesg`/`uname`。
- 编译产物 `Image` 约 41M；`Image.gz` 19M、`Image.lz4` 22M。
- 构建期间 `load average ≈ 9`（8 核跑满），磁盘 `/` 从 18G 用到 ~20G。

## 本机（手机）已验收

- stage5 Full LTO 包（Ubuntu clang 18 编）**可正常启动**：`5.15.227-android13-8-g8b79ce9d4644`，`Tue Dec 29 07:57:21 UTC 2026`，KSU `u:r:ksu:s0`，`lsmod` 418，A 槽，`verifiedbootstate=green`。
- 运行时可调的（无需重编）：MGLRU `enabled=0x0000`（可写 1 打开）、zram `[lz4]`、`swappiness=100`、`sched_energy_aware=1`、TCP 仅 `reno cubic`（BBR 在 V2 才有）。

## GitHub 托管 CI thin-LTO 验证（2026-12-29）

| 项 | 值 |
|---|---|
| run | `52519854750`（`corot thin-LTO verify`，workflow_dispatch） |
| 结果 | **success**，12:23:47 → 12:44:35 UTC ≈ **20.8 分钟** |
| 输入 | android13 / 5.15 / 227 / lts，thin，SukiSU，KPM disabled，BBG/网络/ReKernel/NoMount = false |
| 产物 | artifact `SukiSU_kernel-android13-5.15-227-AnyKernel3`，22 MB（仅 AnyKernel3.zip） |
| 关键成功步骤 | 编译内核 → 准备 Boot 镜像 → 构建 Boot 镜像 (Android 13+) → 上传 AnyKernel3 刷入包 |

→ **上游更新后直接重跑这条命令即可完成验证**，零本地准备。

## ✅ 产物已重建（2026-12-29 21:47，CI 重编）

ECD 释放后丢失的 V0–V4 已由 GitHub Actions 重新编出并拉回本地：

| 本地文件 | 来源 run | 开关 |
|---|---|---|
| `artifacts/final/v1-bbg-AnyKernel3.zip` | 52527375209 | use_bbg |
| `artifacts/final/v2-network-AnyKernel3.zip` | 52527393391 | use_networking |
| `artifacts/final/v3-rekernel-AnyKernel3.zip` | 52527411778 | use_rekernel |
| `artifacts/final/v4-all-AnyKernel3.zip` | 52526449754 | 四开关全开 |
| `artifacts/ci-anykernel3.zip` | 52519854750 | 基线（≈V0） |

每个版本另有 `final/vN-boot.img`（64M）、`Image` 在 AnyKernel3.zip 内部。

## ⚠️ 产物现状（2026-12-29 21:00，ECS 已释放）

用户已释放 ECS 实例，`/root/build/ladder/V0..V4` 的 Image/Image.gz/Image.lz4 **全部丢失**（只存在 ECS 磁盘，未及时拷出）。

仍在手的：
- GitHub Actions artifact `SukiSU_kernel-android13-5.15-227-AnyKernel3`（run 52519854750，22MB，有效期至 2027-03-29）
- 本地 `corot-kernel-work/artifacts/{ci-anykernel3.zip,stage4-anykernel3.zip}`（各 23M，内含 41M Image）
- `/sdcard/Download/corot-boot_a-stage5-fullLTO.img`（64M，已刷机、可启动）、`corot-boot_a-stage4-backup.img`（64M）

要重建 V4（全功能 thin），不再需要 ECS，直接跑 CI 四开关全开：
```bash
gh workflow run ci-thin-verify.yml --repo 3d5028/GKI_KernelSU_SUSFS \
  -f sub_level=227 -f os_patch_level=lts \
  -f use_bbg=true -f use_networking=true -f use_rekernel=true -f use_nomount=true
```
**教训：ECS 上产出任何 Image 都要先 `scp`/`tar` 回本地或上传 artifact，再释放实例。**
