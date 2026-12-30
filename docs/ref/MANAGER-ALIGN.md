# 管理器与内核完全对齐（最小说明）

> 状态：**签名同编已验证，待刷机签批** —— fork `3d5028/SukiSU-Nova` 的 35198/UAPI7 包已跑通；
> 根因已实测钉死：此前只对齐版本号，未把自签证书编进内核内置签名证书表（apk_sign），故管理器永不会被认证、预装永不触发。
> 现 GKI fork 已补三路自适应注入（表/if链，含 nya 树；commit `99758b1`→`63bac1f`→`d71d94d`），
> 管理器 fork 已回滚闪退改动（`507b7593`）；新内核 run `52354673745` 成功，
> Image 已核同时含官方串与自签串（见 §5）。刷机仍单独签批，本轮未写分区。 upstream 零推送、零 Issue/PR。
> 设备：corot，slot `_a`。本文记录当前已刷内核与待编译管理器的对齐基线。

## 1. 当前内核基线（设备实测，2026-12-29）

通过 `rish` → `/data/adb/ksud debug info` 与 `version-spoof get` 实测：

| 项 | 值 |
|---|---|
| 内核版本码 `KSU_VERSION` | `35198` |
| 内核全称 `KSU_VERSION_FULL` | `v3.0.1-c776d8ab@builtin` |
| UAPI 版本 | `7` |
| 槽位 / BL | `_a` / `orange`（已解锁，`flash.locked=0`） |
| 内置签名（硬编码白名单） | `947ae944f3de4ed4…29993eef`（`cert size 0x35c`） |

当前误装的管理器是 `35000 / v3.0.0 / UAPI 6`（`/data/adb/ksud` 与 APK 内嵌库一致，
`ksud debug version` 报 `UAPI version mismatch: kernel=7, ksud=6`）。
这不是签名问题，是**协议代差**：管理器因 UAPI 检查失败无法正常读写授权名单，
重启后 `.allowlist` 被 ksud 按新协议重写裁剪（24312 B → 3928 B，只剩 5 条），
表现为“root 授权名单每次重启丢失”。旧名单无备份，修好管理器后需逐个重新授权。

## 2. “完全对齐”的定义（四项同时满足，缺一不可）

| # | 对齐项 | 当前内核 | 待编译管理器必须达到 |
|---|---|---|---|
| 1 | 版本码 | `35198` | `versionCode = 35198`（`30000 + 4202 + 996`） |
| 2 | 版本名/全称 | `v3.0.1-c776d8ab@builtin` | 与内核同源提交（见下注） |
| 3 | UAPI | `7` | 内置 `ksud` 与 JNI 头部的 `KERNEL_SU_UAPI_VERSION = 7` |
| 4 | 签名/包名 | 包名 `com.sukisu.nova`；硬编码签名 `947ae944…` | 自签包需经 `dynamic_manager` 动态注册（见 §5） |

> 注：`c776d8ab` 在当前上游 `SukiSU-Nova` 的所有远程 ref 中不存在
> （`main=4d2be920 / builtin=4bec532d / builtin-new=5a3ec414 / dev=1439545f`，tag 只有 `v3.0.0`/`manager-ci`）。
> 本地 `main` 恰为 4202 提交 → 版本码同为 `35198`，但全称口径不同（`v3.0.0-…@main`）。
> 因此第 2 项的“全称逐字一致”需在 fork 里对 `KSU_VERSION_FULL` 的生成口径做最小改动
> （见 §4），并以 `ksud debug info` + 管理器首页显示同时为 `35198 / UAPI 7` 作为验收；
> 是否强求 `c776d8ab` 后缀逐字一致，由跑通结果决定，本文不预设结论。

## 3. 为什么用 fork 自有 CI，不在本机编译

- 本机（Termux/aarch64）不具备编译 APK 与内核的条件；
- 上游 `manager.yml` 的 `build-manager`/`repack-manager` 为 `runs-on: android`（自托管），
  `ksud.yml` 为 `ubuntu-latest` 且依赖 `/ci/tools/bin/ci-checkout` 等自托管脚本，直接在 GitHub hosted 上无法原样运行；
- 因此：**只 fork 到账号 `3d5028`，只在自己的 fork 上改动与触发 CI**，
  不向上游 `SukiSU-Nova` 推任何 commit、不开 Issue/PR、不引用任何上游编号。

## 4. Fork 内最小改动（拟定，待 CI 跑通后回填实测结果）

在 `3d5028/SukiSU-Nova` 的 `main` 上，只做以下必要改动（不改功能逻辑）：

1. **版本码固定 35198**：`manager/build.gradle.kts` 的 `getVersionCode()` 改为返回 `35198`
   （或保持公式并保证 `git rev-list --count HEAD == 4202`，二选一，优先固定值更稳）；
2. **版本名对齐**：`getVersionName()` / `KSU_VERSION_FULL` 口径改为与内核一致的 `v3.0.1` 线，
   避免出现 `v3.0.0` 误导；具体改法以 CI 产物名为准回填本文；
3. **UAPI 7**：确认使用 `main`（其 `kernel/include/uapi/supercall.h` 与管理器 JNI 头部均为 `7`），
   不回退到期望 UAPI 6 的旧分支；
4. **Runner 适配**：将仅供自托管的步骤改为 GitHub hosted 可运行的等价步骤
   （checkout、Java/Gradle/Android SDK、NDK 30、Rust aarch64 交叉编译 `ksud`），
   产物仍走 Actions Artifact / fork 的 Release；
5. **签名**：fork 内用自有 keystore 通过 Secrets/Variables 注入（`KEYSTORE*`）签名，**不使用上游生产私钥**。

> 本节只列拟定改动。CI 跑通后按实测回填：实际分支、实际 commit、产物文件名与校验值。

### 4.1 实际落地（2026-12-29，fork 内）

- Fork：`3d5028/SukiSU-Nova`（`main`），`origin` 仅指向该 fork，upstream 零推送。
- 新增单文件：`.github/workflows/aligned-manager.yml`（commit `96b5f6e4`，
  `ci: add fork-only aligned manager workflow (35198/UAPI7)`；后续修复
  `058d56b4` 改直调 sdkmanager）。**未改动**上游任何既有文件
  （版本钉死在 CI 步骤内以 Python 精确替换 `getVersionCode()` 返回值，保证产物 `35198`）。
- 工作流：`workflow_dispatch` 手动触发，`sign_mode=sign` 时用 fork Secrets
  （`KEYSTORE`/`KEYSTORE_PASSWORD`/`KEY_ALIAS`/`KEY_PASSWORD`，本地 keytool 自签，alias `localkey`）
  签名；`unsigned` 仅作本地检查。只编 `aarch64 → arm64-v8a`，随机化仅 lib 名（不改类名）。
- CI run：`52338441321` 成功（`Build Aligned Manager (fork hosted)`，
  https://github.com/3d5028/SukiSU-Nova/actions/runs/52338441321 ）。
  产物 `SukiSU_Nova_v3.0.0_35198-release.apk`，sha256
  `d328aee924a2a43e91d251bdbf6a761f745f0c5ad99409c2dd9b78145aaa51a9`，
  artifact 名 `aligned-manager-35198`。
- 本地签名证书（fork secret 同源）：`cert_bytes=711`，
  `cert_sha256=392b805610fa6e25aee8c98d30a27ab16d70b63d9afcc840ac2a7e6fa678b8c3`。
  内核匹配时用 `cert_size=711` 与该 hash 注册（见 §5）。
- 安装过程：旧包签名不一致无法覆盖，已先卸载旧 `35000` 再装入 `35198`
  （`.allowlist` 在 `/data/adb` 不受卸载影响，md5 未变）。已执行
  `ksud manager add com.sukisu.nova 711 392b…` 并把新 `ksud`（md5
  `65c403367b5759bcc4ddbf5bfa870983`，4,487,104 B）写入 `/data/adb/ksud`
  （旧文件备份为 `/data/adb/ksud.bak-35000`）。

## 5. 自签包与当前内核的同编对齐（签名项，2026-12-29 补齐）

真正“同编对齐”必须四项同源：版本码、UAPI、包名、**签名证书**。此前四项里签名一项
从未对齐——这是首页“未安装”的根因（见 §5.1）。

内核侧如何认管理器（builtin 分支实测代码）：

- `kernel/manager/apk_sign.c` 的 `apk_sign_keys[]` 是硬编码白名单表（builtin 分支现含
  SukiSU `947ae944…/0x35c` 等 7 把官方钥匙；`main` 分支是单值
  `EXPECTED_SIZE/EXPECTED_HASH`，同样默认官方值）；
- 内核签名表扫描 `track_throne() → search_manager() → is_manager_apk()` 必须命中表中一把
  才 `crown_manager()`，写入 `ksu_manager_appid`；之后 setresuid 预装 fd 与
  seccomp 放行才触发；
- `dynamic_manager`（扩展 ID 3）只是 ioctl 权限层擦边：`ksu_manager_uid_authorized()`
  在 `manager_appid` 有效或动态名单命中时返回真（故 `flags=0x22`），
  但不参与管理器认证、不参与预装。

修复落地（2026-12-29，仅在自有 fork，upstream 零推送）：

1. GKI fork `3d5028/GKI_KernelSU_SUSFS` 的 `build.yml` 新增注入步骤
   （位于“钉死 KSU_VERSION”之后、“配置 SukiSU 管理器信息”之前）：从 fork Secrets
   的 keystore 用 `keytool -exportcert` 取证书，计算 `size/sha256`，按检出树的布局
   注入（静态表 `apk_sign_keys[]` 首行，或 if 链 `check_v2_signature` 首项）；
   本地以同一证书（`711 B / 0x2c7 / 392b8056…b8c3`）对 builtin 源码 dry-run 验证通过；
2. 同名 Secrets（`KEYSTORE*` 四项）已复制到 GKI fork，注入步骤的
   `test -n` 前置校验因此能通过；缺任一 secret 会直接报错中止，绝不静默跳过；
3. 管理器 fork 的闪退改动（`39cea56a`）已回滚（commit `507b7593`），
   管理器源码恢复 stock，靠内核签名表预装生效，不再进程内补发魔数。

实测过程：首次触发（run `52352477911`、二次 `52353466823`）均在注入步骤失败
（`table not found`）：CI 经 `main` 的 `setup.sh` 实际从 nya 镜像检出 `builtin`，
其签名表不是 GitHub `builtin` 的静态表布局。改三路自适应后第三次触发
（run `52354673745`，commit `d71d94d`）成功：日志
`aligned manager cert: size=711 sha256=392b8056…` + `baked into apk_sign.c:322`；
下载核 Image（sha256 `9638d0c9…`）：官方串与自签串各 1 处、
`KernelSU version 35198`、时间戳 `Thu Sep 10 09:11:28 UTC 2026`（与现机 stock 一致）、
config 6961 行。AnyKernel3 zip `stage3-180-flash.zip`
（sha256 `59f6faee…`，CRC 通过；`anykernel.sh` 与 stage2 已刷包逐字节一致）。
注入只加一项，官方钥匙保留，旧官方管理器仍可认证；刷机仍需单独签批。

下文为历史：动态注册的旧绕法与两次尝试的排障记录。

1. 确认动态管理器已开启：`ksud extension get dynamic_manager` → `Value: 1`（已开启，sticky=1, persist=1）；
2. 安装自签 APK（包名保持 `com.sukisu.nova`，非 PR 包名）；
3. 用 `rish` 注册：`ksud manager add <package> <cert_size> <sha256>`
   （`cert_size` 与 SHA-256 取自该 APK 的签名证书，与 `ksud debug get-sign` 口径一致）；
4. 验证：`ksud manager list` 含该条目且 `verified`，管理器能打开且不报 UAPI 错；
5. 重新给需要 root 的应用逐个授权（旧名单已丢失，无自动恢复）。

不要用 `version_spoof` 把 UAPI 伪装回 6 长期使用——那只是绕过检查，协议不一致仍可能导致名单不稳。

### 5.1 首页仍显示“未安装”：根因与两次修复尝试（2026-12-29 更新）

实测：root 调 `ksud debug info` 得 `flags: 0x20`，以管理器 UID 10441 调得
`flags: 0x22`——位 `0x02`（MANAGER）已置位，内核已认该 UID 为动态管理器；
但管理器进程 `/proc/<pid>/fd` 中没有 `[ksu_driver]` anon_inode，
首页 `Natives.isManager` 走 ioctl 失败后回退预览模式，显示“未安装 / 点击安装”。
（模块仍可工作：模块加载走 ksud/root 路径，不依赖管理器进程持 fd。）

设计预期（上游 `main`）：zygote fork 并 `setresuid` 到管理器 UID 时，
`ksu_handle_setresuid`（`kernel/hook/setuid_hook.c`）认出管理器后应同时：
① 在当前 seccomp filter 缓存里放行 `__NR_reboot`；② 直接 `ksu_install_fd()` 预装 fd。
之后 JNI 层只需扫描 `/proc/self/fd` 即可拿到 fd（`scan_driver_fd`）。

尝试一（已失败）：在管理器进程内补发 reboot 魔数请求 fd
（fork commit `39cea56a`：`syscall(SYS_reboot, KSU_INSTALL_MAGIC1, KSU_INSTALL_MAGIC2, 0, &fd)`，
镜像 ksud 的 `init_driver_fd()`）。

- CI run `52345589501` 成功出包（`versionCode=35198`，证书 `711/392b8056…` 与已装包一致，
  sha256 `725d231d…`，已核内嵌 ksud 与 JNI 库）；
- 覆盖安装后一启动即闪退：原生崩溃 `SIGSYS (SYS_SECCOMP)`，
  栈 `libc syscall → lib<随机名>.so+0x2bd8`（即新增的 `SYS_reboot` 调用点）。
  原因：**应用进程的 seccomp 过滤在系统调用入口直接拦截 `SYS_reboot` 并杀进程**，
  调用根本没进内核，内核的 reboot kprobe 收不到请求。ksud 能成功是因为它以
  root/shell 域运行、不带应用 seccomp 过滤。该包已回滚至 run `52338441321` 的旧包，
  **不要再安装 run `52345589501` 的包**；动态注册与 `.allowlist` 未受影响
  （`manager list` 仍 enabled，`.allowlist` md5 `a38d8c18…` 未变）。

结论：预装在设备上没有发生（管理器 UID 干净进程实测：无 `[ksu_driver]` fd、
`Seccomp: 0`）。**已实测钉死的根因**：内核签名表扫描 `is_manager_apk()` 只认
`apk_sign_keys[]` 表内证书，stage2 的 Image 里只有官方串 `947ae944…`，
自签证书（`711/392b8056…`）从未编入，`ksu_manager_appid` 永远无效，
故 setresuid 预装与 seccomp 放行永不触发；`dynamic_manager` 仅让 ioctl 返回
MANAGER 位（`flags 0x22`）。修复即同编：构建时把同一证书注入内置签名证书表（apk_sign）
（见 §5 开头），管理器用同一证书签名。注入步骤已落 GKI fork（`99758b1`），
本地以 builtin 源码 + 同一证书 dry-run 插入验证通过；待新 run 出包后核
Image 同时含两串、刷机后看 dmesg `Crowning manager` 与首页转“已安装”。

下一步方向（需用户选定后另行列单确认，本节只记录不执行）：
- 内核侧修：重编内核，在 setuid/zygote 钩子里让动态管理器 UID 也走
  “放行 reboot 缓存位 + 预装 fd”（高风险，需刷 boot，单独签批）；
- 或进程外借道：由不受应用 seccomp 限制的进程（如 Shizuku/root 域 helper）
  申请 fd 后经 SCM_RIGHTS 传回应用进程（需验证通道可行性）；
- 或维持现状：旧包预览模式，模块功能不受影响。
- 重启 2 次后 `.allowlist` 是否稳定、`mount_hide/cpu_spoof/umount_paths/version_spoof`
  开关有效性，仍待人工在 UI 内复验。

## 6. 验收（全过才算“完全对齐跑通”）

- [x] 管理器 `versionCode=35198`（`dumpsys` 实测）、UAPI `7`，无 `UAPI version mismatch`
      （新 `ksud debug info`：`version: 35198 / uapi_version: 7`，首页显示 `35198-7`）
- [x] `ksud debug info`：`version: 35198 / uapi_version: 7`
- [x] 管理器可打开（`pidof com.sukisu.nova` 有进程）、SUSFS `v2.4.0` 可读、模块 11 个可枚举，
      `su_compat=1`；`mount_hide` 开关见管理器 UI（未在此逐项点验）
- [x] 首页显示已安装（非“未安装”卡片）—— **已过（2026-12-29 stage3 刷机后实测）**：
      `dmesg.log` `[19.43] Crowning manager: uid=10443`，进程 fd `29 -> anon_inode:[ksu_driver]`，
      sulog `ioctl_grant_root` 连续 retval=0。旧记录（UID 10441 时 flags=0x22 无 fd）已修复；
      注：`ksud manager list` 仍记旧 UID 10441，内核签名表走包名+证书故不受影响，属陈旧记录。
- [ ] 重启 2 次后授权名单不丢失（`.allowlist` 大小与条目数稳定）—— **待重启验证**
      （2026-12-29 首启：7064 B / md5 `985ec828…`，uptime ~19 分钟仅经 1 次启动）
- [ ] `mount_hide / cpu_spoof / umount_paths / version_spoof` 开关有效（UI 内逐项确认；
      四者中后三者为按次调用 API、Value 0 为默认非故障，仍需 UI 点按复核）
- [x] 记录：fork commit `96b5f6e4`+`058d56b4`、CI run `52338441321`、APK 文件名与 sha256、签名指纹 `711/392b8056…`

## 7. 回滚与边界

- 内核回滚素材在回滚包内（`boot_a` 等），BL 现为解锁态，fastboot 路径可用；
- 不向 upstream 推送任何内容；所有改动只存在于 `3d5028/SukiSU-Nova` fork；
- 本地残缺克隆仅作参考，正式构建以 fork CI 为准。

---

*最小文档到此为止。跑通后补：实际改动 diff、CI 步骤、产物校验、安装与授权截图信息，再整理发布。*
