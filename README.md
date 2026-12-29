# corot-kernel-proj — Redmi K60 Ultra (corot) 5.15 GKI

面向 **Redmi K60 Ultra / MT6985 / corot（23078RKD5C）** 的 Android 13-5.15 GKI 内核项目工程：一键云端部署、thin 级 LTO 验证 CI、复用脚本与踩坑记录。

- 设备：corot，HyperOS 3.0.x，slot `_a`，现跑内核 `5.15.227-android13-8-g8b79ce9d4644`
- 源码基线：AOSP `kernel/common` 分支 `android13-5.15-lts`，固定 `SUBLEVEL=227`（`8b79ce9d`，2026-12-21）
- 编译器：**官方 prebuilts clang-r450784e（14.0.7）**，不允许静默回落到系统 clang-18
- 根方案：SukiSU (builtin) + SUSFS v2.4.0，自签证书（711B / `392b8056…`）烘入 KernelSU
- 可选功能：BBG、Re-Kernel、NoMount、网络增强（BBRv3 + IPSet + Qdisc + WireGuard + CIFS）→ thin LTO

## 仓库布局

| 路径 | 作用 |
|---|---|
| （见下）**一键 CI：thin LTO 验证** | 位于 fork 仓库 `3d5028/GKI_KernelSU_SUSFS` 的 `.github/workflows/ci-thin-verify.yml`：本地 `uses: ./.github/workflows/build.yml` + `secrets: inherit`，直接复用已配好的 KEYSTORE 等 secret。跨仓库调用会 `startup_failure`（`secrets: inherit` 不允许 + build.yml 未声明 workflow_call secrets），故不放本仓库 |
| `scripts/ecs_bootstrap.sh` | 新 ECS 一键拉取部署（源码 + clang + 依赖 + 预检） |
| `scripts/ladder_build.sh` | 本地阶梯编译 V0→V4（全部 thin） |
| `scripts/verify_artifacts.sh` | 产物校验（sha256、关键 config、版本串） |
| `docs/BUILD-RUNBOOK.md` | 编译手册（含踩坑与耗时） |
| `docs/DEPLOY-CHECKLIST.md` | 新 ECS 检查清单 |
| `docs/upstream-sync.md` | 上游同步与“何时该重编”的判断规则 |
| `docs/ladder-results.md` | V0~V4 实测记录（本次 ECS 跑的） |
| `docs/CREDENTIALS.md` | GitHub 凭证管理 |
| `docs/tmp_ecs/` | 2026-12-29 ECS 部署现场导出的脚本与清单（只读存档） |

下游 fork（构建剧本所在）：`3d5028/GKI_KernelSU_SUSFS`，分支 `dev`，含 `build.yml`、`config/stock_defconfig`、`zram/`。

## 快速开始：云端 CI（thin LTO 验证）

> 注：CI 在 fork 仓库里（它已有 KEYSTORE 等 secrets）：
> https://github.com/3d5028/GKI_KernelSU_SUSFS → Actions → **corot thin-LTO verify**

```bash
# 网页：Actions -> "corot thin-LTO verify" -> Run workflow
# 或 gh CLI：
gh workflow run ci-thin-verify.yml --repo 3d5028/GKI_KernelSU_SUSFS \
  -f sub_level=227 -f os_patch_level=lts
```

CI 默认：`android13 / 5.15 / 227 / lts`、thin LTO、SukiSU、KPM 禁用；BBG/网络/ReKernel/NoMount 四开关默认 false（纯基线）。
实测：2026-12-29 run 52519854750 已进入「编译内核」步骤（hosted runner）——默认参数确实能跑。

## 快速开始：ECS 自建机

```bash
scp -r scripts root@<ecs>:/root/build-scripts/
ssh root@<ecs> 'bash /root/build-scripts/ecs_bootstrap.sh'
ssh root@<ecs> 'bash /root/build-scripts/ladder_build.sh preflight'
ssh root@<ecs> 'nohup bash /root/build-scripts/ladder_build.sh > /root/build/ladder/run.out 2>&1 &'
```

详见 `docs/BUILD-RUNBOOK.md`。

## 红线

- 刷机前必须备份**当前** `boot_a/boot_b`；不要用 OTA 原版当回滚。
- 不动 `/sdcard` 大文件（见工作区 AGENTS.md 存储红线）。
- KPM 一律 `# CONFIG_KPM is not set`，特批才试。
- 只做 thin LTO；full LTO 单独一发、可放弃。
