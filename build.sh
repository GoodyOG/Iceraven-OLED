#!/bin/bash
set -e

# Decompile with Apktool (decode resources + classes)
wget -q https://github.com/iBotPeaches/Apktool/releases/download/v2.11.0/apktool_2.11.0.jar -O apktool.jar
java -jar apktool.jar d iceraven.apk -o iceraven-patched
rm -rf iceraven-patched/META-INF

# ============================================================
# NOTE (Iceraven 2.55+): the APK is now R8-obfuscated.
# Every mozilla.components.* and androidx.* class AND field name is
# renamed (verified: 21,624 of 39,847 classes have <=3-char names),
# so the old *.smali patches (PhotonColors, NovaColors, AcornColorsKt,
# ColorDarkTokens, AcornGradientSchemeKt, GeckoView, HorizontalDivider)
# matched nothing and silently did nothing.
# The palette now lives in RESOURCES, which are NOT obfuscated.
# ============================================================

# ---- Nova palette: dark surfaces + private violet family -> black ----
NV=iceraven-patched/res/values/colors.xml
if [ -f "$NV" ]; then
  sed -i 's|#ff515054|#ff000000|g; s|#ff3f3e42|#ff000000|g; s|#ff312f33|#ff000000|g; s|#ff252428|#ff000000|g; s|#ff1d1b1f|#ff000000|g; s|#ff171519|#ff000000|g; s|#ff131215|#ff000000|g; s|#ff121114|#ff000000|g' "$NV"
  sed -i 's|#ff180e30|#ff000000|g; s|#ff281d44|#ff000000|g; s|#ff3e315f|#ff000000|g; s|#ff584a7d|#ff000000|g; s|#b2180e30|#ff000000|g' "$NV"
  echo "[OLED] Nova palette -> black"
fi

# ---- dark theme surface roles -> black (night only, keeps light theme sane) ----
CN=iceraven-patched/res/values-night/colors.xml
if [ -f "$CN" ]; then
  for K in fx_mobile_surface fx_mobile_background fx_mobile_private_surface fx_mobile_surface_bright fx_mobile_surface_container fx_mobile_surface_container_high fx_mobile_surface_container_highest fx_mobile_surface_container_low fx_mobile_surface_container_lowest fx_mobile_surface_container_selected fx_mobile_surface_dim fx_mobile_surface_variant fx_mobile_layer_color_2 fx_mobile_sheet_outline search_bar_widget_background search_bar_widget_button_background search_bar_widget_divider; do
    sed -i "s|<color name=\"$K\">[^<]*</color>|<color name=\"$K\">#ff000000</color>|g" "$CN"
  done
  echo "[OLED] night surface roles -> black"
fi

# ---- splash background (logo drawable untouched) ----
find iceraven-patched/res -name '*.xml' -exec sed -i 's/#ff210340/#ff000000/g; s/#210340/#ff000000/g' {} +

# ---- purple homepage gradient + glance widget backgrounds -> black ----
find iceraven-patched/res -name '*.xml' -exec sed -i 's/#ff0a1a3b/#ff000000/g; s/#ff293564/#ff000000/g; s/#ff20333d/#ff000000/g' {} +

# Strip undeclared Glance attribute (upstream 2.53.0) so aapt2 can link
find iceraven-patched/res -name 'glance_*.xml' -exec sed -i 's/ app:glance_isTopLevelLayout="[^"]*"//' {} +

# Recompile the APK
java -jar apktool.jar b iceraven-patched -o iceraven-patched.apk --use-aapt2

# Align the APK (signing happens in the workflow with the release keystore)
zipalign -f 4 iceraven-patched.apk iceraven-patched-signed.apk

# Clean up
rm -rf iceraven-patched iceraven-patched.apk apktool.jar
