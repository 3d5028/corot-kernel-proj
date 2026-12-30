# 新 ECS 一键部署清单

> 目标：一台空白 Ubuntu 22.04/24.04 ECS → 可 `ladder_build.sh` 跑 V0→V4。
> 全程用 `scripts/ecs_bootstrap.sh`，本文件是它的验收对照表。

## 顺序

```bash
# 0) 从本机传脚本
scp -r scripts root@<ECS_IP>:/root/build-scripts/
ssh root@<ECS_IP>

# 1) 环境 + 依赖 + 源码 + 工具链 + KSU/SUSFS
bash /root/build-scripts/probe_env.sh     # 先探针：ECS 实网测各源可达性
bash /root/build-scripts/one_shot_build.sh preflight

# 2) 预检
bash /root/build-scripts/ladder_build.sh preflight

# 3) 阶梯（后台，避免 SSH 断）
nohup setsid bash /root/build-scripts/ladder_build.sh > /root/build/ladder/run.out 2>&1 < /dev/null &
```

## 验收对照

| 项 | 命令 | 期望 |
|---|---|---|
| 内核源码版本 | `grep '^SUBLEVEL' /root/build/android13-5.15-227/common/Makefile` | `SUBLEVEL = 227` |
| 编译器 | `clang --version` | apt clang-18（无则 clang-14），不做版本号硬校验 |
| 工具链链接 | `ls -l /root/build/android13-5.15-227/prebuilts/clang/host/linux-x86/clang-r450784e` | 指向 apt clang 目录（如 `/usr/lib/llvm-18`） |
| DNS/网络 | `curl -sI https://codeload.github.com` / `git ls-remote` | 200/正常（**注意 raw.githubusercontent 曾 reset**） |
| KernelSU | `git -C /root/build/android13-5.15-227/KernelSU branch --show-current` | `builtin` |
| 写入签名证书 | `grep -rn aligned-manager /root/build/android13-5.15-227/KernelSU/kernel/` | 有 1 处（711/392b…） |
| KPM | `grep KPM .../out/android13-5.15/common/.config` | 默认 `KPM=0` → `# CONFIG_KPM is not set`；`KPM=1` 时为 `CONFIG_KPM=y`（无 KernelPatch 仍不可用，不影响启动） |
| 磁盘 | `df -h /` | ≥ 80G 空闲 |
| 内存 | `free -h` | ≥ 16G（-j8 建议 32G） |

## 释放前的收尾（按时间计费）

- 产物在 `/root/build/ladder/V*/{Image,Image.gz,Image.lz4,SHA256SUMS.txt,config-key.txt}`；把它们下载到本地后再释放实例。
- 释放前**不要**在 ECS 上留长任务；`pgrep -af 'build/build.sh|ladder_build'` 应空。
- 云盘/快照另行计费，停止实例 != 免费。

## 常见返回码/耗时

| 阶段 | 耗时（8核） | 参考日志 |
|---|---|---|
| apt + 源码 tarball | 5–10 min | `/root/build/logs/{apt,bootstrap}.log` |
| clang 稀疏克隆 + LFS 大文件 | 10–40 min（看 GitHub 带宽） | `/root/build/logs/clang.log` |
| V0 单版 | 9–12 min | `/root/build/ladder/V0-*/build.log` |
| V0→V4 全部 | ~50–60 min | `/root/build/ladder/ladder.log` |
