# corot 5.15.227 GKI 性能优化调研（2026-12-29，只读基线）

> 设备：Redmi corot（23078RKD5C / MT6985）
> 内核：`5.15.227-android13-8-g8b79ce9d4644`（stage4-227 thin，KSU 35198）
> 原则：稳定性 > 隐藏性 > 性能；此清单只作调研参考，不默认全上。未刷机、未改配置、未写分区。
> 关联：`CHECKUP-AND-NEXT-PLAN.md` §7.7（stage4 交付）、pull 验证包 `52436474562`（thin 全功能）。

## 0. 基线实测（决定所有结论的前提）

| 项 | 实测 | 对优化的含义 |
|---|---|---|
| 模块数 | `lsmod` 417 个（±1 与 stage3 基线 418 一致） | vendor .ko 已全加载，KMI/CRC 当前匹配 |
| KMI 文件 | 设备内**无** `abi_gki_aarch64.xml` / `Module.symvers`（`/vendor/lib/modules/` 仅 .ko）；`/sys/kernel/btf/vmlinux` 存在，`/sys/kernel/kheaders.tar.xz` 3.5M | 改核心结构/导出符号 CRC 的方案无法在设备侧做 ABI 校验，必须回编译侧用 `abi_gki_aarch64.xml` 比对；运行期只能靠 dmesg `disagrees about version of symbol` / `Unknown symbol` 判定 |
| vermagic | `modinfo` 在 Termux PATH 不可用，未取到样例 vermagic | 判据改用 `dmesg` 加载日志 + `lsmod` 条数（验收清单已有） |
| HZ | `CONFIG_HZ_250=y`，`CONFIG_HZ=250` | 9 号“改 300/1000”须重编且改定时器节拍，vendor 模块对 HZ 的假设需验 |
| LTO | config.gz 显示 `LTO_CLANG_FULL=y` 是 **stock_defconfig 伪装**；CI 实际 `LTO=thin` / `--lto=thin`（build.yml:1852/1866） | 以 CI 日志为准，勿拿 config.gz 判断；full LTO 已在 16G runner 两次 OOM 在终链接，云端 64G 可测但属独立变量 |
| CFI | `CONFIG_CFI_CLANG=y` + `CFI_CLANG_SHADOW=y`，`CFI_PERMISSIVE` 未开 | KCFI/CFI 不能随意关（11 号）；`TRIM_UNUSED_KSYMS=y` 与裁剪符号相关 |
| KASAN/KFENCE | `CONFIG_KASAN=y`（HW_TAGS）、`KFENCE=y`（interval 500, 63 objects）、`DEBUG_INFO=y`（DWARF4+BTF）、`UBSAN=y`、`SCHED_DEBUG/STATS` 开 | 8 号“关闭调试”有真实收益面，但 HW_TAGS KASAN 与部分安全校验绑定，须逐项验 |
| 调度器 governor | 三个 policy 均为 `sugov_ext`（MTK 扩展），不是 upstream `schedutil`；其参数仅 `up_rate_limit_us=1000` / `down_rate_limit_us=1000`，无 `iowait_boost` 节点 | 14 号的 upstream sysfs 名在这台机上不适用，调参面是 sugov_ext 自有节点 |
| EAS | `CONFIG_ENERGY_MODEL=y`，`kernel.sched_energy_aware=1`；policy 下无 energy_model 目录（从 vendor 侧注入） | 13 号优先用现成 sysctl，不改 fair.c |
| uclamp | `CONFIG_UCLAMP_TASK=y`、`UCLAMP_TASK_GROUP=y`，sysctl `sched_util_clamp_min/max=1024` 存在；但 `/sys/fs/cgroup/*/cpu.uclamp.*` **读不到**（cgroup v2 unified 下文件被隐藏/改道） | 15 号“最推荐”的前提要先打折：这台机的 uclamp 有效接口要先确认（cpuctl v1?），不能照抄通用脚本 |
| schedtune | `find` 无 `schedtune.*` 节点，config 无 `SCHEDSTUNE` | 16 号在 5.15 ACK 上**没有**（Android12 起 schedtune 被移除），叠加规则 moot |
| WALT / SCX | kallsyms 无 `walt_`，无 `android_rvh_select_task_rq_fair` 匹配（仅 2 条 rvh 计数）；无 sched_ext | 18/19/17 号需 backport 或 vendor .ko，成本高 |
| cgroup | v2 unified（`/sys/fs/cgroup` cgroup2）+ v1 兼容层（cpuctl/cpuset/blkio/memcg）；`cpuset` 有 `background/audio-app/camera-daemon` 等 Android 分组 | 22 号可直接利用现成 cpuset，不要自创层级 |
| zram | 算法表 `lzo lzo-rle [lz4] lz4hc lz4k lz4k_oplus lz4kd deflate 842 zstd`，当前 `[lz4]`（use_zram 增强生效）；`CONFIG_ZRAM=m`、`ZSMALLOC=m`（模块）；disksize 16 GiB，priority -2 | 27/28 号已有 lz4k 家族在内核内；28 号的“定制 .ko”在这台机上多半是重复造轮子 |
| MGLRU | `CONFIG_LRU_GEN=y` 但 `# CONFIG_LRU_GEN_ENABLED is not set`；`/sys/kernel/mm/lru_gen/enabled=0x0000` | 32 号在 5.15.227 **已编入、默认关**，只需运行时打开验证，不需 backport |
| KSM | `# CONFIG_KSM is not set` | 34 号需重编开启，收益面小 |
| 网络 | `tcp_available = reno cubic`，`default_qdisc=pfifo_fast`，sysctl 面完整（tcp_notsent_lowat/tcp_mtu_probing 等都在）；`IP_SET/CIFS` 未设 | 37/39/40 号在当前 stage4 上**只能用 cubic**；BBR 需先刷全功能包（52436474562 已含 BBRv3 补丁且编过） |
| I/O | `sda` 调度器 `[none] mq-deadline kyber bfq`，`CONFIG_IOSCHED_BFQ=y` 已编入；dm 设备多为 `none` | 45 号 BFQ 可直接切，无需重编 |
| RT | `sched_rt_runtime_us=950000 / period=1000000`（95% 上限） | 21 号有调参空间 |
| 热管理 | `thermal_zone0=soc_max`，policy `step_wise`，governor 链完整 | 49 号任何提频方案都要过热墙，持续性测试必做 |
| trace | `available_tracers` 仅 `nop`（tracing 受限）；`/proc/config.gz` 6961 行 | 26/52 号验证主要靠 sysctl+/proc/stat+perf 事件，不能依赖 systrace 全量 |

**与拉取的 `52436474562`（thin 全功能）对比**：其 IKCONFIG 同样显示 stock 伪装（`FULL=y`、`IP_SET/CIFS not set`、默认 cubic），因为 fork 用 stock_defconfig 覆盖呈现；功能真实性靠 CI 步骤日志（BBG/网络增强/Re-Kernel 三步 success）+ Image 符号串（`baseband_guard version`、`bbr3_init`、`REKERNEL_*`）实证。**刷入前不要用 IKCONFIG 判断功能开关**，用 `strings Image | grep` 与刷后 `tcp_available_congestion_control` 双验。

## 1. 编译与构建（1–12）

### 1 ThinLTO（P1，低-中）
1 项目：保持 `CONFIG_LTO_CLANG_THIN`，LLVM ThinLTO。
2 来源：AOSP GKI 默认（`build.config.gki` + bazel `--lto=thin`），本 fork build.yml:1852 `LTO=thin`、1866 `--lto=thin`。
3 适配：5.15 GKI 原生支持；与 CFI_CLANG_SHADOW 共存（stage4 已在 thin 下跑通，417 模块全载）；体积对比 full 小、链接内存可控。
4 KMI：低-中。ThinLTO 跨模块内联不改导出符号签名，但 `-ffunction-sections` 布局变化可能影响极少数依赖 CRC 的 vendor 模块（当前无此问题）。
5 落地：CI 已是 thin，云端 full 时保持 thin 档对比即可。
6 风险：低。体积略增、I-cache 布局变化；无 bootloop 前科。
7 验证：`strings Image | grep -c ThinLTO` 无意义，改看 CI 日志 `LTO=thin` + 刷后 `dmesg | grep -i \"disagrees\\|Unknown symbol\"` 空、`lsmod | wc -l`≈417。
8 回滚：回 stage4 thin 包（已刷版底稿在 Download）。
9 优先级：P1（默认保持，不动）。

### 2 Full LTO（P2，中-高）
1 项目：`CONFIG_LTO_CLANG_FULL`。
2 来源：LLVM 全程序 LTO，fork commit `2aa7b97` 曾开启。
3 适配：5.15 GKI 支持，但终链接内存峰值 >16G（GitHub runner 两次在 `LTO vmlinux.o` 被 shutdown，run 52364723744 / 52368876106）。云端 64G 可编。
4 KMI：中-高。全程序内联跨模块边界，CFI shadow 与 TRIM_UNUSED_KSYMS 组合historically 易触发 modpost/undefined symbol。
5 落地：仅在云主机单独一发，与 thin 包 A/B 对比，不与功能开关捆绑。
6 风险：中-高。收益个位数百分比；风险集中在链接 OOM（云端已规避 GitHub 那堵墙）与 vendor 模块加载失败。
7 验证：同 1 + `cat /proc/vmstat | grep oom`、Image 体积对比。
8 回滚：thin 包。
9 优先级：P2（可放弃项，PLAN 阶段3 原判）。

### 3 PGO（P2，高）
1 项目：插桩收集负载后以 profile 重编。
2 来源：LLVM PGO；Android 构建链无 GKI 标准支持。
3 适配：5.15 GKI 无现成脚本；需自建 instrumented 内核、跑负载、收集 .profraw、BOLT 式重链，镜像签名与模块 vermagic 需重验。
4 KMI：高。插桩版与正式版代码布局不同，CRC 大面积变化概率高。
5 落地：不推荐。Android 的 perf/采样更适合 AutoFDO 路线。
6 风险：高。bootloop 与模块不载双杀，排障链长。
7 验证：无（不落地）。
8 回滚：不适用。
9 优先级：P2（搁置）。

### 4 AutoFDO（P2，中-高）
1 项目：采样 profile（perf）指导优化，免插桩。
2 来源：LLVM SamplePGO；上游有 arm64 支持补丁（6.x 较完整）。
3 适配：5.15 的 clang 14 工具链 SamplePGO 可用，但 GKI 构建脚本（build.sh/bazel）无现成接线，需改。
4 KMI：中-高。同 PGO。
5 落地：需先在云主机验证工具链，再决定。
6 风险：中-高。
7 验证：`llvm-profdata show` 覆盖率 + 刷后 dmesg/lsmod 回归。
8 回滚：thin 基线包。
9 优先级：P2。

### 5 BOLT（P2，高）
1 项目：链接后二进制布局优化（函数排序/热冷分离）。
2 来源：LLVM BOLT。
3 适配：5.15 GKI 镜像为 kernel Image + .ko 分开签名，BOLT 对 vmlinux 的重排会动 __init/text 布局，与 CFI shadow、module PLT 冲突概率高。
4 KMI：高（文种布局不改签名但布局敏感模块可能挂）。
5 落地：不推荐在 GKI 上做。
6 风险：高。
7 验证：无。
8 回滚：不适用。
9 优先级：P2（搁置）。

### 6 MLGO（P2，高）
1 项目：ML 引导内联/布局。
2 来源：LLVM MLGO（6.x 内核为主）。
3 适配：5.15 backport 成本高，需决策树模型进编译链。
4 KMI：高。
5 落地：不落地。
6 风险：高。
7 验证：无。
8 回滚：不适用。
9 优先级：P2。

### 7 LLVM 内联/优化参数（P1，中）
1 项目：`-O3`/内联阈值/`CONFIG_CC_OPTIMIZE_FOR_PERFORMANCE`。
2 来源：Kconfig `CC_OPTIMIZE_FOR_PERFORMANCE`（5.15 已有）。
3 适配：5.15 GKI 可选；但 GKI defconfig 默认留空走 bazel fast 配置，改 CFLAGS 易与 build.config.gki 冲突。
4 KMI：中。不改结构，纯代码质量；体积与 I-cache 是主要代价。
5 落地：在 CI 的 build.sh `CC` 行追加 `-O3` 对比一发（只动一处），勿全局改 Kconfig。
6 风险：中。无 bootloop 前科，但体积增大可能挤 vendor_boot 分区（corot vendor_boot 64M 余量未知）。
7 验证：Image 体积、chromium 启动/相机回归、`dmesg` 无 CRC 报错。
8 回滚：基线包。
9 优先级：P1（单变量小步）。

### 8 关闭调试选项（P0，低-中）★ 本机收益面最大
1 项目：关 KASAN/KFENCE/DEBUG_INFO 等。
2 来源：Kconfig 原生开关。
3 适配：当前 `KASAN=y(HW_TAGS), KFENCE=y, DEBUG_INFO=y, UBSAN=y(全开), SCHED_DEBUG/STATS=y`。5.15 GKI 允许逐项关闭，但 HW_TAGS KASAN 与 `CONFIG_ARM64_MTE` 相关，关 KASAN 需同步验 `CONFIG_KFENCE_STATIC_KEYS` 等联动。
4 KMI：低-中。关 DEBUG_INFO 只减体积不改签名；关 KASAN 移除 `__asan_*` 引用，可能影响依赖 KASAN 符号的 vendor 模块（极少）。
5 落地：逐项关：先 `DEBUG_INFO`（纯体积）→ `SCHEDSTATS/SCHED_DEBUG` → `UBSAN_SANITIZE_ALL` → 最后评估 KASAN/KFENCE。每项一发。
6 风险：低-中。关 KASAN 后内存错误静默，失去排障眼；KFENCE 关后无样本池开销。
7 验证：`zcat /proc/config.gz | grep -E \"KASAN|KFENCE|DEBUG_INFO=\"`、Image 体积、内存占用（`free`）、`cat /proc/slabinfo | head`。
8 回滚：基线包。
9 优先级：P0（先 DEBUG_INFO 与 SCHEDSTATS，低最稳）。

### 9 HZ 调整（P0？实为 P1，中）
1 项目：`CONFIG_HZ=300/1000`。
2 来源：Kconfig。
3 适配：当前 250。改 1000 增加定时器中断与 RCU 唤醒，延迟受益但功耗上升；vendor 模块若硬编码 HZ 假设（jiffies 换算）会算错超时。
4 KMI：中。HZ 改所有模块的时基。
5 落地：重编一发，单独对比；不与其它开关同发。
6 风险：中。bootloop 低，主要风险是功耗/温控与网络栈超时行为变化。
7 验证：`cat /proc/timer_stats`（若有）、待机功耗（`dumpsys batterystats`）、`sysctl kernel.sched_latency_ns` 行为。
8 回滚：250 基线包。
9 优先级：P1（原列表标 P0 以偏高；HZ 是全局时基，稳定性优先应降级）。

### 10 Preempt/RCU 调参（P2，中-高）
1 项目：PREEMPT/RCU_NOCB/RCU_BOOST。
2 来源：Kconfig。
3 适配：当前已是 `PREEMPT=y, RCU_BOOST=y(delay 500), RCU_NOCB_CPU=y, RCU_LAZY` 全开，配置已激进。
4 KMI：中-高。改 RCU 抢占模型影响所有回调路径。
5 落地：不建议再动；RCU_LAZY_DEFAULT_OFF 已是谨慎档。
6 风险：中-高（延迟与功耗对冲，空闲唤醒增多）。
7 验证：`cat /sys/kernel/rcu/rcu_nocb`、`vmstat` 上下文切换率。
8 回滚：基线包。
9 优先级：P2（现状已是优选，保持）。

### 11 CFI/KCFI（P2，高）
1 项目：`CONFIG_CFI_CLANG`。
2 来源：Kconfig。
3 适配：当前开 + SHADOW。5.15 GKI 的 vendor 模块按 CFI 布局编译，关 CFI 等于换 ABI。
4 KMI：高。关 CFI 直接改函数指针校验布局，vendor .ko 基本必挂。
5 落地：不落地。保持开。
6 风险：高。
7 验证：无（不关）。
8 回滚：不适用。
9 优先级：P2（禁区）。

### 12 模块压缩/签名（P1，中）
1 项目：模块压缩、签名策略。
2 来源：`CONFIG_MODULE_COMPRESS*`、`MODULE_SIG`。
3 适配：当前 `CONFIG_MODULE_SIG` 在 zram 步骤被设 `n`（5.10 分支），整体走强制签名；自定义 .ko 需同密钥签名且 vermagic 匹配。
4 KMI：中。压缩不改符号，签名只验完整性。
5 落地：保持现状；自编 .ko（后续若有）走同密钥重签。
6 风险：中。签名不一致 = insmod 直接拒载（安全，但表现为“模块加载失败”）。
7 验证：`dmesg | grep -i \"signature\\|vermagic\"`、`cat /proc/modules | grep <mod>`。
8 回滚：不加载该 .ko 即回滚。
9 优先级：P1（维持现状，新模块前置项）。

## 2. 调度器（13–26）

### 13 EAS 调优（P0，低-中）
1 项目：energy model/选核阈值。
2 来源：`CONFIG_ENERGY_MODEL=y`（已开），`kernel.sched_energy_aware=1`。
3 适配：5.15 GKI EAS 由 vendor energy model 驱动（policy 下无目录，运行时注入）；阈值类 sysctl 已在 `sched_*` 面。
4 KMI：低。走 sysctl/sysfs，不改 fair.c。
5 落地：先读基线（见 §7 验证），再试 `sched_energy_aware` 对照、sugov_ext rate_limit 微调（见 14）。
6 风险：低-中。EAS 选核激进会增热机功耗。
7 验证：`sysctl kernel.sched_energy_aware`；`cat /proc/sched_debug`（SCHED_DEBUG 开着，可读）；功耗用 `dumpsys batterystats | grep -A5 Discharge`。
8 回滚：sysctl 写回默认值（重启即回）。
9 优先级：P0（运行时调，不重编）。

### 14 schedutil 调参（P0，低）★ 接口名已矫正
1 项目：rate_limit/iowait boost。
2 来源：upstream schedutil + MTK sugov_ext。
3 适配：本机 governor=`sugov_ext`，节点只有 `up_rate_limit_us / down_rate_limit_us`（三 policy 均 1000）。upstream 的 `iowait_boost` 在此不存在。
4 KMI：低（sysfs 写）。
5 落地：`echo 2000 > .../sugov_ext/up_rate_limit_us` 之类小步调，并记录基线。
6 风险：低。调太小（频）增功耗，调太大响应慢。
7 验证：`cat .../sugov_ext/*` 对比；`perf stat`（若有）或简单 monkey 启动计时。
8 回滚：写回 1000。
9 优先级：P0。

### 15 uclamp（P0→实为 P1，低）★ 前提需先核实
1 项目：per-task/per-group uclamp.min/max。
2 来源：`CONFIG_UCLAMP_TASK/GROUP=y`，sysctl `sched_util_clamp_*` 在。
3 适配：cgroup v2 下 `cpu.uclamp.*` 文件读不到（`/sys/fs/cgroup/apps/` 无此文件）；有效路径可能是 v1 `/dev/cpuctl` 或需 `subtree_control` 打开。未确认前不能套通用脚本。
4 KMI：低（接口层）。
5 落地：先确认写入口（逐个 `ls /dev/cpuctl/*/cpu.uclamp.*`、`cat /sys/fs/cgroup/cgroup.subtree_control`），再谈下发策略。
6 风险：低。设错只是限频/不生效，不 bootloop。
7 验证：写入后读回、`cat /proc/<pid>/sched` 看 utilization clamp 行（需 root）。
8 回滚：写 0/1024 默认。
9 优先级：P1（原标 P0 最高，但本机接口未证实，先降级为“先核实再用”）。

### 16 schedtune（不适用）
1 项目：`schedtune.boost/prefer_idle`。
2 来源：Android 旧版 cgroup 扩展，5.15 ACK 已移除。
3 适配：本机无节点、无 CONFIG。
4 KMI：不适用。
5 落地：不落地，用 uclamp/cpuset 替代。
6 风险：无。
7 验证：确认无节点即关闭此项。
8 回滚：不适用。
9 优先级：—（出局）。

### 17 Vendor Hook 选核/唤醒（P1，中）
1 项目：`android_rvh_select_task_rq_fair` 等钩子注入选核策略。
2 来源：Android vendor hook（5.15 GKI 有 rvh 框架，`android/` 目录）。
3 适配：kallsyms 仅 2 条 rvh 命中，`select_task_rq_fair` hook 本机未见。写 .ko 挂钩需 hook 符号导出 + CRC 匹配。
4 KMI：中。hook 点是稳定 ABI，但策略 .ko 若引用未导出符号则加载失败。
5 落地：先 `grep android_rvh /proc/kallsyms` 全量清单，再决定是否值得写 .ko。
6 风险：中。策略写错直接饿死/热机；bootloop 风险低（.ko 不入内核镜像可卸载）。
7 验证：`dmesg | grep -i rvh`、`.ko` 加载后 `lsmod` 增项、选核分布（`/proc/schedstat`）。
8 回滚：`rmmod`。
9 优先级：P1（需先盘点 hook 清单）。

### 18 WALT（P1，中-高）
1 项目：窗口负载跟踪替代 PELT。
2 来源：高通 WALT（vendor hook 实现），ACK 5.15 无原生 WALT。
3 适配：本机无 `walt_` 符号。backport 需拉高通补丁集并适配 MTK 选核，改动面大。
4 KMI：中-高。WALT 改 fair.c 负载统计结构。
5 落地：不自研；若坚持，用现成 vendor .ko 商用方案评估。
6 风险：中-高。替换负载统计 = 全调度行为变更，稳定性优先不建议。
7 验证：无（不落地则无）。
8 回滚：基线包。
9 优先级：P1（搁置，优先级内排序靠后）。

### 19 sched_ext/SCX（P2，高）
1 项目：BPF 定义调度。
2 来源：上游 6.12+ `kernel/sched/ext.c`。
3 适配：5.15 无。backport 需搬 scheduler 核心 + BPF 调度器框架，接近换内核。
4 KMI：高（核心调度结构全变）。
5 落地：不落地。
6 风险：高（bootloop 概率高）。
7 验证：无。
8 回滚：基线包。
9 优先级：P2（禁区，5.15 不做）。

### 20 游戏/UI 线程加速（P1，低-中）
1 项目：大核绑定/RT/uclamp/cpuset。
2 来源：Android 现成 cpuset（`foreground/background`）+ FPSGO（`/sys/kernel/debug/fpsgo` 本机在册）。
3 适配：本机 cpuset 已有分组；FPSGO 是 MTK 现成帧率调优，比自拼大核绑定稳。
4 KMI：低-中。走 userspace 策略，不动内核。
5 落地：优先用系统自带 FPSGO/PerfLock 策略；其次才是手动 cpuset。
6 风险：低-中。绑大核增热耗，饿死后台。
7 验证：`cat /dev/cpuset/*/tasks | wc -l`、帧率（`dumpsys gfxinfo`）、温度（`dumpsys thermalservice`）。
8 回滚：恢复 cpuset 默认。
9 优先级：P1。

### 21 RT throttling（P1，低）
1 项目：`sched_rt_runtime_us`。
2 来源：sysctl。
3 适配：当前 950000/1000000（95%）。5.15 通用。
4 KMI：低。
5 落地：微调（如 900000）防 RT 占满，音频/输入场景观察。
6 风险：低。调太低 RT 任务被限频抖动。
7 验证：`sysctl kernel.sched_rt_*`；`cat /proc/schedstat` 看 nr_running。
8 回滚：写回 950000。
9 优先级：P1（运行时，先看基线再动）。

### 22 cgroup/cpuset（P1，低）
1 项目：CPU 分组、后台限小核。
2 来源：Android cpuset v1 层（`/dev/cpuset`）。
3 适配：本机 cpuset 在，v2 unified 并存。不要自创 v2 组与系统打架。
4 KMI：低。
5 落地：复用系统 `background` 组收紧 cpus 参数（验证后再改）。
6 风险：低。改错只是调度分区不合理。
7 验证：`cat /dev/cpuset/background/cpus`、`cat /sys/fs/cgroup/cgroup.controllers`。
8 回滚：恢复默认 cpus 掩码。
9 优先级：P1。

### 23 IRQ affinity（P1，低-中）
1 项目：中断绑核 + RPS/RFS。
2 来源：`/proc/irq/*/smp_affinity`、net queues `rps_cpus`。
3 适配：本机 `wlan0 rx-0/rps_cpus=ff`（全核）。MTK 网络中断分布由 vendor 驱动定。
4 KMI：低-中（运行时）。
5 落地：先看 `/proc/interrupts` 分布，再试把 wifi 中断迁小核留 UI 核。
6 风险：低-中。绑太集中增单核压力。
7 验证：对比 `/proc/interrupts` 前后分布、iperf3 吞吐（需对端）。
8 回滚：`echo ff > smp_affinity`。
9 优先级：P1。

### 24 CPUFreq governor（P1，低-中）
1 项目：governor 策略。
2 来源：cpufreq。
3 适配：当前 `sugov_ext` 三 policy 一致；`performance` 可用但会被 thermal HAL 覆盖（`step_wise`）。
4 KMI：低（运行时）。
5 落地：保持 sugov_ext，仅微调 rate_limit（14 号）；不切 performance（温控不达标）。
6 风险：低-中。performance 长时 = 热降频+电池亏。
7 验证：`cat scaling_governor`、`dumpsys thermalservice` 限频记录。
8 回滚：切回 sugov_ext。
9 优先级：P1（保持现状即可）。

### 25 PELT 参数（P2，中）
1 项目：half-life/utilization 调参。
2 来源：`kernel.sched_pelt_multiplier` sysctl（本机=4）。
3 适配：5.15 有 sysctl 面（已在册），无需改 fair.c 结构体即可小步调。
4 KMI：中（改 sysctl 值不改布局；改源码常量才动 KMI）。
5 落地：仅调 sysctl，不改源码。
6 风险：中。PELT 窗口感知全局变化。
7 验证：`sysctl kernel.sched_pelt_multiplier`，对比切换延迟主观+`perf sched latency`（若有）。
8 回滚：写回 4。
9 优先级：P2。

### 26 调度 trace/验证（P0，低）
1 项目：基线工具。
2 来源：`/proc/schedstat`、`sched_debug`、ftrace。
3 适配：tracing 仅 `nop`（受限），但 `SCHED_DEBUG=y` 使 `/proc/sched_debug` 可用；`perf` 在设备上需验。
4 KMI：低。
5 落地：所有调度类实验先存基线快照（见第 9 节脚本清单）。
6 风险：低（只读）。
7 验证：能产出可对比的数字即达标。
8 回滚：不适用。
9 优先级：P0（先做）。

## 3. zram 与内存（27–36）

### 27 zram 算法选型（P0，低）★ 已用最优档
1 项目：算法切换。
2 来源：`CONFIG_ZRAM` + SukiSU lz4k 补丁栈。
3 适配：当前 `[lz4]`，可选含 `lz4k/lz4kd/lz4k_oplus/zstd`。lz4 偏速度，zstd 偏压缩率。
4 KMI：低（运行时 `comp_algorithm`）。
5 落地：保持 lz4；内存吃紧场景才试 zstd（掉速换容量）。
6 风险：低。切算法需重建 zram（要 swapoff）。
7 验证：`cat /sys/block/zram0/mm_stat`（orig/compr）、`free`、应用保活数。
8 回滚：切回 lz4。
9 优先级：P0（保持 lz4，只在压测下对比 zstd）。

### 28 定制 zram 算法模块（P1，低-中）
1 项目：lz4k .ko 外置。
2 来源：社区 zram-lkm。
3 适配：本机 lz4k 家族已在内核内（use_zram 栈），外置 .ko 是重复，且受 vermagic/签名约束（12 号）。
4 KMI：低-中。
5 落地：不做。内核内已有。
6 风险：低-中（加载失败即无收益）。
7 验证：无（不落地）。
8 回滚：`rmmod`。
9 优先级：P1（出局，内核内已覆盖）。

### 29 zram multi-comp（P1，中）
1 项目：`CONFIG_ZRAM_MULTI_COMP`。
2 来源：上游 5.19+ / Android backport。
3 适配：5.15 无原生；`CONFIG_ZRAM=m` 结构下加 multi-comp 要改 zram 核心（`drivers/block/zram/zram_drv.c`），动 mm 布局。
4 KMI：中。zram 是模块，改内部结构不影响 vendor CRC，但需重编验证。
5 落地：需重编 + 热/冷页策略自研，性价比低。
6 风险：中。策略错 = 双算法切换抖动。
7 验证：`mm_stat` 分层占用（若实现）。
8 回滚：基线包。
9 优先级：P1（靠后）。

### 30 zram writeback（P1，中）
1 项目：冷页回写闪存。
2 来源：`CONFIG_ZRAM_WRITEBACK`（当前 `# not set`）。
3 适配：5.15 支持，需 backing device。corot UFS 寿命与延迟权衡不划算（16G 内存+16G zram 已够）。
4 KMI：中（新 CONFIG 引入回写路径）。
5 落地：不建议。内存不是本机瓶颈（MemAvailable 7.4G）。
6 风险：中。回写放大闪存磨损。
7 验证：`/sys/block/zram0/writeback_*`（当前无此节点即未开）。
8 回滚：基线包。
9 优先级：P1（不做）。

### 31 zram 大小/swappiness（P0，低）
1 项目：disksize/swappiness/page-cluster。
2 来源：sysctl + init 调参。
3 适配：当前 disksize 16 GiB、swappiness=100、page-cluster=3、watermark_scale_factor=35，已是 Android 激进档。
4 KMI：低（运行时）。
5 落地：保持。仅在保活对比时微调 swappiness（90/110）。
6 风险：低。
7 验证：`free`、`cat /proc/pressure/memory`、后台存活计数。
8 回滚：sysctl 回滚。
9 优先级：P0（保持，仅压测时动）。

### 32 MGLRU（P1，中-高）★ 已编入，只需打开验证
1 项目：多代 LRU。
2 来源：上游 6.x，5.15.227 已含 `CONFIG_LRU_GEN=y`（ACK backport）。
3 适配：`# CONFIG_LRU_GEN_ENABLED is not set`，运行时 `enabled=0x0000`。打开方式二选一：`CONFIG_LRU_GEN_ENABLED=y` 重编，或运行时写 `enabled` 节点（需确认 5.15.227 的 sysfs 写权限/格式）。**无需 backport。**
4 KMI：中。MGLRU 改 mm 回收路径，但不改导出结构；风险在回收行为而非 ABI。
5 落地：先试运行时打开（`echo 0x0007 > /sys/kernel/mm/lru_gen/enabled`，看版本支持位），观察一周再决定是否写进 defconfig。
6 风险：中-高（已知收益面：多任务卡顿改善；风险：回收策略与厂商 memcg 策略冲突、个别应用被误回收）。
7 验证：`/sys/kernel/mm/lru_gen/enabled` 回读、`cat /proc/pressure/memory`、多任务切换流畅度主观 + `amps` 保活统计。
8 回滚：`echo 0x0000 > enabled`（若运行时打开）；或回基线包。
9 优先级：P1（本机最值得一试的内存项，因为不用重编就能验）。

### 33 kshrink_slabd（P1，低-中）
1 项目：异步 slab 回收。
2 来源：社区模块（`kshrink_slabd`）。
3 适配：可做 .ko 挂载（12 号约束）。默认关的理由是前台干扰。
4 KMI：低-中（.ko 引用 slab 符号，CRC 匹配即可）。
5 落地：可加载 .ko 试用，不入内核镜像。
6 风险：低-中（异步回收抢占前台是主要代价）。
7 验证：`cat /proc/slabinfo` 总量变化、`dmesg` 加载日志。
8 回滚：`rmmod`。
9 优先级：P1（.ko 路线里风险最低的一类）。

### 34 KSM/UKSM（P2，中）
1 项目：同页合并。
2 来源：`CONFIG_KSM`（当前未设）。
3 适配：需重编。Android 场景重复页少，CPU 开销大于收益。
4 KMI：中（新子系统）。
5 落地：不建议。
6 风险：中（扫描耗电）。
7 验证：`cat /sys/kernel/mm/ksm/pages_sharing`（开后才有）。
8 回滚：基线包。
9 优先级：P2。

### 35 VM 水印/kswapd（P1，低）
1 项目：`watermark_scale_factor` 等。
2 来源：sysctl。
3 适配：当前 35（默认 10 的 3.5 倍，已偏激进防直接回收）。
4 KMI：低。
5 落地：保持。压测下才试 50/20 对照。
6 风险：低。调太高加剧内存压力抖动。
7 验证：内存压力场景直接回收计数（`/proc/vmstat` 的 `pgscan_direct`）。
8 回滚：sysctl 写回 35。
9 优先级：P1（保持）。

### 36 memcpy/memset 优化（P2，中）
1 项目：AArch64 内存函数替换。
2 来源：社区汇编优化补丁。
3 适配：5.15 的 `lib/string.c` + arm64 汇编已较优，替换 = 改核心符号实现。
4 KMI：中（符号签名不变，实现替换；但 CFI/影子栈需重验）。
5 落地：不建议优先级。
6 风险：中（越界写更隐蔽）。
7 验证：`dmesg` 无 fault、吞吐微测。
8 回滚：基线包。
9 优先级：P2。

## 4. 网络（37–44）

### 37 BBR（P0，低）★ 当前未生效，别误判
1 项目：`tcp_congestion_control=bbr`。
2 来源：上游 `CONFIG_TCP_CONG_BBR`。
3 适配：**当前 stage4 `tcp_available = reno cubic`，只有 cubic。** 5.15 GKI 本身带 BBR 代码但 stage4 没编（见第 0 节 IKCONFIG：只有 CUBIC）。全功能包（52436474562）的网络增强步已编 BBR/BBRv3，刷入后可用。
4 KMI：低（CONFIG 增减，不改结构；BBR 是独立拥塞模块）。
5 落地：刷全功能包后 `sysctl -w net.ipv4.tcp_congestion_control=bbr` 或默认改 bbr（CI 已设 `DEFAULT_TCP_CONG`）。当前设备先不要试图切 bbr（切了也无效，sysctl 会拒）。
6 风险：低。BBR 在移动网络（ccmni）收益不确定，WiFi 收益较稳。
7 验证：`cat /proc/sys/net/ipv4/tcp_available_congestion_control`、`ss -ti` 看 `bbr` 字段、iperf3 对比。
8 回滚：切回 cubic。
9 优先级：P0（前提：先刷全功能包；当前 stage4 上此项未生效）。

### 38 BBRv3（P1，中）
1 项目：BBRv3 backport。
2 来源：WildKernels `kernel_patches/common/bbrv3`（CI 已接线，`BBR3_PATCH` 按版本分派，5.15 用 android13-5.15 补丁，LTS 漂移有回退 BBRv1 逻辑）。
3 适配：全功能包已编过且符号串在册（`bbr3_init`）；刷后 `tcp_available` 应含 `bbr3`。LTS 构建时补丁上下文漂移会 warning 回退，属正常。
4 KMI：中。BBRv3 改 tcp 内部结构（`tcp_sock` 相关），需验 vendor 网络模块 CRC（WiFi 驱动是 .ko）。
5 落地：刷全功能包验收（dmesg 无 CRC、`lsmod`≈417、WiFi 连得上）后切 `bbr3` 对比。
6 风险：中。若 CRC 不匹配，WiFi 直接罢工（回滚即恢复）。
7 验证：同 37 + `dmesg | grep -i disagr`。
8 回滚：stage4 包 / 切 cubic。
9 优先级：P1（已有现成包，先验收再切）。

### 39 TCP 参数调优（P0，低）
1 项目：rmem/wmem/notsent_lowat/mtu_probing 等。
2 来源：sysctl（5.15 齐全）。
3 适配：当前 `tcp_notsent_lowat=4294967295`（无限大，等同关闭）、`mtu_probing=1`、`limit_output_bytes=1048576`。
4 KMI：低。
5 落地：基线先存（见第 9 节），逐项小调并对比（notsent_lowat 设小降延迟、mtu_probing 保持）。
6 风险：低（单项回滚简单，勿全局激进）。
7 验证：`ss -ti` 看 rtt/retrans、`cat /proc/net/snmp | grep -A1 Tcp`、iperf3。
8 回滚：逐项写回。
9 优先级：P0（运行时，先存基线）。

### 40 qdisc（P0，低）
1 项目：`fq/fq_codel` 替代 `pfifo_fast`。
2 来源：`CONFIG_NET_SCH_FQ/FQ_CODEL=y`（都在），`net.core.default_qdisc`。
3 适配：当前 `pfifo_fast`；全功能包网络增强已设 FQ 相关 CONFIG。
4 KMI：低（运行时 `default_qdisc` + 接口级 `tc qdisc replace`）。
5 落地：刷全功能包后切 `fq` 对比延迟抖动；当前设备 `tc` 命令可用性先验。
6 风险：低。
7 验证：`tc qdisc show dev wlan0`、`ping` 抖动、iperf3。
8 回滚：`sysctl -w net.core.default_qdisc=pfifo_fast`（仅影响新建接口，已有接口需复位）。
9 优先级：P0（刷包后，与 37 一起验）。

### 41 GRO/TSO/GSO（P1，低-中）
1 项目：卸载开关。
2 来源：`ethtool -K`（设备命令可用性待验）。
3 适配：MTK WiFi 驱动的 offload 由驱动定，userspace 强关可能被忽略。
4 KMI：低-中（驱动开关）。
5 落地：先读基线（`ethtool -k wlan0` 若有），再对照。
6 风险：低-中。关卸载增 CPU，吞吐降。
7 验证：iperf3 + CPU 占用。
8 回滚：恢复默认。
9 优先级：P1。

### 42 RPS/RFS/XPS（P1，低-中）
1 项目：软中断分发。
2 来源：`queues/rx-*/rps_cpus`、`rfs`。
3 适配：当前 `wlan0 rx-0 = ff`（全核）。与 23 号 IRQ affinity 同面。
4 KMI：低（运行时）。
5 落地：结合 23 号一起测：WiFi 收包分散到小核保 UI 核。
6 风险：低-中。分散过度增跨核传输。
7 验证：iperf3 + `/proc/interrupts`。
8 回滚：写回 `ff`。
9 优先级：P1。

### 43 TCP 小队列（P1，低）
1 项目：`tcp_limit_output_bytes`（TSQ 字节上限）。
2 来源：sysctl，当前 1048576。
3 适配：5.15 齐全。
4 KMI：低。
5 落地：降到 262144 对比 bufferbloat（延迟 vs 吞吐）。
6 风险：低。降太过吞吐掉。
7 验证：`ping` 满载延迟、iperf3。
8 回滚：写回 1048576。
9 优先级：P1（与 39 同批）。

### 44 网络 trace/指标（P0，低）
1 项目：基线工具。
2 来源：`ss/tc/iperf3`。
3 适配：设备内 `ss` 可用；`iperf3` 需对端（台式机/电脑当 server）。
4 KMI：低。
5 落地：刷包前后各存一轮基线（见第 9 节）。
6 风险：低。
7 验证：有数即达标。
8 回滚：不适用。
9 优先级：P0（先做）。

## 5. I/O、电源与其他（45–52）

### 45 I/O 调度器（P0，低-中）
1 项目：`mq-deadline/kyber/bfq`。
2 来源：`CONFIG_IOSCHED_BFQ=y`（已编入）。
3 适配：`sda` 上 `[none] mq-deadline kyber bfq` 可选；UFS 通常 none 最好（硬件队列自理），BFQ 适合混杂负载保前台。
4 KMI：低（运行时切 `queue/scheduler`）。
5 落地：先对比 none vs bfq 的随机读/应用启动，UFS 场景预期收益小，**不默认切 BFQ**。
6 风险：低-中。BFQ 在纯顺序场景可能拖后腿。
7 验证：`cat /sys/block/sda/queue/scheduler`、应用冷启动计时、`fio`（若有）。
8 回滚：切回 none。
9 优先级：P0（试切对比，保持 none 为默认结论也行）。

### 46 读预取/队列参数（P1，低）
1 项目：`read_ahead_kb/nr_requests`。
2 来源：block sysfs。
3 适配：dm 设备多为 1024/128。UFS 随机负载下预取过量有害。
4 KMI：低。
5 落地：保持默认，仅在顺序读场景（视频大文件）对照。
6 风险：低。
7 验证：顺序/随机吞吐对比。
8 回滚：写回默认。
9 优先级：P1。

### 47 定时器/NO_HZ（P2，中）
1 项目：`NO_HZ_IDLE/FULL`。
2 来源：Kconfig（当前 `NO_HZ_IDLE=y`，无 FULL）。
3 适配：NO_HZ_FULL 需 RCU_NOCB 绑核 + 用户态配合，Android 无此模型，`RCU_NOCB_CPU=y` 已开但 FULL 未开。
4 KMI：中（改 tick 模型）。
5 落地：不做 FULL；保持 IDLE。
6 风险：中（空闲唤醒增多反噬功耗）。
7 验证：待机功耗（`dumpsys batterystats`）。
8 回滚：基线包。
9 优先级：P2。

### 48 电源管理调参（P1，低-中）
1 项目：CPU idle/PM QoS。
2 来源：`CONFIG_ARM_CPUIDLE/PSCI`（已开），厂商 HAL 控频。
3 适配：thermal + cpuidle 由 MTK 驱动定，userspace 强干预易与 HAL 打架。
4 KMI：低-中（HAL 层非内核 ABI）。
5 落地：不动。仅观察待机对比（刷包前后常数对比）。
6 风险：低-中（待机回退）。
7 验证：`dumpsys batterystats` 整机待机、`cat /sys/devices/system/cpu/cpuidle/current_driver`。
8 回滚：恢复 HAL 默认。
9 优先级：P1（观察项）。

### 49 热管理策略（P1，低）
1 项目：thermal governor/频点限制。
2 来源：`step_wise`（`thermal_zone0`）。
3 适配：`soc_max` zone + 多 zone（0–13+）。改 governor 需 vendor 侧配合，内核侧 `CONFIG_CPU_FREQ_THERMAL=y` 已在。
4 KMI：低（策略层）。
5 落地：任何提频实验后必看温控曲线；不自改 zone 参数。
6 风险：低（不改则无），改温控阈值上限 = 烫手/降频风险。
7 验证：`dumpsys thermalservice`、持续负载 10 分钟温度点。
8 回滚：恢复默认 zone 配置。
9 优先级：P1（作为所有实验的护栏指标）。

### 50 KPM/KernelPatch（P1，中）
1 项目：不改内核注入模块。
2 来源：KernelPatch/KPM（`use_kpm=disabled` 保持，CI 已显式写 `# CONFIG_KPM is not set` 防误开）。
3 适配：5.15 兼容性看 SukiSU 框架版本；本机 KPM 扩展 `NOT_SUPPORTED`（体检已实测，设计内关闭）。
4 KMI：中-高（KPM 走 kallsyms 动态解析，符号表变即崩）。
5 落地：保持 disabled。要试 KPM 只在独立一发验证包，且先备份 boot。
6 风险：中。KPM 崩 = 内核 panic 连带（与 .ko 可卸载不同）。
7 验证：刷前备份 boot_a；刷后 `dmesg` KPM 状态、扩展 `AVAILABLE`。
8 回滚：stage4 boot 回滚（需保留回滚素材——注意 stage2 rollback 已按用户指示删除，当前回滚点为 stage4 bundle）。
9 优先级：P1（默认关，特批才试）。

### 51 内核模块白名单（P1，中）
1 项目：自定义 .ko 加载策略。
2 来源：`CONFIG_MODULE_SIG` + 模块签名。
3 适配：当前强制签名；自编 .ko 须同证书重签 + vermagic 一致（5.15.227-android13-8 …）。
4 KMI：中（CRC 校验）。
5 落地：所有 .ko 路线（17/28/33 号）前先过签名+vermagic 关。
6 风险：中（失败即拒载，无 bootloop）。
7 验证：`dmesg | grep -iE \"signature|vermagic|disagrees\"`。
8 回滚：不加载。
9 优先级：P1（门禁项）。

### 52 性能基线工具（P0，低）
1 项目：统一基线脚本。
2 来源：`perf/ftrace//proc/vmstat//proc/net/snmp/sysctl`。
3 适配：tracing 受限（仅 nop）、`SCHED_DEBUG` 开、`perf` 设备版有无待验；sysctl+/proc 面完整。
4 KMI：低。
5 落地：刷任何实验包前后各跑一轮基线（清单见第 9 节），差异即证据。
6 风险：低。
7 验证：产出可对比存档。
8 回滚：不适用。
9 优先级：P0（先做）。

## 6. 汇总：编号|方向|项目|做法/接口|GKI风险|优先级|调研要点

| # | 方向 | 项目 | 做法/接口 | GKI风险 | 优先级 | 调研要点 |
|---|---|---|---|---|---|---|
| 1 | 编译 | ThinLTO | CI `LTO=thin` | 低-中 | P1 | 已在用，保持 |
| 2 | 编译 | Full LTO | `LTO=full` 单发 | 中-高 | P2 | 云端单变量测，16G runner 已证 OOM |
| 3 | 编译 | PGO | 插桩重编 | 高 | P2 | 5.15 无现成链，搁置 |
| 4 | 编译 | AutoFDO | 采样 profile | 中-高 | P2 | clang14 可用，需接线 |
| 5 | 编译 | BOLT | 链接后布局 | 高 | P2 | GKI 签名/PLT 冲突，搁置 |
| 6 | 编译 | MLGO | ML 内联 | 高 | P2 | 5.15 backport 成本高 |
| 7 | 编译 | LLVM -O3 | CC_OPTIMIZE / CFLAGS | 中 | P1 | 单变量小步，防体积爆分区 |
| 8 | 编译 | 关闭调试 | DEBUG/KASAN/KFENCE | 低-中 | P0 | 本机全开，逐项关（先 DEBUG_INFO） |
| 9 | 编译 | HZ 250→1000 | CONFIG_HZ | 中 | P1 | 全局时基，原 P0 降级 |
| 10 | 编译 | Preempt/RCU | Kconfig | 中-高 | P2 | 现状已激进，保持 |
| 11 | 编译 | CFI/KCFI | 不关 | 高 | P2 | 禁区，关 = vendor .ko 全挂 |
| 12 | 编译 | 模块签名/压缩 | MODULE_SIG | 中 | P1 | 门禁，保持同密钥 |
| 13 | 调度 | EAS | sysctl `sched_energy_aware` | 低-中 | P0 | 已开，先读基线 |
| 14 | 调度 | schedutil | sugov_ext `*_rate_limit_us` | 低 | P0 | 本机是 sugov_ext，非 upstream 名 |
| 15 | 调度 | uclamp | 待核实接口 | 低 | P1 | cgroup v2 读不到，先核实再用 |
| 16 | 调度 | schedtune | — | — | 出局 | 5.15 已移除 |
| 17 | 调度 | Vendor Hook 选核 | rvh .ko | 中 | P1 | 先盘点 hook 清单 |
| 18 | 调度 | WALT | backport | 中-高 | P1 | 5.15 无，成本大 |
| 19 | 调度 | sched_ext | backport ext.c | 高 | P2 | 5.15 不做 |
| 20 | 调度 | 游戏/UI 加速 | FPSGO/cpuset | 低-中 | P1 | 用 MTK 现成策略 |
| 21 | 调度 | RT throttling | sysctl 950000 | 低 | P1 | 运行时微调 |
| 22 | 调度 | cgroup/cpuset | 复用系统组 | 低 | P1 | 不自创层级 |
| 23 | 调度 | IRQ affinity | smp_affinity | 低-中 | P1 | 先看分布再动 |
| 24 | 调度 | governor | sugov_ext 保持 | 低-中 | P1 | 不切 performance |
| 25 | 调度 | PELT | sysctl multiplier=4 | 中 | P2 | 仅调 sysctl 不改源码 |
| 26 | 调度 | 调度 trace | schedstat/debug | 低 | P0 | 先做基线 |
| 27 | 内存 | zram 算法 | `[lz4]` 保持 | 低 | P0 | 已最优，压测才试 zstd |
| 28 | 内存 | zram .ko | — | 低-中 | 出局 | 内核内已有 lz4k 家族 |
| 29 | 内存 | zram multi-comp | 改 zram 核心 | 中 | P1 | 靠后，策略自研 |
| 30 | 内存 | zram writeback | CONFIG | 中 | P1 | 不做（闪存磨损） |
| 31 | 内存 | swappiness | sysctl 100 | 低 | P0 | 已激进，保持 |
| 32 | 内存 | MGLRU | 运行时开（已编入） | 中-高 | P1 | **最值得先试**，无需重编 |
| 33 | 内存 | kshrink_slabd | .ko | 低-中 | P1 | .ko 路线首选 |
| 34 | 内存 | KSM | CONFIG_KSM | 中 | P2 | 未编入，收益低 |
| 35 | 内存 | VM 水印 | sysctl 35 | 低 | P1 | 已偏激进，保持 |
| 36 | 内存 | memcpy 优化 | 改核心符号 | 中 | P2 | 收益/风险比差 |
| 37 | 网络 | BBR | 需刷全功能包 | 低 | P0 | **当前只有 cubic** |
| 38 | 网络 | BBRv3 | CI 补丁已编 | 中 | P1 | 刷包验收后切 |
| 39 | 网络 | TCP 参数 | sysctl | 低 | P0 | 逐项小调 |
| 40 | 网络 | qdisc fq | default_qdisc | 低 | P0 | 刷包后验 |
| 41 | 网络 | GRO/TSO | ethtool | 低-中 | P1 | MTK 驱动定 |
| 42 | 网络 | RPS/RFS | rps_cpus=ff | 低-中 | P1 | 与 23 合测 |
| 43 | 网络 | TCP 小队列 | limit_output_bytes | 低 | P1 | 与 39 同批 |
| 44 | 网络 | 网络基线 | ss/iperf3 | 低 | P0 | 先存基线 |
| 45 | I/O | I/O 调度 | bfq 可切，保持 none | 低-中 | P0 | UFS 预期收益小 |
| 46 | I/O | 预取参数 | read_ahead_kb | 低 | P1 | 保持默认 |
| 47 | 电源 | NO_HZ_FULL | Kconfig | 中 | P2 | 不做 FULL |
| 48 | 电源 | idle/PM QoS | HAL | 低-中 | P1 | 观察项，不干预 |
| 49 | 电源 | 热管理 | step_wise 保持 | 低 | P1 | 所有实验的护栏 |
| 50 | 其他 | KPM | disabled 保持 | 中 | P1 | 特批才试，panic 风险 |
| 51 | 其他 | 模块白名单 | 签名+vermagic | 中 | P1 | 门禁项 |
| 52 | 其他 | 基线工具 | proc/sysctl | 低 | P0 | 先做 |

## 7. 对原参考清单的订正（与实测不符处）

1. **15 uclamp “最推荐”**：本机 cgroup v2 unified 下接口不可见，须先核实写入口（或经 v1 cpuctl），不能直接套脚本。降为 P1。
2. **16 schedtune**：5.15 ACK 已无此接口（节点与 CONFIG 均无），出局。
3. **32 MGLRU “需 backport”**：5.15.227 已带 `CONFIG_LRU_GEN=y`，仅默认关。运行时打开即可验证（须先验 syfs 写格式），本机最值得先试的内存项。
4. **37 BBR P0**：当前 stage4 只有 `reno cubic`，BBR 代码未编入，sysctl 切了也不生效。先刷全功能包（52436474562，已含 BBRv3 编译通过），再谈 BBR。
5. **14 schedutil**：本机 governor 是 MTK `sugov_ext`，upstream 的 `rate_limit_us/iowait_boost` 节点不存在；有效面是 sugov_ext 的 `up/down_rate_limit_us`（现 1000）。
6. **9 HZ 标 P0 偏高**：HZ 是全局时基，改它牵连 vendor 模块超时假设，稳定性优先下应降为 P1 单独一发。
7. **28 zram .ko**：lz4k 家族已在内核内（use_zram 栈），无事可做，出局。
8. **19 sched_ext / 3,5,6 PGO/BOLT/MLGO**：5.15 GKI 均无现成路径，维持 P2 搁置，勿在 full LTO 云编时捆绑。

## 8. 建议落地顺序（一次一个变量，刷机逐项签批）

**第一梯队（不刷机，运行时即可，零 bootloop 风险）**
1. 基线存档（26/44/52）：sysctl 全量、`/proc/{meminfo,vmstat,pressure/*}`、`ss -ti`、温度与待机功耗——所有后续实验的对照原点。
2. sugov_ext rate_limit 微调对照（14）：1000 → 500/2000 各测一轮应用启动与功耗。
3. TCP 参数逐项（39/43）：`notsent_lowat`、`limit_output_bytes` 小步对比。
4. MGLRU 运行时打开验证（32）：写 `enabled` 节点试开，观察保活与卡顿一周；无改善即关。
5. uclamp 接口核实（15）：找到真实写入口后再谈策略下发。

**第二梯队（刷全功能包后验收，包已编好在手边）**
6. 刷 `52436474562`（thin 全功能：BBG+网络增强 BBRv3+Re-Kernel）：验收 `lsmod`≈417、无 CRC、WiFi/BT/GPS、管理器认证、alloclist 重启×2。
7. 刷后网络三连（37/38/40）：`tcp_available` 应含 `bbr/bbr3`，切 `bbr3` 与 `fq` 对比 iperf3/延迟；不达标切回 cubic。
8. I/O 试切 BFQ 对比（45）：预期无感则保持 none。

**第三梯队（重编单变量，云主机/CI 各一发）**
9. 关 `DEBUG_INFO`（8）：纯体积收益，风险最低。
10. Full LTO 单发（2）：云端与 thin 包对比 Image/体积/启动；前梯队未清零前不捆绑。
11. HZ 1000 单发（9）：功耗与时基验收后再定去留。

**明确不做**：6.12 式 MLGO、BPF 调度（sched_ext）、关 CFI、改 `fair.c` 结构/PELT 源码常量、WALT backport、zram writeback、KSM、KPM 常开。

回滚点：stage4 bundle（Download 三件 + Termux stage4-bundle）；全功能包不满意直接回 stage4，不逐档回退。

## 9. 基线采集命令清单（每轮实验前后各跑一次存档）

```sh
# 设备身份与版本
uname -r; cat /proc/sys/kernel/osrelease 2>/dev/null
lsmod | wc -l; dmesg | grep -iE "disagrees|Unknown symbol|Crowning" | tail -20

# 配置面（注意 config.gz 是 stock 伪装，以 CI 日志为准）
zcat /proc/config.gz | grep -E "^CONFIG_(HZ=|LTO|LRU_GEN|DEBUG_INFO=|KASAN=|KFENCE=|CFI)"
cat /proc/sys/net/ipv4/tcp_available_congestion_control
sysctl kernel.sched_energy_aware kernel.sched_pelt_multiplier vm.swappiness net.core.default_qdisc

# 调度/内存/网络运行时
cat /sys/devices/system/cpu/cpufreq/policy*/scaling_governor
cat /sys/devices/system/cpu/cpufreq/policy*/sugov_ext/*_rate_limit_us
cat /sys/block/zram0/comp_algorithm /sys/block/zram0/mm_stat 2>/dev/null
cat /sys/kernel/mm/lru_gen/enabled 2>/dev/null
free; cat /proc/pressure/memory; cat /proc/vmstat | grep -E "pgscan|pgsteal|oom_kill"
ss -ti | head -20; tc qdisc show 2>/dev/null | head -10

# 电源/热
dumpsys batterystats | head -40
dumpsys thermalservice | grep -iE "zone|status" | head -20
cat /sys/class/thermal/thermal_zone0/temp 2>/dev/null
```

> 注：`dmesg` 在非 root 下可能只回空，需 `su -c`；`perf` 设备端可用性未验，基线以 sysctl/proc/sysfs 为准。
