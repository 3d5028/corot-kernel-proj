# SukiSU Nova 管理器「需要更新内核」红条：根因与彻底修复（2026-12-30 05:15）

## 1. 现象与根因

管理器 `com.sukisu.nova` v3.0.1（versionCode **35198**、uapi 7）首页红条「需要更新内核」。
内核里烘焙的 KernelSU 源码在 `builtin` 分支（`4bec532d`），版本算式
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
