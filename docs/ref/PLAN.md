# corot（Redmi K60 Ultra / MT6985）5.15 内核三阶段计划

> 设备：Redmi corot，`OS3.0.305.0.WMLCNXM`，当前内核 `5.15.180-android13-8-g39bd6e622fc6`，slot `_a`
> 目标：自编 GKI 5.15 + KernelSU(SukiSU-Nova builtin) + SUSFS v2.4.0
> 原则：**每次只动一个变量**，上一阶段不过关不进下一阶段。

## 路线总览

```
阶段0 准备（一次性） → 阶段1 基线复现 5.15.180/thin → 阶段2 升 LTS(X)/thin → 阶段3 full LTO（可选）→ 冻结
```

| 阶段 | 唯一变量 | 目的 |
|---|---|---|
| 0 | fork + Actions + stock_defconfig + 备份/基线 | 一次性地基 |
| 1 | 版本 = 5.15.180（同现内核），thin LTO | 只验证 fork→CI→管理器配对通路 |
| 2 | 版本 → LTS(X)=5.15.227，thin LTO | 只验证 180→227 跨度兼容 vendor 模块 |
| 3 | 只改 `LTO=thin`→`full`，版本锁定数字档 | 性能优化（可放弃） |
| 冻结 | config 钉死 commit + 版本用数字 + 离线归档 | 不再随上游浮动 |

## 阶段 0 —— 准备（本文件即交付物，尚未执行 fork）

### 0.1 设备基线（实测，2026-12-28）

| 项 | 值 |
|---|---|
| `uname -r` | `5.15.180-android13-8-g39bd6e622fc6` |
| 系统版本 | `OS3.0.305.0.WMLCNXM` / OS3.0 |
| slot | `_a`（当前启动） |
| lsmod 条数 | 418 |
| 现内核 config | thin LTO、LZ4KD zram、ZSMALLOC=y、TRIM_UNUSED_KSYMS=y、CFI=y、HZ_250=y、KSU=y、SUSFS 九项开启 |
| OTA 原版 config | FULL LTO、ZRAM=m + lzo-rle、ZSMALLOC=m（与现内核 89 行差异） |
| 工具链 | clang 14.0.7 / LLD 14.0.7（`8508608, based on r450784e`） |
| UNUSED_KSYMS_WHITELIST 指纹 | 现内核含 `/home/runner/work/AnyKernel3/...`（GitHub runner 路径），原版为 `/mnt/disks/build-disk/...` |

现内核 `boot_a` sha256 `2c68e912650789f71030c0511e0d76c1bc71f3dbf4d75832f05954f78596fd59`（非 OTA 原版，含现有 KSU/SUSFS 修改）；`boot_b` `3b6a07d0...`。

### 0.2 回滚素材（已存在，未动 `/sdcard` 大文件）

| 文件 | sha256 | 用途 |
|---|---|---|
| `~/ota/boot_ota.img` | `d6911e27b440e79fe4a7614bfda055602189e223d8b2e6c8bc0cdc2aa4ab6150` | OTA 原版 boot（64M） |
| `~/ota/boot_rebuild.img` | `0ccbab2b7336a4ab6c471cedecb9ef6e5f4f08bf31ffd7e064ddb6a6151a9bb2` | 重打包原版 boot（64M） |
| `~/ota/init_boot_ota.img` | `793b47f29656a07a498c8fda93141864a58f20959fbbd4083c4741c9dadcd07b` | OTA 原版 init_boot（8M） |

⚠️ 刷机前必须先备份**当前** boot_a/boot_b 完整镜像（设备现跑的是已修改内核，回滚优先用它，不要默认用 OTA 原版）。

### 0.3 fork 与 Actions（需你在 GitHub 网页完成，gh token 已失效）

本机 `gh` 登录已失效（`3d5028 token invalid`），无法代 fork。请人工执行：

1. 打开 <https://github.com/zzh20188/GKI_KernelSU_SUSFS> → Fork 到你的账号（仓库名保持 `GKI_KernelSU_SUSFS`）。
2. Fork 后进入你的仓库：Settings → Actions → General → **Allow all actions and reusable workflows**。
3. 把 `prep/stock_defconfig` 提交到 fork 的 `config/stock_defconfig`：
   - 网页：Add file → Upload files → 选 `prep/stock_defconfig`，路径 `config/stock_defconfig`。
   - `config/` 目录在上游已有 `config/config`、`config/zram.config`、`config/SukiSU(40726).config` 等，上传时保持同目录。
   - 校验：提交后该文件 6961 行、sha256 `e3cdaf997a7e2eb70e441944bdfd9af359aa82e8a2d5cb9534d2bce5fcd4a78a`。
4. （可选）Settings → Secrets and variables → Actions → Variables：`MANAGER_STR` 留空（内核版本串为 `v<hash>@branch` 形态）；需要自定义后缀时再设。

`stock_defconfig` 机制（`b.yml:445-475`）：文件存在则复制到源码树 `arch/arm64/configs/stock_defconfig`，并把 `kernel/Makefile` 的 `config_data` 规则改指它，使 `/proc/config.gz` 呈现 OTA 原版样子。不存在则跳过（用真实构建 config）。OTA 原版含 `CONFIG_UNUSED_KSYMS_WHITELIST="/mnt/disks/build-disk/..."`，与 GitHub runner 路径不同，这是预期的伪装差异。

### 0.4 阶段 1 单档构建参数（kernel-custom.yml，一次一档）

Workflow：`Android 内核构建-自定义`（`.github/workflows/kernel-custom.yml`）。其 `resolve-version` 按 `data/android13/5.15.json` 解析：`lts`→`lts=5.15.227, sub_level=X`；具体月份→`kernel` 字段派生 sub_level。5.15.180 对应 `date=2025-05, ref=deprecated/android13-5.15-2025-05`。

| 输入 | 阶段1（180） | 阶段2（LTS） | 阶段3（full，仅改 LTO） |
|---|---|---|---|
| `kernel_version` | `5.15` | `5.15` | `5.15` |
| `os_patch_level` | `2025-05` | `lts` | 锁定数字月份（如阶段2 确认的 `2025-12`→194 或届时确认的档），**不用 lts** |
| `kernelsu_variant` | `SukiSU` | `SukiSU` | `SukiSU` |
| `ksu_mode` | `关闭` | `关闭` | `关闭` |
| `use_kpm` | `disabled (关闭)` | 同 | 同 |
| `droidspaces` | `off` | `off` | `off` |
| `droidspaces_ntsync` | `false` | `false` | `false` |
| `artifact_upload_mode` | `仅上传 AnyKernel3.zip` | 同 | 同 |
| `use_zram` | `true` | `true` | `true` |
| `use_bbg` | `false` | `false` | `false` |
| `use_rekernel` | `false` | `false` | `false` |
| `use_nomount` | `false` | `false` | `false` |
| `use_networking` | `false` | `false` | `false` |
| `supp_op` | `false` | `false` | `false` |
| `cve_2026_43499_patch` | `true` | `true` | `true` |
| `version` | 留空 | 留空 | 留空 |
| `build_time` | 留空（=当前 UTC） | 留空 | 留空 |
| LTO（不在表单内，改代码） | `b.yml` 默认 thin | thin | 改 `b.yml:1704` `LTO=thin`→`full` |

⚠️ 不要用 `kernel-a13-5-15.yml` 的矩阵 Run（一次跑 20 档）。单档用 custom；custom 末尾的 `get-ksu-manager` job 会出管理器，无需单独触发。

⚠️ `build_time` 默认值是 `Sun Dec 01 08:10:00 UTC 2024`，**必须清空**，否则 uname 构建日期停在 2024 年。

拿到产物后立刻核对（阶段1/2 的关键关卡）：

- 构建日志中 `SukiSU-Nova version:` 打印的版本号（builtin Makefile 口径）与所选 Manager APK 文件名代码是否一致；
- Manager APK 实际为 `SukiSU_Nova_v3.0.0_35000-arm64-v8a-release.apk` 级别（`get-manager.yml` 按 `NOVA_MIN_VERSION=35000` 筛选）；
- `susfs-*` 附件存在（`ksu_module_susfs.zip` v2.4.0 / versionCode 204000）。

版本错位预警：builtin 内核口径 `30000+4202-4001=30201`，管理器筛选口径 `30000+4202+996=35198`（上限）、下限 35000。两边若协议不兼容，表现为管理器识别不了内核或功能开关无效——阶段1 就是用来暴露这个问题的。

## 阶段 1 —— 基线复现（5.15.180 / thin）

- 触发：上表「阶段1」列参数，Run workflow。预计 ~2 小时，产物 `android13-5.15.180-2025-05-AnyKernel3.zip` + Manager。
- 刷机前：备份当前 `boot_a`/`boot_b`；确认 AnyKernel3 针对 corot + 当前 slot。
- 验收（全过才进阶段2）：
  - [ ] 能正常开机，反复重启 2~3 次无 bootloop
  - [ ] WiFi / 蓝牙 / 基带 / GPS 正常（对应模块 `wlan_drv_gen4m_6985_6639` 等能加载）
  - [ ] `dmesg | grep -iE 'disagree|unknown symbol'` 无新增报错
  - [ ] `lsmod | wc -l` 与基线 418 基本一致（±允许模块增减并记录差异）
  - [ ] 管理器能打开、识别内核、SUSFS 状态可见、隐藏功能开关可操作（mute_hide/cpu_spoof/version_spoof/umount_paths）
  - [ ] `uname -r` 为 `5.15.180-...`，`/proc/config.gz` 呈现 stock 形态（含原版 whitelist 路径）
- 不过：停在本阶段修配对（先查版本号与 APK 代码），**不进入阶段2**。

## 阶段 2 —— 升级 LTS（X / thin）

- 唯一变更：`os_patch_level` 改 `lts`（=227）。其余参数与阶段1 完全一致。
- 仓库版本数据对账（`data/android13/5.15.json`，实测）：`lts=5.15.227`；`2025-05→180, 2025-07→185, 2025-09→189, 2025-12→194`。180/185 在 `deprecated/` 下，框架 `init_repo()` 会自动在 manifest 里加 `deprecated/` 前缀并回退到发布 tag。
- 验收标准同阶段1，加一条：驱动/模块加载无 CRC 警告。
- 不过：按 194 → 189 → 185 逐档回退，取**能跑通的最高数字档**锁定，不再追滚动 LTS。

## 阶段 3 —— full LTO（可选，可放弃）

- 唯一变更：`b.yml:1704` `LTO=thin` → `LTO=full`（5.15 走 `build/build.sh` 路径；注意这是环境变量，改一处即可；bazel 路径的 `--lto=thin` 在 5.15 不走，改它无效）。
- 版本保持阶段2 锁定的数字档（不用 `lts`）。
- 风险：16G runner 可能 OOM，构建时间 3~5 小时；收益仅个位数百分比与体积。
- 判定：编得出 + 刷后稳定才保留；OOM 或失败就回到阶段2 成品（thin 不影响可用性），**full 不是必需品**。

## 冻结（最终成品后，一次做完）

| 项 | 动作 |
|---|---|
| SUSFS / SukiSU 提交 | fork 的 `config/config` 设 `custom=true`，填 `gki-android13-5.15=<sha>`、`sukisu=<sha>`（仅 SukiSU 变体生效） |
| 内核版本 | 用数字月份，不再用 `lts`/`X` |
| 离线归档 | AnyKernel3.zip、Manager APK、`ksu_module_susfs.zip`、构建日志（含 KSU 版本号）、当前 boot 镜像，存到非 `/sdcard` 大文件禁区外单独目录，并记录 sha256 |
| stock_defconfig | 随官方 OTA 更新（如 OS3.0.305.0 之后的新包）重新抽取替换 |
| LTO | 保留最终验证过的那一档（thin 或 full），不要再改 |

## 矩阵速查（已核实）

| 部件 | 来源 | 版本/分支 |
|---|---|---|
| 内核源码 | `kernel/manifest common-android13-5.15-{月份}` → `kernel/common` + `kernel/build`（提供 `build/build.sh`） | 180=`2025-05`(deprecated)；227=`-lts`(活跃)；KMI gen 8 全部 |
| 补丁框架 | `zzh20188/GKI_KernelSU_SUSFS` 的 `build.yml`（repo sync → Stock 伪装 → KSU 注入 → SUSFS 补丁 → `build.sh`） | 12-25 更新，含 HyperOS EROFS 解压余量修复 |
| SUSFS | `gitlab.com/simonpunk/susfs4ksu` 分支 `gki-android13-5.15` | `SUSFS_VERSION v2.4.0`，模块 `versionCode 204000` |
| KSU 变体 | `SukiSU-Nova/SukiSU-Nova`，`setup.sh -s builtin`（SUSFS 开） | unity build：`ksu_main.c` include 四个扩展模块 |
| 隐藏模块 | builtin 编入 `mount_hide / umount_paths / version_spoof`（无条件）+ `cpu_spoof`（≥5.10，5.15 满足） | `cpu_spoof` 为 io-only，靠管理器用户态下发 |
| 管理器 | `get-manager.yml` 从 Nova Release 筛 `35000 ≤ code ≤ 35198` 的 arm64 APK | `SukiSU_Nova_v3.0.0_35000-arm64-v8a-release.apk` |
| 固定提交 | `config/config` custom + `config/SukiSU(40726).config` 等 | 旧变体专用，SukiSU/ Nova 用 `config/config` |
| 产物 | Actions Artifacts：AnyKernel3 + `${variant}-Manager(KSU_VERSION)` + `susfs-*` | 单档触发含管理器 job |

## 未验证清单（诚实标注，不冒充通过)

- [ ] 真构建（阶段1 尚未执行，fork 未完成）——`gh` 登录失效，需人工 fork 后方能触发
- [ ] 管理器与内核版本号错位（30201 vs 35000）是否实际兼容——阶段1 用构建日志确认
- [ ] 180→227 的 vendor 模块 CRC 兼容——阶段2 用 dmesg 确认（KMI gen 8 仅理论保证）
- [ ] full LTO 在 16G runner 是否 OOM——阶段3 才知道
- [ ] `/proc/config.gz` 伪装对深度检测的实际效果——未测，仅观感层

## 本次已落盘文件

- `prep/stock_defconfig`（= `~/ota/ota_config_v2.txt`，6961 行，sha256 `e3cdaf99...`，OTA 原版 5.15.180 配置）
- 本文件（计划与矩阵）
- 未触碰：`/sdcard` 下任何大文件；`~/ota/` 仅只读引用。

## 下一步（轮到你）

1. 在 GitHub 网页 Fork `zzh20188/GKI_KernelSU_SUSFS`，开 Actions。
2. 上传 `prep/stock_defconfig` 到 fork 的 `config/stock_defconfig` 并比对 sha256。
3. 按「阶段1 参数表」触发一次 custom 构建（180 / thin / SukiSU）。
4. 把构建日志里 `SukiSU-Nova version:` 那行和产物列表发我，我来判定配对版本是否对齐，再决定刷机与否。
