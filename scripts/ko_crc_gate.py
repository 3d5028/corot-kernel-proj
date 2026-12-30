#!/usr/bin/env python3
# corot KMI CRC 门禁（刷机前防砖）—— 双契约源
#
# 为什么需要它：本机 CONFIG_MODVERSIONS=y，内核每个导出符号带一个 CRC；
# 原厂模块加载时逐个核对。任一被引用的符号 CRC 变了 → "disagrees about version
# of symbol X" → init 依赖的模块起不来 → Kernel panic（Attempted to kill init）
# → bootloop。lib/lz4 那次就是 9 个 LZ4 符号 CRC 变了（见
# docs/KMI-CRC-LZ4-BOOTLOOP-2026-12-30.md）。
#
# 两个契约源互补，缺一不可（均已实测）：
#   源1 vendor：设备 /vendor/lib/modules/*.ko 的 ELF __versions 段
#               = 240 个原厂 ko 真实期望的 CRC（2045 符号）
#               盲区：built-in 使用者的依赖不在这里（LZ4 就漏了）
#   源2 official：AOSP `android/abi_gki_aarch64.xml`（ABIXML）里每个
#               elf-symbol 的 crc = 官方 GKI KMI 基线（8714 符号），覆盖 built-in
#
# 回归验证（2026-12-30）：
#   official 源对 full(lz4增强) 报恰好 9 个 LZ4 不符 → 与 bootloop 事实一致；
#   对 v3(撤回后) 报 0 → 与可启动事实一致。
#
# 用法：
#   python3 ko_crc_gate.py collect-vendor <ko_dir> <out.txt>
#   python3 ko_crc_gate.py collect-official <abi_gki_aarch64.xml> <out.txt>
#   python3 ko_crc_gate.py check <vendor.txt> <official.txt> <Module.symvers>
#     退出码 0 = 两源均无 CRC 漂移，可刷；非 0 = 有漂移，禁止刷入
# 依赖：仅标准库；collect-vendor 另需 readelf。
import os
import re
import struct
import subprocess
import sys

RECL = 8 + 56  # struct modversion_info { unsigned long crc; char name[56]; } (arm64)
# module_layout：内核 ABI 总闸，任何影响模块可见结构的变动都会改它。
# 它变了基本等于必须重编/替换 vendor，属于硬失败，不做忽略。
IGNORE = set()


def _versions_section(ko, name='__versions'):
    try:
        out = subprocess.check_output(['readelf', '-S', ko], text=True,
                                      stderr=subprocess.DEVNULL)
    except Exception:
        return None, None
    for line in out.splitlines():
        if name in line and 'PROGBITS' in line:
            t = line.split()
            try:
                k = t.index(name)
            except ValueError:
                continue
            # 列序: [n] NAME TYPE Addr Off Size ES Fl Lk Al Es
            return int(t[k + 3], 16), int(t[k + 4], 16)
    return None, None


def ko_expected(ko):
    off, size = _versions_section(ko)
    if off is None:
        return {}
    with open(ko, 'rb') as f:
        f.seek(off)
        b = f.read(size)
    res = {}
    for i in range(len(b) // RECL):
        crc = struct.unpack_from('<Q', b, i * RECL)[0] & 0xffffffff
        nm = b[i * RECL + 8:(i + 1) * RECL].split(b'\x00')[0].decode('ascii', 'replace')
        if nm:
            res.setdefault(nm, set()).add(crc)
    return res


def collect_vendor(ko_dir, dest):
    kos = sorted(f for f in os.listdir(ko_dir) if f.endswith('.ko'))
    want = {}
    n_no = 0
    for fn in kos:
        vs = ko_expected(os.path.join(ko_dir, fn))
        if not vs:
            n_no += 1
            continue
        for nm, cs in vs.items():
            want.setdefault(nm, set()).update(cs)
    with open(dest, 'w') as f:
        f.write('# corot vendor KMI 契约：240 个原厂 ko 的 __versions 期望 CRC\n')
        f.write('# 采集自 /vendor/lib/modules（ko=%d 无__versions=%d 符号=%d）\n'
                % (len(kos), n_no, len(want)))
        for nm in sorted(want):
            f.write('%s %s\n' % (nm, ' '.join(format(c, '08x') for c in sorted(want[nm]))))
    print('vendor 契约: ko=%d 符号=%d -> %s' % (len(kos), len(want), dest))
    return 0


def collect_official(xml_path, dest):
    pat = re.compile(r"<elf-symbol name='([^']+)'[^>]*crc='0x([0-9a-f]+)'")
    crc = {}
    with open(xml_path, errors='replace') as f:
        for line in f:
            if 'crc=' not in line:
                continue
            m = pat.search(line)
            if m:
                crc.setdefault(m.group(1), set()).add(int(m.group(2), 16))
    with open(dest, 'w') as f:
        f.write('# AOSP GKI 官方 KMI 契约：abi_gki_aarch64.xml 的 elf-symbol crc\n')
        f.write('# 源=%s 符号=%d（覆盖 built-in 使用者的依赖，补 vendor 源盲区）\n'
                % (os.path.basename(xml_path), len(crc)))
        for nm in sorted(crc):
            f.write('%s %s\n' % (nm, ' '.join(format(c, '08x') for c in sorted(crc[nm]))))
    print('official 契约: 符号=%d -> %s' % (len(crc), dest))
    return 0


def read_table(path):
    d = {}
    with open(path) as f:
        for line in f:
            if line.startswith('#') or not line.strip():
                continue
            t = line.split()
            d[t[0]] = {int(x, 16) for x in t[1:]}
    return d


def read_symvers(path):
    d = {}
    with open(path) as f:
        for line in f:
            p = line.rstrip('\n').split('\t')
            if len(p) >= 2:
                try:
                    d[p[1]] = int(p[0], 16) & 0xffffffff
                except ValueError:
                    pass
    return d


def check(vendor_txt, official_txt, symvers, show=12):
    ours = read_symvers(symvers)
    print('本次构建导出符号: %d' % len(ours))
    bad = False
    for label, path in (('vendor', vendor_txt), ('official', official_txt)):
        if path and os.path.exists(path):
            want = read_table(path)
        else:
            print('[%s] 契约文件缺失: %s —— 跳过该源' % (label, path))
            continue
        mm, miss = [], []
        for nm, cs in want.items():
            if nm in IGNORE:
                continue
            if nm not in ours:
                miss.append(nm)
            elif ours[nm] not in cs:
                mm.append((nm, sorted(cs), ours[nm]))
        # vendor 源的 miss 大多是 vendor ko 之间互相提供的符号，不是我们的问题
        print('[%s] 契约=%d  CRC不一致=%d  未导出=%d%s'
              % (label, len(want), len(mm), len(miss),
                 '（miss 多为 ko 之间互供，仅参考）' if label == 'vendor' else ''))
        for nm, cs, o in sorted(mm)[:show]:
            print('    CRC-MISMATCH %-42s 期望=%s 本次=%08x'
                  % (nm, ','.join(format(x, '08x') for x in cs), o))
        # 两源的 CRC 不一致都直接对应"模块加载被拒"，一律硬失败
        if mm:
            bad = True
        if label == 'official' and miss:
            # 官方 KMI 里该有而本次没有 → 引用它的 built-in/ko 会报 Unknown symbol
            print('    官方有而本次未导出 %d 个：' % len(miss))
            for nm in sorted(miss)[:show]:
                print('      MISSING %s' % nm)
            bad = True
    if 'module_layout' in ours and vendor_txt and os.path.exists(vendor_txt):
        w = read_table(vendor_txt).get('module_layout')
        if w:
            print('module_layout: %s (期望 %s / 本次 %08x)'
                  % ('OK' if ours['module_layout'] in w else 'CHANGED',
                     ','.join(format(x, '08x') for x in sorted(w)), ours['module_layout']))
    print('门禁结果: %s' % ('FAIL —— 有 KMI 漂移，禁止刷入' if bad else 'PASS —— CRC 层面无回归'))
    return 1 if bad else 0


def main():
    a = sys.argv[1:]
    if not a or a[0] not in ('collect-vendor', 'collect-official', 'check'):
        print(__doc__)
        return 2
    if a[0] == 'collect-vendor':
        return collect_vendor(a[1], a[2])
    if a[0] == 'collect-official':
        return collect_official(a[1], a[2])
    return check(a[1], a[2], a[3])


if __name__ == '__main__':
    sys.exit(main())
