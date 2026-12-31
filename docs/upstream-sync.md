# 上游同步与“何时该重新编译”

## 事实基线（2026-12-29 实测）

| 项 | 值 |
|---|---|
| 本地方案树 | `android13-5.15-lts`，`SUBLEVEL=227`，commit `8b79ce9d`（2026-12-21 merge） |
| 上游 HEAD（`kernel/common` `android13-5.15`） | `f0804c70`（比我们新，约一周） |
| 上游 HEAD（`HEAD`） | `648e1379` |
| 判断方式 | `git ls-remote https://android.googlesource.com/kernel/common refs/heads/android13-5.15` |

即：**上游一直在动，我们落后约 1 周**。但“落后”≠“该重编”。

## 何时值得重编（触发条件，满足其一即可）

1. **季度 LTS 合并**：`android13-5.15-lts` 每季度合并一次 stable 修复，合并后 `SUBLEVEL` 变化（如 227→2xx）。合并当天重编一次。
2. **有影响你的 CVE**：Google/Android Security Bulletin 点名 5.15 内核的漏洞（如 CVE-2026-43499 rtmutex 链），并且上游已修。
3. **vendor 模块不兼容**：刷新系统（HyperOS 新版本）后出现 `Unknown symbol`/模块加载失败。

**不要**因为“版本号新鲜”就重编：LTS 改动对性能影响微弱，我们的差异集中在本地补丁（KSU/SUSFS/BBG/网络）上——它们每版都要重打，重编有成本。

## 一次“追上游”的标准动作

```bash
# 1) 看上游与本地差异
git ls-remote https://android.googlesource.com/kernel/common refs/heads/android13-5.15
# 2) 在 $KR/common 换新源码（tarball 或 repo sync），确认 SUBLEVEL
grep '^SUBLEVEL' $KR/common/Makefile
# 3) 按 scripts/ladder_build.sh 重放本地补丁：stock 伪装 → KSU/SUSFS → 写入签名证书
# 4) preflight → V0 编译 → 刷机验收（先备份 boot_a）
# 5) 校验产物：bash scripts/verify_artifacts.sh /root/build/ladder
```

## 何时用 GitHub CI vs ECS

| 场景 | 选 CI | 选 ECS |
|---|---|---|
| thin LTO 基线/回归验证 | ✅ 免费、免运维 | |
| 叠功能（BBG/网络/Re-Kernel/NoMount 阶梯） | 可行（build.yml 有开关） | ✅ 更快（ccache、工具链已在） |
| 追上游后全量重编 | 可行（但 200+ 分钟/次，超时风险） | ✅ |
| 只改一个 sysctl/刷机 | 都不需要 | 都不需要 |

CI 超时上限：`build.yml` 里 `timeout-minutes: 210`。github hosted 单 job 上限 6h。

## 上游更新后“clone 就能编译吗？”——诚实回答

**CI 路线：是。**
`gh workflow run ci-thin-verify.yml --repo 3d5028/GKI_KernelSU_SUSFS -f os_patch_level=lts`
不需要任何本地环境：runner 上 `repo init` 拉源码、npm/apt 工具、ccache 全由 `build.yml` 自助完成。
（实测 2026-12-29 run 52519854750 已跑进“编译内核”。）

**ECS 自建路线：还不能 100% 一键，需一口气确认 4 件事：**
1. 主入口是 `scripts/one_shot_build.sh`（`ecs_bootstrap.sh` 仅转调）；先 `bash scripts/one_shot_build.sh preflight`。
2. `$WORK/cert.der`（自签证书 711B/392b8056…）**不在任何仓库里**（故意），必须从本机/上一台 ECS 拷入，否则 CI 的 "Embed aligned manager signing cert" 步骤会跳过、管理器不被内核认证。
3. 源码 tarball URL 可用性：`android.googlesource.com/kernel/common/+archive/refs/heads/android13-5.15-lts.tar.gz` 测过 200；国内镜像（tuna）未验证。
4. 工具链：不再 clone clang、不拉 LFS（2026-12-30 改）。`one_shot_build.sh` 用 apt `clang-14`（无则 `clang-18`）软链成 `clang-r450784e`；`fetch_lfs_par.py` 已删。

所以：上游更新后**优先用 CI（零本地准备）；只有要大改/多版阶梯时再上 ECS，并按上面的清单逐项确认**。

## 已证实的 CI 实测（2026-12-29）

run `52519854750` **success**，约 20.8 分钟，产物 `SukiSU_kernel-android13-5.15-227-AnyKernel3`（22MB）。
所以“上游更新后先跑一次 CI 验证”这条路是经过实测的，不是纸面推演。

## 谱系与特性核查（2026-12-30 实测，git ls-remote + 逐树 grep）

```
tiann/KernelSU (v3.3.2, 12-12) → SukiSU-Ultra → SukiSU-Nova (ShirkNeko)
  ├─ builtin     4bec532 11-16  ← 我们在用（+手工 uapi7/uid_policy 补丁钉 35198）
  ├─ builtin-new 5a3ec41 11-16  ← builtin 补特性分支
  ├─ main        4d2be92 12-19  ← 重构布局，特性最全，无 SUSFS，原生 uapi7
  └─ dev         1439545 11-17  ← main 布局，无 SUSFS
SukiSU-Nova → BakaSU (Ephemera42): main 177b014 12-27（更新最快），SUSFS 已内联，
  原生 uapi7，有 module_blacklist/uts_spoof/uid_policy，但无 KSU 原生 avc_spoof(10003)。
打包链：tiann GKI → WildKernels → zzh20188 → 3d5028(dev)；fork vs 上游 behind_by=0（12-30 验证）。
5.15 stable 最新即 227，无更新。

| 特性 | builtin | builtin-new | main | BakaSU |
|---|---|---|---|---|
| SUSFS 配置项数（`^config *SUSFS`） | 11 | 12 | 0(需patch) | 11 |
| SUSFS 相关文件数（kernel/ 树内） | 21 | 27 | 0 | 17 |
| avc_spoof 10003（`feature/avc_spoof.c`） | ✗ | ✓ | ✓ | ✗ |
| module_blacklist / uts_spoof | ✗ | ✓ | ✓ | ✓ |
| uid_policy（`policy/uid_policy.c`） | ✗（靠手工补丁） | ✗ | ✓ | ✓ |
| 原生 uapi（`uapi/supercall.h`） | 6 | 6 | 7 | 7 |
| KPM Kconfig 默认 | n | n | **y** | 无该选项 |

> 2026-12-30 复核修正：原先记的「SUSFS Kconfig 28 / 38 / 33」用 5 种口径
> （kernel/Kconfig 行、全 Kconfig 行、kernel 树文件数、仓库文件数、`^config` 项数）
> 都复现不出来，已替换为上表两种可复现口径并注明测量方式。定性结论不变：
> builtin-new 的 SUSFS 覆盖多于 builtin，main/dev 完全无 SUSFS。
> 另注意 uapi 声明位置各分支不同（builtin 用 `DECLARE(...,6)`、
> builtin-new 用 `#define ... 6`、main/dev/BakaSU 用 `static const __u32 ... = 7/6`），
> 且 main/dev/BakaSU 的在仓库顶层 `uapi/supercall.h`，只在 `kernel/` 下 grep 会漏。

注意：`kernel_patches/ksu-uapi7-uid-policy.patch` 是按 builtin 形态写的（ksu_main.c 等），
在 builtin-new 上 dry-run 有 4 处冲突（文件改名 ksu.c、上下文漂移），换基座需先重写补丁。

### 何时重编跟进
- Nova 的 builtin/builtin-new 若停更（11-16 后未动），追 main/BakaSU 才有意义；
- 若 manager 升到 uapi>7 或 feature id 变动，内核必须跟进重编；
- tiann 上游 v3.3.x 的 supercall 变更会经 main 分支传导，关注 SukiSU-Nova main 提交。

---

## 6. CI ↔ ECS 互复现（thin 对账）— 2026-12-30 实测对齐

政策边界不变：**GitHub CI 只跑 LTO=thin 冒烟测试**（基线可编译 / 上游合并回归 /
产物可驱动设备），**full LTO 成品一律 ECS 云编译**。因此「互复现」的口径是：
同一套功能与补丁序列，两端都能跑出可启动的 thin Image，而不是逐字节可比。

### 6.1 步骤对齐矩阵（实测逐项比对 build.yml ↔ scripts/one_shot_build.sh）

| 构建环节 | GitHub CI（`build.yml`） | ECS（`one_shot_build.sh`） | 一致性 |
|---|---|---|---|
| 内核源码 | `repo init/sync` AOSP `common-android13-5.15-lts` | tarball（googlesource → codeload 镜像） | 同一分支，HEAD 相同即等价 |
| Stock config 伪装 | 步骤「应用 Stock Config 伪装」 | `fix_build_cfg()` 复制 + 改 `config_data` 规则 | ✅ 同一 `config/stock_defconfig` |
| KernelSU 根 | setup.sh `-s builtin`（Nova 上游） | `git_try` clone Nova `builtin` | ✅ 同分支 |
| uapi 7 / uid_policy | 新增步骤「应用 corot uapi 7 / uid_policy 移植补丁」 | `fetch_ksu()` 内打补丁 | ✅ 同一 URL + 同一 sha256 指纹 |
| KSU 版本 35198 | 步骤「钉死…」按 GitHub API 计算并覆盖 | 补丁内 `LOCAL_COUNT := 4202` 固定式 | ✅ 结果同为 35198（上游 main 提交数变化时需同步，见 6.3） |
| 管理器签名证书 | 从 `secrets.KEYSTORE` 用 keytool 导出后写入 `apk_sign.c` | 读 `CERT=/root/build/cert.der`（由 `export-manager-cert.yml` 产出） | ✅ 同一证书（711 B / `392b8056…`） |
| SUSFS | 克隆 ShirkNeko→simonpunk 回退 + `scripts/susfs_fixes/apply.sh` | 直接 simonpunk + 同一 `apply.sh` | ✅ 同脚本；ShirkNeko fork 已 404（见 6.4） |
| BBG | 「添加 BBG 防格机补丁」setup.sh + LSM default | `apply_all_features()` 同逻辑 | ✅ |
| BBRv3 / IPSet / Qdisc / CIFS | 「应用网络增强」含 `-lts` 补丁择优 + `tcp_min_rcvbuf` 兜底 | 只按固定两个候选文件名 | ⚠️ 已让 ECS 走同一 `kernel_patches` 仓；`-lts` 择优逻辑仍在 CI 侧 |
| Re-Kernel / NoMount | 同名步骤 | 同名函数 | ✅ |
| Unicode 绕过修复 | 步骤存在（Action-Build 补丁） | 本次新增 | ✅ 已补 |
| EROFS LZ4 原地解压余量 | 步骤存在（无条件） | 本次新增（1 处调用才改写） | ✅ 已补（`fs/erofs/decompressor.c:136` 实测单点命中） |
| `CONFIG_TMPFS_XATTR/POSIX_ACL` | 「配置内核选项」写入 | 本次新增 | ✅ 已补 |
| `-dirty` 去除 | 「配置内核名称」`sed -dirty` | 本次新增 | ✅ 已补 |
| CVE-2026-43499/53163 | 输入 `cve_2026_43499_patch`（现默认开启） | 新增 `CVE=1`（默认开，同脚本同补丁） | ✅ 已补 |
| ZRAM lz4 增强 | 默认 **false**，仅允许手动对照 | 已撤回，无该步骤 | ✅ 两端都不打（致砖项） |
| KPM | `disabled (关闭)` 显式 not set | 同 | ⚠️ 两端一致但**非硬约束**（无 bootloop 证据，见 §6.6） |
| 工具链 | AOSP prebuilts clang（`build.sh` 默认） | apt clang-18（软链伪装 `clang-r450784e`） | ⚠️ **有意不同**：hosted runner 拉官方 clang 不稳定；已实测 apt clang-18 thin/full 均可编译可启动 |

### 6.2 冒烟测试开关策略

`ci-thin-verify.yml` 现按「除会致设备启动失败的项以外全开」：
`use_bbg / use_networking / use_rekernel / use_nomount / cve_2026_43499_patch / enable_susfs = true`，
`use_zram = false`（9 个 KMI 符号 CRC 变化 → bootloop ×2，见 `KMI-CRC-LZ4-BOOTLOOP-2026-12-30.md`），
`use_kpm = disabled`（沿用 builtin 默认；无致启动失败证据，见 §6.6），`droidspaces = off`（非 corot 需求），
`lto_mode` 从输入项改为**固定 `thin`**（full 请走 ECS）。

复现对账方法：CI 产物 `SHA256SUMS.txt` 与 ECS `$OUT/result/SHA256SUMS.txt` 不要求相同
（工具链/时间戳/ccache 不同），要核对的是 `config-key.txt` 中的符号集合一致 +
`strings Image | grep 'Linux version'` 版本串结构一致 + KSU `uapi 7 / 35198` 一致。

### 6.3 上游同步 SOP（现在可执行，浅克隆问题已解决）

```bash
# 内核构建剧本仓（fork 自 zzh20188，已配 upstream/wild 两个 remote，本地已转全量克隆）
cd ~/repos/GKI_KernelSU_SUSFS
git fetch upstream dev && git rev-list --left-right --count upstream/dev...HEAD   # behind 在左
git merge upstream/dev            # 冲突多在 build.yml 步骤体，逐段保留我们的注释与开关
# 管理器仓（fork 自 SukiSU-Nova）
cd ~/repos/SukiSU-Nova && git fetch upstream main && git merge upstream/main
# 上游有新提交时必做：uapi7 补丁 dry-run 必须零冲突后才推
~/upbuiltin 重新 clone 到目标提交后：
  ( cd <builtin>/kernel && patch -p1 --dry-run --forward < ~/repos/corot-kernel-proj/kernel_patches/ksu-uapi7-uid-policy.patch )
# 冲突 → 重做补丁（参考 docs/ref/MANAGER-ALIGN.md），并把新 sha256 同步到
#   build.yml「应用 corot uapi 7…」的 PATCH_SHA256 与 one_shot_build.sh 的 U7P_SHA
# 通过 → 提交推送，然后跑一次 ci-thin-verify 冒烟（免费），再决定是否开 ECS full
```

### 6.4 本轮上游实测（2026-12-30 19:00+08）

| 上游 | 状态 | 对本次的影响 |
|---|---|---|
| `SukiSU-Nova/SukiSU-Nova` main / builtin / builtin-new / dev | 与 12-19 记录一致，无新提交（main `4d2be920`、builtin `4bec532d`） | 无 |
| SukiSU-Nova 最新 Release | `v3.0.0`（2026-11-15） | 管理器版本公式仍按 main 提交数算 35198 |
| `Baka-SU/BakaSU` | main `177b0144`(12-27)；**dev `e2a78aaa`(12-29)** 新增 5 个 kernel 侧文件改动（`selinux_hide_auto.c` 加 `ss/sidtab.h`、`rules.c`、`Makefile` 改 6.13 `MO=` 判定） | dev 属活跃开发线，未出现 avc_spoof(10003)；不追 |
| `tiann/KernelSU` | 最新 tag 仍 `v3.3.2` | 无 |
| `zzh20188/GKI_KernelSU_SUSFS` dev | `52c4d421`（12-25）**我们 behind=0 / ahead=18** | 无待合并 |
| `WildKernels/GKI_KernelSU_SUSFS` dev | 分叉（与 zzh 比 558/2351），最后同步 11-12 | 仍以 zzh 为上游 |
| `WildKernels/kernel_patches` main | `7960104`（12-30 07:37，仅动 5.10 samsung 编译） | 无 |
| AOSP `android13-5.15-lts` | `8b79ce9d`（=我们的基线，SUBLEVEL 227） | **无新 stable** |
| kernel.org 5.15 | 仍 5.15.227 | 无需重编 |
| `ShirkNeko/susfs4ksu`、`simonpunk/susfs4ksu`(GitHub) | **GitHub 侧仓库 404**；GitLab `simonpunk/susfs4ksu` 的 `gki-android13-5.15` 正常（`021f562e`） | `build.yml` 第一步克隆必然失败后回退 GitLab，行为正确但白等 5 次重试；ECS 侧一直直接用 GitLab，无影响 |

### 6.5 冒烟测试抓到的关键分歧（run 52745540100，已修复）

**CI 与 ECS 之前编的 KernelSU 不是同一棵树。**证据链：

1. `build.yml` 通过 `curl …/SukiSU-Nova/SukiSU-Nova/main/kernel/setup.sh | bash "-s builtin"` 装内核，
   而该 `setup.sh` 里克隆的是 **`https://git.nya.shirkneko.top:20003/shirkneko/SukiSU`**（私有站），
   不是 GitHub 的 `SukiSU-Nova/SukiSU-Nova`。
2. 私有站的 `builtin` 已是 **main 新布局**：无 `ksu_main.c`（改名 `ksu.c`）、
   **已自带 `policy/uid_policy.c/h`**、KSU 提交日期 2026-12-17 19:05。
3. GitHub 的 `builtin`（`4bec532d`，2026-11-16）是**旧布局**：有 `ksu_main.c`、uapi 6、无 `uid_policy`，
   需要我们的 `ksu-uapi7-uid-policy.patch`。ECS `one_shot_build.sh` 一直 clone 的是这一份。
4. `setup.sh` 用 `git checkout "$1" || echo "[-] Checkout default branch"`，**参数传入形态不对时会静默回落**，
   所以 CI 拿到 main 布局却不报错 —— 补丁打不上（`uid_policy.c already exists`）才发现。

**影响**：CI 冒烟产物是 uapi 6 内核，与设备在跑的 full 成品（uapi 7 / 35198）不同根，
「CI 通过」当时并不能证明 ECS 成品的那套源码没问题。

**修复（本轮）**：
- `build.yml` 新增「对齐 corot KernelSU 固定提交（与 ECS 同源）」：从 `3d5028/SukiSU-Nova`
  fetch 后 `checkout --detach 4bec532d`，并断言 HEAD 相同 + `ksu_main.c` 存在。
- uapi 7 步骤加布局守卫：缺 `ksu_main.c` 或已存在 `policy/uid_policy.c` 直接报错，绝不打半套补丁。
- `one_shot_build.sh` 改为先 clone `3d5028/SukiSU-Nova`（fork，不会被上游移动）再回落上游，
  并同样钉住 `KSU_SHA=4bec532d` + 校验 `ksu_main.c`。

> 结论：跟进上游 `builtin`/`main` 变化时，**不要相信 setup.sh 的静默回落**；
> 先 `git ls-remote` 私有站（若可达）或直接对比 GitHub 分支树，再决定补丁是否重做。

### 6.6 KPM「会 bootloop」说法的纠正（2026-12-30 复查）

我之前在 README、ECS 文档、两份 `ci-thin-verify.yml` 注释里写过
「KPM 必须 not set，否则 bootloop」。**那句话没有实测依据，是我的推断被写成了事实**，现已全部改正。

复查取证（本次实测）：

| 证据 | 实测结果 |
|---|---|
| 历史上有没有 KPM=y 的构建 | 无。三次 ECS 编译的 defconfig 全是 `# CONFIG_KPM is not set`，`~/corot-out/*/Image` 里 `strings` 只见 `IO disabled: rebuild SukiSU with CONFIG_KPM=y` |
| KPM=y 到底改什么 | 只影响 `extension/kpm.c` 的两个 `#ifdef`：`_get` 改为真的去探测桥接，`_io` 改为走 `do_kpm()`。另有 4 个 `EXPORT_SYMBOL`（`sukisu_compact_find_symbol` / `sukisu_super_find_struct` / `sukisu_super_access` / `sukisu_super_container_of`） |
| 有没有 boot 期副作用 | 无。`extension/kpm/` 全目录 grep 无 `initcall` / `module_init` / `hook_fops` / `text_poke` / `stop_machine` / `panic` / `BUG()`；`ksu_main.c` 只在 `#ifdef KSU_CAN_USE_KPM`（≥4.4 恒真）下 include，不按 `CONFIG_KPM` 开关 |
| 上游 Kconfig 怎么写的 | `builtin`：`default n`；`main`：`default y`；`builtin-new`：`default n`。三处 help 都是「may affect system stability」，**没有一处提到 bootloop** |
| 设备侧有无 KPM 崩溃记录 | `/sys/fs/pstore/` 只有本次开机的 `console-ramoops-0`（14:25，刷 v3 成功后），grep `kpm` 无命中；两份归档 dmesg 只有上面那条 `IO disabled` 警告 |
| 真开了能用吗 | **不能**。KPM 走 KernelPatch 桥接（`extension/kpm/bridge.h`：ABI 镜像自 `KernelPatch patch/sukisu/supercall.h`，靠 `__arm64_sys_truncate` 传 magic）。设备上 `/proc/kp_version`、`/proc/kp_flags`、`/dev/kp_supp` 全部 absent → 无 KP；探测失败返回 `-EOPNOTSUPP`（与现在实测 `ksud kpm list` → `os error 95` 一致） |

所以正确结论是：

1. **`CONFIG_KPM=y` 不会变砖，也没有证据会 bootloop**；它不新增任何启动期代码路径，只多导出 4 个符号。
2. 但**在本机它没有用处**：没有 KernelPatch，KPM 模块加载不了，ioctl 仍 `EOPNOTSUPP`。想真用 KPM 得先刷 KernelPatch（那是另一套 root 方案，和 KernelSU builtin 共存要重新验证）。
3. 保留 `disabled` 的唯一理由是「与 builtin 分支默认一致 + 少 4 个导出符号」，不是安全红线。
4. 真正有实测致砖证据的只有两条：`use_zram`（改 `lib/lz4` → 9 个 KMI CRC → bootloop ×2，见 `KMI-CRC-LZ4-BOOTLOOP-2026-12-30.md`）与 `use_kpm` 无关；另有一类是**不能关**（UBSAN 被 240 个 vendor ko 依赖、KASAN 被 8 个依赖）。

> 冒烟测试策略据此调整：CI 里 KPM 不再是禁项。下面 §6.7 是给「想验证 KPM=y 能否正常构建并启动」的最小成本路径。

### 6.7 若要实测 KPM=y（建议顺序）

```bash
# 1) 免费：CI 冒烟先证明能编出来（KPM=y 不改 KMI，不会重演 lz4 事故）
gh workflow run ci-thin-verify.yml --repo 3d5028/GKI_KernelSU_SUSFS -f sub_level=227 -f os_patch_level=lts
#    （已在 ci-thin-verify.yml 暴露 use_kpm 输入项；选 "enabled (开启)"）

# 2) 本地已有 boot 备份，回滚路径已验证过：
su -c 'dd if=/dev/block/by-name/boot_a of=/sdcard/Download/boot_a-backup-$(date +%s).img bs=4M'

# 3) 刷 KPM=y 的 thin Image 试机（只看能否开机 + dmesg 有无新报错；不指望 kpm 可用）
#    预期：能正常开机；ksud kpm list 仍 os error 95（因为没 KP）
```
注意：thin 产物只用于验证「KPM=y 不破坏构建与启动」，成品仍需 ECS full LTO。

**实测结果（2026-12-30 22:4x，已完成，替代上面第 3 步的预期描述）**

刷的是 CI run `52752616858`（KPM=on + 全开 + `use_zram=false` + thin，官方
clang-r450784e/14.0.7 编译）的 artifact Image，magiskboot 重打包为 boot.img：

| 项 | 实测 |
|---|---|
| 开机 | ✅ 正常（这是 CI thin 产物**首次**在本机开机成功） |
| `uname -r` | `5.15.227-android13-8-g8b79ce9d4644`（标准 KMI 串，无自创后缀） |
| boot_a sha256 | `a00c2d9f9b3943b8f93d166f9d2d53463f2ee3c1b9d91763536f56c6dd50851f` |
| 源 Image sha256 | `af3d85309464b5a09a4b9ca103f61f885ab9fff1d3251ed8b4a81cf6453f7b35` |
| `id -Z` / `getenforce` | `u:r:ksu:s0` / `Enforcing`（证书认证正常，35198） |
| `lsmod` / 致命 dmesg | 419 模块 / `Unknown symbol\|disagrees\|panic` 计数 **0** |
| KPM=y 是否真编入 | ✅ 判别子：`kernel/extension/kpm.c` 中警告串 `"IO disabled: rebuild SukiSU with CONFIG_KPM=y"` 仅 CONFIG_KPM=n 时编译；新 Image 命中 **0**、旧 v3（KPM=off）命中 **1** |
| `ksud kpm list` | 仍 `os error 95`（EOPNOTSUPP），且 **dmesg 无 "IO disabled"** → 不是 KPM=n 那条分支 |

EOPNOTSUPP 的真实根因（读 `kernel/extension/kpm/kpm.c:24-48` 确认，非推断）：
SukiSU 的 KPM 是**到 KernelPatch 的桥**，不是内核自足功能 ——
`sukisu_kpm_bridge()` 先 `find_kernel_symbol_exact("__arm64_sys_truncate")`
（KP 劫持该 syscall 作超级调用入口），再要求 `fn(&regs) == SUKISU_KPM_ABI_VERSION(2)`；
本机无 KP（`/proc/kp_version`、`/proc/kp_flags`、`/dev/kp_supp` 全 absent），
该地址就是个真 truncate 处理函数，返回值≠2 → 在 `kpm.c:48` 返回 EOPNOTSUPP。
结论不变且已实测闭环：**KPM=y 安全可启动，但在纯 GKI KernelSU 流水线里 ioctl 永远 95；
要用 KPM 必须换 KernelPatch 引导链（另一条构建/刷入流程），不是开关问题。**
KPM=y 的成品取舍：默认仍 `KPM=0`（ECS）/ `use_kpm` 可选（CI），无 KP 前开着没有收益。

> 另记：本 CI artifact 的 **IKCFG 内嵌 config 与 `config/stock_defconfig` 符号差异 0 行**
> —— 伪装同样覆盖了 `/proc/config.gz` 之外的内嵌 config。所以**产物 Image 里解出的
> config 也不能当真实构建配置**（LTO 会被显示成 stock_defconfig 的口径），
> 真实参数以 ECS 侧 `.config` 留档和 CI 日志为准。
### 6.8 仓库/上游现状快照（2026-12-30 21:00 +08 实测）

| 项 | 实测值 |
|---|---|
| `3d5028/corot-kernel-proj` | `main` @ `236a87c`，34 提交，全量克隆，dirty=0，与 origin 一致 |
| `3d5028/GKI_KernelSU_SUSFS` | `dev` @ `fe69cc7f`，1549 提交，全量，dirty=0；vs `zzh20188/dev` **behind=0 / ahead=23**，merge-base=`52c4d421`(12-25) |
| `3d5028/SukiSU-Nova` | `main` @ `0c054442`，4210 提交，全量，dirty=0；vs `upstream/main` **behind=0 / ahead=8** |
| Nova fork 的 builtin / builtin-new / dev / weblate | 与上游**逐字节相同**（同 SHA），未改动 |
| zzh 上游分支全貌 | 20 个分支；活跃线只有 `dev`(52c4d421, 12-25)；`stable` 是陈旧线（tip 2025-06-11，独有 4 提交全是 `Update gki-kernel.yml`），无跟价值 |
| KernelSU 基座（CI 与 ECS 共同钉住） | `4bec532dd4`（builtin，11-16）；上游与 fork 该分支 tip 一致 |
| 今日 CI 冒烟 4 次 | `52745540100` fail（抓到 CI/ECS 源码分歧）→ `52746759880` fail（我的断言路径写错）→ **`52748135500` success（22m12s，KPM=off 全开）** → **`52752616858` success（KPM=on 全开）** |
| KPM=on 真生效证据 | 日志含 `KPM 功能: enabled (开启)`、`echo CONFIG_KPM=y >> DEFCONFIG`、KSU 侧 `-- KPM is enabled` |
| 12-29 旧冒烟 | `52519854750` success（本文档前述，已复核确实存在） |

### 6.9 内核版本串自创字段 `Ecstasy` 的追查与纠正（2026-12-30 实测）

设备当前 `uname -r` = `5.15.227-Ecstasy-v1.2`。追查该字段来源，结论：
**是本项目 v3 构建时在 ECS 上手工写进 `gki_defconfig` 的自创后缀，无出处、无功能作用。**

排除取证（本次全部重跑）：

| 查证对象 | 方法 | 结果 |
|---|---|---|
| 三仓工作区 | `grep -rni ecstasy ~/repos/`（绝对路径，跟随符号链接） | 仅命中本项目 2 处文档，代码/脚本 0 |
| 三仓 git 全历史 | `git log --all -S'Ecstasy'` / `--grep`（大小写不敏感） | 0 提交 |
| 上游 `zzh20188/dev`、`WildKernels/dev` | 各自 clone 后 grep | 0 |
| `build.yml` / `ci-thin-verify.yml` | `grep LOCALVERSION` | 只有 `inputs.version` → `CLEAN_VERSION` 的改写逻辑，无硬编码值 |
| 4 次 CI run 的 `inputs.version` | `gh api .../.inputs` | 均为空 → 非 CI 注入 |
| `one_shot_build.sh`（改前） | `grep -c CONFIG_LOCALVERSION` | 0：脚本从不写版本后缀 |
| `config/stock_defconfig` | 第 34 行 | `CONFIG_LOCALVERSION=""` |
| `~/.bash_history`、operit 记忆、`docs/tmp_ecs/`、`~/gki-fix` | grep | 0 |
| 各历史产物 `strings` | 提取 UTS 串 | v3 之前是 `5.15.227-android13-8-g8b79ce9d4644`；只有 v3 是 `-Ecstasy-v1.2` |

标准串的生成机制（读上游真源，非推断）：

- AOSP `android13-5.15-lts` 的 `gki_defconfig` **不含任何 `CONFIG_LOCALVERSION` 行**
  （实测 `grep -c LOCALVERSION` = 0），所以 `build.yml` 里那句 `sed CONFIG_LOCALVERSION`
  在 `version` 留空时是**无操作**；且 `init/Kconfig` 中 `config LOCALVERSION_AUTO` 是 `default y`。
- 上游 `scripts/setlocalversion`：先 `collect_files localversion*` + `${CONFIG_LOCALVERSION}${LOCALVERSION}`，
  再当 `CONFIG_LOCALVERSION_AUTO=y` 时追加 `scm_version`；`scm_version()` 开头
  `if test -e .scmversion; then cat .scmversion; return; fi`，否则在有 git 树时
  `printf -${android_release}-${kmi_generation}` 再接 `-g$(head|cut -c1-12)`。
- `android13` 取自 `build.config.constants` 的 `BRANCH`，`8` 取自 `build.config.common` 的
  `KMI_GENERATION=8`。CI 日志 run `52748135500` 第 9137 行实证产物为
  `Linux version 5.15.227-android13-8-g8b79ce9d4644`（源码 `REMOTE_BRANCH: 8b79ce9d46441da0…`）。

**为什么 ECS 之前生不出这个串**：`one_shot_build.sh` 用 tarball 解包（`+archive/<branch>.tar.gz`），
树内**没有 `.git`**，`git rev-parse --verify HEAD` 失败 → `scm_version` 返回空 → 只剩裸 `5.15.227`。
当时为了让版本串"有内容"，就直接手工塞了个花名后缀 —— 这一步不在任何可复现流程里，
违反"CI ↔ ECS 相互复现"的约定。

影响面（实测）：

1. 纯标识字段，无功能作用；不参与 `CONFIG_MODVERSIONS` 的符号 CRC 计算，改它不会重现 LZ4 那次 bootloop。
2. 本机 240 个 vendor `.ko` 的 vermagic 是 `5.15.180-android13-8-g95d07c485b77`，与本 kernels
   的 `5.15.227-*` 本就不同；419 个模块正常加载，`dmesg` 中 `version magic` /
   `disagrees about version` 各 0 条，`CONFIG_MODULE_FORCE_LOAD` 未开、也无
   `ignore_vermagic` 参数 —— 即该后缀对模块加载不起实际阻断作用。
3. 与伪装方向相反：stock/GKI 合法样式是 `5.15.227-android13-8-g<sha>`，
   `-Ecstasy-v1.2` 一眼是自编译内核，削弱 `stock_defconfig` 伪装的意义。

已实施的纠正：

| 改动 | 位置 |
|---|---|
| tarball 改为**按基线 SHA 取**（`+archive/${KERNEL_BASE_SHA}.tar.gz`），使 hash 与源码真实一致 | `one_shot_build.sh` `fetch_source` |
| 镜像回退时用 `git ls-remote` 取分支真实 tip 覆盖 `KERNEL_BASE_SHA`，不硬编码 | 同上 |
| 写入 `$K/.scmversion` = `-android13-8-g<sha12>`（上游正式入口），并置 `CONFIG_LOCALVERSION=""`、显式 `CONFIG_LOCALVERSION_AUTO=y`、清除残留 `localversion*` | `fix_build_cfg` |
| 新增 `KERNEL_BASE_SHA` / `KMI_GENERATION` / `ANDROID_RELEASE` 环境开关；同步基线时三者一起改 | 变量区 |
| 缓存树沿用 `$WORK/.kernel-base-sha` 记录，避免 hash 与实际源码不符 | `fetch_source` |
| preflight 断言 `.scmversion` 内容、`CONFIG_LOCALVERSION=""`、`AUTO=y`、无残留 `localversion*` | `preflight` |
| 产物硬校验：`strings Image` 提取 `5.15.227-android13-8-g[0-9a-f]{12}` 并与期望串比对，不符即 fail | `run_build` |
| `config-key.txt` 纳入 `CONFIG_LOCALVERSION`（排除 `LOCALVERSION_AUTO`）留痕 | `run_build` |

CI 侧**无需改动**：`ci-thin-verify.yml` 已是 `version: ""`，由 kleaf 从真实 git 树自动产出同格式串。

验证（离线，不占 ECS/不刷机）：

**复现前提**：CI 走 repo manifest 的分支 tip，ECS 走 `KERNEL_BASE_SHA` 固定值 —— 两者的
`-android13-8-` 格式恒同，但 `g<hash>` 段只在基线一致时相同。同步内核基线时，
把 `one_shot_build.sh` 的 `KERNEL_BASE_SHA` 改成 CI 当时 `REMOTE_BRANCH` 报出的 SHA
（两者不一致时版本串不同属正常，不是 bug）。

- 取上游真实 `scripts/setlocalversion` + 真实 AOSP `gki_defconfig`，用脚本中**实际代码段**跑端到端：
  产出后缀 `-android13-8-g8b79ce9d4644`，拼出 `5.15.227-android13-8-g8b79ce9d4644`
  与 CI 实测串**逐字符相等** → PASS。
- 负例（把 defconfig 改回 `CONFIG_LOCALVERSION="-Ecstasy-v1.2"` + `AUTO` 关闭 + 无 `.scmversion`）：
  三条 preflight 断言全部命中 → 防呆有效。
- 反例验证了 `CONFIG_LOCALVERSION_AUTO` 置 `n` 的危害：上游会走 `scm=$(scm_version --short)`
  再 `res="$res${scm:++}"`，非空 `.scmversion` 被替换成单个 `+`（实测输出 `"+"`），
  后缀直接丢失 —— 所以必须保持 `AUTO=y`。

未验证：改后 ECS 实际编译产物（需开 ECS）、以及刷机后 `uname -r`。设备当前仍跑
`5.15.227-Ecstasy-v1.2`，需重新编译并刷入才会变成标准串。

### 6.10 上游巡检（2026-12-30 23:0x +08 实测）与基线结论

| 上游 | 我们钉/同步的点 | 上游 tip（实测） | 落后? | 需要动? |
|---|---|---|---|---|
| AOSP `kernel/common` `android13-5.15-lts`（googlesource） | `8b79ce9d46441da0…`（= `KERNEL_BASE_SHA`） | **`8b79ce9d46441da0afd983e2c79886da5d8d0ae8`** | **0** | ❌ 基线就是当前 tip，版本串 hash 无需改 |
| kernel.org stable 5.15 线 | `SUBLEVEL=227` | 仅列 5.15.227 | 0 | ❌ |
| `zzh20188/GKI_KernelSU_SUSFS` `dev` | 同步至 merge-base `52c4d421`(12-25) | behind **0** / ahead 23 | 0 | ❌ 无新提交 |
| `WildKernels` dev | 仅作 `kernel_patches` 源 | 不做整仓同步（差异 2351 提交） | — | ❌ 维持现状 |
| `SukiSU-Nova/SukiSU-Nova` `main` | 同步至 `4d2be920`(12-19) | tip = **`4d2be920…`** | **0** | ❌ 上游自 12-19 无新提交 |
| Nova `builtin` / `builtin-new` / `dev` | 4bec532d / 5a3ec414 / 1439545f | 上游与 fork **同 SHA** | 0 | ❌ |
| Nova 最新 release | 自装 v3.0.1（fork 自建） | release `v3.0.0`(11-15) | — | ❌ 我们的更新 |
| `tiann/KernelSU`（谱系根） | 经 SukiSU 间接继承 | 12-30 有新 push：`069328106 manager: Miuix 0.9.5-rc08`；12-29 前一条 `a3958a6a5 kernel: Preserve original SELinux callbacks across hook rollback (#4141)` | 不直接追 | ⚠️ 记录：#4141 是内核侧 SELinux hook 回滚修复，若将来迁 `main` 线需关注；builtin 线不含此逻辑 |
| SUSFS `gki-android13-5.15` | 钉 `021f562e`(12-29，CI 实际所用) | tip = **`021f562e…`** | **0** | ❌ |
| BBG `vc-teahouse/Baseband-guard` main | CI 日志 `BBG version: 48d9fdea` | tip = **`48d9fdea643b…`** | **0** | ❌ |
| NoMount `maxsteeel/nomount` dev | 分支浮动（CI/ECS 都 `--depth 1 -b dev`） | tip = `cba19ac9…` | 浮动 | ⚠️ 不钉 SHA 意味着两次构建可能不同源；与 KMI 稳定性相关，建议后续钉（见下） |
| Re-Kernel `Sakion-Team/Re-Kernel` main | 分支浮动 | tip = `ac082961…` | 浮动 | ⚠️ 同上 |
| KernelPatch（KPM 桥接目标） | 不在本流水线 | `tiann/KernelPatch` **404**；社区线在 `bmax121/KernelPatch`（12-19 有 push） | — | ℹ️ 要用 KPM 才需要引入，见 §6.7 实测结论 |

**本次巡检要点**

1. **全线零落后**：内核基线、KSU 基座、SUSFS、BBG、GKI 剧本仓、Nova 上游全部与
   我们的钉点/同步点一致，**没有任何待合并的上游新提交**。距离上次同步动作没有新增量。
2. **两个浮动依赖是不一致隐患**（不是落后问题）：NoMount、Re-Kernel 按分支 tip 拉取。
   ECS 与 CI 若在不同日期跑，会拿到不同补丁内容 → KMI/行为可能漂移且难对账。
   修法与 uapi7 补丁同套路：`kernel_patches` 式固定 SHA + sha256 指纹断言（待办）。
3. **版本串 hash 自洽性再确认**：`one_shot_build.sh` 的默认 `KERNEL_BASE_SHA` 恰好等于
   googlesource 当前 tip，所以 ECS 默认产出的 `5.15.227-android13-8-g8b79ce9d4644`
   与今天 CI 实测产物、与 stage5 可启动包**三者同串**，互复现成立。
4. `SukiSU-Ultra/SukiSU_Ultra` org 已 404（谱系历史记录里的上游名失效）；
   现役上游是 `SukiSU-Nova/SukiSU-Nova`。§6 谱系表按此为准。
5. 备选线 `Baka-SU/BakaSU` 无变化（main `177b0144` 12-27 / dev `e2a78aaa` 12-29，与 §6.4 记录一致），
   不改变"BakaSU 仅作对照、不追"的结论。
6. Nova setup.sh 背后的私有站 `git.nya.shirkneko.top:20003` 本机探测 `http=000`（不可达/TLS 失败）。
   对 CI 无影响：`build.yml` 的「对齐 corot KernelSU 固定提交」步骤硬断言 `4bec532d + ksu_main.c + uapi 6`，
   setup.sh 无论克隆成功或静默回落都会被纠正（run 52748135500/52752616858 均通过该断言）。
7. 本轮 KPM=y 刷机验证同时交付了新事实：**CI thin 产物首次在本机开机成功**
   （此前所有可启动成品都出自 ECS；CI 产物此前从未上过机）。

### 6.11 刷机前 KMI CRC 门禁（2026-12-30 深夜建成，已回归验证）

动机：`CONFIG_MODVERSIONS=y` 下内核每个导出符号带 CRC，原厂模块加载时逐符号核对；
任一被引用的符号 CRC 漂移 → `disagrees about version of symbol X` → init 依赖的模块
起不来 → `Kernel panic - Attempted to kill init` → bootloop。lib/lz4 那两次就是
9 个 LZ4 符号漂移，当时靠人工拿 `Module.symvers` 对 AOSP ABIXML 才发现。
门禁把这件事变成刷机前的自动硬闸门。

**两个契约源，缺一不可（均实测）**

| 源 | 取得方式 | 符号数 | 覆盖 | 盲区 |
|---|---|---|---|---|
| vendor | 本机 `/vendor/lib/modules` 240 个原厂 `.ko` 的 ELF `__versions` 段（`struct modversion_info{u64 crc; char name[56]}`，RECL=64） | 3063 | 原厂 **ko** 真实期望的 CRC | 引用者是 built-in 时不在此列（LZ4 在此 0 命中） |
| official | AOSP `kernel/common` 的 `android/abi_gki_aarch64.xml`（ABIXML 14.7 MB）中每个 `<elf-symbol crc=.../>` | 8714 | **官方 GKI KMI 基线**，覆盖 built-in 使用者 | 与本机 vendor 定制符号无交集 |

两源互校：交集 1718 符号，期望 CRC 完全矛盾 **0** 个（一致率 100%）→ 两个独立来源互证。

**回归验证（拿已知两次真实结果当用例）**

| 用例 | 门禁输出 | 退出码 | 事实 |
|---|---|---|---|
| `~/corot-out/full/Module.symvers`（带 lz4 增强） | `[official] CRC不一致=9`，逐条列 `LZ4_compress_HC 期望=ddf86133 本次=927798f2` 等，与事故文档逐一吻合 | **1 / FAIL** | 刷了会 bootloop ✅ |
| `~/corot-out/v3/Module.symvers`（撤回后） | 两源 CRC 不一致 **0**，`module_layout: OK` | **0 / PASS** | 正常启动 ✅ |

**落地位置**

| 处 | 做法 |
|---|---|
| `GKI_KernelSU_SUSFS:scripts/ko_crc_gate.py` | `collect-vendor` / `collect-official` / `check` 三子命令，仅标准库 + `readelf` |
| `GKI_KernelSU_SUSFS:kmi_contract/{vendor_ko,official_gki}.txt` | 契约随仓分发（379 KB），重采集才变 |
| `corot-kernel-proj` 同名副本 | `build.yml` / `scripts/` / `kmi_contract/` 与 GKI 仓 diff=0 |
| `one_shot_build.sh` | `KMI_GATE=1`（默认开）：编译后自动比对，FAIL 即 `return 1` 不出产物；preflight 先检查三个门禁文件存在 |
| `build.yml` 第 50 步「KMI CRC 门禁」 | 编译内核之后；4 个候选 symvers 路径 + `find` 兜底；取不到 symvers 只 `::warning::`，不假通过 |

**由此得到的安全边界（后续做"功能全开"的判据）**

- `genksyms` 按**函数原型 + 其引用的类型定义**算 CRC，不看函数体。因此：
  - 只改函数**内部实现** → CRC 不变 → 零漂移 → 可刷
  - 改**导出函数签名**、或改被导出函数原型引用的**结构体布局**（如给 `task_struct` 加字段）
    → 大面积 CRC 变 → 门禁逐条点名 → 必须回退或同步重编 vendor
- Android vendor hook（`__tracepoint_android_rvh_*` / `_vh_*`）在本机契约里共 **78** 个，
  其中**调度直接相关 34 个**（`rvh_select_task_rq_fair`、`rvh_can_migrate_task`、
  `rvh_enqueue/dequeue_task_fair`、`rvh_try_to_wake_up`、`vh_scheduler_tick`、
  `rvh_newidle_balance`、`rvh_set_user_nice`、`vh_cgroup_set_task`、`pelt_rt_tp` 等）。
  这些 tracepoint 是 AOSP 原生已有符号（已实测存在于本机契约），按上文 genksyms 机制
  推断"用 vendor hook 写调度补丁不改原型 → 不漂 CRC"；**该推断尚未经一次实际 vendor
  hook 补丁构建验证**，落地时仍以门禁输出为准。
- 硬约束面量化：vendor∩official 交集内调度/任务类符号 **208** 个、仅 official 有 **426** 个
  —— 改动若触及，门禁立刻报出。
### 6.12 调度优化补丁全开冒烟（2026-12-31 实测）

用户决定：不做阶梯测试，先全开跑 GitHub thin，有问题再收敛。落地方式：

- 补丁随仓入库（`patches/sched/`，两仓各一份、diff=0），CI 与 ECS 同源、无外链依赖。
- `build.yml` 新增 workflow_call 输入 `use_sched`（boolean，默认 false）+ 步骤
  「应用调度优化补丁」（位于 Re-Kernel 之后、配置内核选项之前），`patch -p1 -F5` 依次应用
  三个补丁，并做落地断言（特征行 + 死变量复查）。
- `ci-thin-verify.yml` 新增同名 dispatch 输入（默认 true）并透传。

纳入的三个补丁（基线 8b79ce9d4644 上 dry-run 核验，来源 WildKernels/kernel_patches `common/`）：

| 补丁 | 触及文件 | dry-run | 备注 |
|---|---|---|---|
| `fair_5.15_53caecc2.patch` | kernel/sched/fair.c + sched-pelt.h | -F5 干净，14 hunk | 上游调度回溯簇 |
| `cpufreq_force_schedutil_5.15.patch` | drivers/cpufreq/cpufreq.c | 默认干净 | governor sysfs 重定向 |
| `rcu_unbound_5.15.patch` | kernel/rcu/tree.c | 默认干净 | rcu_gp/rcu_par_gp 加 WQ_UNBOUND |

共同点（实测）：EXPORT_SYMBOL 增删 = 0、`include/` 改动 = 0 —— CRC 风险面小，最终以 KMI 门禁为准。

排除项（实测，不是没试）：
- `fair_5.15.patch`（另一变体）：-F5 仍有 1 hunk 失败 → 不用。
- `schedutil_5.15*.patch` 三个变体：hunk#1 全部失败（要求删的 `saved_idle_calls` 段与我们的
  `sugov_cpu` 结构不符）→ 不用。
- `adjust_cpu_scan_order.patch`：与 fair 补丁同文件，互斥风险 → 暂不纳入。
- AOSP 5.15 树里不存在 `SCHED_CORE`/`GROUP_IDENTITY`/`BORE` 这些 Kconfig（实测 0 命中）；
  `SCHED_AUTOGROUP` 与 Android cgroup 管理冲突，不可开。

冒烟记录：
- run 52873800125：新步骤因循环变量漏写 `.patch` 后缀失败（工具层 bug，非内核问题）→ 修 `83545292`。
- run 52874527669：三个补丁全部落地成功，**编译失败于 fair.c:10076
  `unused variable 'sd' [-Werror]`** —— 上游补丁删掉了 `need_active_balance()` 里 `sd` 的全部使用
  但没删声明（该补丁面向的树没开 -Werror）。这是 thin 冒烟抓到的第一个真实内核级问题，
  正是“CI 全开”要检验的东西。修正：在补丁内新增 hunk 删除该声明（后续 hunk 新侧行号相应 -1），
  CI 步骤加死变量断言。本地以钉基线原文件重放：14/14 hunk 成功、函数内 `sd` 计数=0。
  提交 GKI `9195c259` / proj `582f2f4`。
- run **52875890606 = 全绿**（编译 success、KMI 门禁 **PASS**：vendor 3063 符号 CRC不一致=0、
  official 8714 CRC不一致=0；调度步骤「3/3 落地」，`kernel/sched` 相关 error/warning=0，
  .rej=0，产物 Image sha256 前缀 `c377a8b8384b0d3f`，版本串仍为标准
  `5.15.227-android13-8-g8b79ce9d4644`）。**调度补丁组合在 thin 下可编译、CRC 零漂移**——
  待办只剩上机验证（重点：governor 是否被重定向出 `sugov_ext`，见下）。

⚠️ 已知行为变更（设备现状实测过）：`cpufreq_force_schedutil` 只拦截 sysfs `scaling_governor`
写入路径，白名单 schedutil/performance/powersave。本机当前 governor 是 MTK 的 **`sugov_ext`**
（available: `sugov_ext conservative powersave performance schedutil`），任何向 `sugov_ext` 的
sysfs 切换都会被重定向到 `schedutil`。刷入后需实测 governor 现状与续航/温控表现，
不满意就把该补丁从 `use_sched` 组合拆成独立开关。

### 6.13 SukiSU-Nova `builtin-new` 分支状态（2026-12-31 实测）

结论：**builtin-new 不存在“跟上上游”这回事——它是被上游搁置的补特性分支，最后提交停在
11-16，已停滞 6 周**。需要它独有的东西只能自己 rebase/cherry-pick，不是等合并。

| 事实 | 实测值 |
|---|---|
| builtin-new tip | `5a3ec414`，日期 **2026-11-16**（与 builtin `4bec532d` 同日） |
| 上游 main tip | `4d2be920`（12-19），**领先 builtin-new 377 个提交** |
| builtin-new 独有提交 | **862 个**（merge-base `cf41f112`，10-18） |
| 上游全部分支 | builtin / builtin-new / dev / main / weblate，共 5 个 |
| 上游最后整体 push | 2026-12-19（main 线在动，builtin 两线没动） |
| fork 的 builtin-new | 与上游逐字节同 SHA（我们没动过它） |
| 我们的钉点 | CI 钉 builtin `4bec532d`；fork main = upstream/main + 本地 8 提交、落后 0 |

builtin-new 独有提交按前缀聚类以 `kernel/` 为主（451/862），最后几条 11-14~11-16，如
`sucompat: fix adb_root hooks`、`Add sus_path_uid_filter`。特性矩阵（逐树 grep 文件数，本轮修正
了上一轮 `\|` 在 ERE 里当字面竖线造成的假阴性）：

| 特性 | builtin | builtin-new | main |
|---|---|---|---|
| susfs\|SUSFS | 25 | 32 | 116（kernel 侧仅 4，manager/ksud 侧 84） |
| avc_spoof | 0 | 7 | 22 |
| uts_spoof | 0 | 1 | 4 |
| module_blacklist | 0 | 5 | 8 |

即 main 的 susfs 命中大头在**管理器侧**，kernel 侧反而 builtin-new 最全；换基座到 builtin-new
要重写我们的 uapi7/uid_policy 移植补丁（此前 dry-run 4 处冲突）。当前判断：**不动**，继续钉
builtin，若需要 builtin-new 独有 kernel 特性再按单补丁评估移植。
### 6.14 刷机后运行时全量验证 + A 层调优落地（2026-12-31 实测，boot bd792151）

刷机对象：CI thin 全开包（schedutil 强制 + RCU unbound + fair 补丁），boot_a sha256
`bd792151e826…2af13851`，slot _a，419 模块加载，KernelSU `u:r:ksu:s0`，Enforcing。

**补丁运行时判定**

| 项 | 证据 | 结论 |
|---|---|---|
| cpufreq_force_schedutil | 刷前三 policy=sugov_ext；刷后全 schedutil；判别测试 root 写 conservative → 读回 schedutil | **生效** |
| rcu_unbound | `kworker/u16:*-rcu_gp`（u=unbound pool）13 个 | **生效** |
| fair 补丁 | 14/14 hunk、CRC 零漂移、无 .rej；无运行时可观测指纹 | 代码在，**收益未证实** |
| 温控共存 | 强制 schedutil 后 policy7 max 2850000→1900000 随温变、12 cooling device 正常 | 无副作用 |
| dmesg 致命 | `BUG:`/`Oops`/`panic`/`disagrees about version`/`Unknown symbol` 全 0 | 干净 |

**⚠ 测量自纠两条**
1. 上轮"致命计数 627"系大小写不敏感 grep 把 `debug:` 误配成 `BUG:`；敏感重测为 0。
2. **设备 `/proc/config.gz` 是伪装串**（坐实）：与仓库 `config/stock_defconfig` 的
   `CONFIG_*` 行 diff=0，且显示 `LTO_CLANG_FULL=y` 而 CI 日志是 thin。真值核对要用
   `/proc/kallsyms`（rekernel=30 / nomount=8 / baseband_guard=1 / susfs=31 符号在树）、
   `/proc/sys/*` 实读、`uname -v`、btf 存在性等旁证。**运行时诊断勿信 config.gz**。

**vermagic≠内核版也能加载的机制**（240 个 vendor ko 全为 5.15.180，内核 5.15.227）：
`kernel/module.c same_magic()` 在 `has_crcs`（=CONFIG_MODVERSIONS）时先跳过版本段再比
flags+arch，故版本串不参与比较；拦大版本迁移的不是 vermagic 而是 3063 个符号 CRC 契约。

**A 层调优（已落地 `/data/adb/modules/corot-tunable`，service.sh 立即+15s+60s 三次重施）**

| 项 | 值 | 依据 |
|---|---|---|
| tcp_congestion_control | bbr3 | vendor `networksetting.rc` early-init 写死 bic 盖掉内核默认；实测 137 连接跑 bbr3 |
| min_free_kbytes | 32768 | 默认 11584：6.6GB 固定持有暴压下 MemFree 塌到 17-77MB、allocstall 最高 9502、p_max 800ms、PSI 10.2；抬后同压 MemFree 201MB、回收计数≈0 |
| watermark_scale_factor | 80 | 同上；`persist.vendor.watermark_scale_factor` prop 钩子（init.rc:1566）实测可用，双保险 |

**MGLRU 决定性对照（bench7 同压）**：OFF direct=+13389 / allocstall+147；ON(0x3) **direct=0**
全走 kswapd、尾延迟 max 183<211ms、majfault 略高（224 vs 130，样本弱）。方向利好但 n=1，
冻结前补 2 轮。写 0x7 读回 0x3（bit2 该树不接受）。

**agent+btop 同时"崩溃"事件（11:05-11:08）**：内核无恙——pstore 是上次开机的尾巴
（`reboot … 'shell'`，panic 命中 0）、oom_kill=0、crash buffer 无 operit/btop；实为
我的暴压（8×6GB 持有 + 16 CPU 忙等）触发 AMS 回收：`am_kill app.operit adj50 SwipeUpClean`。
**教训：本机制造内存负载即可，禁止 CPU 忙等+满持有叠加；`pkill -f` 会误杀自身 shell(143)，
清进程必须按 PID。** 另发现与压测无关的背景负载：`com.xiaomi.xmsfkeeper` 自 09:38 起
每 10s 死一次（SecurityException bind XMPushService，dropbox 117+ 份），是 load 常态
15-18 的来源之一，待单独处置。

**运行时余项**：debugfs 未默认挂载（sched_features 类手段需临时挂载）；
`sched_pelt_multiplier=4` 不动；`bbr3` 在 available 列表确认 networking 特性在树。
### 6.15 MGLRU 复测否决 + B 层 config 判据（2026-12-31 实测）

**MGLRU 两轮复测（同压 6.6GB 固定持有，默认水位）方向翻转 → 否决编进默认：**

| 轮 | 组 | direct_scan | kswapd | allocstall | p_max |
|---|---|---|---|---|---|
| rep0 | OFF(0x0) | 0 | 0 | 0 | 352ms |
| rep0 | ON(0x3) | +4288 | +66986 | +11 | 231ms |
| rep1 | OFF(0x0) | +42713 | +59066 | +293 | 412ms |
| rep1 | ON(0x3) | +55755 | +103615 | +740 | 567ms |

上一轮"ON 后 direct=0"属运气样本；两轮合计 **ON 不比 OFF 好**（rep1 反而更差）。
结论：`CONFIG_LRU_GEN_ENABLED` **保持不编进**，运行时想试再手动 `echo 0x3`。已回滚 0x0000。
（同时说明：水位才是本机直接回收的主导变量，见 6.14 A 层数据。）

**B 层（重编相关）vendor ko 依赖扫描**（240 个 ko，python 原始字节提取）：

| 符号 | 命中 | 含义 |
|---|---|---|
| `__ubsan_handle_cfi_check_fail_abort` | 480 | CFI/UBSAN shim，**CFI+UBSAN 不能关**（证实旧结论） |
| `__cfi_check` / `__cfi_slowpath_diag` / `__cfi_jt_*` | 240/248/224/212 | 同上 |
| `__asan_*` | **0** | KASAN 其实无 ko 依赖；但 HW_TAGS 被 cmdline `arm64.nomte` 关闭，省不了什么 → **不动** |
| `btf_trace_*` | 26 | vendor ko 引用 tracepoint BTF → **DEBUG_INFO_BTF 不能关**（6MB 常驻是必须付的钱） |

BTF 旁证：`/sys/fs/bpf` 有 35 个 pin 项，BPF 在被实际使用。

**由此收敛：本轮无任何需要进内核 config 的未决项。**
- bbr3 / min_free / wsf 全部落在运行时模块 `corot-tunable`（内核改不动 vendor rc 的写入）；
- MGLRU 否决；CFI/UBSAN/BTF 必须保留；KASAN(HW_TAGS+nomte) 无收益；SCHEDSTATS/HZ 改动
  收益不可证明、且各有回归面 → 不搭车。
- 故"再来一次全量 thin"没有必要：**当前已刷的 bd792151 就是特性全开的 thin 定稿**，
  直接以同源码 + `CONFIG_LTO_CLANG_FULL=y` 上 ECS 出 full 定稿即可（省一次编译）。

**A 层持久化待验一项**：模块 service.sh 的开机时序（vendor 在 boot_completed 写 11584，
模块立即+15s+60s 三次重施压制）——需一次真重启验证，非编译成本。
### 6.16 xmsfkeeper 死亡循环处置（2026-12-31，重启验证前）

**根因链**：`com.xiaomi.xmsfkeeper`（MIUI 推送保活器）每 10s bind
`com.xiaomi.xmsf/.XMPushService` 被拒 → `SecurityException`（Intent `xflg=0x4`，MIUI 后台绑定限制）
→ 自杀 → AMS 复拉 → 循环。开机 2h 累计 735 次 `am_proc_died`、267 份 dropbox 崩溃。
排查确认：非模块所致（`/data/adb` 全搜无 xmsf 关联；`wps_netban.sh` 只封 WPS uid，无关）。
唯一循环源即 keeper（其余小米包死亡均为个位数、正常回收）。

**处置**：`pm disable-user --user 0 com.xiaomi.xmsfkeeper`（用户级禁用，可逆，
恢复：`pm enable com.xiaomi.xmsfkeeper`；xmsf 本体未动）。

**验证**（禁用后 7 分钟观察窗）：
- 最后一次 keeper 死亡 = 禁用瞬间 11:44:25，此后零新增
- 残留进程存活 6:46+（此前从不超过 10s）；重启后不复活即为最终确认
- dropbox 新增 1 份系 `com.xiaomi.aicr:cognitionService`（另一事件，全开机仅 2 次，不处置）

**顺带纠偏 load=17 归因**：keeper 非主力（只贡献周期性 JVM 冷启+日志/IO 噪音）。
`top` 实测主力：systemui ~103%、surfaceflinger ~86%、app.operit ~75%、system_server ~32%。
`kz`（termux_keepalive 的 epoll cgroup watcher，用户自建，勿动）：`/proc/1790/stat`
utime delta 实测 98 ticks/5s ≈ **2% CPU**，top 显示的 85.7% 是瞬时唤醒毛刺——不是忙等。

**再次自纠**：`pgrep -f xmsfkeeper` / `pkill -f brutal.py` 两次都匹配到调用方自身命令行，
分别导致 shell 被 137/143 自杀。**规则：模式串绝不与自身命令行文本重叠，杀进程按 PID。**

**真重启验证（12:33 重启，up 2min 与 6min 两次采样）**：A 层三项全部由模块开机自动落地
tcp=bbr3 / mf=32768 / wsf=80（prop=80 双保险）；mglru=0x0000、pelt=4、三 policy=schedutil
如设计；boot_a=bd792151e826 未变、419 模块、dmesg 致命 0、ping 0% 丢包；keeper 禁用持久
（disabled-list 在列、开机以来死亡 0 次、dropbox 冻结在 288 不再增长）。load 稳态回落中
（1/5/15=14.6/10.2/4.4，主力 systemui/sf/operit，非 keeper）。allocstall_normal=0（开机以来）。
注意：pgscan_direct 开机 6min 即 ~3.7M 为本机启动固有（上次开机同量级），水位健康度看
allocstall 而非 pgscan。

**→ 运行时检查全部通过，thin 定稿 = bd792151（无需再编 thin，无未决 config）。冻结待 ECS full。**
### 6.17 调度最优性盘点 + duck_detector 报告归因分类（2026-12-31）

**调度面终态**（依据：/proc/kallsyms、debugfs sched_features、构建侧 patch 集）
- 编译层已含：fair 修复回移（不改 feature 默认值，运行时特性列表=5.15 stock 集合）、
  cpufreq 强制 schedutil（sugov_ext 代码仍在树 kallsyms=780 符号，但不再被选中）、
  rcu unbound、PSI=y、NO_HZ_IDLE、PREEMPT、HZ=250。
- 树里**不存在**：WALT/group identity（walt_sym=0、gi_sym=0、无 /dev/stune）——GKI 5.15 无此项，
  MTK 厂商调度在 ko 里（vermagic 契约锁定，不可动）；SCHED_CORE（arm64 5.15 不支持）。
- 运行时已核：autogroup 文件不存在（GKI 未编）；rt_runtime=950000 stock；pelt_multiplier=4 保持。
- P1-2（sugov_ext rate_limit 对照）**作废**：governor 已钉 schedutil，sugov_ext 参数不再被使用。
- 结论：在不引入新回移（每引一个都要过 CRC 契约+刷机回归）的前提下，调度编译配置=当前可达最优。
  剩余已知候选均被数据否决或收益不可证：MGLRU（6.15 否决）、HZ1000（P2）、SCHEDSTATS（可运行时
  切换无需重编）。

**A 层三项与"编译时错误"的关系**：均**不是**编译错、被 KSU 打补丁遮掩——
- 内核 `CONFIG_DEFAULT_TCP_CONG="bbr3"` 已编对，是 vendor `networksetting.rc` 在 early-init
  用 bic 覆盖（cmdline/config 都赢不了 boot 后的 rc 写入，运行时模块是唯一正确层）。
- min_free/wsf 同理：vendor rc 在 boot_completed 写值，内核无对应 config 可控；
  governor 强制才是编译层的活，我们已放编译层。

**duck_detector（2026-12-31 12:51 扫描，v1310）5 DANGER + 2 WARNING 归因**：
| 卡片 | 归因 | 内核相关? |
|---|---|---|
| Dangerous Apps (HMA×5) | HMA 模块（PackageInstaller session 差分） | 否，用户态 |
| Mount critical | Zygisk/hybrid_mount 跨进程 mount 表差异 | 否，模块 |
| Native Root 1 信号 | ksud sulist 扫描的 procfs atime 副作用（FindSulist）；supercall ratio 2.54 为 KernelPatch 探针（本机无 KP，纯计时噪声级） | 否，KSU 用户态 |
| SELinux DirtySepolicy | avdSeqNo=8 策略重载（Zygisk/SUSFS 注入）；ksu 域/context 全部 INVALID 正确拒绝 | 否，模块 |
| TEE review | Play Integrity 相关，non-kernel | 否 |
| ADB enabled / usb.config=adb | 用户设置+property | 否 |
| **Kernel Check 卡本身：CLEAR**（uname 三源一致 g8b79ce9d4644、CVE-2024-43093 patched、kptr_restrict OK、cmdline 14 规则无命中） | — | **内核侧零红项** |

内核侧附带核清两事实：① tiann PR#3958（wrapped pty 引用平衡）10-31 已合并，早于 builtin 钉点
11-16，`kernel/infra/file_wrapper.c` 内含 get_file/fput 配对 → 该探针在我们的树上原理性不可阳；
② app seccomp 拦掉了 ksu_driver fd 探针（设备 seccomp 策略，非我们改动）。
### 6.18 load 14-18 的 R/D 拆解（2026-12-31，纯只读采样，无负载制造）

方法：/proc/*/task/*/stat 遍历，0.2s×27 快照求时间平均，对齐 loadavg 口径（kernel 的 load
= R+D 的指数衰减均值）。

**结论先行：本机 load 里约 12 是恒定内核线程占位，真实可运行压力只有 R≈2.7/8 核，是健康的。**

| 量 | 实测 |
|---|---|
| active(R+D) 时间平均 | **14.74**（对照 loadavg=15.08，吻合，口径验证通过） |
| D 平均 | **12.07**（5 次快照恒为整 12 个，零波动） |
| R 平均 | **2.67**（含采样 python3 自身 1.0；扣除后用户态 R≈1.7） |

**D=12 的成分（全部 ppid=2 内核线程、全部自开机累计 CPU 合计仅 0.8s）**：

| 线程 | 数量 | wchan | 本质 |
|---|---|---|---|
| `wdtk-0..7` | 8 | `kwdt_thread` | MTK 看门狗喂狗线程（每核一个），周期性 uninterruptible sleep |
| `hang_detect` | 1 | msleep | MTK 卡死检测 |
| `ccci_poll`/`ccci_spd` | 2 | msleep | MTK modem(IPC) 轮询 |
| `disp_echk` | 1 | msleep | 显示错误检查 |

这是 MTK vendor 内核线程用 `msleep`(TASK_UNINTERRUPTIBLE) 而非可冻结/中断等待的**固有
loadavg 通胀**，设计使然、零 CPU 代价、不可也不需要消除（除非改 vendor 线程实现）。
任何在 MTK 机上看到的 "load 底数≈12" 都应先扣掉这项再解读。

**对既有记录的修正**：6.14 里把 load 15-18 归因"背景负载来源之一 xmsfkeeper"不准确——
keeper 被掐后 load 只从 ~17 降到 ~15，降幅≈2，与 R 端吻合；底数 12 一直是内核线程。
systemui/sf/operit 是 CPU 时间大户（top 103%/86%/75%）但绝大多数时刻处于 S 态，
不贡献 loadavg。btop 显示的"负载高"同理是 CPU% 瞬时值，与 load 口径不同。

**方法沉淀**：以后看本机"真实负载" = loadavg − 12，或直接用 `nr_active − 12`
（active 探针脚本 `loadavg_probe.py`，只读、无负载，可复用）。
### 6.19 ECS full-LTO 定稿构建：流程验证 + 两个脚本 bug（2026-12-31）

（按约定不记录机型/磁盘等采购配置——随市场变；命令序列与坑见
`docs/ECS-FULL-LTO-2026-12-29.md`、`docs/ECS-PITFALLS-2026-12-30.md`。）

**流程验证结论**：`probe_env.sh → one_shot_build.sh preflight → LTO=full USE_SCHED=1 build`
三步链路在干净机器上可复现，preflight 全绿（KSU 正确钉回 4bec532、证书 711B/392b8056 写入 OK、
调度补丁 3/3 断言通过）。

**本轮修掉两个真 bug**：
1. `27f8350` 内核 tarball 只有 googlesource 单线——ECS 到 googlesource 不通（10s connect timeout），
   而原回退分支用"镜像分支 tip"会污染版本串 hash。改为回退到 **同固定 SHA** 的镜像 tarball
   （TapasKitchen codeload，实测 200），版本串 hash 保持 `8b79ce9d…` 与 thin 定稿完全一致。
2. `e91c0cf` shell 优先级 bug：`[ -d "$PS" ] || git_try … && PS=…` 解析为 `(a||b)&&c`，
   导致补丁目录**已存在**时反而把 PS 覆盖成不存在的路径 → `FATAL: 缺少 patches/sched`。
   改成显式 `if [ ! -d "$PS" ]`。这个 bug 只在"WS 已含 patches/sched"时触发（我们的 fork 里有），
   CI 不复现，属于 ECS 路径独有。

**运维坑两个（非脚本问题，记录以免重复踩）**：
- `pkill -f one_shot_build` 会把发起它的 ssh 远端 shell 一起带走（命令行含匹配串），
  表现为"命令无输出/后续启动没执行"。改用按构建树路径匹配的 `pk.sh`，且排除自身与 PPID。
- GitHub 侧偶发 `GnuTLS recv error (-110)`（TLS 抖动，同一 URL 重试即过）。ECS 已配
  `http.version HTTP/1.1` + lowSpeedLimit 提升韧性；fetch_url/git_try 本身有重试。

**重跑纪律**：feature 补丁段（BBG/BBRv3/NoMount）非幂等，中途 FATAL 后**必须清 common 树**
（tarball 有缓存，重解包 ~5s）再重跑，否则 `--forward` 撞已应用报错。
