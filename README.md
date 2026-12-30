> ## ⚠️ 重要声明（先读）
>
> - **仅支持 Redmi K60 Ultra（corot / 23078RKD5C / MT6985）**：本项目的内核、脚本、CI 参数与产物均为该机型专项，其它机型不要使用。
> - **只支持自定义 key**：内核侧只认本项目自签的自定义签名证书（711 B / `392b8056…b8c3`），并与**管理器 APK 的签名 key 同源绑定**（同 keystore 签出）。换成别的 key、或用官方/他人管理器，会出现管理器不被认证、功能异常。
> - **刷机属于高风险操作**：本项目**仅提供参考**与构建说明，**不构成任何“可以直接刷入设备”的授权**。是否刷机、刷什么、刷哪里，由你自行判断并自行承担后果（务必先备份当前 `boot_a/boot_b`，并有可回退的 fastboot 方案）。
> - 仓库内**不含任何凭证、私钥**；如需复现，请使用自己的 key 并自行承担对应风险。

# corot-kernel-proj — Redmi K60 Ultra (corot) 5.15 GKI

面向 **Redmi K60 Ultra / MT6985 / corot（23078RKD5C）** 的 Android 13-5.15 GKI 内核项目工程：一键云端部署、thin 级 LTO 验证 CI、复用脚本与踩坑记录。

- 设备：corot，HyperOS（Android 13 基座），slot `_a`，现跑内核 `5.15.227-android13-8-g8b79ce9d4644`（CI thin 全开 + KPM=y 首测包，KSU 35198 / uapi 7）
  - 历史注记：v3 曾带自创后缀 `-Ecstasy-v1.2`（在 ECS 上手工写进 `gki_defconfig`，无出处、无功能作用，且与 stock 伪装方向相反）。已从流程移除：`one_shot_build.sh` 改用上游正式入口 `.scmversion` 拼标准串，CI 侧 `version` 输入留空由 kleaf 自动产出同一格式，两边可互相复现；换机实测 `uname -r` 已是标准串（详见 docs/upstream-sync.md §6.9）。
- 源码基线：AOSP `kernel/common` 分支 `android13-5.15-lts`，固定 `SUBLEVEL=227`（`8b79ce9d`，2026-12-21）
- 编译器：**apt clang-18（回退 clang-14）**，已实测 thin/full LTO 均可编译且可启动；不再 clone 官方 clang（ECS 到 googlesource 不通 + LFS 巨慢，见 docs/ECS-PITFALLS-2026-12-30.md）
- 根方案：SukiSU-Nova `builtin` 分支（4bec532，2026-11-16）+ SUSFS，自签证书（711B / `392b8056…`）内置进 KernelSU 管理器签名表（内核据此认证管理器）；uapi 7 / 版本 35198 由 `kernel_patches/ksu-uapi7-uid-policy.patch` 手工对齐
- ⚠️ 已知功能缺口：`builtin` 无 avc_spoof(10003)/module_blacklist/uts_spoof/uid_policy（`builtin-new` 补前三个、`main` 全有但无 SUSFS）；候选升级路线见 docs/upstream-sync.md
- ⚠️ `zram/`（lz4 增强）已废弃：曾导致 9 个 KMI 符号 CRC 变化 → bootloop 两次，`one_shot_build.sh` 已撤，CI `use_zram` 已默认 false（见 docs/KMI-CRC-LZ4-BOOTLOOP-2026-12-30.md）
- 可选功能：BBG、Re-Kernel、NoMount、网络增强（BBRv3 + IPSet + Qdisc + WireGuard + CIFS）→ thin LTO

## 仓库布局

| 路径 | 作用 |
|---|---|
| （见下）**一键 CI：thin LTO 验证** | 位于 fork 仓库 `3d5028/GKI_KernelSU_SUSFS` 的 `.github/workflows/ci-thin-verify.yml`：本地 `uses: ./.github/workflows/build.yml` + `secrets: inherit`，直接复用已配好的 KEYSTORE 等 secret。跨仓库调用会 `startup_failure`（`secrets: inherit` 不允许 + build.yml 未声明 workflow_call secrets），故不放本仓库 |
| `scripts/ecs_bootstrap.sh` | 兼容入口，转调 `one_shot_build.sh`（旧版会 clone clang 并拉 LFS，已废弃） |
| `scripts/one_shot_build.sh` | 主入口：新 ECS 一键到编译 Image（官方+镜像双线，一遇错就报错）；工具链是 apt clang-14/18 |
| `scripts/probe_env.sh` | 在 ECS 实网探测可达源，写 `env.cache` 供 one_shot 优先使用 |
| `scripts/ladder_build.sh` | 本地阶梯编译 V0→V4（全部 thin） |
| `scripts/verify_artifacts.sh` | 产物校验（sha256、关键 config、版本串） |
| `scripts/ko_crc_gate.py` + `kmi_contract/` | **刷机前 KMI CRC 门禁**：拿本次 `Module.symvers` 比对 vendor ko `__versions` 与 AOSP 官方 KMI 双契约，漂移即判不可刷（已用 lz4 事故回归验证） |
| `docs/BUILD-RUNBOOK.md` | 编译手册（含踩坑与耗时） |
| `docs/DEPLOY-CHECKLIST.md` | 新 ECS 检查清单 |
| `docs/upstream-sync.md` | 上游同步与“何时该重编”的判断规则 |
| `docs/ladder-results.md` | V0~V4 实测记录（本次 ECS 跑的） |
| `docs/ECS-FULL-LTO-2026-12-29.md` | ECS 上 **LTO=full 全功能** 构建记录（googlesource 不可达时的镜像清单与 7 个硬点） |
| `docs/PERF-REPORT-2026-12-30.md` | **性能调研报告**（只读实测：sugov_ext/FPSGO/温控限频/MGLRU/KASAN-UBSAN 开销 + 不变砖前提的优先级） |
| `docs/CREDENTIALS.md` | GitHub 凭证管理 |
| `docs/tmp_ecs/` | 2026-12-29 ECS 部署现场导出的脚本与清单（只读存档） |

下游 fork（构建剧本所在）：`3d5028/GKI_KernelSU_SUSFS`，分支 `dev`，含 `build.yml`、`config/stock_defconfig`、`zram/`。

## 快速开始：云端 CI（thin LTO 冒烟测试）

> **CI 定位**：GitHub 政策通常不允许用免费托管算力做完整内核量产编译，因此本 CI 只跑
> **LTO=thin 冒烟测试**——验证基线可编译、脚本与上游合并后不破坏构建、产物能正常驱动设备。
> **full LTO 成品一律在 ECS 云服务器编译**（`ld.lld` 峰值 RSS ~21.5 GB，hosted runner 内存/时长都不够）。

> 注：CI 在 fork 仓库里（它已有 KEYSTORE 等 secrets）：
> https://github.com/3d5028/GKI_KernelSU_SUSFS → Actions → **corot thin-LTO verify**

```bash
# 网页：Actions -> "corot thin-LTO verify" -> Run workflow
# 或 gh CLI：
gh workflow run ci-thin-verify.yml --repo 3d5028/GKI_KernelSU_SUSFS \
  -f sub_level=227 -f os_patch_level=lts
```

CI 默认（2026-12-30 调整）：`android13 / 5.15 / 227 / lts`、**LTO 固定 thin**、SukiSU + SUSFS、KPM 禁用；
BBG / 网络增强 / Re-Kernel / NoMount / CVE-2026-43499 修复链**默认全开**——除实测会
导致 corot 启动失败的 `use_zram` 外不再关功能（KPM 无致启动失败证据，见下；droidspaces 非需求）。
关它们省不了多少算力，开着反而能在 CI 阶段暴露回归。
> CI 与 ECS 的步骤对齐矩阵、thin 互复现口径见 `docs/upstream-sync.md` 第 6 节。
已实测：2026-12-29 run 52519854750 在 hosted runner 上进入「编译内核」步骤。
> ⚠️ 全开新默认（含 Re-Kernel + NoMount + CVE 链）+ 新增 uapi 7 步骤尚未在 CI 跑过，
> 首次请以默认参数触发一次 thin 冒烟确认通过，再作为上游合并的回归基线。

## 快速开始：ECS 自建机

```bash
scp -r scripts root@<ecs>:/root/build-scripts/
ssh root@<ecs> 'bash /root/build-scripts/one_shot_build.sh'
# LTO=full: ssh root@<ecs> 'LTO=full bash /root/build-scripts/one_shot_build.sh'
ssh root@<ecs> 'bash /root/build-scripts/ladder_build.sh preflight'
ssh root@<ecs> 'nohup bash /root/build-scripts/ladder_build.sh > /root/build/ladder/run.out 2>&1 &'
```

详见 `docs/BUILD-RUNBOOK.md`。

## 红线

- 刷机前必须备份**当前** `boot_a/boot_b`；不要用 OTA 原版当回滚。
- 不动 `/sdcard` 大文件（见工作区 AGENTS.md 存储红线）。
- KPM 默认 `# CONFIG_KPM is not set`（builtin 分支 Kconfig 默认值）。
  早先写的「开 KPM 会 bootloop」是我未经实测的错误说法，已纠正：KPM=y 不新增启动期代码路径，
  只是本机无 KernelPatch 时仍不可用（ioctl `EOPNOTSUPP`），取证见 docs/upstream-sync.md §6.6。
  成品线保守起见仍关，CI 冒烟则默认开启以验证构建/启动。
- 只做 thin LTO；full LTO 单独一发、可放弃。
