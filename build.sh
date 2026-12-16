#!/bin/bash
set -euo pipefail

# ============================================================
# IceRaven-OLED build & patch script
#
# Normal CI usage (unchanged):
#   bash build.sh
#     -> downloads apktool 2.11.0, decodes iceraven.apk,
#        applies all OLED patches, rebuilds with --use-aapt2,
#        zipaligns to iceraven-patched-signed.apk, cleans up.
#
# Local inspection / dry-run mode (no apktool b / zipalign):
#   bash build.sh --patch-only <decoded_dir>
# ============================================================

PATCH_ONLY_DIR=""
if [ "${1:-}" = "--patch-only" ]; then
  PATCH_ONLY_DIR="${2:?Usage: $0 --patch-only <decoded_dir>}"
fi

apply_oled_patches() {
  local TARGET_DIR="$1"
  python3 - "$TARGET_DIR" <<'PYEOF'
import glob
import os
import re
import sys
import xml.etree.ElementTree as ET

base = sys.argv[1]
warnings = []
modified_xmls = set()


def ok(msg):
    print(f"[OLED] OK: {msg}")


def warn(msg):
    warnings.append(msg)
    print(f"[OLED] WARN: {msg}", file=sys.stderr)


def read_text(path):
    with open(path, "r", encoding="utf-8", errors="surrogateescape") as f:
        return f.read()


def write_text(path, text):
    with open(path, "w", encoding="utf-8", errors="surrogateescape") as f:
        f.write(text)


# ------------------------------------------------------------------
# Index smali files once (fast single pass across all smali* dirs)
# ------------------------------------------------------------------
smali_files = []
for sdir in sorted(glob.glob(os.path.join(base, "smali*"))):
    if not os.path.isdir(sdir):
        continue
    for root, _, files in os.walk(sdir):
        for fn in files:
            if fn.endswith(".smali"):
                smali_files.append(os.path.join(root, fn))

if not smali_files:
    warn(f"No smali files found under {base}")
else:
    ok(f"Indexed {len(smali_files)} smali files")

nova_candidates = []
acorn_candidates = []
photon_candidates = []
palette_candidates = []
surface_elev_candidates = []
divider_candidates = []
gecko_candidates = []

rgb_call_re = re.compile(
    r"invoke-static\s+\{[vp]\d+,\s*[vp]\d+,\s*[vp]\d+\},\s+L[^;]+;->\w+\(III\)J"
)

for fp in smali_files:
    txt = read_text(fp)
    low = txt.lower()
    if "0xff1d1b1fl" in low and "0xff180e30l" in low:
        nova_candidates.append(fp)
    if "0xff11042bl" in low and "0xff20163al" in low and "0xff0d0321l" in low:
        acorn_candidates.append(fp)
    if "0xff15141al" in low and "0xff1c1b22l" in low:
        photon_candidates.append(fp)
    if "(III)J" in txt and len(rgb_call_re.findall(txt)) >= 30:
        palette_candidates.append(fp)
    if "Ljava/lang/Math;->log(D)D" in txt and "0x40900000" in low:
        surface_elev_candidates.append(fp)
    if '"ADDRESSBAR_HORIZONTAL_DIVIDER"' in txt:
        divider_candidates.append(fp)
    if "-0xd5d5d2" in low:
        gecko_candidates.append(fp)


# ------------------------------------------------------------------
# 1. Compose NovaColors (dark greys + dark/private violets +
#    tab-bar/status-bar accentSubtle gradient stops -> pure black)
#    Found dynamically by ARGB hex signature (survives R8 renames).
# ------------------------------------------------------------------
if not nova_candidates:
    warn("NovaColors smali target NOT found (0xff1d1b1fL + 0xff180e30L vanished)")
else:
    # Dark greys (Gray65..Gray90, covering BOTH Dark and OLED/Darkest schemes)
    # + Dark/Private violet family + Dark/OLED/Private accentSubtle gradient stops.
    # Intentionally leaves Gray55 (#ff515054) and Gray60 (#ff3f3e42) intact for
    # subtle 1dp borders, OLED text selection highlight, and PlayPause/TabGroup contrast.
    nova_wide_hexes = [
        # Dark & OLED surfaces
        "ff312f33",  # NovaGray65 (Dark surfaceVariant/Bright/ContainerHighest, OLED surfaceVariant/Selected)
        "ff252428",  # NovaGray70 (Dark surfaceContainerHigh)
        "ff1d1b1f",  # NovaGray75 (Dark background/surface/surfaceContainer, SharedTabItemUi)
        "ff171519",  # NovaGray80 (Dark surfaceContainerLow, OLED surfaceBright/ContainerHighest)
        "ff131215",  # NovaGray85 (Dark surfaceContainerLowest/surfaceDim)
        "ff121114",  # NovaGray90 (OLED surfaceContainerHigh/Low/tertiaryContainer/layer3)
        # Private / dark violet family
        "ff180e30",  # NovaVioletDesaturated90 (Private background/surface/container, Dark tertiaryContainer)
        "ff281d44",  # NovaVioletDesaturated80 (Private surfaceVariant/Bright/Highest + Private accentSubtle)
        "ff3e315f",  # NovaVioletDesaturated70 (Dark secondaryContainer)
        "ff584a7d",  # NovaVioletDesaturated60 (Private surfaceTint/ContainerSelected)
        "ff3e2976",  # NovaViolet70 (Dark/Private inversePrimary, Private secondaryContainer, OLED primaryContainer)
        "ff5939a8",  # NovaViolet60 (Dark/Private primaryContainer)
        "80180e30",  # NovaVioletDesaturated90A50
        "b2180e30",  # NovaVioletDesaturated90A70
        # Tab bar / status bar accentSubtle gradient end (Dark & OLED)
        "80711d08",  # NovaOrange70A50
    ]
    total_nova = 0
    for fp in nova_candidates:
        rel = os.path.relpath(fp, base)
        txt = read_text(fp)
        orig = txt
        missing = []
        file_hits = 0
        for hx in nova_wide_hexes:
            pat = re.compile(rf"\b0x{hx}L\b", re.I)
            txt, n = pat.subn("0xff000000L", txt)
            file_hits += n
            if n == 0:
                missing.append(f"0x{hx}L")

        # NovaVioletDesaturated90A40 (0x66180e30): Dark & OLED accentSubtle gradient start.
        # In smali this is loaded via `const v0, 0x66180e30` -> Color(int).
        # Replacing with `-0x1000000` (signed 32-bit 0xFF000000) yields opaque #ff000000.
        pat_a40_int = re.compile(r"(\bconst(?:/32)?\s+[vp]\d+,\s+)0x66180e30\b", re.I)
        txt, n_int = pat_a40_int.subn(r"\g<1>-0x1000000", txt)
        pat_a40_wide = re.compile(r"\b0x66180e30L\b", re.I)
        txt, n_wide = pat_a40_wide.subn("0xff000000L", txt)
        n_a40 = n_int + n_wide
        file_hits += n_a40
        if n_a40 == 0:
            missing.append("0x66180e30 (VioletDesaturated90A40 tab/status gradient)")

        if txt != orig:
            write_text(fp, txt)
        total_nova += file_hits
        ok(f"NovaColors ({rel}): {file_hits} constants -> black")
        if missing:
            warn(f"NovaColors ({rel}): missing expected constants: {', '.join(missing)}")
    if total_nova == 0:
        warn("NovaColors matched 0 constants overall")


# ------------------------------------------------------------------
# 2. Compose AcornColors inline Private palette -> pure black
# ------------------------------------------------------------------
if not acorn_candidates:
    warn("AcornColors smali target NOT found (0xff11042bL/0xff20163aL/0xff0d0321L vanished)")
else:
    acorn_hexes = [
        "ff11042b",  # Private layerGradientStart + surfaceContainerLow
        "ff20163a",  # Private surfaceContainerHigh
        "ff0d0321",  # Private surfaceContainerLowest + surfaceDim
        "ff332752",  # Private outlineVariant (new in 2.55)
    ]
    for fp in acorn_candidates:
        rel = os.path.relpath(fp, base)
        txt = read_text(fp)
        orig = txt
        missing = []
        file_hits = 0
        for hx in acorn_hexes:
            pat = re.compile(rf"\b0x{hx}L\b", re.I)
            txt, n = pat.subn("0xff000000L", txt)
            file_hits += n
            if n == 0:
                missing.append(f"0x{hx}L")
        if txt != orig:
            write_text(fp, txt)
        ok(f"AcornColors ({rel}): {file_hits} private inline constants -> black")
        if missing:
            warn(f"AcornColors ({rel}): missing expected constants: {', '.join(missing)}")


# ------------------------------------------------------------------
# 3. Compose PhotonColors DarkGrey90 (#ff15141a) -> pure black
# ------------------------------------------------------------------
if not photon_candidates:
    warn("PhotonColors smali target NOT found (0xff15141aL + 0xff1c1b22L vanished)")
else:
    for fp in photon_candidates:
        rel = os.path.relpath(fp, base)
        txt = read_text(fp)
        txt2, n = re.subn(r"\b0xff15141aL\b", "0xff000000L", txt, flags=re.I)
        if n > 0:
            write_text(fp, txt2)
            ok(f"PhotonColors ({rel}): {n} DarkGrey90 constant(s) -> black")
        else:
            warn(f"PhotonColors ({rel}): 0xFF15141AL matched 0 times")


# ------------------------------------------------------------------
# 4. Compose Material 3 ColorDarkTokens (Neutral4/6/10/12/17/22/24
#    + NeutralVariant30 -> Neutral0 pure black, leaving Light untouched)
# ------------------------------------------------------------------
if not palette_candidates:
    warn("Material3 PaletteTokens smali target NOT found")
else:
    const_re = re.compile(r"const(?:/16|/4)?\s+([vp]\d+),\s+(-?0x[0-9a-f]+)", re.I)
    invoke_rgb_re = re.compile(
        r"invoke-static\s+\{([vp]\d+),\s*([vp]\d+),\s*([vp]\d+)\},\s+L[^;]+;->\w+\(III\)J"
    )
    class_re = re.compile(r"^\.class\s+.*?(L[^;]+;)", re.M)
    dark_rgb_targets = {
        (0x0F, 0x0D, 0x13): "Neutral4",
        (0x14, 0x12, 0x18): "Neutral6",
        (0x1D, 0x1B, 0x20): "Neutral10",
        (0x21, 0x1F, 0x26): "Neutral12",
        (0x2B, 0x29, 0x30): "Neutral17",
        (0x36, 0x34, 0x3B): "Neutral22",
        (0x3B, 0x38, 0x3E): "Neutral24",
        (0x49, 0x45, 0x4F): "NeutralVariant30",
    }

    patched_m3 = False
    for pfp in palette_candidates:
        ptxt = read_text(pfp)
        cm = class_re.search(ptxt)
        if not cm:
            continue
        pcls = cm.group(1)
        sput_re = re.compile(rf"sput-wide\s+[vp]\d+,\s+{re.escape(pcls)}->(\w+):J")
        regs = {}
        last_rgb = None
        rgb_to_field = {}
        for line in ptxt.splitlines():
            s = line.strip()
            mc = const_re.match(s)
            if mc:
                regs[mc.group(1)] = int(mc.group(2), 16)
                continue
            mi = invoke_rgb_re.match(s)
            if mi:
                r = regs.get(mi.group(1))
                g = regs.get(mi.group(2))
                b = regs.get(mi.group(3))
                if r is not None and g is not None and b is not None:
                    last_rgb = (r, g, b)
                continue
            ms = sput_re.match(s)
            if ms and last_rgb is not None:
                rgb_to_field[last_rgb] = ms.group(1)

        black_field = rgb_to_field.get((0, 0, 0))
        n6_field = rgb_to_field.get((0x14, 0x12, 0x18))
        if not black_field or not n6_field:
            continue

        dark_fields = {}
        missing_tokens = []
        for rgb, tname in dark_rgb_targets.items():
            fld = rgb_to_field.get(rgb)
            if fld:
                dark_fields[fld] = tname
            else:
                missing_tokens.append(tname)
        if missing_tokens:
            warn(f"PaletteTokens ({os.path.relpath(pfp, base)}): missing {', '.join(missing_tokens)}")

        # Find ColorDarkTokens: class(es) reading PaletteTokens.Neutral6
        n6_needle = f"{pcls}->{n6_field}:J"
        dark_token_files = []
        for sfp in smali_files:
            if sfp == pfp:
                continue
            stxt = read_text(sfp)
            if n6_needle in stxt and "sget-wide" in stxt:
                dark_token_files.append((sfp, stxt))

        if not dark_token_files:
            warn(f"ColorDarkTokens NOT found (no reader of {n6_needle})")
            continue

        for dfp, dtxt in dark_token_files:
            drel = os.path.relpath(dfp, base)
            total_sub = 0
            for fld in dark_fields:
                pat = re.compile(
                    rf"(sget-wide\s+[vp]\d+,\s+{re.escape(pcls)}->){re.escape(fld)}(:J)"
                )
                dtxt, n = pat.subn(rf"\g<1>{black_field}\g<2>", dtxt)
                total_sub += n
            if total_sub > 0:
                write_text(dfp, dtxt)
                ok(
                    f"ColorDarkTokens ({drel}, via {pcls}->{black_field}): "
                    f"{total_sub} dark neutral references -> Neutral0 black"
                )
                patched_m3 = True
            else:
                warn(f"ColorDarkTokens ({drel}): matched 0 dark neutral sget-wide lines")
    if not patched_m3:
        warn("Material3 ColorDarkTokens patch did not apply to any class")


# ------------------------------------------------------------------
# 5. Compose Material 3 Tonal Elevation Tint Killer (Surface.kt)
#    Zeroes the 4.5f and 2.0f alpha constants in surfaceColorAtElevation
#    so elevated Compose Surfaces stay #ff000000 instead of grey-tinted.
# ------------------------------------------------------------------
if not surface_elev_candidates:
    warn("Compose Surface.kt tonal elevation formula (Math.log + 4.5f) NOT found")
else:
    method_re = re.compile(r"(\.method\b.*?^\.end method)", re.S | re.M)
    patched_elev = 0
    for fp in surface_elev_candidates:
        rel = os.path.relpath(fp, base)
        txt = read_text(fp)

        def patch_elev_method(m):
            global patched_elev
            body = m.group(1)
            if "Ljava/lang/Math;->log(D)D" not in body or "0x40900000" not in body.lower():
                return body
            body2, n1 = re.subn(
                r"const/high16\s+([vp]\d+),\s+0x40900000\b[^\n]*",
                r"const \1, 0x0",
                body,
                flags=re.I,
            )
            body2, n2 = re.subn(
                r"const/high16\s+([vp]\d+),\s+0x40000000\b[^\n]*",
                r"const \1, 0x0",
                body2,
                flags=re.I,
            )
            if n1 > 0 and n2 > 0:
                patched_elev += n1 + n2
                return body2
            warn(f"Surface.kt ({rel}): expected both 4.5f and 2.0f in elevation method (got {n1}, {n2})")
            return body

        new_txt = method_re.sub(patch_elev_method, txt)
        if new_txt != txt:
            write_text(fp, new_txt)
            ok(f"Compose tonal elevation disabled ({rel}): {patched_elev} constants zeroed")
    if patched_elev == 0:
        warn("Compose tonal elevation killer matched 0 constants")


# ------------------------------------------------------------------
# 6. GeckoView loading/cover background (#ff2a2a2e = -0xd5d5d2 -> #ff000000)
# ------------------------------------------------------------------
if not gecko_candidates:
    warn("GeckoView loading background (-0xd5d5d2) NOT found in any smali file")
else:
    gecko_total = 0
    gecko_files = []
    for fp in gecko_candidates:
        rel = os.path.relpath(fp, base)
        if "GeckoView.smali" not in rel and "GeckoEngineView.smali" not in rel:
            # Only patch files actually related to GeckoView / coverUntilFirstPaint
            if "coverUntilFirstPaint" not in read_text(fp):
                continue
        txt = read_text(fp)
        txt2, n = re.subn(r"-0xd5d5d2\b", "-0x1000000", txt, flags=re.I)
        if n > 0:
            write_text(fp, txt2)
            gecko_total += n
            gecko_files.append(f"{rel}({n})")
    if gecko_total >= 3:
        ok(f"GeckoView loading background -> black: {gecko_total} hits in {', '.join(gecko_files)}")
    elif gecko_total > 0:
        warn(f"GeckoView loading background patched only {gecko_total} hits (<3 expected): {', '.join(gecko_files)}")
    else:
        warn("GeckoView loading background matched 0 hits")


# ------------------------------------------------------------------
# 7. Address bar horizontal divider removed
#    Found dynamically via "ADDRESSBAR_HORIZONTAL_DIVIDER" testTag.
# ------------------------------------------------------------------
if not divider_candidates:
    warn('Address bar divider NOT found ("ADDRESSBAR_HORIZONTAL_DIVIDER" vanished)')
else:
    div_invoke_re = re.compile(
        r"^([ \t]*)invoke-static(?:/range)?\s+\{[^}]+\},\s+L[^;]+;->\w+\(L[^;]+;FJL[^;]+;II\)V\s*$"
    )
    div_patched = 0
    for fp in divider_candidates:
        rel = os.path.relpath(fp, base)
        lines = read_text(fp).splitlines(True)
        in_window = False
        window_left = 0
        changed = False
        for i, line in enumerate(lines):
            if '"ADDRESSBAR_HORIZONTAL_DIVIDER"' in line:
                in_window = True
                window_left = 120
                continue
            if in_window:
                window_left -= 1
                m = div_invoke_re.match(line)
                if m:
                    lines[i] = f"{m.group(1)}nop\n"
                    div_patched += 1
                    changed = True
                    in_window = False
                elif window_left <= 0 or line.startswith(".end method"):
                    in_window = False
        if changed:
            write_text(fp, "".join(lines))
            ok(f"Address bar divider removed ({rel}): {div_patched} call(s) nopped")
    if div_patched == 0:
        warn("Address bar divider testTag found, but HorizontalDivider invoke signature matched 0 times")


# ------------------------------------------------------------------
# 8. XML styles: kill Material 3 View elevation overlay tint
# ------------------------------------------------------------------
sv_path = os.path.join(base, "res", "values", "styles.xml")
if not os.path.isfile(sv_path):
    warn("res/values/styles.xml NOT found")
else:
    txt = read_text(sv_path)
    orig = txt
    txt, n_en = re.subn(
        r'<item name="elevationOverlayEnabled">true</item>',
        '<item name="elevationOverlayEnabled">false</item>',
        txt,
    )
    txt, n_cp = re.subn(
        r'<item name="elevationOverlayColor">\?colorPrimary</item>',
        '<item name="elevationOverlayColor">@android:color/transparent</item>',
        txt,
    )
    txt, n_cs = re.subn(
        r'<item name="elevationOverlayColor">\?colorOnSurface</item>',
        '<item name="elevationOverlayColor">@android:color/transparent</item>',
        txt,
    )
    if txt != orig:
        write_text(sv_path, txt)
        modified_xmls.add(sv_path)
    if n_en == 0 or (n_cp + n_cs) == 0:
        warn(f"styles.xml elevation overlay partial/zero match (enabled={n_en}, colorPrimary={n_cp}, colorOnSurface={n_cs})")
    else:
        ok(f"styles.xml elevation overlay disabled (enabled={n_en}, colorPrimary={n_cp}, colorOnSurface={n_cs})")


# ------------------------------------------------------------------
# 9. XML colors: helper to patch named <color> elements with exact audit
# ------------------------------------------------------------------
def patch_xml_colors(rel_path, keys, label):
    fp = os.path.join(base, rel_path)
    if not os.path.isfile(fp):
        warn(f"{label}: {rel_path} NOT found")
        return
    txt = read_text(fp)
    orig = txt
    hits = 0
    missing = []
    for k in keys:
        pat = re.compile(rf'(<color name="{re.escape(k)}">)[^<]*(</color>)')
        txt, n = pat.subn(r"\g<1>#ff000000\g<2>", txt)
        hits += n
        if n == 0:
            missing.append(k)
    if txt != orig:
        write_text(fp, txt)
        modified_xmls.add(fp)
    ok(f"{label} ({rel_path}): {hits}/{len(keys)} color keys -> #ff000000")
    if missing:
        warn(f"{label} ({rel_path}): missing keys: {', '.join(missing)}")


# 9a. res/values/colors.xml — M3 dark scheme, legacy dark surfaces,
#     Nova dark/private palette, Photon dark layers, explicit OLED & Private tokens
values_color_keys = [
    # M3 dark neutral palette + M3 dark system surfaces
    "m3_ref_palette_neutral4",
    "m3_ref_palette_neutral6",
    "m3_ref_palette_neutral10",
    "m3_ref_palette_neutral12",
    "m3_ref_palette_neutral17",
    "m3_ref_palette_neutral20",
    "m3_ref_palette_neutral22",
    "m3_ref_palette_neutral24",
    "m3_sys_color_dark_background",
    "m3_sys_color_dark_surface",
    "m3_sys_color_dark_surface_dim",
    "m3_sys_color_dark_surface_bright",
    "m3_sys_color_dark_surface_container",
    "m3_sys_color_dark_surface_container_high",
    "m3_sys_color_dark_surface_container_highest",
    "m3_sys_color_dark_surface_container_low",
    "m3_sys_color_dark_surface_container_lowest",
    "m3_sys_color_dark_surface_variant",
    # Legacy Material / AppCompat / CardView / Snackbar dark surfaces
    "design_dark_default_color_background",
    "design_dark_default_color_surface",
    "cardview_dark_background",
    "design_snackbar_background_color",
    "material_grey_800",
    "material_grey_850",
    "material_grey_900",
    # Fenix Nova dark greys (Gray65..90) + dark/private violet family
    "novaGray65",
    "novaGray70",
    "novaGray75",
    "novaGray80",
    "novaGray85",
    "novaGray90",
    "novaViolet60",
    "novaViolet70",
    "novaVioletDesaturated60",
    "novaVioletDesaturated70",
    "novaVioletDesaturated80",
    "novaVioletDesaturated90",
    "novaVioletDesaturated90A70",
    # Legacy Photon dark surfaces/layers
    "photonDarkGrey90",
    "photonDarkGrey30",
    "photonInk50",
    "photonInk90",
    "photonViolet90",
    # Private browsing explicit surfaces & containers (live in values/colors.xml, not values-night!)
    "fx_mobile_private_background",
    "fx_mobile_private_surface",
    "fx_mobile_private_surface_bright",
    "fx_mobile_private_surface_container",
    "fx_mobile_private_surface_container_high",
    "fx_mobile_private_surface_container_highest",
    "fx_mobile_private_surface_container_low",
    "fx_mobile_private_surface_container_lowest",
    "fx_mobile_private_surface_container_selected",
    "fx_mobile_private_surface_dim",
    "fx_mobile_private_surface_variant",
    "fx_mobile_private_sheet_outline",
    "fx_mobile_private_outline_variant",
    "fx_mobile_private_layer_color_2",
    "fx_mobile_private_layer_color_3",
    "fx_mobile_private_primary_container",
    "fx_mobile_private_secondary_container",
    "fx_mobile_private_tertiary_container",
    "homepage_tab_edge_to_edge_private_toolbar_outline",
    "protections_dashboard_chip_background_private",
    "protections_dashboard_gradient_start_private",
    "protections_dashboard_gradient_end_private",
    "mozac_additional_note_background",
    # Upstream OLED ("Darkest") explicit surfaces & containers (so Darkest is also true black)
    "fx_mobile_oled_background",
    "fx_mobile_oled_surface",
    "fx_mobile_oled_surface_bright",
    "fx_mobile_oled_surface_container",
    "fx_mobile_oled_surface_container_high",
    "fx_mobile_oled_surface_container_highest",
    "fx_mobile_oled_surface_container_low",
    "fx_mobile_oled_surface_container_lowest",
    "fx_mobile_oled_surface_container_selected",
    "fx_mobile_oled_surface_dim",
    "fx_mobile_oled_sheet_outline",
    "fx_mobile_oled_outline_variant",
    "fx_mobile_oled_primary_container",
    "fx_mobile_oled_secondary_container",
    "fx_mobile_oled_tertiary_container",
]
patch_xml_colors("res/values/colors.xml", values_color_keys, "Base palette + OLED/Private surfaces")

# 9b. res/values-night/colors.xml — Night surfaces, containers, splash, homepage gradient, widgets
#     NOTE: Deliberately preserves fx_mobile_primary (#ffcdb7ff), accent_normal_theme,
#     fx_mobile_tertiary, and fx_mobile_on_* so buttons, switches, checkboxes, and links stay visible.
values_night_keys = [
    "fx_mobile_background",
    "fx_mobile_surface",
    "fx_mobile_surface_bright",
    "fx_mobile_surface_container",
    "fx_mobile_surface_container_high",
    "fx_mobile_surface_container_highest",
    "fx_mobile_surface_container_low",
    "fx_mobile_surface_container_lowest",
    "fx_mobile_surface_container_selected",
    "fx_mobile_surface_dim",
    "fx_mobile_surface_variant",
    "fx_mobile_layer_color_2",
    "fx_mobile_sheet_outline",
    "fx_mobile_primary_container",
    "fx_mobile_secondary_container",
    "fx_mobile_tertiary_container",
    "fx_mobile_splashscreen_background",
    "homepage_edge_to_edge_gradient_start",
    "homepage_edge_to_edge_gradient_end",
    "glance_colorSurface",
    "glance_colorWidgetBackground",
    "search_bar_widget_background",
    "search_bar_widget_button_background",
    "search_bar_widget_divider",
    "protections_dashboard_chip_background",
    "protections_dashboard_gradient_start",
    "protections_dashboard_gradient_end",
]
patch_xml_colors("res/values-night/colors.xml", values_night_keys, "Night surfaces + splash + gradients + widgets")

# 9c. res/values-night-v31/colors.xml — Android 12+ Glance widget night overrides
patch_xml_colors(
    "res/values-night-v31/colors.xml",
    ["glance_colorSurface", "glance_colorWidgetBackground"],
    "Android 12+ Glance widget night overrides",
)

# 9d. Splash purple (#ff210340 / #210340) & dark onboarding gradient (#ff29074c) across res/ XML
splash_hits = 0
splash_files = 0
for root, _, files in os.walk(os.path.join(base, "res")):
    for fn in files:
        if not fn.endswith(".xml"):
            continue
        fp = os.path.join(root, fn)
        txt = read_text(fp)
        orig = txt
        txt, n1 = re.subn(r"#(?:ff)?210340\b", "#ff000000", txt, flags=re.I)
        n2 = 0
        if "drawable-night" in root:
            txt, n2 = re.subn(r"#ff29074c\b", "#ff000000", txt, flags=re.I)
        if n1 + n2 > 0:
            write_text(fp, txt)
            modified_xmls.add(fp)
            splash_hits += n1 + n2
            splash_files += 1
if splash_hits > 0:
    ok(f"Splash & dark onboarding purple -> black: {splash_hits} hits across {splash_files} XML files")
else:
    warn("Splash/dark onboarding purple (#210340 / #ff29074c) matched 0 XML occurrences")


# ------------------------------------------------------------------
# 10. Strip undeclared Glance attribute (upstream 2.53.0+) so aapt2 links
# ------------------------------------------------------------------
glance_hits = 0
glance_files = 0
for root, _, files in os.walk(os.path.join(base, "res")):
    for fn in files:
        if not (fn.startswith("glance_") and fn.endswith(".xml")):
            continue
        fp = os.path.join(root, fn)
        txt = read_text(fp)
        txt2, n = re.subn(r' app:glance_isTopLevelLayout="[^"]*"', "", txt)
        if n > 0:
            write_text(fp, txt2)
            modified_xmls.add(fp)
            glance_hits += n
            glance_files += 1
if glance_hits > 0:
    ok(f"Stripped undeclared app:glance_isTopLevelLayout: {glance_hits} attrs in {glance_files} files")
else:
    warn("app:glance_isTopLevelLayout matched 0 files (upstream may have fixed it)")


# ------------------------------------------------------------------
# 11. Sanity-check every modified XML parses cleanly
# ------------------------------------------------------------------
xml_errors = 0
for xfp in sorted(modified_xmls):
    try:
        ET.parse(xfp)
    except ET.ParseError as exc:
        xml_errors += 1
        warn(f"XML parse error in {os.path.relpath(xfp, base)}: {exc}")
if xml_errors > 0:
    sys.exit(f"[OLED] FATAL: {xml_errors} modified XML file(s) failed well-formedness check")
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
