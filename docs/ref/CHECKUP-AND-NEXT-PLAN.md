# corot stage3 跑通后全面体检 + 下一步计划（2026-12-29，只读）

> 范围：本轮只读（`su` 直连 `u:r:ksu:s0`），未刷机、未写分区、未改配置、未删文件。
> 结论：**kernel → ksud/模块 → Android/管理器 三层均通，管理器认证与 fd 预装已生效。**
> 遗留 3 个小项 + 1 个无关项（Shizuku 掉线），无阻断性故障。

## 1. 体检结果（实测）

### 1.1 内核层 ✅

| 项 | 实测 | 判定 |
|---|---|---|
| uname | `5.15.180-android13-8-g39bd6e622fc6 #1 SMP PREEMPT Thu Sep 10 09:11:28 UTC 2026`（stock 时间戳保留） | ✅ |
| KSU | `debug info`: version 35198 / uapi 7 / features 0x2714 / lkm=false / runtime_mode=built-in / bundled=false | ✅ |
| 管理器认证 | `dmesg.log`: `[19.43] KernelSU: Crowning manager: uid=10443`（开机 19 秒即认证自签证书） | ✅ 同编签名生效 |
| dmesg 报错 | `grep Unknown symbol/disagree/CIT/BUG/Oops/Call Trace` = 空；`lsmod` = **418**（与 PLAN 基线完全一致）；wlan/bt/gps 驱动均加载 | ✅ |
| KPM | extension `kpm NOT_SUPPORTED`（disabled 保持） | ✅ 按设计关闭 |
| config | `/proc/config.gz` 6961 行 stock 形态、clang 14.0.7(r450784e)、HZ_250、CFI_CLANG_SHADOW、TRIM_UNUSED_KSYMS | ✅ 伪装口径（注意：FULL LTO 字样来自 stock_defconfig，实际构建为 thin，见 §4 注） |
| ZRAM 运行时 | 算法 `lz4`（已选 `[lz4]`，非 config.gz 里伪装的 lzo-rle）、disksize 16GiB、swap 在用 | ✅ use_zram 增强生效 |

### 1.2 ksud / 扩展 / SUSFS ✅（1 处命名澄清）

| 项 | 实测 | 判定 |
|---|---|---|
| ksud | `/data/adb/ksud` 4,487,104 B，md5 `65c40336…`，`--version` = `manager-ci-203-g058d56b4 (uapi: 7)`，无 UAPI mismatch | ✅ / `ksud.bak-35000` 备份仍在 |
| 扩展 | cpu_spoof(1)/umount_paths(2)/version_spoof(5)/susfs(4) 均 `AVAILABLE`、`Value: 0`；dynamic_manager(3) `ENABLED sticky=1 persist=1` | ✅ 前四者是“按次调用 API”无常驻开关，Value 0 为默认值非故障；`mount_hide` 不是扩展名（走 SUSFS 藏挂载，见下行），`su_compat` 同理走内置 sucompat |
| SUSFS | `/data/adb/ksu/bin/ksu_susfs show version` → `v2.4.0`；`.susfs.json` enabled=true、avc_log_spoofing=true、hide_sus_mnts_for_non_su_procs=true；dmesg 多处 `susfs_show_version -> ret: 0` | ✅（注：设备上无 `ksu_module_susfs` 模块目录，走内核内置 + `/data/adb/ksu/bin` 用户态，与 builtin 线形态一致） |
| su | `su -c id` → `uid=0 context=u:r:ksu:s0` | ✅ |

### 1.3 模块层 ✅ 11 个全启用、无 disable/remove

FreePPS v1.7.0 / HyperUnlocked v2.4.0 / RescueBrick / WorkSettingPro / fixdd /
Hybrid Mount 6.3.0（meta，OverlayFS 模式，`enabled=true` 描述正常）/
termux_keepalive / TrickyStore 1.0.4 / Asterisk Enhance 1.0.13 /
Vector 2.2（`zygisk=false`，仅框架未注入时序，属预期）/
Zygisk Next 1.5.2（`zygisk_running=true`，注入计数正常）。
`ksud module list` 可枚举，无 suppressed_by_builtin 异常。

### 1.4 Android / 管理器层 ✅（2 处尾巴见 §2）

| 项 | 实测 | 判定 |
|---|---|---|
| 系统 | boot_completed=1、zygote/surfaceflinger running、默认网络 VALIDATED（WiFi 2401Mbps）、ping 网关 0% 丢包、蓝牙服务在册；GPS last-location 为 null（室内无定位点，非故障证据，待户外/地图 App 复核） | ✅ |
| 管理器包 | `com.sukisu.nova` v3.0.0 / versionCode=35198 / targetSdk 37，UID 10443，进程存活（pid 28719） | ✅（版本名尾巴见 §2.1） |
| fd 预装 | `/proc/<pid>/fd/29 -> anon_inode:[ksu_driver]` | ✅ 预装生效（旧内核永不触发的正是这一条） |
| 授权链 | sulog 连续 `ioctl_grant_root retval=0`（管理器 UID 10443 拉起子进程授权链正常）；近期 tombstone 为 02:35 的 0B 占位，无新崩溃 | ✅ |
| `.allowlist` | 7064 B，md5 `985ec82879f3…`（旧记 3928 B / `a38d8c18…`） | ⚠️ 已变大=重装后补授权写入生效，稳定性见 §2.3 |

## 2. 遗留项（按优先级）

1. **版本名尾巴**：APK `versionName=v3.0.0`，内核全称 `v3.0.1-c776d8ab@builtin`。
   仅观感/识别项，不影响协议（versionCode 35198 / UAPI 7 已对齐）。
   下一包顺手对齐 `v3.0.1`（见 §5 Phase A）。
2. **动态名单旧 UID**：`ksud manager list` 仍记 `com.sukisu.nova … 10441`，
   实际 UID 已是 10443（重装重分配）。内核签名表走“包名+证书”认证，故功能从不受影响
   （Crowning uid=10443 已实测）；属陈旧记录，可在下次动 ksud 时
   `ksud manager add` 重注册刷新，或放着不动。
3. **`.allowlist` 重启×2 稳定性未验**：本轮 uptime 仅 ~19 分钟（stage3 首次启动后），
   只经历 1 次启动。验收标准不变：再重启 2 次后 `.allowlist` 大小/条目数/md5 稳定才算过。
4. **（与 KSU 无关）Shizuku/rish 掉线**：`pidof moe.shizuku.privileged.api` 为空，
   `rish` 报连接超时（系统限制/电池优化类）。不影响 KSU（su 直连正常），
   只影响以后走 rish 的流程；需要时在 Shizuku App 内重开服务并关电池优化即可。

## 3. 上游状态（2026-12-29 查，仍只读未动）

- SukiSU-Nova 上游：main=`4d2be92`、builtin=`4bec532`、builtin-new=`5a3ec41`、dev=`1439545`
  —— 与 stage2/3 时**无新增**，35198 仍是当前管理器上限，本侧无需追新 KSU 版本。
- GKI 框架（zzh20188 dev 近期仅 chore 更新版本数据）：`lts=5.15.227`，
  数字档最高 `2025-12 → 5.15.194`（2025-09→189、2025-07→185 仍在）。
- SUSFS：SIMONPUNK 线版本仍为 v2.4.0（设备已在用）；下轮构建前再核对
  `gki-android13-5.15` 分支头与 ShirkNeko 镜像可用性，注入/回退逻辑已在 CI 内自适应。

## 4. 下一步计划（一次只动一个变量；刷机各阶段单独签批）

沿用 PLAN.md 三阶段原则，插入管理器优化为不刷机的先行项：

### Phase A —— 管理器优化包（不动内核，可先行）
同一证书、versionCode 仍钉 35198，只改 `aligned-manager.yml` 构建参数（见 §5），
出包核对哈希后覆盖安装回归（首页已安装→fd→模块列表→SUSFS）。
证书不变 ⇒ 内核签名表/动态名单/allowlist 均不受影响，随时可回滚旧 APK。

### Phase B —— 内核 5.15.194（2025-12，thin，其余参数与 stage3 完全一致）
唯一变量：`os_patch_level=2025-12`。保留：SukiSU builtin、`use_kpm=disabled`、
`use_zram=true`、`cve_2026_43499_patch=true`、build_time=stock 戳（Sep 10 2026）、
证书同编注入（711/`392b8056…`）、KSU_VERSION 钉死逻辑。
刷前备份当前 stage3 boot_a；验收同 PLAN（lsmod≈418、dmesg 无 CRC/unknown symbol、
WiFi/BT/GPS、管理器认证 uid、重启×2 allowlist 稳定）。

### Phase C —— 内核 5.15.227 LTS（thin，其余同 B）
唯一变量：`os_patch_level=lts`（=`5.15.227`，一经编出即pin数字，不再追滚动 lts）。
全过则**冻结在此档**；不过回退 Phase B 成品，不逐档回退烧时间。
注：180→194→227 均 KMI gen 8，vendor 模块兼容性以 dmesg 验收为准。

### Phase D —— 可选（独立评估，一次一开关，勿与版本跳跃捆绑）
`use_networking`（BBRv3/IPSet/Qdisc/CIFS）、`use_rekernel`（熄屏唤醒治理）、
`use_bbg`（防格机加固，与现有模块的兼容性需单测）三选可逐一试；
`use_nomount`与当前 Hybrid Mount meta 冲突，不开；`droidspaces/supp_op` 与本设备无关，保持 off。
full LTO 仍为可放弃项（16G runner OOM 风险 > 个位数收益），放最后或放弃。
冻结收尾：GKI fork `config/config` 钉 custom SHA、离线归档最终 boot/APK/日志/哈希。

> 注（LTO 观感）：`/proc/config.gz` 呈现 stock 的 FULL LTO 是 stock_defconfig 伪装的预期结果，
> 实际构建档位以 CI 参数（thin→full）为准，两者不一致是设计内行为，不要拿 config.gz 判断构建档。

## 5. 管理器构建优化实测（纠正前提：R8 已开，缺的是 -O3）

对 fork `manager/app/build.gradle.kts` + 根 `Cargo.toml` 实测：

| 层 | 现状 | 判定 |
|---|---|---|
| Java/Kotlin（R8） | `release { isMinifyEnabled=true; isShrinkResources=true; proguard-android-optimize.txt + proguard-rules.pro }`，AGP 9.5.3 内置 R8，`android.r8.maxWorkers=4`，`enableNewResourceShrinker.preciseShrinking=true` | ✅ **R8 已在优化**，无需再开；maxWorkers=4 即 hosted runner 4 核上限 |
| Native C++（JNI 小库 jni.cc/ksu.cc） | 已有 `-flto -ffunction-sections --gc-sections --icf=all -s strip`，但 `configFlags="-Oz -DNDEBUG"` | ⚠️ 优化目标是**体积**（-Oz）。改 `-O3` 可提速、略增体积；该库仅薄封装层，体感收益有限，但按用户要求改（低风险） |
| Rust ksud（APK 内大头，4.49MB） | workspace `opt-level="z"`、根 `lto=true`、`panic=abort`、`strip=true`、ksud 包 `codegen-units=1` | ⚠️ 同理 `-Oz` 等价档。改 `opt-level=3` 预期 ksud 增大约一两成、模块安装/解压等 CPU 路径变快；`lto=true` 即 fat LTO 已是最高档，保持 |
| 版本名 | `v3.0.0`（上游 tag 口径） | 顺手对齐 `v3.0.1`，与 §2.1 同步处理 |
| 包体 | APK 11MB（仅 arm64，`--strip` 已执行） | 优化后略增属预期，以体积换性能 |

Phase A 的具体改动面（只在 fork CI 步骤内，源码最小侵入）：
① native `configFlags` `-Oz`→`-O3`；② Rust 改在 CI 用 `CARGO_PROFILE_RELEASE_OPT_LEVEL=3`
环境变量覆盖（不动上游 Cargo.toml）；③ 版本名对齐 v3.0.1；④ 其余 R8/资源收缩保持不动。
验收：versionCode 仍 35198、证书不变、首页“已安装”、 `[ksu_driver]` fd、模块/SUSFS 可读。

## 6. 待人工项（本轮只读未代行）

- [ ] 重启 2 次后：`.allowlist` 大小/md5 稳定、首页仍“已安装”、UI 内 cpu_spoof/umount_paths/version_spoof 各点一遍有效性（Value 为按次API，UI 点按后读 `/proc/cpuinfo` 等复核）
- [ ] 户外定位/地图 App 复核 GPS 定位（室内 null 不作判定）
- [ ] Shizuku 重开（如需继续用 rish 流程）
- [ ] Phase A/B/C 逐阶段签批（刷机命令清单另列）

---

## 7. 用户拍板（2026-12-29 第二轮）：稳定性 > 隐藏性 > 性能，内核+管理器同轮升级

用户指令：先保证稳定性，再隐藏性、性能；下一轮同时升级内核与管理器；
内核要最新、跟进上游、支持更多功能、full LTO、CI 配置不要失败；
管理器跟进上游、性能优先。

### 7.1 上游核对结论（2026-12-29 实测）

- **SukiSU-Nova 上游无新提交**：main=`4d2be92`（2026-12-19）、builtin=`4bec532`、
  builtin-new=`5a3ec41`、dev=`1439545`，均与 stage2/3 时一致；main 提交数仍 4202
  → `35198 = 30000+4202+996` 不变。所谓“跟进上游”本轮没有新代码可跟，
  管理器继续基于 fork main（`4d2be92` + fork-only workflow）是最新的。
- **内核最新档**：官方 kernel.org `linux-5.15.227.tar` 即当前 5.15.y 最高版本，
  zzh20188 数据 `lts=5.15.227` 与之吻合；数字档最高 `2025-12 → 194`。
  227 就是“最新”，不存在更高档。
- **GKI 框架上游 dev**（`52c4d42`）：`a6d7ad8` 之后仅 build.yml 两处：
  version.mk 支持（本 fork 已含）+ HyperOS4 bootloop 尝试修复（与 corot 无关，
  且按“只动必要”不合入）。fork 现领先 3 commit（证书注入三路自适应为新增）。
  `config/stock_defconfig` 在上游被删除——**本 fork 保留它是正确的**（6961 行 stock 形态）。

### 7.2 本轮 CI 改动（仅自有 fork，零上游推送）

| 仓库 | commit | 改动 |
|---|---|---|
| `3d5028/GKI_KernelSU_SUSFS` dev | `2aa7b97` | `LTO=thin→full`（build.sh 路径，5.15 实际走这条）+ bazel `--lto=thin→full`（6.12 的 `--lto=none` 规则保留）；`timeout-minutes 60→210`；ccache `2G→10G`。证书注入/KPM 禁用/版本钉死三步一字未动 |
| `3d5028/SukiSU-Nova` main | `4b03aedd` | pin 步骤内 assert 守卫新增：versionName→`v3.0.1`、native `-Oz→-O3`；ksud 构建加 `CARGO_PROFILE_RELEASE_OPT_LEVEL=3` 覆盖上游 `opt-level=z`（fat LTO 已是最高档）；timeout 90→120。versionCode 仍钉 35198、证书不变 |

动机与风险控制：full LTO 是 5.15 在 `ubuntu-24.04`（16G）runner 上最可能 OOM 的环节，
timeout 拉到 210 分钟 + ccache 放大就是为它留的余量；先保证编得出来，再谈刷机验收。
227 与 full LTO 同轮是用户明确要求（接受“两变量同动”的风险），
回滚点(stage3 成品)完整保留：任何一项不过关都回 stage3，不逐档浪费。

### 7.3 触发与验收点

- 管理器 run `52364723021`：核对 log `pinned versionName=v3.0.1, native -O3`、
  APK versionCode=35198/versionName=v3.0.1、证书仍 711/`392b8056…`、体积对比旧包 11MB。
- 内核 run `52364723744`（`lts`→227、full LTO、其余参数与 stage3 一致、
  build_time 仍锁 `Thu Sep 10 09:11:28 UTC 2026`）：核对 log 证书注入行、
  `pinned …: 35198`、Image 含官方串+自签串、KPM disabled、`Linux version 5.15.227`。
- 两包出齐后同轮交付（新 7z 包），刷机仍单独签批；刷后按 §1 清单复核
  （Crowning uid、fd、`lsmod`≈418、dmesg 无 CRC/unknown symbol、allowlist 重启×2）。
- “更多功能”本轮先不叠加（networking/rekernel/bbg）——227 本身是 CVE/驱动修复大版本，
  一次只叠一个新变量才分得清是版本问题还是功能问题；227+full 过关后再逐个评估。

### 7.4 第一轮失败与修复（run `52364723021`，2026-12-29）

- 现象：run 表面 `completed`，但 artifacts 为空；逐步查得 pin 步（第 7 步）
  `failure`、后续全 `skipped`，job 末尾 Complete job 把结论带绿 = **假绿灯**。
  这正是“CI 配置不要失败”的要害：校验步自身 failure 时不能靠看总状态放行，
  必须核对 artifact 存在 + 关键步 conclusion。
- 根因：新 PY2 块的 `getVersionName` 锚点抄了 versionCode 块的 12 空格缩进，
  实际文件是 4 空格（`    return getGitDescribe()`）→ assert 失败。
- 修复：锚点改 4 空格（commit `49b72c03`）。推送前在本地把两文件复制到临时目录，
  **原样执行 CI heredoc 的 PY2 主体**模拟通过（输出 `pinned versionName=v3.0.1, native -O3`），
  再 re-dispatch。本地复刻纪律：改 CI 内嵌脚本必须先模拟、再触发，不盲派。
- 第二发 run `52365255869` 全步骤 success，产物已核：
  `SukiSU_Nova_v3.0.1_35198-release.apk`，sha256 `39153ef75fc7151b2270920dbd98e6a6965b855cb08885b4cdcb725d0550dffa`，
  11717229 B（旧包 11217517 B；opt3 后内嵌 ksud 5741504 B，比旧包增长，属预期）；
  aapt: name=`com.sukisu.nova` versionCode=35198 versionName=`v3.0.1`；
  apksigner（CI 日志原文）: v2 verified=true、DN=`CN=Local`、
  certificate SHA-256 `392b8056…b8c3`（与内核注入证书一致 ⇒ 覆盖安装可直接升级）。

### 7.5 内核 227/full LTO run `52364723744` 关键锚点（进行中）

- resolve-version / get-ksu-manager 已 completed（`lts` 正确解析为 227）；
- 「钉死 SukiSU-Nova 内核版本号与管理器对齐」「Bake aligned manager signature into kernel」
  （该步骤后已更名为 "Embed aligned manager signing cert into kernel"，此处为当时历史名）
  「配置 SukiSU 管理器信息」三步均 `completed success`（证书注入与版本钉死逻辑未被本轮改动破坏）；
- SUSFS/ZRAM 配置步全 success，BBG/网络增强/Re-Kernel 按参数 skipped（本轮不叠加）；
- 「编译内核」in_progress 中：full LTO 链接为长尾环节，60 分钟旧 timeout 已放宽到 210 分钟兜底。

### 7.6 full LTO 两发实测失败 → 回退 thin（2026-12-29）

- run `52364723744`：日志证明 227 配置全对（`-- SukiSU version: 35198 [v3.0.1-c776d8ab@builtin]`、
  `KERNEL_VERSION: 5.15`、`KPM is disabled`、`SUSFS_VERSION: v2.4.0`、签名哈希行正常），
  编译推进到 `LTO vmlinux.o` 后 runner shutdown（步时长 18 分钟，撞 retry 步骤的
  `timeout_minutes: 30` 警告帽——`retry_on: timeout` 在 shutdown signal 后不生效）。
- 修复：retry 步骤 `timeout_minutes 30→180`（commit `258e5f6`），job 级 210 分钟兜底保留。
- run `52368876106`：同样卡死在 `LTO vmlinux.o`，步时长 27 分钟被 shutdown。
  两发共同点：**零编译错误、死法相同、只死在 full LTO 终链接**。结论：
  full LTO 的链接阶段在本 runner 规格上跑不出来，与 227 版本本身无关
  （同配置 thin 版 stage3 已验证可编）。

**决策（稳定性优先）**：不再为 full LTO 重试烧额度（PLAN.md 阶段3 原判「可放弃」由此实测坐实）。
回退 `LTO=thin`（commit `c305c0b`），版本保持最新 **5.15.227 LTS**，其余参数与 stage3 一致；
timeout 放宽（180/210）作为无害余量保留。待 run `52410729882` 出包后同轮交付。

### 7.7 thin 227 出包与交付（run `52410729882`，已完成）

- 编译步约 23 分钟正常收尾（wall-cap 180 分钟未触发），run conclusion=success。
- Image 核验：`Linux version 5.15.227-android13-8-g8b79ce9d4644`、官方串与自签串各 1 处、
  `KernelSU version 35198, package name com.sukisu.nova`、stock 构建时间 2 处、42,670,592 B。
- AK3 zip：`anykernel.sh` 与 stage3 逐字节一致（只换 Image）；zip CRC 完整。
- 交付（`/sdcard/Download/`）：`corot-stage4-227.7z`（sha256 `6852f16d…`）、
  `stage4-227-AnyKernel3.zip`（`74de28a6…`）、`SukiSU_Nova_v3.0.1_35198-release.apk`（`39153ef7…`），
  另有 bundle 目录 `~/corot-kernel/stage4-bundle/`（README + SHA256SUMS + kernel/{zip,Image} + manager/apk）。
- **本轮未刷机、未安装新包**：刷写仍需用户单独签批；回滚点为 stage3 束（已在 Download）。
  刷后验收：Crowning uid、fd、lsmod≈418、dmesg 无 CRC/unknown-symbol、allowlist 重启×2 稳定。



