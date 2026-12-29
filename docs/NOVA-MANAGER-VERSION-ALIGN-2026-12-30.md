# SukiSU Nova 管理器「需要更新内核」红条：根因与处置（2026-12-30 01:20）

## 1. 现象

管理器 `com.sukisu.nova` v3.0.1 (versionCode 35198) 首页显示红条「需要更新内核」，
但其余信息全部正常：内核 5.15.227、内核完整版本 `v3.0.0-4bec532d@builtin`、
管理器版本 v3.0.1 (35198-7)、SuSFS v2.4.0、Zygisk Next 1.5.4、超级用户 11、模块 11。

## 2. 根因（内核没有坏）

- 内核里烘焙的 KernelSU 源码在 `builtin` 分支（commit `4bec532d`），版本算式
  `30000 + LOCAL_COUNT(4692) - OFFSET(4001)` → **30201 / v3.0.0-4bec532d@builtin**；
  `uapi/supercall.h` 里 `KERNEL_SU_UAPI_VERSION = 6`。
- 管理器 v3.0.1 的 versionCode 来自 `main` 分支算式 `30000 + 4202 + 996 = 35198`，uapi 7。
- 管理器拿 ksuVersionCode(35198) 对比内核回报的 kernelVersionCode(30201) → 判为内核偏旧，画红条。
- 功能侧实测正常：su 可用、sim 417 个 vendor ko 全部加载（dmesg CRC/Unknown symbol 报错 0）、SUSFS/Zygisk 在位。

## 3. 处置：version_spoof（免重编，已执行且持久化）

内核自带 `version_spoof` 扩展（`ksud extension check version_spoof` → supported），
把向管理器回报的版本号改为一致：

```bash
su -c '/data/adb/ksu/bin/ksud extension version-spoof set \
  --version 35198 --full v3.0.1-35198@builtin --uapi 7 --acknowledge-compatibility'
```

结果：`/data/adb/ksu/.version_spoof_config` = `{"version":35198,"full":"v3.0.1-35198@builtin","uapi":7}`，
`version-spoof get` 同时仍能读到真实值：`defaultVersion=30201, defaultFull=v3.0.0-4bec532d@builtin, defaultUapi=6`。

**本质：这是临时伪造上报值，不是内核真的升到 v3.0.1。**
- 恢复真实上报：`ksud extension version-spoof reset`。
- 真实 uapi 6→7 的差异仍在（如 `KPM ioctl 7 failed ... os error 95`；内核 `# CONFIG_KPM is not set`），
  KPM 等 v3.0.1 新特性仍不可用，spoof 只消除红条。
- 设置在 /data/adb 持久化，重启与刷回仍带 version_spoof 的内核后保留。

## 4. 若需真正对齐（需重编，代价）

- KernelSU 源码切到 `main` 分支（uapi 7 / versionCode 35198）后重新编译内核：
  8C/64G ECS 约 15 min；本轮 ECS 已空闲，可随时开。
- 硬约束（不可关，否则变砖）：240/240 个 vendor ko 依赖 `__ubsan_handle_cfi_check_fail_abort`
  （UBSAN 必须留）；8 个 vendor ko（含 WiFi/GPU）依赖 `kasan_flag_enabled`（KASAN 必须留）。
  「最强版」只能关 KFENCE / PAGE_OWNER / SCHEDSTATS / SCHED_DEBUG / DEBUG_LIST /
  SLUB_DEBUG / INIT_ON_ALLOC_DEFAULT_ON。

## 5. ECS 收尾状态（2026-12-30 01:20）

- 实例 `i-bp1c2ztf4nlm33ske3k9`（cn-hangzhou，8.154.26.133，8C/61G）root SSH 正常。
- 已把 `gki_defconfig` 从 `/root/gki_defconfig.v2bak` 恢复为原样（791 行，KASAN/KFENCE/UBSAN 均在），
  与当前在跑内核一致；ECS 无残留编译进程（load 0.00，pgrep 空）。
- 本机无阿里云 CLI/凭据，**无法用 API 释放**；请在阿里云控制台释放实例（不是关机）。
- 产物已在本地，释放前不需再拉：
  `/sdcard/Download/corot-5.15.227-fullLTO-v2-AnyKernel3.zip`、
  `/sdcard/Download/corot-5.15.227-fullLTO-v2-Image`。
