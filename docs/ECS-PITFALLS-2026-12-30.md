# 真机踩坑：Ubuntu 24.04 全新 ECS 上跑 5.15.227 GKI 一键编译

> 2026-12-30，阿里云 ECS ecs.r9i.2xlarge（8 vCPU / 64 GiB / Ubuntu 24.04.5），
> 系统盘 20G + 数据盘 120G。下面每条都是**实测踩到**的，带「症状 → 根因 → 修法」。

## 0. 挂盘（系统盘不够）

系统盘 20G（DC5 12% 已用，剩 17G）→ 不够编译（需 ≥80G）。数据盘 120G 是裸盘，**未 mkfs、未挂载**。

```bash
mkfs.ext4 -F -L build /dev/nvme0n1
mkdir -p /root/build && mount /dev/nvme0n1 /root/build
echo "/dev/nvme0n1 /root/build ext4 defaults,nofail 0 2" >> /etc/fstab
df -h /root/build   # 118G / 112G 可用
```

## 1. 探针误判 codeload 不可达

**症状**：`KERNEL_TARBALL 官方 [000] 000 0 0  镜像 [000] 000 0 0` → 「两条都不可达」，但 `curl -I codeload...` 是 200。

**根因**：旧探针用 `curl -r 0-262143`（Range）测速；**codeload 不支持 Range**，带 `-r` 会整包下载 128MB，20s 超时 → 判死。

**修法**：先 `HEAD`（`curl -I`）取状态码判可达；只有响应含 `Accept-Ranges: bytes` 才测 256KB 速率。见 `scripts/probe_env.sh` `probe_one()`。

## 2. Ubuntu 24.04 的 clang-18 没有 `/usr/bin/clang`

**症状**：`FATAL: 缺少宿主工具: clang`（apt 装好了 clang-18）。

**根因**：24.04 的 clang-18 只建带版本号的 `clang-18`/`clang++-18`，没有无版本号的 `/usr/bin/clang`；内核 build.sh 认 `clang`。

**修法**：`apt_install` 末尾补软链（`set -e` 下 `ls` 找不到 `-14` 会 rc=2，必须 `|| true`）：

```bash
path=$(ls /usr/bin/$c-18 /usr/bin/$c-14 2>/dev/null | head -1 || true)
[ -n "$path" ] && ln -sfn "$path" "/usr/local/bin/$c"
```

## 3. apply.sh 没有可执行位

**症状**：`FATAL: 缺少 .../scripts/susfs_fixes/apply.sh`，文件明明在（23422 B）。
**根因**：clone 出来是 `-rw-r--r--`，脚本用 `[ -x ]` 判断。
**修法**：改 `[ -f ]`（调用处本来就是 `bash apply.sh`）。

## 4. 缺 pahole（dwarves）→ BTF 生成必挂

**症状**（跑到最后一步才炸，白等 10 分钟）：
```
BTF: .tmp_vmlinux.btf: pahole (pahole) is not available
Failed to generate BTF for vmlinux
```
**修法**：apt 列表加 `dwarves`；宿主工具检查加 `pahole`。

## 5. 缺 lz4 → Image.lz4 生成失败

**症状**：`LZ4 arch/arm64/boot/Image.lz4` / `/bin/sh: 1: lz4: not found` / Error 127。
**修法**：apt 列表加 `lz4`。

> 教训：`pahole`/`lz4` 都是**最后一步才炸**的缺失，一次对齐 CI 的完整依赖。

## 6. drivers/Makefile 里 `+= kernelsu` 少斜杠 → llvm-ar 认成文件

**症状**：
```
  AR      drivers/built-in.a
llvm-ar: error: .../common/drivers/kernelsu: Is a directory
make[1]: *** [scripts/Makefile.build:446: drivers/built-in.a] Error 1
```
**根因**：`obj-$(CONFIG_KSU) += kernelsu` 缺末尾 `/`，kbuild 当目标文件去 ar。
**修法**：写 `kernelsu/`；判重也要改 `grep -q 'kernelsu/'`，并 sed 修掉已写进去的旧行。

## 7. BBRv3 补丁不能重跑

**症状**（第二次 preflight）：
```
Reversed (or previously applied) patch detected!  Assume -R? [n]
12 out of 12 hunks ignored -- saving rejects to file net/ipv4/tcp_input.c.rej
FATAL: BBRv3 补丁应用失败
```
**根因**：第一次已把补丁打进 `$K`（永久落盘），第二次就是「已应用」。
**修法**：先 `grep -q 'config TCP_CONG_BBR3' net/ipv4/Kconfig`，在树里就跳过；打完 `find "$K" -name '*.rej' -delete`。

## 8. cert.der 不存在 → 静默跳过写签名证书

**症状**：`WARN: /root/build/cert.der 不存在，跳过写入签名证书（自签管理器不会被内核认证）`
**根因**：自签证书（711 B / sha256 `392b805610fa6e25aee8c98d30a27ab16d70b63d9afcc840ac2a7e6fa678b8c3`）**故意不进仓库**，只在 GitHub Actions `secrets.KEYSTORE`。
**修法**：新增 `.github/workflows/export-manager-cert.yml`（workflow_dispatch），用 `keytool -exportcert` 导出**公钥证书**（不含私钥，可公开）并上传 artifact；下载后核对 711 B / sha 一致，`scp` 到 `/root/build/cert.der`。

## 9. build.sh 用得到 `soong_zip`，但 PATH 里没有

**症状**（Image 已生成之后才报，最后打包阶段）：
```
 Generating test_mappings.zip
build/build.sh: line 916: soong_zip: command not found
```
**根因**：`soong_zip` 在 `prebuilts/build-tools/linux-x86/bin/`（=`$WORK/kbt/linux-x86/bin`），build.sh 自己不加 PATH。
**修法**：`run_build` 里给子 shell 前缀 `PATH="$btbin:$PATH"`。

## 10. BBG / NoMount 的 setup.sh 每次 git pull

**症状**：`应用功能全开...` 卡 2 分钟以上；`feat.log` 出现
`fatal: unable to access 'https://github.com/maxsteeel/nomount/': Failed to connect to github.com port 443 after 134981 ms`
→ `FATAL: NoMount setup.sh 失败`。
**根因**：setup.sh 内部 `git pull`，ECS 到 github 443 偶发不通。
**修法**：已在树就跳过 setup.sh（`[ -e "$K/security/baseband-guard" ]` / `[ -L "$K/fs/nomount" ]`）。

## 11. 时间参考（8 vCPU）

| 阶段 | 耗时 |
|---|---|
| apt + probe + clone（源码 196MB） | ~4 min |
| 打补丁/写证书/配置 | ~1 min |
| thin LTO 编译 | ~12 min |
| **合计** | **~20 min** |

## 12. thin 产物实测（已成功）

```
Image      44194304  sha256 1d977e9943e61bdb38eb7a6cbe61cd4178bea76e6be34b8ca194f8ce7e4ac1b9
Image.gz   20000540  sha256 3c06435980bfb0c2129b352c434204883f58dc27ed0a87c9be14311844379d04
Image.lz4  23038652  sha256 25d50ee1aafc3de875568a43c7bb7148ea9fe9753bd0909f64649fa523308cf1
```
`out/android13-5.15/common/.config` 实测：`LTO_CLANG_THIN=y` `KSU=y` `KSU_SUSFS=y`
`BBG=y` `REKERNEL=y` `NOMOUNT=y` `TCP_CONG_BBR3=y` `DEFAULT_TCP_CONG="bbr3"`。

## 13. 完整命令序列（root）

```bash
scp -r scripts .github root@<ECS_IP>:/root/
WORK=/root/build bash /root/scripts/probe_env.sh                 # 探针→env.cache
WORK=/root/build bash /root/scripts/one_shot_build.sh preflight   # 预检
nohup setsid bash -c "WORK=/root/build LTO=full bash /root/scripts/one_shot_build.sh \
  > /root/build/out/build-full.out 2>&1" </dev/null >/dev/null 2>&1 &
```
产物：`/root/build/out/result/`（Image / gz / lz4 / vmlinux / config-key.txt / SHA256SUMS.txt）。

## 14. ABI 静态校验（刷机前）

`out/android13-5.15/dist/` 里有 `abi.xml`（14MB）、`abi_symbollist`、`abi_symbollist.report`。
`abi_symbollist.report` 的 KMI 差异必须为 0（否则 vendor 模块加载会 `Unknown symbol`）。
