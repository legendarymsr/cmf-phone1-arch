#!/usr/bin/env python3
"""vendor_boot v3/v4: extract or replace the vendor ramdisk, keeping the dtb, cmdline,
load addresses and ramdisk table exactly as they were.

  vbtool.py info    <vendor_boot.img>
  vbtool.py extract <vendor_boot.img> <out ramdisk>
  vbtool.py replace <vendor_boot.img> <new ramdisk> <out vendor_boot.img>

Layout (AOSP bootimg.h): header (header_size bytes, padded to page_size) | vendor ramdisk
(vendor_ramdisk_size, padded) | dtb (dtb_size, padded) | ramdisk table | bootconfig.
Only images with a single ramdisk table entry (or none, v3) are accepted.
"""
import struct
import sys

def align(v, a):
    return (v + a - 1) // a * a

def parse(d):
    if d[:8] != b"VNDRBOOT":
        sys.exit("no VNDRBOOT magic")
    ver, page, _ka, _ra, rd_size = struct.unpack_from("<5I", d, 8)
    if ver not in (3, 4):
        sys.exit(f"vendor_boot header version {ver}, expected 3 or 4")
    if page == 0 or page & (page - 1):
        sys.exit(f"bad page size {page}")
    hdr_size, dtb_size = struct.unpack_from("<II", d, 2096)
    if ver == 4:
        tbl_size, tbl_num, tbl_esz, bootconfig = struct.unpack_from("<IIII", d, 2112)
    else:
        tbl_size = tbl_num = tbl_esz = bootconfig = 0
    rd_off = align(hdr_size, page)
    dtb_off = rd_off + align(rd_size, page)
    tbl_off = dtb_off + align(dtb_size, page)
    bc_off = tbl_off + align(tbl_size, page)
    end = bc_off + align(bootconfig, page)
    if dtb_off + dtb_size > len(d):
        sys.exit("dtb out of range")
    if tbl_num > 1:
        sys.exit(f"{tbl_num} vendor ramdisk fragments; only a single ramdisk is supported")
    dtb = d[dtb_off:dtb_off + dtb_size]
    if dtb[:4] not in (b"\xd0\x0d\xfe\xed", b"\xd7\xb7\xab\x1e"):
        sys.exit("data at the dtb offset is not a device tree")
    return dict(ver=ver, page=page, rd_size=rd_size, hdr_size=hdr_size, dtb_size=dtb_size,
                rd_off=rd_off, dtb_off=dtb_off, tbl_off=tbl_off, tbl_size=tbl_size,
                tbl_num=tbl_num, tbl_esz=tbl_esz, bc_off=bc_off, bootconfig=bootconfig, end=end)

def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    cmd, src = sys.argv[1], sys.argv[2]
    d = open(src, "rb").read()
    h = parse(d)
    rd = d[h["rd_off"]:h["rd_off"] + h["rd_size"]]
    if cmd == "info":
        cmdline = d[28:28 + 2048].split(b"\0")[0].decode(errors="replace")
        print(f"header v{h['ver']} page {h['page']} header_size {h['hdr_size']} ramdisk {h['rd_size']} "
              f"dtb {h['dtb_size']} table {h['tbl_size']} ({h['tbl_num']} entries) bootconfig {h['bootconfig']} "
              f"image {len(d)} ramdisk magic {rd[:4].hex()}")
        print(f"cmdline:{cmdline}")
    elif cmd == "extract":
        open(sys.argv[3], "wb").write(rd)
    elif cmd == "replace":
        new = open(sys.argv[3], "rb").read()
        page = h["page"]
        pad = lambda b: b + b"\0" * ((-len(b)) % page)
        hdr = bytearray(d[:h["rd_off"]])
        struct.pack_into("<I", hdr, 24, len(new))
        if h["ver"] == 4 and h["tbl_num"] == 1 and h["tbl_esz"] >= 4:
            tbl = bytearray(d[h["tbl_off"]:h["tbl_off"] + h["tbl_size"]])
            old = struct.unpack_from("<I", tbl, 0)[0]
            if old != h["rd_size"]:
                sys.exit(f"ramdisk table entry size {old} != vendor_ramdisk_size {h['rd_size']}")
            struct.pack_into("<I", tbl, 0, len(new))
        else:
            tbl = bytearray(d[h["tbl_off"]:h["tbl_off"] + h["tbl_size"]])
        out = bytes(hdr) + pad(new) + pad(d[h["dtb_off"]:h["dtb_off"] + h["dtb_size"]])
        out += pad(bytes(tbl)) + pad(d[h["bc_off"]:h["bc_off"] + h["bootconfig"]])
        # keep only non-zero trailer data (e.g. AVB footer); drop raw-partition zero padding
        if len(d) > h["end"]:
            tail = d[h["end"]:]
            if any(tail):
                out += tail
        open(sys.argv[4], "wb").write(out)
        h2 = parse(out)
        rd2 = out[h2["rd_off"]:h2["rd_off"] + h2["rd_size"]]
        if rd2 != new or out[h2["dtb_off"]:h2["dtb_off"] + h2["dtb_size"]] != d[h["dtb_off"]:h["dtb_off"] + h["dtb_size"]]:
            sys.exit("repacked vendor_boot does not read back correctly")
        print(f"repacked: ramdisk {h['rd_size']} -> {len(new)} bytes, image {len(d)} -> {len(out)} bytes, dtb unchanged")
    else:
        sys.exit(__doc__)

main()
