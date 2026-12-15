#!/bin/bash
set -e

wget -q https://github.com/iBotPeaches/Apktool/releases/download/v2.11.0/apktool_2.11.0.jar -O apktool.jar
java -jar apktool.jar d iceraven.apk -o iceraven-patched
rm -rf iceraven-patched/META-INF

# ============================================================
# Iceraven 2.55 turned on R8 obfuscation (Bug 2071819), so every
# *.smali class-path patch is dead. Colours come from RESOURCES.
#
# The grey panels are NOT a palette value: the app theme inherits
# Material3's elevation overlay
#     elevationOverlayColor = ?colorPrimary   (light lavender)
#     elevationOverlayEnabled = true
# so every elevated surface is painted as
#     base surface colour + primary * elevation alpha
# e.g. black + lavender = #26272c / #2a2a2e (values that exist
# nowhere in the dex or in resources -> they are blended).
# Blackening the base colours can never remove that film.
# ============================================================

# ---- kill the Material3 elevation tint ----
SV=iceraven-patched/res/values/styles.xml
if [ -f "$SV" ]; then
  sed -i 's|<item name="elevationOverlayEnabled">true</item>|<item name="elevationOverlayEnabled">false</item>|g' "$SV"
  sed -i 's|<item name="elevationOverlayColor">?colorPrimary</item>|<item name="elevationOverlayColor">@android:color/transparent</item>|g' "$SV"
  sed -i 's|<item name="elevationOverlayColor">?colorOnSurface</item>|<item name="elevationOverlayColor">@android:color/transparent</item>|g' "$SV"
  echo "[OLED] elevation overlay tint disabled"
fi

# ---- M3 dark scheme -> black ----
MV=iceraven-patched/res/values/colors.xml
if [ -f "$MV" ]; then
  sed -i -E 's@<color name="m3_ref_palette_neutral(4|6|10|12|17|20|22|24)">[^<]*</color>@<color name="m3_ref_palette_neutral\1">#ff000000</color>@g' "$MV"
  sed -i -E 's@<color name="m3_sys_color_dark_(background|surface|surface_dim|surface_bright|surface_container|surface_container_high|surface_container_highest|surface_container_low|surface_container_lowest|surface_variant)">[^<]*</color>@<color name="m3_sys_color_dark_\1">#ff000000</color>@g' "$MV"
  echo "[OLED] M3 dark scheme -> black"

  # ---- Fenix Nova palette (dark greys + private violet) -> black ----
  sed -i 's|#ff515054|#ff000000|g; s|#ff3f3e42|#ff000000|g; s|#ff312f33|#ff000000|g; s|#ff252428|#ff000000|g; s|#ff1d1b1f|#ff000000|g; s|#ff171519|#ff000000|g; s|#ff131215|#ff000000|g; s|#ff121114|#ff000000|g' "$MV"
  sed -i 's|#ff180e30|#ff000000|g; s|#ff281d44|#ff000000|g; s|#ff3e315f|#ff000000|g; s|#ff584a7d|#ff000000|g; s|#b2180e30|#ff000000|g' "$MV"
  echo "[OLED] Nova palette -> black"
fi

# ---- dark theme semantic roles -> black ----
CN=iceraven-patched/res/values-night/colors.xml
if [ -f "$CN" ]; then
  for K in fx_mobile_surface fx_mobile_background fx_mobile_private_surface fx_mobile_surface_bright fx_mobile_surface_container fx_mobile_surface_container_high fx_mobile_surface_container_highest fx_mobile_surface_container_low fx_mobile_surface_container_lowest fx_mobile_surface_container_selected fx_mobile_surface_dim fx_mobile_surface_variant fx_mobile_layer_color_2 fx_mobile_sheet_outline search_bar_widget_background search_bar_widget_button_background search_bar_widget_divider; do
    sed -i "s|<color name=\"$K\">[^<]*</color>|<color name=\"$K\">#ff000000</color>|g" "$CN"
  done
  echo "[OLED] night semantic roles -> black"
fi

# ---- splash background (logo drawable untouched) ----
find iceraven-patched/res -name '*.xml' -exec sed -i 's/#ff210340/#ff000000/g; s/#210340/#ff000000/g' {} +

# ---- purple homepage gradient + glance widget backgrounds -> black ----
find iceraven-patched/res -name '*.xml' -exec sed -i 's/#ff0a1a3b/#ff000000/g; s/#ff293564/#ff000000/g; s/#ff20333d/#ff000000/g' {} +

# Strip undeclared Glance attribute (upstream 2.53.0) so aapt2 can link
find iceraven-patched/res -name 'glance_*.xml' -exec sed -i 's/ app:glance_isTopLevelLayout="[^"]*"//' {} +

java -jar apktool.jar b iceraven-patched -o iceraven-patched.apk --use-aapt2
zipalign -f 4 iceraven-patched.apk iceraven-patched-signed.apk
rm -rf iceraven-patched iceraven-patched.apk apktool.jar
