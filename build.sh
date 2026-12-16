#!/bin/bash
set -euo pipefail

# IceRaven-OLED build & patch script
# CI:    bash build.sh
# Local: bash build.sh --patch-only <decoded_dir>

PATCH_ONLY_DIR=""
if [ "${1:-}" = "--patch-only" ]; then
  PATCH_ONLY_DIR="${2:?Usage: $0 --patch-only <decoded_dir>}"
fi

apply_oled_patches() {
  python3 - "$1" <<'PYEOF'
import glob, os, re, sys, xml.etree.ElementTree as ET

base, warnings, modified_xmls = sys.argv[1], [], set()
ok = lambda msg: print(f"[OLED] OK: {msg}")
def warn(msg): warnings.append(msg); print(f"[OLED] WARN: {msg}", file=sys.stderr)
def rd(p):
    with open(p, "r", encoding="utf-8", errors="surrogateescape") as f: return f.read()
def wr(p, t):
    with open(p, "w", encoding="utf-8", errors="surrogateescape") as f: f.write(t)

# Single-pass smali index & R8-independent target finder
smali_files = [
    os.path.join(r, fn)
    for d in sorted(glob.glob(os.path.join(base, "smali*"))) if os.path.isdir(d)
    for r, _, fns in os.walk(d) for fn in fns if fn.endswith(".smali")
]
(ok(f"Indexed {len(smali_files)} smali files") if smali_files else warn(f"No smali files found under {base}"))

rgb_call_re = re.compile(r"invoke-static\s+\{[vp]\d+,\s*[vp]\d+,\s*[vp]\d+\},\s+L[^;]+;->\w+\(III\)J")
cands = {k: [] for k in ("nova", "acorn", "photon", "palette", "elev", "divider", "gecko")}
for fp in smali_files:
    txt = rd(fp); low = txt.lower()
    if "0xff1d1b1fl" in low and "0xff180e30l" in low: cands["nova"].append(fp)
    if "0xff11042bl" in low and "0xff20163al" in low and "0xff0d0321l" in low: cands["acorn"].append(fp)
    if "0xff15141al" in low and "0xff1c1b22l" in low: cands["photon"].append(fp)
    if "(III)J" in txt and len(rgb_call_re.findall(txt)) >= 30: cands["palette"].append(fp)
    if "Ljava/lang/Math;->log(D)D" in txt and "0x40900000" in low: cands["elev"].append(fp)
    if '"ADDRESSBAR_HORIZONTAL_DIVIDER"' in txt: cands["divider"].append(fp)
    if "-0xd5d5d2" in low: cands["gecko"].append(fp)

def patch_smali_hexes(files, hexes, label, not_found_msg, extra_a40=False):
    if not files: return warn(not_found_msg)
    total = 0
    for fp in files:
        rel, txt = os.path.relpath(fp, base), rd(fp)
        orig, hits, missing = txt, 0, []
        for hx in hexes:
            txt, n = re.subn(rf"\b0x{hx}L\b", "0xff000000L", txt, flags=re.I)
            hits += n
            if n == 0: missing.append(f"0x{hx}L")
        if extra_a40:
            # VioletDesaturated90A40 (0x66180e30): Dark & OLED accentSubtle tab/status gradient start
            txt, n1 = re.subn(r"(\bconst(?:/32)?\s+[vp]\d+,\s+)0x66180e30\b", r"\g<1>-0x1000000", txt, flags=re.I)
            txt, n2 = re.subn(r"\b0x66180e30L\b", "0xff000000L", txt, flags=re.I)
            hits += n1 + n2
            if n1 + n2 == 0: missing.append("0x66180e30 (VioletDesaturated90A40)")
        if txt != orig: wr(fp, txt)
        total += hits
        ok(f"{label} ({rel}): {hits} constants -> black")
        if missing: warn(f"{label} ({rel}): missing expected constants: {', '.join(missing)}")
    if total == 0: warn(f"{label} matched 0 constants overall")

# 1. Compose NovaColors (Gray65..90 + private/dark violets + accentSubtle tab/status gradient)
NOVA_HEXES = (
    "ff312f33 ff252428 ff1d1b1f ff171519 ff131215 ff121114 "
    "ff180e30 ff281d44 ff3e315f ff584a7d ff3e2976 ff5939a8 "
    "80180e30 b2180e30 80711d08"
).split()
patch_smali_hexes(cands["nova"], NOVA_HEXES, "NovaColors", "NovaColors smali target NOT found", extra_a40=True)

# 2. Compose AcornColors inline Private palette
ACORN_HEXES = "ff11042b ff20163a ff0d0321 ff332752".split()
patch_smali_hexes(cands["acorn"], ACORN_HEXES, "AcornColors", "AcornColors smali target NOT found")

# 3. Compose PhotonColors DarkGrey90
patch_smali_hexes(cands["photon"], ["ff15141a"], "PhotonColors", "PhotonColors smali target NOT found")

# 4. Compose Material 3 ColorDarkTokens (Neutral4/6/10/12/17/22/24 + NeutralVariant30 -> Neutral0)
if not cands["palette"]:
    warn("Material3 PaletteTokens smali target NOT found")
else:
    const_re = re.compile(r"const(?:/16|/4)?\s+([vp]\d+),\s+(-?0x[0-9a-f]+)", re.I)
    inv_re = re.compile(r"invoke-static\s+\{([vp]\d+),\s*([vp]\d+),\s*([vp]\d+)\},\s+L[^;]+;->\w+\(III\)J")
    cls_re = re.compile(r"^\.class\s+.*?(L[^;]+;)", re.M)
    DARK_RGB = {
        (0x0F, 0x0D, 0x13): "Neutral4",  (0x14, 0x12, 0x18): "Neutral6",
        (0x1D, 0x1B, 0x20): "Neutral10", (0x21, 0x1F, 0x26): "Neutral12",
        (0x2B, 0x29, 0x30): "Neutral17", (0x36, 0x34, 0x3B): "Neutral22",
        (0x3B, 0x38, 0x3E): "Neutral24", (0x49, 0x45, 0x4F): "NeutralVariant30",
    }
    patched_m3 = False
    for pfp in cands["palette"]:
        ptxt = rd(pfp)
        cm = cls_re.search(ptxt)
        if not cm: continue
        pcls = cm.group(1)
        sput_re = re.compile(rf"sput-wide\s+[vp]\d+,\s+{re.escape(pcls)}->(\w+):J")
        regs, last_rgb, rgb_map = {}, None, {}
        for line in ptxt.splitlines():
            s = line.strip()
            if (m := const_re.match(s)): regs[m.group(1)] = int(m.group(2), 16)
            elif (m := inv_re.match(s)):
                rgb = tuple(regs.get(m.group(i)) for i in (1, 2, 3))
                if None not in rgb: last_rgb = rgb
            elif (m := sput_re.match(s)) and last_rgb is not None:
                rgb_map[last_rgb] = m.group(1)
        black_f, n6_f = rgb_map.get((0, 0, 0)), rgb_map.get((0x14, 0x12, 0x18))
        if not black_f or not n6_f: continue
        dark_f = {rgb_map[rgb]: nm for rgb, nm in DARK_RGB.items() if rgb in rgb_map}
        miss_t = [nm for rgb, nm in DARK_RGB.items() if rgb not in rgb_map]
        if miss_t: warn(f"PaletteTokens ({os.path.relpath(pfp, base)}): missing {', '.join(miss_t)}")
        n6_needle = f"{pcls}->{n6_f}:J"
        dt_files = [(sfp, t) for sfp in smali_files if sfp != pfp and n6_needle in (t := rd(sfp)) and "sget-wide" in t]
        if not dt_files: warn(f"ColorDarkTokens NOT found (no reader of {n6_needle})"); continue
        for dfp, dtxt in dt_files:
            drel, n_sub = os.path.relpath(dfp, base), 0
            for fld in dark_f:
                dtxt, n = re.subn(rf"(sget-wide\s+[vp]\d+,\s+{re.escape(pcls)}->){re.escape(fld)}(:J)", rf"\g<1>{black_f}\g<2>", dtxt)
                n_sub += n
            if n_sub > 0:
                wr(dfp, dtxt); patched_m3 = True
                ok(f"ColorDarkTokens ({drel}, via {pcls}->{black_f}): {n_sub} dark neutral references -> Neutral0 black")
            else: warn(f"ColorDarkTokens ({drel}): matched 0 dark neutral sget-wide lines")
    if not patched_m3: warn("Material3 ColorDarkTokens patch did not apply to any class")

# 5. Compose Material 3 tonal elevation tint killer (Surface.kt: 4.5f & 2.0f -> 0x0)
if not cands["elev"]:
    warn("Compose Surface.kt tonal elevation formula (Math.log + 4.5f) NOT found")
else:
    patched_elev = [0]
    for fp in cands["elev"]:
        rel, txt = os.path.relpath(fp, base), rd(fp)
        def patch_elev(m):
            body = m.group(1)
            if "Ljava/lang/Math;->log(D)D" not in body or "0x40900000" not in body.lower(): return body
            b2, n1 = re.subn(r"const/high16\s+([vp]\d+),\s+0x40900000\b[^\n]*", r"const \1, 0x0", body, flags=re.I)
            b2, n2 = re.subn(r"const/high16\s+([vp]\d+),\s+0x40000000\b[^\n]*", r"const \1, 0x0", b2, flags=re.I)
            if n1 > 0 and n2 > 0: patched_elev[0] += n1 + n2; return b2
            warn(f"Surface.kt ({rel}): expected both 4.5f and 2.0f (got {n1}, {n2})"); return body
        new_txt = re.sub(r"(\.method\b.*?^\.end method)", patch_elev, txt, flags=re.S | re.M)
        if new_txt != txt:
            wr(fp, new_txt); ok(f"Compose tonal elevation disabled ({rel}): {patched_elev[0]} constants zeroed")
    if patched_elev[0] == 0: warn("Compose tonal elevation killer matched 0 constants")

# 6. GeckoView loading/cover background (#ff2a2a2e = -0xd5d5d2 -> #ff000000)
if not cands["gecko"]:
    warn("GeckoView loading background (-0xd5d5d2) NOT found in any smali file")
else:
    g_total, g_files = 0, []
    for fp in cands["gecko"]:
        rel, txt = os.path.relpath(fp, base), rd(fp)
        if "GeckoView.smali" not in rel and "GeckoEngineView.smali" not in rel and "coverUntilFirstPaint" not in txt: continue
        txt2, n = re.subn(r"-0xd5d5d2\b", "-0x1000000", txt, flags=re.I)
        if n > 0: wr(fp, txt2); g_total += n; g_files.append(f"{rel}({n})")
    if g_total >= 3: ok(f"GeckoView loading background -> black: {g_total} hits in {', '.join(g_files)}")
    elif g_total > 0: warn(f"GeckoView loading background patched only {g_total} hits (<3 expected): {', '.join(g_files)}")
    else: warn("GeckoView loading background matched 0 hits")

# 7. Address bar horizontal divider removed (via "ADDRESSBAR_HORIZONTAL_DIVIDER" testTag)
if not cands["divider"]:
    warn('Address bar divider NOT found ("ADDRESSBAR_HORIZONTAL_DIVIDER" vanished)')
else:
    div_re = re.compile(r"^([ \t]*)invoke-static(?:/range)?\s+\{[^}]+\},\s+L[^;]+;->\w+\(L[^;]+;FJL[^;]+;II\)V\s*$")
    div_n = 0
    for fp in cands["divider"]:
        rel, lines = os.path.relpath(fp, base), rd(fp).splitlines(True)
        win, changed = 0, False
        for i, line in enumerate(lines):
            if '"ADDRESSBAR_HORIZONTAL_DIVIDER"' in line: win = 120; continue
            if win > 0:
                win -= 1
                if (m := div_re.match(line)):
                    lines[i] = f"{m.group(1)}nop\n"; div_n += 1; changed = True; win = 0
                elif line.startswith(".end method"): win = 0
        if changed: wr(fp, "".join(lines)); ok(f"Address bar divider removed ({rel}): {div_n} call(s) nopped")
    if div_n == 0: warn("Address bar divider testTag found, but HorizontalDivider invoke matched 0 times")

# 8. XML styles: disable Material 3 View elevation overlay tint
sv_path = os.path.join(base, "res", "values", "styles.xml")
if not os.path.isfile(sv_path):
    warn("res/values/styles.xml NOT found")
else:
    txt = orig = rd(sv_path)
    txt, n_en = re.subn(r'<item name="elevationOverlayEnabled">true</item>', '<item name="elevationOverlayEnabled">false</item>', txt)
    txt, n_cp = re.subn(r'<item name="elevationOverlayColor">\?colorPrimary</item>', '<item name="elevationOverlayColor">@android:color/transparent</item>', txt)
    txt, n_cs = re.subn(r'<item name="elevationOverlayColor">\?colorOnSurface</item>', '<item name="elevationOverlayColor">@android:color/transparent</item>', txt)
    if txt != orig: wr(sv_path, txt); modified_xmls.add(sv_path)
    (warn if n_en == 0 or (n_cp + n_cs) == 0 else ok)(
        f"styles.xml elevation overlay (enabled={n_en}, colorPrimary={n_cp}, colorOnSurface={n_cs})"
    )

# 9. XML colors: base palette + OLED + Private + night + Android 12+ Glance overrides
def patch_xml_colors(rel_path, keys, label):
    fp = os.path.join(base, rel_path)
    if not os.path.isfile(fp): return warn(f"{label}: {rel_path} NOT found")
    txt = orig = rd(fp); hits, missing = 0, []
    for k in keys:
        txt, n = re.subn(rf'(<color name="{re.escape(k)}">)[^<]*(</color>)', r"\g<1>#ff000000\g<2>", txt)
        hits += n
        if n == 0: missing.append(k)
    if txt != orig: wr(fp, txt); modified_xmls.add(fp)
    ok(f"{label} ({rel_path}): {hits}/{len(keys)} color keys -> #ff000000")
    if missing: warn(f"{label} ({rel_path}): missing keys: {', '.join(missing)}")

FX_COMMON = (
    "background surface surface_bright surface_container surface_container_high surface_container_highest "
    "surface_container_low surface_container_lowest surface_container_selected surface_dim sheet_outline "
    "primary_container secondary_container tertiary_container"
).split()
VALUES_KEYS = (
    [f"m3_ref_palette_neutral{n}" for n in (4, 6, 10, 12, 17, 20, 22, 24)]
    + [f"m3_sys_color_dark_{s}" for s in (
        "background surface surface_dim surface_bright surface_container surface_container_high "
        "surface_container_highest surface_container_low surface_container_lowest surface_variant"
    ).split()]
    + (
        "design_dark_default_color_background design_dark_default_color_surface cardview_dark_background "
        "design_snackbar_background_color material_grey_800 material_grey_850 material_grey_900 "
        "novaGray65 novaGray70 novaGray75 novaGray80 novaGray85 novaGray90 novaViolet60 novaViolet70 "
        "novaVioletDesaturated60 novaVioletDesaturated70 novaVioletDesaturated80 novaVioletDesaturated90 "
        "novaVioletDesaturated90A70 photonDarkGrey90 photonDarkGrey30 photonInk50 photonInk90 photonViolet90 "
        "homepage_tab_edge_to_edge_private_toolbar_outline protections_dashboard_chip_background_private "
        "protections_dashboard_gradient_start_private protections_dashboard_gradient_end_private "
        "mozac_additional_note_background"
    ).split()
    + [f"fx_mobile_private_{s}" for s in FX_COMMON + ["surface_variant", "outline_variant", "layer_color_2", "layer_color_3"]]
    + [f"fx_mobile_oled_{s}" for s in FX_COMMON + ["outline_variant"]]
)
patch_xml_colors("res/values/colors.xml", VALUES_KEYS, "Base palette + OLED/Private surfaces")

# Night surfaces, splash, gradients & widgets (preserves fx_mobile_primary for legible controls)
NIGHT_KEYS = (
    [f"fx_mobile_{s}" for s in FX_COMMON + ["surface_variant", "layer_color_2", "splashscreen_background"]]
    + (
        "homepage_edge_to_edge_gradient_start homepage_edge_to_edge_gradient_end glance_colorSurface "
        "glance_colorWidgetBackground search_bar_widget_background search_bar_widget_button_background "
        "search_bar_widget_divider protections_dashboard_chip_background protections_dashboard_gradient_start "
        "protections_dashboard_gradient_end"
    ).split()
)
patch_xml_colors("res/values-night/colors.xml", NIGHT_KEYS, "Night surfaces + splash + gradients + widgets")
patch_xml_colors("res/values-night-v31/colors.xml", ["glance_colorSurface", "glance_colorWidgetBackground"], "Android 12+ Glance night overrides")

# 10. Single res/ XML sweep: splash (#210340), dark onboarding (#ff29074c), & undeclared Glance attr
splash_hits = splash_files = glance_hits = glance_files = 0
for r, _, fns in os.walk(os.path.join(base, "res")):
    in_night_dr = "drawable-night" in r
    for fn in fns:
        if not fn.endswith(".xml"): continue
        fp = os.path.join(r, fn); txt = orig = rd(fp)
        txt, n1 = re.subn(r"#(?:ff)?210340\b", "#ff000000", txt, flags=re.I)
        n2 = 0
        if in_night_dr: txt, n2 = re.subn(r"#ff29074c\b", "#ff000000", txt, flags=re.I)
        if n1 + n2 > 0: splash_hits += n1 + n2; splash_files += 1
        if fn.startswith("glance_"):
            txt, ng = re.subn(r' app:glance_isTopLevelLayout="[^"]*"', "", txt)
            if ng > 0: glance_hits += ng; glance_files += 1
        if txt != orig: wr(fp, txt); modified_xmls.add(fp)
(ok(f"Splash & dark onboarding purple -> black: {splash_hits} hits across {splash_files} XML files")
 if splash_hits > 0 else warn("Splash/dark onboarding purple (#210340 / #ff29074c) matched 0 XML occurrences"))
(ok(f"Stripped undeclared app:glance_isTopLevelLayout: {glance_hits} attrs in {glance_files} files")
 if glance_hits > 0 else warn("app:glance_isTopLevelLayout matched 0 files (upstream may have fixed it)"))

# 11. Verify every modified XML parses cleanly
xml_errors = 0
for xfp in sorted(modified_xmls):
    try: ET.parse(xfp)
    except ET.ParseError as exc: xml_errors += 1; warn(f"XML parse error in {os.path.relpath(xfp, base)}: {exc}")
if xml_errors > 0: sys.exit(f"[OLED] FATAL: {xml_errors} modified XML file(s) failed well-formedness check")
ok(f"Verified {len(modified_xmls)} modified XML files parse cleanly")
print(f"[OLED] Patch summary: {len(warnings)} warning(s)")
PYEOF
}

if [ -n "$PATCH_ONLY_DIR" ]; then
  echo "[OLED] Running in --patch-only mode on: $PATCH_ONLY_DIR"
  apply_oled_patches "$PATCH_ONLY_DIR"
  exit 0
fi

wget -q https://github.com/iBotPeaches/Apktool/releases/download/v2.11.0/apktool_2.11.0.jar -O apktool.jar
java -jar apktool.jar d iceraven.apk -o iceraven-patched
rm -rf iceraven-patched/META-INF

apply_oled_patches iceraven-patched

java -jar apktool.jar b iceraven-patched -o iceraven-patched.apk --use-aapt2
zipalign -f 4 iceraven-patched.apk iceraven-patched-signed.apk
rm -rf iceraven-patched iceraven-patched.apk apktool.jar
