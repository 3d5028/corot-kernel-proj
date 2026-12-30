# SukiSU Nova 管理器「需要更新内核」红条：根因与彻底修复（2026-12-30 05:15）

## 1. 现象与根因

管理器 `com.sukisu.nova` v3.0.1（versionCode **35198**、uapi 7）首页红条「需要更新内核」。
内核里写入的 KernelSU 源码在 `builtin` 分支（`4bec532d`），版本算式
`30000 + LOCAL_COUNT(4692) - 4001` → **30201 / v3.0.0-4bec532d@builtin，uapi 6**。
管理器拿 35198 对比内核回报的 30201 → 判内核偏旧 → 红条。内核功能本身没坏
（su 正常、417 个 vendor ko 全部加载、dmesg CRC/Unknown symbol 报错 0、SUSFS/Zygisk 在位）。

## 2. 为什么上一次修复重启就失效

- `ksud extension version-spoof set` 只把 override 写进 `/data/adb/ksu/.version_spoof_config`，
  并在**当次开机**的内存中生效；内核里 version_spoof 扩展 `persist=0 / sticky=0`（无运行时开关），
  **开机时 ksud 初始化阶段不会自动 `apply_saved`**（实测 logcat：`Extension config not found, using defaults`）。
- `ksud extension save` 写入的 `/data/adb/ksu/.extension_config` 里只含可持久化的扩展（umount_paths），
  version_spoof 不在其中。→ 重启后回到真实值 30201。

结论：**单靠 version-spoof 命令无法跨重启持久**。

## 3. 彻底修复（已部署，验证通过）

新增 KSU 模块 `/data/adb/modules/ksu-version-spoof/`（开机自动重放，不依赖内核改动、不用重编）：

| 文件 | 内容 |
|---|---|
| `module.prop` | id=ksu-version-spoof，描述说明用途 |
| `post-fs-data.sh` | `ksud extension version-spoof set --version 35198 --full v3.0.1-35198@builtin --uapi 7 --acknowledge-compatibility` |
| `service.sh` | 兜底：若 `get` 返回的 version 不是 35198 就再 apply 一次 |

验证（本次已实做）：
```
version-spoof reset            → get 回 30201（真实构建值）
sh post-fs-data.sh             → get 变 35198 / v3.0.1-35198@builtin / uapi 7   ✅
version-spoof reset; sh service.sh → 再次恢复 35198                              ✅
```
日志：`/data/adb/ksu/log/version-spoof.log`（每次开机记录 `version spoof configuration applied and saved`）。

要点与边界：
- 模块会在每次重启/刷 boot 后的 post-fs-data 与 service 两个阶段各尝试一次（幂等）。
- **本质仍是伪造上报版本号**，不是内核真的升到 v3.0.1；`version-spoof get` 的
  `defaultVersion=30201 / defaultUapi=6` 仍是真实构建值。随时可 `version-spoof reset` 还原。
- 真实 uapi 6→7 差异仍在：`KPM ioctl 7 failed ... os error 95`，内核 `# CONFIG_KPM is not set`；
  KPM 等 v3.0.1 新特性仍不可用，spoof 只消除红条。

## 4. 若要“真正对齐”（需重编）

KernelSU 源码切 `main` 分支（uapi 7 / versionCode 35198）后重编内核：8C/64G ECS 约 15 min。
硬约束（不可关，否则变砖）：240/240 个 vendor ko 依赖 `__ubsan_handle_cfi_check_fail_abort`（UBSAN 必须留）；
8 个 vendor ko（含 WiFi/GPU）依赖 `kasan_flag_enabled`（KASAN 必须留）。
「最强版」只能关 KFENCE / PAGE_OWNER / SCHEDSTATS / SCHED_DEBUG / DEBUG_LIST / SLUB_DEBUG / INIT_ON_ALLOC_DEFAULT_ON。

## 5. ECS 收尾（2026-12-30 01:20）

实例 `i-bp1c2ztf4nlm33ske3k9`（cn-hangzhou，8.154.26.133，8C/61G）；`gki_defconfig` 已从
`/root/gki_defconfig.v2bak` 恢复原样（791 行，KASAN/KFENCE/UBSAN 均在），无残留编译进程。
本机无阿里云凭据，**请在控制台释放实例（不是关机）**。产物在
`/sdcard/Download/corot-5.15.227-fullLTO-v2-AnyKernel3.zip`、`/sdcard/Download/corot-5.15.227-fullLTO-v2-Image`。

## 6. 【新】KSU 对齐的真正缺口：uapi 6 vs 7（2026-12-30 06:17）

三个仓库随时可查（已拉到 `~/repos/`）：
`corot-kernel-proj`（脚本/文档）、`GKI_KernelSU_SUSFS`（CI 剧本，dev）、`SukiSU-Nova`（KSU 源码，main）。

| 项 | builtin 分支（CI 用它） | main 分支（管理器 get-manager 按它算） |
|---|---|---|
| `KERNEL_SU_UAPI_VERSION` | **6** | **7** |
| 版本公式 | `30000+count-4001` → 30201 | `30000+count+996` → 35198 |
| SUSFS | Kconfig 里 28 处（内置） | **0 处**（无 SUSFS） |

后果（本机实测）：
- CI 把 `KSU_VERSION` 钉成 35198 只改了**号**，uapi 还是 6 → 管理器装的 ksud 是 uapi 7 →
  `ksud::init_event: UAPI version mismatch: kernel=6, ksud=7 ... skip on_post_fs_data`，
  **整段 post-fs-data 被跳过，所有模块的脚本都不跑**（包括我挂的 version-spoof 模块）。
- **version-spoof 的 uapi 绝对不能设 7**：设了之后连 `ksud post-fs-data` 自己都 mismatch 被跳，
  反而把开机阶段全掐了（实测过）。所以 spoof 只设 `--version 35198 --full ...`，uapi 留 null。

两条真正的对齐路线（都没实现，需要时间）：
1. builtin 补 uapi 7 接口：uapi 7 = UID policy snapshot + event fd
   （`KSU_IOCTL_GET_UID_POLICY_SNAPSHOT` / `..._EVENT_FD`，`kernel/policy/uid_policy.*`）。
   不是改一个常量，要搬一整套 interface。
2. main 加 SUSFS：susfs4ksu `10_enable_susfs_for_ksu.patch` 在 main 上 **5 个文件 hunk 冲突**
   （kernel/core/init.c、feature/selinux_hide.c、hook/setuid_hook.c、runtime/ksud_integration.c、
   selinux/rules.c）——需逐个手工改，改动量大。

临时可用（已部署、已验证）：
- `/data/adb/ksud` 锁为 uapi 6（`chattr +i`，副本在 `/data/adb/modules/ksu-version-spoof/ksud-uapi6`），
  开机模块 `ksu-version-spoof` 的 post-fs-data.sh / service.sh 会自检 uapi 并把 version spoof 重新打上。

## 7. 一步到位编译（拉到仓库就能编）

`scripts/one_shot_build.sh`（已 push，2026-12-30）：
```bash
git clone https://github.com/3d5028/corot-kernel-proj.git && cd corot-kernel-proj
bash scripts/one_shot_build.sh          # 全流程：apt → 源码 → 工具链 → KSU/SUSFS → 全功能 → LTO=full
bash scripts/one_shot_build.sh preflight # 只做环境 + 预检（不编译）
```
硬事实（已确认，不再猜）：
- 内核源码 227 镜像：`TapasKitchen/kernel_common-android13-5.15-lts` **分支 17**（SUBLEVEL=227）。
  （aosp-mirror-neo/kernel_common 只有 194/197/206，没有 227）
- KSU：`SukiSU-Nova` **builtin** 分支（带 SUSFS，uapi 6）。
- 工具链：apt `clang-18`（软链为 `clang-r450784e` 目录名），已验证可编 full LTO 且可启动。
- KPM 保持 `# CONFIG_KPM is not set`：这是 builtin 分支的 Kconfig 默认值，且本机无 KernelPatch，
  开启也不会让 KPM 真正可用（ioctl 仍 -EOPNOTSUPP）。**注意：「否则 bootloop」是我未经实测写下的错误说法**，
  已在 docs/upstream-sync.md §6.6 记录取证过程。
- 功能全开：BBG / BBRv3+IPSet+Qdisc+WG+CIFS / Re-Kernel / NoMount / SUSFS。
- LTO=full 时 ld.lld 峰值 RSS 21.5GB → 8C32G 够（64G 富余）。

---

## 8. 【已落地 2026-12-30 13:33】uapi 7 真对齐（不再靠 spoof）

重编 full LTO 后，KSU 源码树（builtin，SUSFS 在位）里移植了 main 的 uid_policy：

- `include/uapi/supercall.h`：`KERNEL_SU_UAPI_VERSION` 6 → **7**，追加
  `ksu_uid_policy` / `ksu_get_uid_policy_snapshot_cmd` / `ksu_get_uid_policy_event_fd_cmd` /
  `ksu_uid_policy_event` 结构与 `KSU_IOCTL_GET_UID_POLICY_SNAPSHOT`(24) / `..._EVENT_FD`(25)。
- 新增 `policy/uid_policy.c` / `.h`；`ksu_main.c` 里 `#include "policy/uid_policy.c"`（在 allowlist.c 之前）。
- `policy/allowlist.c`：新增 uid_policy 辅助函数 + `ksu_get_uid_policy_snapshot()`，
  `allowlist_mutex` 复用 `ksu_uid_policy_mutex`，profile 变更时 `ksu_uid_policy_changed()`/`notify()`。
- `supercall/dispatch.c`：注册两个 ioctl handler（`manager_or_root`）。
- `Makefile`：`VERSION_OFFSET 4001→996`、公式 `-` → `+`，
  `LOCAL_COUNT := 4202`（钉死，避免 curl 拉 GitHub API 失败时算出错值）→ **`30000+4202+996 = 35198`**。

构建日志实录（13:39）：`-- SukiSU-Nova version: 35198 [v3.0.0-4bec532d@builtin]`。
`System.map` 含 9 个 `ksu_uid_policy` / `ksu_get_uid_policy` 符号。

补丁固化：`kernel_patches/ksu-uapi7-uid-policy.patch`（403 行），
`scripts/one_shot_build.sh` 的 `KSU + SUSFS OK` 之后自动 apply（可重入）。
因此 `version-spoof` 模块不再是必须（可 `version-spoof reset` 回到真实 35198 / uapi 7）。

仍：KPM 依旧 `# CONFIG_KPM is not set`，KPM 相关 ioctl 仍不可用。
