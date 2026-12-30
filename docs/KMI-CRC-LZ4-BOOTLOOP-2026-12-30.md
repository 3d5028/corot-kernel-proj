# KMI 事故复盘：zram lz4 增强 → 9 个符号 CRC 不符 → bootloop（2026-12-30）

## 1. 现象

刷入 12-30 的 thin LTO 全功能内核后开机即 panic，两次。
`/sys/fs/pstore/console-ramoops-0`（11:43）实录：

```
[    1.682917] mifs: disagrees about version of symbol LZ4_compress_HC
[    1.682922] mifs: Unknown symbol LZ4_compress_HC (err -22)
[    1.682924] mifs: disagrees about version of symbol LZ4_compress_default
[    1.682927] mifs: disagrees about version of symbol LZ4_decompress_safe
[    1.691633] Kernel panic - not syncing: Attempted to kill init! exitcode=0x00007f00
          Tainted: G S W OE  5.15.227-Ecstasy-v1.2 #1   Hardware: MT6985
```
> 注：上面这行是崩溃现场 dmesg 原文，其中 `Ecstasy` 是当时内核的自创版本后缀（成因与处理见 docs/upstream-sync.md §6.9）；它与本次 bootloop 无关，根因是 `lib/lz4` 改动导致 9 个符号 CRC 不符。


`mifs` 是**编进内核的 built-in**（`/sys/module/mifs/uevent` 在、`/sys/kernel/btf/mifs` 在、
`scmversion g95d07c485b77`、全机找不到 `mifs.ko`），所以它加载时按 `CONFIG_MODVERSIONS`
逐符号核对 CRC。

## 2. 根因（已实测确证）

`scripts/one_shot_build.sh` 的「zram lz4 增强」步骤把上游 `lib/lz4/` 整目录覆盖：

```bash
cp -r "$WS/zram/lz4/." lib/lz4/          # LZ4 v1.10.0 + lz4armv8 (华为 NEON 汇编)
cp -r "$WS/zram/include/linux/." include/linux/
bash "$WS/zram/apply_lz4_neon.sh"        # 再把 crypto/lz4.c、fs/f2fs/compress.c 等改成调 LZ4_arm64_*
```

| | 上游 GKI `lib/lz4/`（tar 原件） | 覆盖后 |
|---|---|---|
| Makefile | `lz4_compress.o` `lz4hc_compress.o` `lz4_decompress.o` | `lz4.o lz4hc.o` + `lz4armv8/{lz4accel,lz4armv8}.o` |
| lz4.h | 2016 年 fork（无 `LZ4_VERSION_MAJOR`） | **LZ4 v1.10.0**（`LZ4_VERSION_MINOR 10`）|

`genksyms` 按**函数原型**算 CRC。换库改了 9 个 KMI 符号的类型签名：

```
LZ4_compress_HC            LZ4_decompress_safe
LZ4_compress_default       LZ4_decompress_safe_continue
LZ4_compress_fast          LZ4_decompress_safe_partial
LZ4_compress_fast_continue LZ4_loadDict
LZ4_setStreamDecode
```

官方基线与本次构建对比（8714 个 KMI 符号中**恰好这 9 个**错，其余 8705 个全对）：

| 符号 | `common/android/abi_gki_aarch64.xml` | 本地 `Module.symvers` |
|---|---|---|
| `LZ4_compress_HC` | `0xddf86133` | `0x927798f2` ❌ |
| `LZ4_compress_default` | `0x4f4d78c5` | `0x1f46eb66` ❌ |
| `LZ4_decompress_safe` | `0xc7c1107a` | `0xcaacb0bf` ❌ |
| `LZ4_decompress_safe_partial` | `0x15bed7a5` | `0x3daaefd8` ❌ |

→ `mifs` 报 `disagrees about version` → init 死 → panic。

> 后续处置（2026-12-30 深夜）：本节的人工比对已自动化为 `scripts/ko_crc_gate.py` +
> `kmi_contract/` 双契约门禁，接入 `one_shot_build.sh`（`KMI_GATE=1` 默认开）与
> `build.yml`「KMI CRC 门禁」步骤；对本文涉及的 `full` 构建实测报 FAIL/9 项、
> 对撤回后的 `v3` 报 PASS（详见 docs/upstream-sync.md §6.11）。

## 3. 为什么上次校验没拦住（教训）

- `abi_symbollist.report` 全量是 `UNKNOWN`，**它不带 CRC**；只看它“无 ADDED/REMOVED”得出
  “KMI 通过”的结论是错的。
- 真正的官方 CRC 基线在 **`common/android/abi_gki_aarch64.xml`**（`elf-symbol … crc='0x…'`），
  和 `out/.../common/Module.symvers` 一比就能出来。这个比对以后**每次刷机前必做**。
- 另一个坑：`/proc/config.gz` 是 `stock_defconfig` **伪装**的（项目文档早有记录），
  不能拿它判断真实的 LTO/MODVERSIONS 开关。

## 4. 收益实测 → 不值得保留（已据此撤销）

当前运行内核（12-29 版，同时含两套：`LZ4_arm64_decompress_safe` + `lz4k_init`/`lz4kd_*`）。
用 zram1 + 32MB `framework.jar` 实测，逐个 `comp_algorithm` 切换：

| 算法 | 压缩耗时 | 压缩后 | 压缩率 |
|---|---|---|---|
| lz4（含我们的 NEON） | 203 / 122 ms | 20,936,214 | 62.4% |
| lz4kd（原厂默认 ZRAM_DEF_COMP） | 139 ms | 21,035,567 | 62.7% |
| lz4k | 143 ms | 22,152,099 | 66.0% |
| lz4k_oplus | 142 ms | 21,466,952 | 64.0% |
| lz4hc | 520 ms | 19,653,709 | 58.6% |
| zstd | 592 ms | 14,731,304 | 43.9% |

解压（多轮，ms）：lz4 255/262/251 vs lz4kd 259/261/244 → **差异在噪声内，测不出优势**。

结论：压缩率打平、压缩更慢、解压无显著收益 → **撤销该增强**，恢复上游 `lib/lz4`。

## 5. 处置（本次已做）

1. `scripts/one_shot_build.sh` 的 zram lz4 步骤已删除。
2. ECS 树里被污染的 6 个文件从 `common-227.tar.gz` 恢复：
   `lib/lz4/{{Makefile,lz4_compress.c,lz4_decompress.c,lz4defs.h,lz4hc_compress.c}}`、
   `include/linux/lz4.h`、`crypto/lz4.c`、`crypto/lz4hc.c`、`fs/f2fs/compress.c`、`fs/incfs/data_mgmt.c`
   （`grep -rl LZ4_arm64` 已为空，`include/linux/lz4.h` 与 tar 字节级一致）。
3. 刷机前判据（硬）:**`abi_gki_aarch64.xml` vs `Module.symvers` 的 crc 必须 0 个 mismatch**。
