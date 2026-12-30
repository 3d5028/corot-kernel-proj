# 凭证管理（GitHub Credentials）

> 原则：**仓库是 public 的，任何凭证都不进 git**。凭证只放三类地方：①GitHub Actions Secrets ②你本机 `~/.config/gh` 或环境变量 ③临时 ECS 的 root-only 文件。

## 1. 现在 credential 在哪

| 位置 | 内容 | 作用 | 处置建议 |
|---|---|---|---|
| 本机（Termux）`~/.config/gh/hosts.yml` | `gh` 的 OAuth token，账号 `3d5028`，scope `gist, read:org, repo, workflow` | `gh` CLI 建仓/推文件/触发 workflow | **不要复制到仓库或 ECS**；换机时 `gh auth login` 重新登录 |
| GitHub `3d5028/GKI_KernelSU_SUSFS` → Actions Secrets | `KEYSTORE` / `KEYSTORE_PASSWORD` / `KEY_ALIAS` / `KEY_PASSWORD` | CI 里给管理器 APK 签名（同编对齐） | 保持；**新仓库 `corot-kernel-proj` 也要建同名 4 个 secret**，否则 SukiSU 写入步骤会失败 |
| 临时 ECS `/root/cert.der` | 自签证书 der（711B，`392b8056…`） | 内核写入管理器认证证书 | **可公开**（它只是公钥证书，不含私钥）；不敏感 |
| 临时 ECS `/root/keystore*`（如有） | 私钥 | 签名 | **禁止复制进仓库/共享目录**；释放 ECS 前删除或先确认已不再需要 |

## 2. 你要做的：给新仓库补 3+1 个 secret

```bash
gh secret set KEYSTORE           --repo 3d5028/corot-kernel-proj < keystore.b64
gh secret set KEYSTORE_PASSWORD  --repo 3d5028/corot-kernel-proj
gh secret set KEY_ALIAS          --repo 3d5028/corot-kernel-proj
gh secret set KEY_PASSWORD       --repo 3d5028/corot-kernel-proj
```

> 来源：`3d5028/SukiSU-Nova` 那边已有同名 secret；如你手上没备份，去 Actions 里看不到 secret 明文，只能重新生成一份 keystore 再**同步改**内核里写入的证书（否则管理器不被认证）。所以：**keystore 原件请线下留一份**（1Password/U盘），别只存 GitHub。

## 3. 给 CI 的权限（最小化）

- 触发 CI 不需要 token 进仓库；你在网页点 Run workflow 即可。
- `gh workflow run` 只需你本机已登录的 `gh`（`repo` + `workflow` 两个 scope 足够；当前 token 就是这个范围）。
- 如果以后让 CI 自己 push tag/release：在 workflow 里用内置 `${{ github.token }}`（已带 `contents: write`），**不要**把个人 PAT 写进 workflow。
- 若确实要用 PAT（fine-grained）：只给「Actions: read/write」+「Contents: read」+「Metadata: read」，到期日 ≤90 天，且只对这两个仓库生效。

## 4. 禁止做法（血泪）

- ❌ 把 token 写进 `.yml`、`README`、`scripts/*.sh`、`docs/*`、commit message。
- ❌ 把 `~/.config/gh/hosts.yml`、`~/.netrc`、`~/.ssh/id_*` 上传到共享目录（`/sdcard` 会同步）。
- ❌ 在 ECS 上留 `~/.gh-token` 明文后忘记删。
- ✅ 用：`GH_TOKEN=$(gh auth token) ssh ...` 只在单条命令里用；或 `gh auth login` 走 device flow（不落盘于仓库）。

## 5. 撤销/轮换

```bash
# 查看当前 token 权限与状态
gh auth status
# 重新登（轮换）
gh auth logout -h github.com && gh auth login
# 若怀疑泄露：GitHub → Settings → Developer settings → Personal access tokens / OAuth Apps 吊销
```

**泄露应急**：吊销 token → `gh auth login` 重登 → 若 keystore 泄了，重新生成 keystore、重编内核（写入签名证书改新值）并重新分发管理器 APK（版本码不动则覆盖安装需同签，所以这是**最坏情况**才做）。
