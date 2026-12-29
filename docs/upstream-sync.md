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
# 3) 按 scripts/ladder_build.sh 重放本地补丁：stock 伪装 → KSU/SUSFS → 证书烘焙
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
