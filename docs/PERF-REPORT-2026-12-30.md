# corot（MT6985 / MTK 9200+）5.15 LTS 性能调研报告（2026-12-30，只读）

> 设备：Redmi K60 Ultra（corot / 23078RKD5C / MT6985，3 cluster：policy0/4/7）
> 当前内核：`5.15.227-android13-8-g8b79ce9d4644`（thin LTO，**KASAN=y**，KSU 35198）
> 约束：**一切以「不变砖」为前提** —— 只读采集 + 运行时 sysfs/sysctl（可随时写回）；任何重编/刷机项一律单变量、先备份。
> 本次**未改任何配置、未写分区、未刷机**，全部为 `su -c` 只读查询。
> 关联：`docs/ref/PERF-RESEARCH-227.md`（735 行，编号 1–52 的完整清单）。本文件只写**新增实测**与**决策**。

---

## 1. 现状快照（2026-12-30 00:40 实测）

| 项 | 实测值 | 含义 |
|---|---|---|
| 调度器 governor | 三个 cluster 都是 **`sugov_ext`**（MTK 扩展，非 upstream schedutil）| 只有 `up_rate_limit_us` / `down_rate_limit_us` 两个可调节点（均 `1000`），无 `iowait_boost`；MTK 调度主导是 **FPSGO/FBT**（见下）|
| EAS | `kernel.sched_energy_aware=1`，`sched_pelt_multiplier=4` | 已开；**不要改 PELT multiplier**（vendor 功耗模型按 4 标定）|
| FPSGO/FBT | `/sys/kernel/fpsgo/fbt/*` 可用：`limit_cfreq=0` `limit_rfreq=0` `limit_uclamp=0` `heavy_task_num=0`；`/proc/fpsgo/{common,fbt,fstb,xgf,minitop,composer,fbt_cam}` 在；`fbt_info` 显示 `dfps=144 vsync=...`，3 个 cluster | **可调面存在但全部为 0（未设限）**；`fbt_info` 里 `enable=1` |
| CPU 频点上限 | cpuinfo_max：little 2.0G / medium 3.0G / big 3.35G | — |
| **当前限频（重要）** | `scaling_max_freq`：little **1.9G**、medium **2.6G**、big **2.85G**；`Thermal Status: 3`（SEVERE），CPU/GPU/NPU 均 **88.85 °C**，`soc_max=86 °C`（trip 119）| **此刻已被温控压频**（−15 %/−13 %/−15 %）。真要测性能必须先冷却+场景固定，否则任何对比都被温控污染 |
| MGLRU | `CONFIG_LRU_GEN=y`，`# CONFIG_LRU_GEN_ENABLED is not set`，`/sys/kernel/mm/lru_gen/enabled=0x0000` | **已编入、默认关**，运行时写节点即可试（无需重编）|
| swappiness / 水印 | `swappiness=100`、`min_free_kbytes=11584` | 常规值，**未做激进调整** |
| zram | `comp_algorithm`：`lzo lzo-rle [lz4] lz4hc lz4k lz4k_oplus lz4kd deflate 842 zstd` → 现用 **[lz4]**；disksize 16 GiB；`mm_stat` 显示已压缩 3.95 GB→1.26 GB | **已经是最优档之一（lz4）**；lz4k 家族亦在内核内（本轮新编的 full-LTO v2 里也带了 lz4kd）|
| I/O 调度器 | `sda/sdb/sdc`：`[none] mq-deadline kyber bfq`；`zram0`：**none**；`loop*`：**`[none]`**；dm-*：none | **zram/loop 已经是 none**（上游推荐值）→ 本项无剩余空间，勿动 |
| UFS devfreq | `112b0000.ufshci`：gov `simple_ondemand`，cur 273M / max 458M | 可调面在 goverb 上，风险中，**不建议** |
| **GPU** | devfreq `13000000.mali`：gov **`dummy`**，`cur_freq=224M`、**`max_freq=547M`**，而 `available_frequencies` 最高 **1150M**（50 档）| **GPU 被 cap 到 547M（不到一半）** —— 真正的性能天花板在这里，但**不是内核问题**（是厂商 dvfscore/温控/APU 约束在控）|
| 温控 | `soc_max=86°C`，`step_wise`，trip 119°C；`Thermal Status: 3`；thermal_zone 25+ 个（cpu-big1/2、cpu-medium*、soc*、apu-*） | 温控是本机**当前最大的 GPU/CPU 限制源** |
| 网络 | `tcp_available = reno cubic`、默认 `cubic`、qdisc `pfifo_fast` | **BBR 尚未在手内**（此 thin 包无 BBR）；本轮新编的 **full-LTO v2 含 `CONFIG_TCP_CONG_BBR3=y` + 默认 bbr3** → 刷它才谈得上 BBR |
| 调试/插桩 | `CONFIG_KASAN=y` + `KASAN_HW_TAGS=y`、`KFENCE=y`(500/63)、`UBSAN=y` + `UBSAN_TRAP=y` + `UBSAN_LOCAL_BOUNDS=y`、`DEBUG_INFO_BTF=y`、`DEBUG_INFO_DWARF4=y`、`SCHEDSTATS=y`、`TRACING=y` | **这些是真金白银的开销**：KASAN(HW_TAGS) 每访存检查、UBSAN_TRAP 在每个边界检查点（失败即 `BUG`），`DEBUG_INFO` 只是体积（内核 491M vmlinux）。**这是「编译期可关」的最大收益面** |
| `HZ` | `CONFIG_HZ=250`（`HZ_1000` 未设） | 保守值；改它牵连 vendor 超时，**不建议** |
| PREEMPT | `CONFIG_PREEMPT=y`（完全可抢占）| 已是交互友好档 |
| ARM SPE | `# CONFIG_ARM_SPE_PMU is not set`（PMU 有 `armv8_pmuv3`、`arm_dsu_0`）| **AutoFDO 没戏**（无 SPE 采样硬件）|
| cpuset | `top-app=0-7`、`foreground=0-7`、`background=0-3`、`system-background=0-3`、misf=4-7 | 原厂已把前台铺满 8 核；background 挤到小核。**可调空间有限** |
| uclamp | sysctl `sched_util_clamp_min/max=1024`；`/sys/fs/cgroup/*/cpu.uclamp.*` **读不到**；`/dev/cpuset/top-app/` 下无 uclamp 节点 | **接口不可见**（cgroup v2 unified 下被隐藏）→ 不能照抄通用脚本 |
| 负载/内存现状 | `Mem 15354M total / 15176M used / 177M free`、`Swap 16.4G / 3.8G used`、`pgscan_direct=3308430`、`oom_kill=0` | **内存已接近满**，直扫回收 330 万次 → **内存是第二瓶颈**（MGLRU/水印有真实作用面）|
| TOP 热点 | systemui 77.7 %、surfaceflinger 62.9 %、`app.operit` 55.5 %(3.7G RSS)、system_server 55.5 % | 这轮数据被 `operit` 自己 + UI 撑高，**不是干净的 idle 基线**（下次采样请先安静 5 min）|
| 模块 | 10 个 KSU 模块（FreePPS / HyperUnlocked / RescueBrick / WorkSettingSpec / fixdd / hybrid_mount / termux_keepalive / tricky_store / zygisk-next-asterisk-enhance / zygisk_vector / zygisksu）| **`FreePPS`（帧率/功耗）与 `hyper`** 可能在控频，属「可调模块」而非内核 |

---

## 2. 可**安全自动化**的调优项（不刷机、不改内核，随时可回滚）

| 序号 | 动作 | 写哪里 | 风险 | 备注 |
|---|---|---|---|---|
| A1 | **MGLRU 运行时试开** | `echo 0x0007 > /sys/kernel/mm/lru_gen/enabled` | 低（回写 `0x0000` 即回） | 内存已 15.1G/15.3G + `pgscan_direct` 330 万，**本机最值得先试**；先读 `cat enabled` 确认位宽再写 |
| A2 | **sugov_ext rate_limit 对照** | `policy{0,4,7}/sugov_ext/{up,down}_rate_limit_us`（现 1000）| 低 | 单变量：500 / 2000 各测一轮；但**FPSGO 主导调频，收益可能被稀释**（先把 `fbt` 的 `limit_uclamp` 等确认是 0，已确认）|
| A3 | **TCP 小参数** | `net.ipv4.tcp_notsent_lowat`、`tcp_limit_output_bytes`、`net.core.default_qdisc` | 低 | 当前只有 cubic（BBR 需刷 full-LTO v2 后）|
| A4 | **不要在热机上测** | `dumpsys thermalservice` 看 `Thermal Status` | — | 现在 status=3（SEVERE）会被限频 13–15 %，测什么都测不准；先冷却到 status≤1 |
| A5 | 复活 `FreePPS`/`hyper` 模块参数检查 | `/data/adb/modules/*/` | 低 | 属于**模块层**（用户态），比内核层安全 |

**不要做的（本轮实测判定）**：
- ❌ I/O 调度器：`zram0`/`loop*`/`dm-*` **已经是 `none`**，`sda` 是 `none`——**无处可调**。
- ❌ zram 算法：已是 `lz4`（且内核里有 lz4k/lz4kd）；**换 zstd 只会更耗 CPU**。
- ❌ GPU governor：`dummy` + `max_freq=547M` 是**厂商 dvfscore/温控**在控（不是 devfreq governor 能改的）；强行写 `max_freq` 会与 APU/thermal 打架 → **变砖/相机/GPU 崩风险**，不做。
- ❌ cpuset/uclamp：原厂已铺满，uclamp 写入口**不可见**。
- ❌ HZ / PELT multiplier / CFI：牵连 vendor 模块假设或安全边界。

---

## 3. 编译优化决策（本轮实测 + 已完成）

| 项 | 结论 | 依据 |
|---|---|---|
| **ThinLTO vs FullLTO** | **full LTO 已在本轮 ECS 编成功**：`Image` **48 MB**（thin 为 41–43 MB），sha256 `ae729203…`（v2，含 zram）| 见 `docs/ECS-FULL-LTO-2026-12-29.md` §4.1。**`ld.lld` 峰值 RSS 21.5 GB**（8 核 ~17 min/版）。手机端之前已验证「clang-18 编的 full LTO 包可正常启动」→ 可用 |
| **关 KASAN/KFENCE/UBSAN/DEBUG_INFO** | **✅ 唯一「真收益」的编译项**。本机实测 `KASAN=y(HW_TAGS)`、`KFENCE=y`、`UBSAN=y + UBSAN_TRAP=y + UBSAN_LOCAL_BOUNDS=y`、`DEBUG_INFO_DWARF4=y + DEBUG_INFO_BTF=y`、`SCHEDSTATS=y` 都在 defconfig 里且**真的编进 Image**（`strings` 命中 141 次 kasan_/kfence_，V4 是 140 次 → 可验证）| **务必逐个单变量**，先 `DEBUG_INFO`（只减体积、风险最低）→ 再 `SCHEDSTATS` → 再 `UBSAN_*` → **最后**才评估 `KASAN/KFENCE`（关掉会失去排障眼，且 `__asan_*` 符号没了，vendor 模块若有引用会加载失败）。**KASAN_HW_TAGS 与 MTE 绑定**，关它可能改 ARM64 特性路径 → 必须单独一版 |
| **AutoFDO** | **❌ 不可行**：`CONFIG_ARM_SPE_PMU is not set`（无硬件采样）；`perf` 设备侧不可用 | — |
| **PGO/BOLT/MLGO** | ❌ 5.15 GKI 无现成路径；BOLT 要 `-ffunction-sections` 与 vmlinux，成本远超自用收益 | — |
| **-O3** | ❌ 无 MTK 平台验证；LTO 下收益不确定 | — |
| **HZ 1000** | ⚠️ 降为 P2：会改全局时基与定时粒度，vendor 模块（超时/轮询）假设需验；**不稳定优先次序里最后再谈** | — |

---

## 4. 风险与回滚（每项都要能一键回去）

| 改动 | 回滚 |
|---|---|
| MGLRU 运行时开 | `echo 0x0000 > /sys/kernel/mm/lru_gen/enabled`；重启也恢复（除非写进 init 脚本，**不要写**）|
| sugov_ext 参数 | 记录原值（up/down=1000）原样写回；建议先 `for p in 0 4 7; do cat ... > /root/sugov.orig; done` |
| TCP sysctl | `sysctl -w` 重启即回；固定写 `/etc/sysctl.conf` 才有持久性 → **不写持久化** |
| 刷 full-LTO v2（含 BBRv3/zram 增强）| 已备份 `Download/corot-boot_a-stage4-backup.img`；回刷即回 |
| 关 KASAN/UBSAN（重编）| 保留本 thin 包 + V4 的 `boot.img` 在手（`artifacts/final/v4-boot.img`）；**刷前必 dd 备份 boot_a**（`dd if=/dev/block/by-name/boot_a of=/sdcard/Download/boot_a-preKasan.img bs=4M`）|
| **铁律** | 任何 Image **先 scp 回本地 + sha256sum 校验**；任何刷机 **先备份 boot_a/boot_b**；**一次只变一个变量** |

---

## 5. 优先级排序（体感收益 / 成本）

| 优先级 | 动作 | 预期体感 | 成本/风险 |
|---|---|---|---|
| **P0-1** | 先冷却到 `Thermal Status ≤ 1`，再采一份**干净基线**（本轮数据被 operit+thermal 污染）| —（否则一切对比失真）| 0 |
| **P0-2** | MGLRU 运行时试开（`0x0007`）+ 观察 `pgscan_direct`/多任务切换 | 中（内存满机）| 极低（一条命令回滚）|
| **P0-3** | 刷 **full-LTO v2（含 BBRv3 + zram lz4kd）** 做 A/B：`tcp_available` 应见 `bbr3`；核对 `lsmod≈417`、无 `disagrees`、认证、WiFi/BT/GPS | 中（网络+编译优化）| 中（已有备份，按铁律）|
| **P1-1** | 重编**关 DEBUG_INFO / SCHEDSTATS / UBSAN**（单变量三发）| 中（体积/热/即时延迟）| 中（需 ECS 17 min/版 + 刷机）|
| **P1-2** | sugov_ext rate_limit 500 vs 2000 对照 | 小（FPSGO 主导）| 极低 |
| **P2** | 关 KASAN/KFENCE（最后一发，风险最大）| 中（CPU 开销）| **中-高**，需先确认 vendor 模块不依赖 `__asan_*` |
| **不做** | GPU max_freq / cpuset / HZ / PELT / CFI / zram 算法 / I/O 调度器 / AutoFDO | — | — |

> **一句话**：本机**真正的两个天花板**是 (1) 温控（当前 88.85°C → 限频 13–15 %、GPU 被 cap 547M/1150M），
> (2) **KASAN(HW_TAGS)+UBSAN_TRAP+KFENCE 全开**编进了内核。前者靠**散热/场景**（不能靠改内核，改 apt 只会更糟）；
> 后者是**唯一有明确收益且可控的编译项**。其余（I/O 调度器、zram 算法、cpuset）已是最优档，**没有剩余空间**。
