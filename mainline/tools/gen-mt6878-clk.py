#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""
Generates the MT6878 mainline clock drivers and their dt-bindings header from the vendor
clock driver (kernel_device_modules-6.1, drivers/clk/mediatek/clk-mt6878*.c and
include/dt-bindings/clock/mt6878-clk.h). The vendor tables use the same macros as mainline;
this resolves their symbolic offsets to numbers (mainline style), takes the production
branch of the mux tables (MT_CCF_MUX_DISABLE 0), turns the hardware-voter muxes (MUX_HWV,
MUX_IPI: display, camera, codec) into plain parent selectors, and checks that every parent
name is defined and every block's ids are dense.
  mainline/tools/gen-mt6878-clk.py <vendor kernel_device_modules tree> <mainline/ dir>
The PLL table (apmixedsys) is written by hand in the template below.
"""
import pathlib
import re
import sys

V = pathlib.Path(sys.argv[1])
OUT = pathlib.Path(sys.argv[2])
CLK = V / "drivers/clk/mediatek"
top_c = (CLK / "clk-mt6878.c").read_text()
peri_c = (CLK / "clk-mt6878-peri.c").read_text()
bus_c = (CLK / "clk-mt6878-bus.c").read_text()
hdr = (V / "include/dt-bindings/clock/mt6878-clk.h").read_text()

COPYRIGHT = """\
/*
 * Copyright (c) 2023 MediaTek Inc.
 * Author: Chuan-wen Chen <chuan-wen.chen@mediatek.com>
 *
 * Generated from the vendor driver by mainline/tools/gen-mt6878-clk.py.
 */"""


def strip_comments(s):
    return re.sub(r"/\*.*?\*/", "", s, flags=re.S)


# ---- symbolic values ------------------------------------------------------------------------
defines = {}
for src in (top_c, peri_c, bus_c):
    for m in re.finditer(r"^#define\s+(\w+)\s+(0x[0-9A-Fa-f]+|\d+)\s*$", src, re.M):
        defines[m.group(1)] = int(m.group(2), 0)


def val(tok):
    tok = tok.strip()
    if tok in defines:
        return defines[tok]
    return int(tok, 0)


def hexv(tok):
    return "0x%03x" % val(tok)


# ---- ids ------------------------------------------------------------------------------------
ids = {}            # name -> (block, value)
blocks = {}         # block comment -> [(name, value)]
cur = None
for line in hdr.splitlines():
    m = re.match(r"/\* (\w+) \*/", line)
    if m:
        cur = m.group(1)
        blocks[cur] = []
        continue
    m = re.match(r"#define\s+(CLK_\w+)\s+(\d+)", line)
    if m and cur and not m.group(1).endswith("_NR_CLK"):
        ids[m.group(1)] = (cur, int(m.group(2)))
        blocks[cur].append((m.group(1), int(m.group(2))))

# ---- parsing helpers ------------------------------------------------------------------------


def table(src, decl):
    """Body of 'static const struct <decl>[] = { ... };' (production branch of #if/#else)."""
    i = src.index(decl)
    j = src.index("{", i) + 1
    depth, k = 1, j
    while depth:
        if src[k] == "{":
            depth += 1
        elif src[k] == "}":
            depth -= 1
        k += 1
    body = src[j:k - 1]
    if "#else" in body:
        body = body.split("#else", 1)[1].split("#endif", 1)[0]
    return body


def calls(body):
    """[(macro, [args])] for each top-level MACRO(...) in a table body."""
    body = strip_comments(body)
    out = []
    for m in re.finditer(r"\b([A-Z_0-9]+)\(", body):
        if out and m.start() < out[-1][2]:
            continue
        depth, k = 1, m.end()
        while depth:
            if body[k] == "(":
                depth += 1
            elif body[k] == ")":
                depth -= 1
            k += 1
        args, cur, d = [], "", 0
        for ch in body[m.end():k - 1]:
            if ch == "," and d == 0:
                args.append(cur.strip())
                cur = ""
                continue
            d += ch in "("
            d -= ch in ")"
            cur += ch
        args.append(cur.strip())
        out.append((m.group(1), args, k))
    return [(a, b) for a, b, _ in out]


parents = {}
for m in re.finditer(r"static const char \* const (\w+)\[\] = \{(.*?)\};", top_c, re.S):
    parents[m.group(1)] = re.findall(r'"([^"]+)"', strip_comments(m.group(2)))

defined = {}        # clock name -> where
used = {}           # parent name -> [users]


def define(name, where):
    defined[name] = where


def use(name, user):
    used.setdefault(name, []).append(user)


def q(s):
    return s if s.startswith('"') else '"%s"' % s


# ---- topckgen / vlpckgen ----------------------------------------------------------------------


# parent names the vendor misspells, or that nothing defines (the UFS bus clocks)
RENAME = {'"armpll_bl"': '"armpll-bl"', '"armpll_ll"': '"armpll-ll"',
          '"hf_fufs_faxi_ck"': '"top_axi_ufs_ck"',
          '"hf_fufs_fmem_sub_ck"': '"top_mem_sub_ufs_ck"'}


def factors(decl):
    out = []
    for mac, a in calls(table(top_c, decl)):
        assert mac == "FACTOR", mac
        idn, name, par, mul, div = a
        par = RENAME.get(par, par)
        define(name.strip('"'), idn)
        use(par.strip('"'), name)
        out.append("\tFACTOR(%s, %s, %s, %s, %s)," % (idn, name, par, mul, div))
    return out


def muxes(decl):
    out, used_parents = [], []
    for mac, a in calls(table(top_c, decl)):
        idn, name, par = a[0], a[1], a[2]
        define(name.strip('"'), idn)
        used_parents.append(par)
        for p in parents[par]:
            use(p, name)
        if mac == "MUX_GATE_CLR_SET_UPD":
            ofs, st, cl, sh, w, g, uo, u = a[3:]
            out.append("\tMUX_GATE_CLR_SET_UPD(%s, %s, %s, %s, %s, %s, %d, %d, %d, %s, %d)," %
                       (idn, name, par, hexv(ofs), hexv(st), hexv(cl), val(sh), val(w), val(g),
                        hexv(uo), val(u)))
        elif mac == "MUX_CLR_SET_UPD":
            ofs, st, cl, sh, w, uo, u = a[3:]
            out.append("\tMUX_CLR_SET_UPD(%s, %s, %s, %s, %s, %s, %d, %d, %s, %d)," %
                       (idn, name, par, hexv(ofs), hexv(st), hexv(cl), val(sh), val(w), hexv(uo),
                        val(u)))
        elif mac == "MUX_CLR_SET":
            ofs, st, cl, sh, w = a[3:]
            out.append("\tMUX_CLR_SET(%s, %s, %s, %s, %s, %s, %d, %d)," %
                       (idn, name, par, hexv(ofs), hexv(st), hexv(cl), val(sh), val(w)))
        elif mac in ("MUX_HWV", "MUX_IPI"):
            ofs, st, cl = a[3:6]
            rest = a[9:] if mac == "MUX_HWV" else a[10:]
            sh, w, g, uo, u = rest
            out.append("\t/* gated through the hardware voter: parent selection only */")
            out.append("\tMUX_CLR_SET_UPD(%s, %s, %s, %s, %s, %s, %d, %d, %s, %d)," %
                       (idn, name, par, hexv(ofs), hexv(st), hexv(cl), val(sh), val(w), hexv(uo),
                        val(u)))
        else:
            raise SystemExit("unknown mux macro " + mac)
    return out, used_parents


def wrap(rows):
    """break table rows longer than 100 columns after the name/parents arguments"""
    out = []
    for r in rows:
        if len(r.expandtabs(8)) <= 100 or not r.startswith("\t") or "(" not in r:
            out.append(r)
            continue
        head, args = r.split("(", 1)
        parts = args.split(", ")
        n = 3 if len(("%s(%s," % (head, ", ".join(parts[:3]))).expandtabs(8)) <= 100 else 2
        out.append("%s(%s," % (head, ", ".join(parts[:n])))
        line = "\t\t"
        for a in parts[n:]:
            if len((line + a + ", ").expandtabs(8)) > 100:
                out.append(line.rstrip())
                line = "\t\t"
            line += a + ", "
        out.append(line.rstrip()[:-1])     # the row's own "," stays, the joiner's goes
    return out


def parent_arrays(names):
    out = []
    for n in dict.fromkeys(names):
        out.append("static const char * const %s[] = {" % n)
        out += ['\t"%s",' % p for p in parents[n]]
        out.append("};\n")
    return out


def composites():
    out, used_parents = [], []
    for mac, a in calls(table(top_c, "mtk_composite top_composites")):
        if mac == "MUX":
            idn, name, par, ofs, sh, w = a
            define(name.strip('"'), idn)
            used_parents.append(par)
            for p in parents[par]:
                use(p, name)
            out.append("\tMUX(%s, %s, %s, %s, %d, %d)," % (idn, name, par, hexv(ofs), val(sh),
                                                          val(w)))
        elif mac == "DIV_GATE":
            idn, name, par, gr, gs, dr, dw, ds = a
            define(name.strip('"'), idn)
            use(par.strip('"'), name)
            out.append("\tDIV_GATE(%s, %s, %s, %s, %d, %s, %d, %d)," %
                       (idn, name, par, hexv(gr), val(gs), hexv(dr), val(dw), val(ds)))
        else:
            raise SystemExit("unknown composite macro " + mac)
    return out, used_parents


def gate_regs(src, regname):
    m = re.search(r"static const struct mtk_gate_regs %s = \{(.*?)\};" % regname, src, re.S)
    f = dict(re.findall(r"\.(\w+)\s*=\s*(\w+)", m.group(1)))
    return val(f["set_ofs"]), val(f["clr_ofs"]), val(f["sta_ofs"])


def gate_macros(src):
    """GATE_X -> (regs struct name, ops)"""
    out = {}
    for m in re.finditer(r"#define (GATE_\w+)\(_id, _name, _parent, _shift\) \{(.*?)\n\s*\}",
                         src, re.S):
        regs = re.search(r"\.regs = &(\w+)", m.group(2)).group(1)
        ops = re.search(r"\.ops = &(\w+)", m.group(2)).group(1)
        out[m.group(1)] = (regs, ops)
    return out


def gates(src, decl, macros):
    out = []
    for mac, a in calls(table(src, decl)):
        idn, name, par, sh = a
        par = RENAME.get(par, par)
        define(name.strip('"'), idn)
        use(par.strip('"'), name)
        out.append("\t%s(%s, %s, %s, %d)," % (mac, idn, name, par, val(sh)))
    return out


# gates whose registers need the parent running (reading them with it off is an external abort)
PARENT_ENABLE = {"GATE_IM_C_S", "GATE_IMP_E_S", "GATE_IMP_ES_S", "GATE_IMP_W_S"}


def gate_block(src, decl, macros, prefix):
    """regs structs, GATE_ macros and the table of one gate block"""
    rows = gates(src, decl, macros)
    used_macros = dict.fromkeys(r.split("(")[0].strip() for r in rows)
    out = []
    for mac in used_macros:
        regs, ops = macros[mac]
        s, c, t = gate_regs(src, regs)
        out += ["static const struct mtk_gate_regs %s = {" % regs,
                "\t.set_ofs = 0x%x," % s, "\t.clr_ofs = 0x%x," % c, "\t.sta_ofs = 0x%x," % t,
                "};", ""]
    for mac in used_macros:
        regs, ops = macros[mac]
        if mac == "GATE_IM_C_S":
            out.append("/* The I2C wrapper registers only answer while top_i2c_sel runs. */")
        if mac in PARENT_ENABLE:
            out += ["#define %s(_id, _name, _parent, _shift)\t\\" % mac,
                    "\tGATE_MTK_FLAGS(_id, _name, _parent, &%s, _shift,\t\\" % regs,
                    "\t\t       &%s, CLK_OPS_PARENT_ENABLE)" % ops, ""]
            continue
        out += ["#define %s(_id, _name, _parent, _shift)\t\\" % mac,
                "\tGATE_MTK(_id, _name, _parent, &%s, _shift, &%s)" % (regs, ops), ""]
    tname = decl.split()[-1]
    out += ["static const struct mtk_gate %s[] = {" % tname] + wrap(rows) + ["};", ""]
    return out, tname


# ---- generate -------------------------------------------------------------------------------
top_div_rows = factors("mtk_fixed_factor top_divs")
top_mux_rows, top_mux_par = muxes("mtk_mux top_muxes")
comp_rows, comp_par = composites()
top_gate_macros = gate_macros(top_c)
top_gate_rows = gates(top_c, "mtk_gate top_clks", top_gate_macros)
vlp_div_rows = factors("mtk_fixed_factor vlp_divs")
vlp_mux_rows, vlp_mux_par = muxes("mtk_mux vlp_muxes")

PLLS = [  # id, name, flags, en bit, pd/pcw reg (CON1), pcw bits, tuner
    ("CLK_APMIXED_ARMPLL_LL", "armpll-ll", "PLL_AO", 9, "ARMPLL_LL", 22, None),
    ("CLK_APMIXED_ARMPLL_BL", "armpll-bl", "PLL_AO", 8, "ARMPLL_BL", 22, None),
    ("CLK_APMIXED_CCIPLL", "ccipll", "PLL_AO", 7, "CCIPLL", 22, None),
    ("CLK_APMIXED_MAINPLL", "mainpll", "PLL_AO", 6, "MAINPLL", 22, None),
    ("CLK_APMIXED_UNIVPLL", "univpll", "PLL_AO", 5, "UNIVPLL", 22, None),
    ("CLK_APMIXED_MSDCPLL", "msdcpll", "0", 4, "MSDCPLL", 22, None),
    ("CLK_APMIXED_MMPLL", "mmpll", "PLL_AO", 3, "MMPLL", 22, None),
    ("CLK_APMIXED_UFSPLL", "ufspll", "0", 2, "UFSPLL", 22, None),
    ("CLK_APMIXED_APLL1", "apll1", "0", 1, "APLL1", 32, ("APLL1_TUNER_CON0", 0)),
    ("CLK_APMIXED_APLL2", "apll2", "0", 0, "APLL2", 32, ("APLL2_TUNER_CON0", 1)),
]
pll_rows = []
for idn, name, flags, en, base, bits, tuner in PLLS:
    define(name, idn)
    pcw = "%s_CON2" % base if bits == 32 else "%s_CON1" % base
    if tuner:
        tr, ter, te = ("0x%03x" % defines[tuner[0]], "0x%03x" % defines["AP_PLL_CON3"],
                       tuner[1])
    else:
        tr, ter, te = "0", "0", 0
    pll_rows.append('\tPLL(%s, "%s", 0x%03x, %s, %d, 0x%03x, 0x%03x, %s, %s, %d, %d),' %
                    (idn, name, defines[base + "_CON0"], flags, en, defines[base + "_CON1"],
                     defines[pcw], tr, ter, te, bits))
for n in ("mfg-ao-mfgpll", "mfgsc-ao-mfgscpll"):   # GPU PLLs: not ported yet
    define(n, "external")

peri_macros = gate_macros(peri_c)
bus_macros = gate_macros(bus_c)
GATE_BLOCKS = [  # file text, table, compatible, desc name, header block
    (bus_c, "mtk_gate ifrao_clks", bus_macros, "mediatek,mt6878-infracfg-ao", "INFRA_AO_REG"),
    (peri_c, "mtk_gate perao_clks", peri_macros, "mediatek,mt6878-pericfg-ao", "PERICFG_AO"),
    (peri_c, "mtk_gate im_c_s_clks", peri_macros, "mediatek,mt6878-imp-iic-wrap-c",
     "IMP_IIC_WRAP_CEN_S"),
    (peri_c, "mtk_gate imp_e_s_clks", peri_macros, "mediatek,mt6878-imp-iic-wrap-e",
     "IMP_IIC_WRAP_E_S"),
    (peri_c, "mtk_gate imp_es_s_clks", peri_macros, "mediatek,mt6878-imp-iic-wrap-es",
     "IMP_IIC_WRAP_ES_S"),
    (peri_c, "mtk_gate imp_w_s_clks", peri_macros, "mediatek,mt6878-imp-iic-wrap-w",
     "IMP_IIC_WRAP_W_S"),
    (peri_c, "mtk_gate ufsao_clks", peri_macros, "mediatek,mt6878-ufscfg-ao", "UFSCFG_AO"),
    (peri_c, "mtk_gate ufspdn_clks", peri_macros, "mediatek,mt6878-ufscfg-pdn", "UFSCFG_PDN"),
]
# blocks with reset lines: desc name -> set register (clear is +4), from the vendor dts
# (ti,syscon-reset: 0 UniPro, 1 crypto, 2 UFSHCI)
RESETS = {"ufspdn_desc": 0x48}
gate_out = []
gate_match = []
for src, decl, macros, compat, blk in GATE_BLOCKS:
    rows, tname = gate_block(src, decl, macros, None)
    desc = tname.replace("_clks", "_desc")
    gate_out += rows
    rst = desc.replace("_desc", "_rst")
    if desc in RESETS:
        gate_out += ["/* bit 0: UniPro, 1: crypto, 2: UFSHCI */",
                     "static u16 %s_ofs[] = { 0x%x };" % (rst, RESETS[desc]), "",
                     "static const struct mtk_clk_rst_desc %s_desc = {" % rst,
                     "\t.version = MTK_RST_SET_CLR,",
                     "\t.rst_bank_ofs = %s_ofs," % rst,
                     "\t.rst_bank_nr = ARRAY_SIZE(%s_ofs)," % rst, "};", ""]
    gate_out += ["static const struct mtk_clk_desc %s = {" % desc,
                 "\t.clks = %s," % tname, "\t.num_clks = ARRAY_SIZE(%s)," % tname]
    if desc in RESETS:
        gate_out.append("\t.rst_desc = &%s_desc," % rst)
    gate_out += ["};", ""]
    gate_match.append((compat, desc))

# names the vendor tree defines outside these blocks (fixed clocks in its dts)
EXTERNAL = {"clk26m", "clk13m", "clk32k", "ulposc", "ulposc3", "vowpll", "dummy"}
missing = sorted(p for p in used if p not in defined and p not in EXTERNAL)

# ---- id checks ------------------------------------------------------------------------------
HDR_BLOCKS = ["TOPCKGEN", "INFRA_AO_REG", "APMIXEDSYS", "PERICFG_AO", "IMP_IIC_WRAP_CEN_S",
              "UFSCFG_AO", "UFSCFG_PDN", "IMP_IIC_WRAP_E_S", "IMP_IIC_WRAP_ES_S",
              "IMP_IIC_WRAP_W_S", "VLP_CKSYS"]
problems = []
for blk in HDR_BLOCKS:
    vals = sorted(v for _, v in blocks[blk])
    if vals != list(range(len(vals))):
        problems.append("%s: ids not dense" % blk)
    for n, _ in blocks[blk]:
        if n not in defined.values() and blk != "APMIXEDSYS":
            problems.append("%s: %s has no clock" % (blk, n))
for n in defined.values():
    if n.startswith("CLK_") and n not in ids:
        problems.append("%s used but not in the header" % n)

# ---- write ----------------------------------------------------------------------------------
H = ["/* SPDX-License-Identifier: (GPL-2.0-only OR BSD-2-Clause) */", COPYRIGHT, "",
     "#ifndef _DT_BINDINGS_CLK_MEDIATEK_MT6878_H",
     "#define _DT_BINDINGS_CLK_MEDIATEK_MT6878_H", ""]
for blk in HDR_BLOCKS:
    H.append("/* %s */" % blk)
    for n, v in blocks[blk]:
        if blk == "APMIXEDSYS" and n not in defined.values():
            continue
        H.append("#define %s%s%d" % (n, "\t" * max(1, (48 - 8 - len(n)) // 8 + 1), v))
    H.append("")
H.append("#endif /* _DT_BINDINGS_CLK_MEDIATEK_MT6878_H */")
(OUT / "include/dt-bindings/clock").mkdir(parents=True, exist_ok=True)
(OUT / "include/dt-bindings/clock/mediatek,mt6878-clk.h").write_text("\n".join(H) + "\n")

D = OUT / "drivers/clk/mediatek"
D.mkdir(parents=True, exist_ok=True)

INC = """#include <dt-bindings/clock/mediatek,mt6878-clk.h>
#include <linux/clk-provider.h>
#include <linux/mod_devicetable.h>
#include <linux/module.h>
#include <linux/platform_device.h>
"""

top = ["// SPDX-License-Identifier: GPL-2.0-only", COPYRIGHT, "", INC,
       '#include "clk-mtk.h"', '#include "clk-mux.h"', '#include "clk-gate.h"', "",
       "static DEFINE_SPINLOCK(mt6878_clk_lock);", "",
       "static const struct mtk_fixed_factor top_divs[] = {"] + wrap(top_div_rows) + ["};", ""]
top += parent_arrays(top_mux_par + comp_par)
top += ["static const struct mtk_mux top_muxes[] = {"] + wrap(top_mux_rows) + ["};", ""]
top += ["static const struct mtk_composite top_composites[] = {"] + wrap(comp_rows) + ["};", ""]
s, c, t = gate_regs(top_c, "top_cg_regs")
top += ["static const struct mtk_gate_regs top_cg_regs = {",
        "\t.set_ofs = 0x%x," % s, "\t.clr_ofs = 0x%x," % c, "\t.sta_ofs = 0x%x," % t, "};", "",
        "#define GATE_TOP(_id, _name, _parent, _shift)\t\\",
        "\tGATE_MTK(_id, _name, _parent, &top_cg_regs, _shift, &mtk_clk_gate_ops_no_setclr)",
        "", "static const struct mtk_gate top_clks[] = {"] + wrap(top_gate_rows) + ["};", ""]
top += """static const struct mtk_clk_desc topck_desc = {
	.factor_clks = top_divs,
	.num_factor_clks = ARRAY_SIZE(top_divs),
	.mux_clks = top_muxes,
	.num_mux_clks = ARRAY_SIZE(top_muxes),
	.composite_clks = top_composites,
	.num_composite_clks = ARRAY_SIZE(top_composites),
	.clks = top_clks,
	.num_clks = ARRAY_SIZE(top_clks),
	.clk_lock = &mt6878_clk_lock,
};

static const struct of_device_id of_match_clk_mt6878_topck[] = {
	{ .compatible = "mediatek,mt6878-topckgen", .data = &topck_desc },
	{ /* sentinel */ }
};
MODULE_DEVICE_TABLE(of, of_match_clk_mt6878_topck);

static struct platform_driver clk_mt6878_topck_drv = {
	.probe = mtk_clk_simple_probe,
	.remove = mtk_clk_simple_remove,
	.driver = {
		.name = "clk-mt6878-topck",
		.of_match_table = of_match_clk_mt6878_topck,
	},
};
module_platform_driver(clk_mt6878_topck_drv);

MODULE_DESCRIPTION("MediaTek MT6878 top clock generators driver");
MODULE_LICENSE("GPL");
""".splitlines()
(D / "clk-mt6878-topckgen.c").write_text("\n".join(top) + "\n")

vlp = ["// SPDX-License-Identifier: GPL-2.0-only", COPYRIGHT, "", INC,
       '#include "clk-mtk.h"', '#include "clk-mux.h"', "",
       "static DEFINE_SPINLOCK(mt6878_vlp_clk_lock);", "",
       "static const struct mtk_fixed_factor vlp_divs[] = {"] + wrap(vlp_div_rows) + ["};", ""]
vlp += parent_arrays(vlp_mux_par)
vlp += ["static const struct mtk_mux vlp_muxes[] = {"] + wrap(vlp_mux_rows) + ["};", ""]
vlp += """static const struct mtk_clk_desc vlpck_desc = {
	.factor_clks = vlp_divs,
	.num_factor_clks = ARRAY_SIZE(vlp_divs),
	.mux_clks = vlp_muxes,
	.num_mux_clks = ARRAY_SIZE(vlp_muxes),
	.clk_lock = &mt6878_vlp_clk_lock,
};

static const struct of_device_id of_match_clk_mt6878_vlpck[] = {
	{ .compatible = "mediatek,mt6878-vlpckgen", .data = &vlpck_desc },
	{ /* sentinel */ }
};
MODULE_DEVICE_TABLE(of, of_match_clk_mt6878_vlpck);

static struct platform_driver clk_mt6878_vlpck_drv = {
	.probe = mtk_clk_simple_probe,
	.remove = mtk_clk_simple_remove,
	.driver = {
		.name = "clk-mt6878-vlpck",
		.of_match_table = of_match_clk_mt6878_vlpck,
	},
};
module_platform_driver(clk_mt6878_vlpck_drv);

MODULE_DESCRIPTION("MediaTek MT6878 VLP clock generator driver");
MODULE_LICENSE("GPL");
""".splitlines()
(D / "clk-mt6878-vlpckgen.c").write_text("\n".join(vlp) + "\n")

apm = ["// SPDX-License-Identifier: GPL-2.0-only", COPYRIGHT, "", INC,
       '#include "clk-mtk.h"', '#include "clk-pll.h"', "",
       """/*
 * The PLLs share one enable register with set/clear addresses (vendor "setclr_data");
 * mainpll, univpll and mmpll are also voted by the hardware voter, which mainline does
 * not have for this SoC: they stay on (PLL_AO), as do the CPU and CCI PLLs. There is no
 * fence status register as on MT8196; the set/clear ops read the enable bit back instead
 * (the generic ops would also write power bits at offset 0, AP_PLL_CON0 here).
 */
#define PLLEN_ALL		0x070
#define PLLEN_ALL_SET		0x074
#define PLLEN_ALL_CLR		0x078

#define MT6878_PLL_FMAX		(3800UL * MHZ)
#define MT6878_PLL_FMIN		(1500UL * MHZ)
#define MT6878_INTEGER_BITS	8

#define PLL(_id, _name, _reg, _flags, _en_bit, _pd_reg, _pcw_reg,	\\
	    _tuner_reg, _tuner_en_reg, _tuner_en_bit, _pcwbits) {	\\
		.id = _id,						\\
		.name = _name,						\\
		.reg = _reg,						\\
		.en_reg = PLLEN_ALL,					\\
		.en_set_reg = PLLEN_ALL_SET,				\\
		.en_clr_reg = PLLEN_ALL_CLR,				\\
		.pll_en_bit = _en_bit,					\\
		.fenc_sta_ofs = PLLEN_ALL,				\\
		.fenc_sta_bit = _en_bit,				\\
		.ops = &mtk_pll_fenc_clr_set_ops,			\\
		.flags = _flags,					\\
		.fmax = MT6878_PLL_FMAX,				\\
		.fmin = MT6878_PLL_FMIN,				\\
		.pd_reg = _pd_reg,					\\
		.pd_shift = 24,						\\
		.tuner_reg = _tuner_reg,				\\
		.tuner_en_reg = _tuner_en_reg,				\\
		.tuner_en_bit = _tuner_en_bit,				\\
		.pcw_reg = _pcw_reg,					\\
		.pcw_shift = 0,						\\
		.pcwbits = _pcwbits,					\\
		.pcwibits = MT6878_INTEGER_BITS,			\\
	}
""", "static const struct mtk_pll_data apmixed_plls[] = {"] + wrap(pll_rows) + ["};", ""]
apm += """static const struct of_device_id of_match_clk_mt6878_apmixed[] = {
	{ .compatible = "mediatek,mt6878-apmixedsys" },
	{ /* sentinel */ }
};
MODULE_DEVICE_TABLE(of, of_match_clk_mt6878_apmixed);

static int clk_mt6878_apmixed_probe(struct platform_device *pdev)
{
	struct device_node *node = pdev->dev.of_node;
	struct clk_hw_onecell_data *clk_data;
	int r;

	clk_data = mtk_alloc_clk_data(ARRAY_SIZE(apmixed_plls));
	if (!clk_data)
		return -ENOMEM;

	r = mtk_clk_register_plls(&pdev->dev, apmixed_plls, ARRAY_SIZE(apmixed_plls),
				  clk_data);
	if (r)
		goto free_clk_data;

	r = of_clk_add_hw_provider(node, of_clk_hw_onecell_get, clk_data);
	if (r)
		goto unregister_plls;

	platform_set_drvdata(pdev, clk_data);
	return 0;

unregister_plls:
	mtk_clk_unregister_plls(apmixed_plls, ARRAY_SIZE(apmixed_plls), clk_data);
free_clk_data:
	mtk_free_clk_data(clk_data);
	return r;
}

static void clk_mt6878_apmixed_remove(struct platform_device *pdev)
{
	struct clk_hw_onecell_data *clk_data = platform_get_drvdata(pdev);

	of_clk_del_provider(pdev->dev.of_node);
	mtk_clk_unregister_plls(apmixed_plls, ARRAY_SIZE(apmixed_plls), clk_data);
	mtk_free_clk_data(clk_data);
}

static struct platform_driver clk_mt6878_apmixed_drv = {
	.probe = clk_mt6878_apmixed_probe,
	.remove = clk_mt6878_apmixed_remove,
	.driver = {
		.name = "clk-mt6878-apmixed",
		.of_match_table = of_match_clk_mt6878_apmixed,
	},
};
module_platform_driver(clk_mt6878_apmixed_drv);

MODULE_DESCRIPTION("MediaTek MT6878 PLLs driver");
MODULE_LICENSE("GPL");
""".splitlines()
(D / "clk-mt6878-apmixedsys.c").write_text("\n".join(apm) + "\n")

per = ["// SPDX-License-Identifier: GPL-2.0-only", COPYRIGHT, "", INC,
       '#include "clk-mtk.h"', '#include "clk-gate.h"', ""] + gate_out
per += ["static const struct of_device_id of_match_clk_mt6878_peri[] = {"]
per += ['\t{ .compatible = "%s", .data = &%s },' % m for m in gate_match]
per += ["\t{ /* sentinel */ }", "};", "MODULE_DEVICE_TABLE(of, of_match_clk_mt6878_peri);", ""]
per += """static struct platform_driver clk_mt6878_peri_drv = {
	.probe = mtk_clk_simple_probe,
	.remove = mtk_clk_simple_remove,
	.driver = {
		.name = "clk-mt6878-peri",
		.of_match_table = of_match_clk_mt6878_peri,
	},
};
module_platform_driver(clk_mt6878_peri_drv);

MODULE_DESCRIPTION("MediaTek MT6878 infra, peri, I2C and UFS clock gates driver");
MODULE_LICENSE("GPL");
""".splitlines()
(D / "clk-mt6878-peri.c").write_text("\n".join(per) + "\n")

print("clocks defined:", len(defined))
print("parents not defined (%d):" % len(missing))
for p in missing:
    print("  %s <- %s" % (p, ", ".join(used[p][:3])))
print("id problems (%d):" % len(problems))
for p in problems:
    print("  " + p)
