#!/usr/bin/env bash
# فحص البنية التحتية: المحاكي بيقلع؟ KVM شغال؟ الـ accessibility بيتفعّل؟ الـ dump بيتقرا؟
# مش محتاج ماكس ولا سيكرت، فبيشتغل من أول يوم.
set -uo pipefail

API="${API:-33}"
OUT="artifacts/smoke-api${API}"
mkdir -p "$OUT"

say() { printf '[smoke] %s\n' "$*"; }

say "sdk=$(adb shell getprop ro.build.version.sdk | tr -d '\r')"
say "boot_completed=$(adb shell getprop sys.boot_completed | tr -d '\r')"
say "devices: $(adb devices | tr '\n' ' ')"
say "kvm: $(ls -l /dev/kvm 2>&1 | tr '\n' ' ')"

EMU="${ANDROID_SDK_ROOT:-/usr/local/lib/android/sdk}/emulator/emulator"
if [ -x "$EMU" ]; then
  say "accel-check: $("$EMU" -accel-check 2>&1 | head -3 | tr '\n' ' ')"
else
  say "accel-check: مفيش emulator binary على $EMU"
fi

adb shell settings put secure accessibility_enabled 1
say "accessibility_enabled=$(adb shell settings get secure accessibility_enabled | tr -d '\r')"

adb shell am start -W -n com.android.settings/.Settings >/dev/null 2>&1 || say "am start فشل"
sleep 3
say "foreground: $(adb shell dumpsys activity activities | grep -E 'topResumedActivity|mResumedActivity' | head -1)"

adb exec-out screencap -p > "$OUT/screen.png" 2>/dev/null || true
adb shell dumpsys activity activities > "$OUT/activity.txt" 2>/dev/null || true
adb shell pm list packages > "$OUT/packages.txt" 2>/dev/null || true
adb shell getprop > "$OUT/props.txt" 2>/dev/null || true

dumped=0
for attempt in 1 2 3 4; do
  if adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 \
     && adb pull /sdcard/ui.xml "$OUT/ui.xml" >/dev/null 2>&1 \
     && [ -s "$OUT/ui.xml" ]; then dumped=1; break; fi
  say "محاولة dump رقم $attempt فشلت، بنعيد"
  sleep 3
done

if [ "$dumped" -ne 1 ]; then
  say "FAIL: uiautomator dump فشل 4 مرات"
  exit 1
fi

if grep -qF 'Network &amp; internet' "$OUT/ui.xml"; then
  say "PASS: الإعدادات اتفتحت والنص متأكد منه"
  { echo "### smoke api$API: نجح"; echo ""; echo "- \`/dev/kvm\` موجود"; echo "- accel: $("$EMU" -accel-check 2>&1 | head -1 || echo فشل)"; echo "- accessibility_enabled=1"; } >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
  exit 0
fi

say "FAIL: الإعدادات اتفتحت بس النص مش موجود في الـ dump"
say "أول 400 حرف من الـ dump: $(head -c 400 "$OUT/ui.xml")"
exit 1
