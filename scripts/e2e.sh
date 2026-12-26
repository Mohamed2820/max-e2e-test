#!/usr/bin/env bash
# سيناريو واحد على محاكي واحد: ينزّل ماكس، يثبته، يفعّل اللي محتاجه، يبعت أمر عربي،
# ويتأكد إن الفعل حصل فعلاً (مش إن التطبيق رد بكلام).
# أي فشل بيطلع مع أدلة (screenshot + UI dump + dumpsys + logcat) في artifacts/.
set -euo pipefail

: "${SCENARIO:?SCENARIO مش متحدد}"
: "${API_LEVEL:?API_LEVEL مش متحدد}"
: "${COMMAND:?COMMAND مش متحدد}"
CMD_MODE="${CMD_MODE:-ui_ar}"
MAX_PKG="${MAX_PKG:-}"            # فاضي = يكتشف لوحده (release أو debug)
A11Y_CLASS="${A11Y_CLASS:-com.max.voicecontrol.service.MaxAccessibilityService}"
MAIN_ACTIVITY="${MAIN_ACTIVITY:-ai.max.agent.ui.MainActivity}"
MAIN_COMPONENT="${MAIN_COMPONENT:-}"
EXPECT_PKG="${EXPECT_PKG:-}"
EXPECT_TEXT="${EXPECT_TEXT:-}"
SETTLE_SECONDS="${SETTLE_SECONDS:-40}"
INPUT_TAP="${INPUT_TAP:-540 1900}"
SEND_TAP="${SEND_TAP:-980 1900}"
REPO="${REPO:-Mohamed2820/max-android-v2}"
ARTIFACT_NAME="${ARTIFACT_NAME:-max-apk}"
APK_RUN_ID="${APK_RUN_ID:-}"
APK_URL="${APK_URL:-}"
APK_RELEASE_TAG="${APK_RELEASE_TAG:-}"
ADBKB_URL="${ADBKB_URL:-https://raw.githubusercontent.com/senzhk/ADBKeyBoard/master/ADBKeyboard.apk}"

OUT="artifacts/${SCENARIO}-api${API_LEVEL}"
mkdir -p "$OUT" apk

log()  { printf '\n[e2e] %s\n' "$*"; }
warn() { printf '\n[e2e][warn] %s\n' "$*" >&2; }

# ---------- أدلة ----------
collect() {
  adb exec-out screencap -p > "$OUT/screen.png" 2>/dev/null || true
  cp -f "$OUT/screen.png" "$OUT/after.png" 2>/dev/null || true
  if adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; then
    adb pull /sdcard/ui.xml "$OUT/ui.xml" >/dev/null 2>&1 || true
  fi
  adb shell dumpsys activity activities > "$OUT/activity.txt" 2>/dev/null || true
  adb shell dumpsys accessibility   > "$OUT/accessibility.txt" 2>/dev/null || true
  adb shell dumpsys window          > "$OUT/window.txt" 2>/dev/null || true
  adb shell pm list packages        > "$OUT/packages.txt" 2>/dev/null || true
  adb shell getprop ro.build.version.sdk > "$OUT/api.txt" 2>/dev/null || true
  adb logcat -d -v time > "$OUT/logcat.txt" 2>/dev/null || true
  printf '%s\n' "$COMMAND" > "$OUT/command.txt"
  printf 'mode=%s api=%s expect_pkg=%s expect_text=%s\n' \
    "$CMD_MODE" "$API_LEVEL" "$EXPECT_PKG" "$EXPECT_TEXT" > "$OUT/scenario.txt"
  log "الأدلة اتحفظت في $OUT"
}

fail() {
  printf '\n[e2e][FAIL] %s\n' "$*" >&2
  collect || true
  {
    echo "### فشل: $SCENARIO (api $API_LEVEL)"
    echo ""
    echo "**السبب:** $*"
    echo ""
    echo "**الأمر:** \`$COMMAND\` (طريقة الإرسال: $CMD_MODE)"
    echo "**المتوقع:** باكدج \`$EXPECT_PKG\` ونص \`$EXPECT_TEXT\`"
    echo ""
    echo "**اللي كان في المقدمة وقت الفشل:**"
    echo '```'
    fg_line || true
    echo '```'
  } >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
  exit 1
}

# ---------- مساعدات ----------
fg_line() {
  adb shell dumpsys activity activities 2>/dev/null \
    | grep -E 'topResumedActivity|mResumedActivity' | head -1
}

fg_pkg() {
  fg_line | grep -oE 'u0 [A-Za-z0-9_.]+/' | head -1 | sed 's/^u0 //; s#/$##'
}

pkg_matches() {
  local cur="$1" list="$2" one
  [ -z "$list" ] && return 0
  [ -z "$cur" ] && return 1
  IFS=',' read -ra items <<< "$list"
  for one in "${items[@]}"; do
    [ "$one" = "$cur" ] && return 0
  done
  return 1
}

# ---------- 0) تنزيل الـ APK ----------
download_apk() {
  if [ -n "$APK_URL" ]; then
    log "بننزل الـ APK من الرابط"
    curl -fsSL -H "Authorization: Bearer ${GH_TOKEN:-}" -o apk/max.apk "$APK_URL" \
      || fail "تنزيل الـ APK من الرابط فشل. لو الريبو private، الـ PAT لازم يكون فيه Contents: read."
    return 0
  fi
  [ -n "${GH_TOKEN:-}" ] || fail "السيكرت MAX_READ_TOKEN مش موجود. لازم توكن fine-grained على $REPO بصلاحية Actions: read (وContents: read لو الـ APK على release)."

  if [ -n "$APK_RUN_ID" ]; then
    gh run download "$APK_RUN_ID" -R "$REPO" -n "$ARTIFACT_NAME" -D apk || fail "تنزيل الـ artifact فشل"
    return 0
  fi
  # 1) آخر release فيه apk
  if [ -n "$APK_RELEASE_TAG" ]; then
    gh release download "$APK_RELEASE_TAG" -R "$REPO" -p '*.apk' -D apk 2>/dev/null && return 0
  else
    gh release download -R "$REPO" -p '*.apk' -D apk 2>/dev/null && return 0
  fi
  # 2) آخر artifact
  local run_id
  run_id="$(gh api "repos/$REPO/actions/artifacts?name=$ARTIFACT_NAME&per_page=1" \
              --jq '.artifacts[0].workflow_run.id // empty' || true)"
  [ -n "$run_id" ] || fail "مفيش release فيه apk ولا artifact اسمه '$ARTIFACT_NAME' في $REPO."
  log "بننزل الـ artifact من run $run_id"
  gh run download "$run_id" -R "$REPO" -n "$ARTIFACT_NAME" -D apk || fail "تنزيل الـ artifact فشل"
}

# ---------- كتابة نص عربي ----------
setup_ime() {
  if adb shell ime list -s 2>/dev/null | grep -q 'adbkeyboard'; then return 0; fi
  log "بنثبت ADBKeyboard عشان نقدر نكتب عربي (adb input text بياخد ASCII بس)"
  curl -fsSL -o /tmp/adbkb.apk "$ADBKB_URL" || fail "تنزيل ADBKeyboard فشل"
  adb install -r /tmp/adbkb.apk >/dev/null 2>&1 || fail "تثبيت ADBKeyboard فشل"
  adb shell ime enable com.android.adbkeyboard/.AdbIME >/dev/null 2>&1 || true
  adb shell ime set com.android.adbkeyboard/.AdbIME >/dev/null 2>&1 || fail "تفعيل ADBKeyboard فشل"
}

type_text() {
  local text="$1" b64
  if printf '%s' "$text" | LC_ALL=C grep -q '[^ -~]'; then
    setup_ime
    b64="$(printf '%s' "$text" | base64 -w0)"
    adb shell am broadcast -a ADB_INPUT_B64 --es msg "$b64" 2>&1 | grep -q 'Broadcast completed' \
      || fail "إرسال النص العربي عبر ADBKeyboard فشل"
  else
    adb shell input text "$(printf '%s' "$text" | tr ' ' '%s')"
  fi
}

# ---------- 1) استنى الجهاز ----------
log "بنستنى المحاكي يقوم"
adb wait-for-device
deadline=$((SECONDS + 900))
while [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" != "1" ]; do
  [ $SECONDS -gt $deadline ] && fail "المحاكي ماقامش في 15 دقيقة"
  sleep 3
done
sdk="$(adb shell getprop ro.build.version.sdk | tr -d '\r')"
log "المحاكي جاهز، SDK=$sdk (المطلوب $API_LEVEL)"
[ "$sdk" = "$API_LEVEL" ] || warn "الـ SDK اللي قام ($sdk) مش المطلوب ($API_LEVEL)"

# ---------- 2) الـ APK ----------
if [ -z "${APK_PATH:-}" ]; then
  APK_PATH="$(find apk -name '*.apk' -type f 2>/dev/null | head -1 || true)"
fi
if [ -z "${APK_PATH:-}" ]; then
  download_apk
  APK_PATH="$(find apk -name '*.apk' -type f | head -1 || true)"
fi
[ -n "${APK_PATH:-}" ] && [ -f "$APK_PATH" ] || fail "مفيش APK خالص"

# لو الهاش متحدد، نتأكد إن الملف اللي نزل هو الملف المطلوب بالظبط
if [ -n "${APK_SHA256:-}" ]; then
  got="$(sha256sum "$APK_PATH" | cut -d' ' -f1)"
  if [ "$got" != "$APK_SHA256" ]; then
    fail "هاش الـ APK مش مطابق. اللي نزل: $got — المتوقع: $APK_SHA256. مش هنختبر ملف مش متأكدين منه."
  fi
  log "هاش الـ APK مطابق: ${got:0:16}…"
fi

abis="$(unzip -l "$APK_PATH" 2>/dev/null | grep -oE 'lib/[^/]+/' | sort -u | tr '\n' ' ' || true)"
log "الـ ABIs اللي في الـ APK: ${abis:-مفيش libs أصلًا (تطبيق Java/Kotlin خالص)}"
if [ -n "$abis" ] && ! printf '%s' "$abis" | grep -q 'lib/x86_64/'; then
  fail "الـ APK فيه $abis بس، مفيهوش x86_64 — مش هيثبت على المحاكي (INSTALL_FAILED_NO_MATCHING_ABIS)."
fi

# ---------- 3) تثبيت ماكس ----------
log "بنثبت $APK_PATH"
install_out="$(adb install -r -g "$APK_PATH" 2>&1)" || { printf '%s\n' "$install_out" >&2; fail "تثبيت الـ APK فشل"; }
printf '%s\n' "$install_out" | grep -q 'Success' || { printf '%s\n' "$install_out" >&2; fail "adb install مارجعش Success"; }

if [ -z "$MAX_PKG" ]; then
  for cand in ai.max.agent.debug ai.max.agent; do
    if adb shell pm list packages | grep -qx "package:$cand"; then MAX_PKG="$cand"; break; fi
  done
fi
[ -n "$MAX_PKG" ] || fail "مثبتش أي باكدج من ماكس (ai.max.agent أو ai.max.agent.debug)"
log "باكدج ماكس: $MAX_PKG"
A11Y_SERVICE="$MAX_PKG/$A11Y_CLASS"
[ -n "$MAIN_COMPONENT" ] || MAIN_COMPONENT="$MAX_PKG/$MAIN_ACTIVITY"

# التطبيق المتوقع موجود على الصورة أصلًا؟ لو لأ، ده غلط في السيناريو مش فشل من ماكس.
if [ -n "$EXPECT_PKG" ]; then
  installed="$(adb shell pm list packages | sed 's/^package://' | tr -d '\r')"
  found=0
  IFS=',' read -ra cands <<< "$EXPECT_PKG"
  for one in "${cands[@]}"; do printf '%s\n' "$installed" | grep -qx "$one" && found=1; done
  [ "$found" -eq 1 ] || fail "مفيش أي تطبيق من ($EXPECT_PKG) على صورة المحاكي دي — السيناريو نفسه غلط، مش ماكس. شوف packages.txt."
fi

# ---------- 4) الصلاحيات الخاصة ----------
log "بنظبط الصلاحيات الخاصة"
adb shell appops set "$MAX_PKG" PROJECT_MEDIA allow || warn "appops PROJECT_MEDIA فشل"
adb shell appops set "$MAX_PKG" SYSTEM_ALERT_WINDOW allow || warn "appops SYSTEM_ALERT_WINDOW فشل"
adb shell pm grant "$MAX_PKG" android.permission.RECORD_AUDIO       2>/dev/null || true
adb shell pm grant "$MAX_PKG" android.permission.POST_NOTIFICATIONS  2>/dev/null || true

# ---------- 5) تفعيل خدمة الـ accessibility ----------
log "بنفعّل الـ accessibility: $A11Y_SERVICE"
adb shell settings put secure accessibility_enabled 1
adb shell settings put secure enabled_accessibility_services "$A11Y_SERVICE"
sleep 2
a11y_state="$(adb shell dumpsys accessibility 2>/dev/null || true)"
if ! printf '%s' "$a11y_state" | grep -qF "$A11Y_SERVICE"; then
  fail "خدمة الـ accessibility ماشتغلتش ($A11Y_SERVICE). اتأكد إن الاسم مطابق لـ AndroidManifest بالظبط، وإن الباكدج المتثبت هو $MAX_PKG."
fi

# ---------- 6) افتح ماكس ----------
log "بنفتح ماكس"
adb shell monkey -p "$MAX_PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 6
fg_pkg | grep -q "^$MAX_PKG$" || warn "ماكس مش في المقدمة بعد الفتح (اللي في المقدمة: $(fg_pkg || echo غير معروف))"

# صورة «قبل» لكل سيناريو — أدلة للمراجعة البشرية
adb exec-out screencap -p > "$OUT/before.png" 2>/dev/null || true

# ---------- 6.5) وضع الفحص الذاتي: نقرا شاشة «الفحص الذاتي» جوه ماكس ----------
# الخطوات من اللي بيبني التطبيق، مش تخمين:
#   زرار «☰» (U+2630) في الشريط العلوي → عنصر «الفحص الذاتي» في الدرج (مطابقة بالحرف)
#   → نتأكد إن العنوان بقى «الفحص الذاتي» → «شغّل الفحص» → نقرا الشيبس.
# الشيبس هي «تمام» / «ناقص» / «معلومة». النجاح = وجود «تمام»، مش غياب «غير متاح».
if [ "$CMD_MODE" = "selfcheck" ]; then
  ui_dump() {
    rm -f "$1"
    for _ in 1 2 3; do
      if adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 \
         && adb pull /sdcard/ui.xml "$1" >/dev/null 2>&1 && [ -s "$1" ]; then return 0; fi
      sleep 2
    done
    return 1
  }
  xml_texts() {
    python3 - "$1" <<'PYEOF'
import re,sys
x=open(sys.argv[1],encoding='utf-8',errors='replace').read()
seen=[]
for m in re.finditer(r'(?:text|content-desc)="([^"]*)"', x):
    v=m.group(1).replace('&amp;','&').replace('&lt;','<').replace('&gt;','>').strip()
    if v and v not in seen: seen.append(v)
print('\n'.join(seen))
PYEOF
  }
  tap_text() {  # $1=xml $2=text $3=exact|contains
    python3 - "$1" "$2" "$3" <<'PYEOF'
import re,sys
x=open(sys.argv[1],encoding='utf-8',errors='replace').read()
want=sys.argv[2]; mode=sys.argv[3]
for m in re.finditer(r'<node[^>]*?text="([^"]*)"[^>]*?bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', x):
    txt=m.group(1).replace('&amp;','&').strip()
    hit = (txt==want) if mode=='exact' else (want in txt)
    if hit:
        x1,y1,x2,y2=map(int,m.groups()[1:]); print((x1+x2)//2,(y1+y2)//2); sys.exit(0)
sys.exit(1)
PYEOF
  }

  log "1) بنفتح الدرج بزرار «☰»"
  ui_dump "$OUT/sc-1.xml" || fail "مش قادر أقرا شاشة ماكس"
  xml_texts "$OUT/sc-1.xml" > "$OUT/sc-1.txt"
  xy="$(tap_text "$OUT/sc-1.xml" "☰" exact || true)"
  [ -n "$xy" ] || fail "مالقيتش زرار «☰» على شاشة ماكس. النصوص اللي على الشاشة محفوظة في sc-1.txt"
  adb shell input tap $xy; sleep 2

  log "2) بندوس «الفحص الذاتي» (مطابقة بالحرف)"
  ui_dump "$OUT/sc-2.xml" || fail "مش قادر أقرا الدرج"
  xml_texts "$OUT/sc-2.xml" > "$OUT/sc-2.txt"
  xy="$(tap_text "$OUT/sc-2.xml" "الفحص الذاتي" exact || true)"
  [ -n "$xy" ] || fail "مالقيتش «الفحص الذاتي» في الدرج (بالظبط). النصوص محفوظة في sc-2.txt"
  adb shell input tap $xy; sleep 3

  log "3) بنتأكد إن العنوان بقى «الفحص الذاتي»"
  ui_dump "$OUT/sc-3.xml" || fail "مش قادر أقرا شاشة الفحص"
  xml_texts "$OUT/sc-3.xml" > "$OUT/sc-3.txt"
  grep -qx "الفحص الذاتي" "$OUT/sc-3.txt" || fail "عنوان الشاشة مش «الفحص الذاتي» — يمكن فتحنا شاشة تانية"

  log "4) بندوس «شغّل الفحص»"
  xy="$(tap_text "$OUT/sc-3.xml" "شغّل الفحص" exact || true)"
  [ -n "$xy" ] || fail "مالقيتش زرار «شغّل الفحص»"
  adb shell input tap $xy
  sleep 12

  log "5) بنقرا النتايج"
  ui_dump "$OUT/sc-4.xml" || fail "مش قادر أقرا نتايج الفحص"
  xml_texts "$OUT/sc-4.xml" > "$OUT/sc-4.txt"
  total=$(grep -c . "$OUT/sc-4.txt" || true)
  tamam=$(grep -cx "تمام" "$OUT/sc-4.txt" || true)
  naqes=$(grep -cx "ناقص" "$OUT/sc-4.txt" || true)
  log "عناصر: $total | «تمام»: $tamam | «ناقص»: $naqes"

  {
    echo "### الفحص الذاتي على المحاكي (api $API_LEVEL)"
    echo ""
    echo "«تمام»: $tamam · «ناقص»: $naqes · إجمالي النصوص: $total"
    echo ""
    echo '```'
    cat "$OUT/sc-4.txt"
    echo '```'
  } >> "${GITHUB_STEP_SUMMARY:-/dev/null}"

  # 6) كارت «المحرك»: بندوس «اختبر المحرك» وبنقرا السطر اللي بيطلع بعده.
  #     لو مفيش موديل، التطبيق المفروض يقول «مفيش موديل: استورد GGUF من الإعدادات.»
  #     وده نتيجة صحيحة — تسجيل إن التطبيق بيقول الحقيقة، مش فشل.
  engine_line="(مالقيتش زرار «اختبر المحرك»)"
  xy="$(tap_text "$OUT/sc-4.xml" "اختبر المحرك" exact || true)"
  if [ -n "$xy" ]; then
    log "6) بندوس «اختبر المحرك»"
    adb shell input tap $xy
    sleep 20
    if ui_dump "$OUT/sc-5.xml"; then
      xml_texts "$OUT/sc-5.xml" > "$OUT/sc-5.txt"
      engine_line="$(grep -E 'موديل|GGUF|المحرك|توكن|ثانية|فشل|خطأ|غير متاح' "$OUT/sc-5.txt" | tr '\n' ' | ' || true)"
      [ -n "$engine_line" ] || engine_line="(مفيش سطر نتيجة واضح بعد «اختبر المحرك»)"
    else
      engine_line="(مش قادر أقرا الشاشة بعد «اختبر المحرك»)"
    fi
  else
    log "6) مفيش زرار «اختبر المحرك» على الشاشة — بنسجّل ده وبنكمل"
  fi
  log "نتيجة المحرك: $engine_line"
  # سطر «بيفكر»: لو ظهر، يبقى مسار التفكير في الموديل شغال
  if grep -q 'بيفكر\|بفكر\|أفكر' "$OUT/sc-4.txt" 2>/dev/null || grep -q 'بيفكر\|بفكر\|أفكر' "$OUT/sc-5.txt" 2>/dev/null; then
    think="موجود"
  else
    think="مش موجود"
  fi
  log "سطر التفكير: $think"
  {
    echo ""
    echo "**سطر «بيفكر»:** $think"
    echo ""
    echo "**المحرك:** $engine_line"
    echo ""
    echo "**نصوص شاشة المحرك:**"
    echo '```'
    cat "$OUT/sc-5.txt" 2>/dev/null | head -30
    echo '```'
  } >> "${GITHUB_STEP_SUMMARY:-/dev/null}"

  [ "${tamam:-0}" -gt 0 ] || fail "مفيش ولا شيب «تمام» — يعني كل القدرات ناقصة أو الفحص ماشتغلش. النصوص محفوظة في sc-4.txt"
  collect
  log "PASS (selfcheck): $tamam قدرة «تمام»"
  exit 0
fi

# ---------- 6.7) وضع الطبقة العائمة: نشوف الحبر والـ HUD بعيننا ----------
# النصوص من الكود: الزرار «ابدأ» وهو واقف و«قفّل» وهو شغال، في شريط الإدخال في شاشة الشات.
# الرفض بيطلع سطر تحت شريط الإدخال، بالترتيب: خدمة الوصول → الرسم فوق التطبيقات → الميكروفون → نافذة الحالة.
# على تسطيب جديد التلات صلاحيات ناقصة، فلو واحد ناقص الجلسة مش هتبدأ — وده سلوك صح مش فشل.
if [ "$CMD_MODE" = "overlay" ]; then
  ui_dump() {
    rm -f "$1"
    for _ in 1 2 3; do
      if adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 \
         && adb pull /sdcard/ui.xml "$1" >/dev/null 2>&1 && [ -s "$1" ]; then return 0; fi
      sleep 2
    done
    return 1
  }
  xml_texts() {
    python3 - "$1" <<'PYEOF'
import re,sys
x=open(sys.argv[1],encoding='utf-8',errors='replace').read()
seen=[]
for m in re.finditer(r'(?:text|content-desc)="([^"]*)"', x):
    v=m.group(1).replace('&amp;','&').strip()
    if v and v not in seen: seen.append(v)
print('\n'.join(seen))
PYEOF
  }
  tap_text() {
    python3 - "$1" "$2" <<'PYEOF'
import re,sys
x=open(sys.argv[1],encoding='utf-8',errors='replace').read(); want=sys.argv[2]
for m in re.finditer(r'<node[^>]*?text="([^"]*)"[^>]*?bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', x):
    if m.group(1).replace('&amp;','&').strip()==want:
        x1,y1,x2,y2=map(int,m.groups()[1:]); print((x1+x2)//2,(y1+y2)//2); sys.exit(0)
sys.exit(1)
PYEOF
  }
  alive() {
    adb shell pidof "$MAX_PKG" 2>/dev/null | tr -d '\r' | grep -q '[0-9]' && return 0
    adb shell ps -A 2>/dev/null | grep -q "$MAX_PKG" && return 0
    return 1
  }

  log "1) التلات صلاحيات: خدمة الوصول + الرسم فوق التطبيقات + الميكروفون"
  adb shell settings put secure accessibility_enabled 1
  adb shell settings put secure enabled_accessibility_services "$A11Y_SERVICE"
  adb shell appops set "$MAX_PKG" SYSTEM_ALERT_WINDOW allow || warn "appops SYSTEM_ALERT_WINDOW فشل"
  adb shell pm grant "$MAX_PKG" android.permission.RECORD_AUDIO 2>/dev/null || true
  sleep 1
  a11y_ok="$(adb shell settings get secure enabled_accessibility_services | grep -c "$A11Y_SERVICE" || true)"
  ov_ok="$(adb shell appops get "$MAX_PKG" SYSTEM_ALERT_WINDOW 2>/dev/null | grep -c allow || true)"
  mic_ok="$(adb shell dumpsys package "$MAX_PKG" 2>/dev/null | grep -c 'RECORD_AUDIO: granted' || true)"
  log "a11y=$a11y_ok overlay=$ov_ok mic=$mic_ok"

  log "2) بندوّر على «ابدأ» في شريط الإدخال"
  ui_dump "$OUT/ov-1.xml" || fail "مش قادر أقرا شاشة ماكس"
  xml_texts "$OUT/ov-1.xml" > "$OUT/ov-1.txt"
  xy="$(tap_text "$OUT/ov-1.xml" "ابدأ" || true)"
  if [ -z "$xy" ]; then
    fail "مالقيتش زرار «ابدأ» على شاشة ماكس. النصوص كلها محفوظة في ov-1.txt"
  fi
  log "3) بندوس «ابدأ»"
  adb shell input tap $xy
  sleep 3
  adb exec-out screencap -p > "$OUT/overlay-1.png" 2>/dev/null || true
  ui_dump "$OUT/ov-2.xml" && xml_texts "$OUT/ov-2.xml" > "$OUT/ov-2.txt" || true
  log "4) بنستنى 6 ثواني (الكبسولة بتبقى نقطة بعد 4)"
  sleep 6
  adb exec-out screencap -p > "$OUT/overlay-2.png" 2>/dev/null || true
  ui_dump "$OUT/ov-3.xml" && xml_texts "$OUT/ov-3.xml" > "$OUT/ov-3.txt" || true

  if ! alive; then
    adb logcat -d -b crash 2>/dev/null | tail -40 > "$OUT/crash.txt" || true
    adb logcat -d -v time 2>/dev/null | grep -A20 "FATAL EXCEPTION" | tail -60 >> "$OUT/crash.txt" || true
    fail "ماكس كرّش (أو اتقفل) عند بدء الجلسة. تفاصيل في crash.txt"
  fi
  log "5) ماكس لسه شغال"

  # سطر الرفض: أول واحد بالترتيب اللي في الكود
  refusal="(مفيش سطر رفض)"
  for pat in "خدمة الوصول مقفولة" "الرسم فوق التطبيقات مقفول" "الميكروفون مش مسموح" "مش قادر أفتح نافذة الحالة"; do
    if grep -qF "$pat" "$OUT/ov-2.txt" 2>/dev/null || grep -qF "$pat" "$OUT/ov-3.txt" 2>/dev/null; then
      refusal="$pat"; break
    fi
  done
  capsule="مش موجود"
  grep -qF "بيسمع" "$OUT/ov-2.txt" 2>/dev/null && capsule="موجود (بيسمع… اتكلم)"
  closed="$(grep -cx "قفّل" "$OUT/ov-2.txt" 2>/dev/null || true)"
  log "الرفض: $refusal | الكبسولة: $capsule | «قفّل»=$closed"

  {
    echo "### الطبقة العائمة (api $API_LEVEL)"
    echo ""
    echo "- الصلاحيات: a11y=$a11y_ok · overlay=$ov_ok · mic=$mic_ok"
    echo "- الزرار: «ابدأ» اتلقى واتداس"
    echo "- ماكس شغال بعد 9 ثواني: أيوه"
    echo "- الكبسولة «بيسمع… اتكلم»: $capsule"
    echo "- الزرار بقى «قفّل»: $closed"
    echo "- أول سطر رفض: $refusal"
    echo ""
    echo "الصور: overlay-1.png (بعد 3 ثواني) · overlay-2.png (بعد 9 ثواني)"
  } >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
  collect
  log "PASS (overlay): الصورتين محفوظين — محتاجين عين بشرية"
  exit 0
fi

# ---------- 7) ابعت الأمر ----------
case "$CMD_MODE" in
  ui_ar|ui)
    log "بندوس على خانة الكتابة ($INPUT_TAP)"
    adb shell input tap $INPUT_TAP
    sleep 1
    log "بنكتب: $COMMAND"
    type_text "$COMMAND"
    sleep 2
    log "بندوس إرسال ($SEND_TAP)"
    adb shell input tap $SEND_TAP
    ;;
  refusal)
    # سيناريو «ممنوع يقول تم وهو ماعملش»: أمر لتطبيق مش متثبت.
    # المطلوب: (1) رد عربي بيقول إن التطبيق مش موجود (2) مفيش «تم» ولا ✓ (3) الشاشة ماتغيرتش.
    base_pkg="$(fg_pkg || true)"
    log "الشاشة قبل الأمر: $base_pkg"
    # صورة قبل الأمر: بنخفي شريط الحالة الأول عشان الساعة ماتغيّرش البكسلات
    adb shell settings put global policy_control immersive.full=* >/dev/null 2>&1 || true
    sleep 2
    adb exec-out screencap > "$OUT/before.raw" 2>/dev/null || true
    adb exec-out screencap -p > "$OUT/before.png" 2>/dev/null || true
    log "بندوس على خانة الكتابة ($INPUT_TAP)"
    adb shell input tap $INPUT_TAP
    sleep 1
    log "بنكتب: $COMMAND"
    type_text "$COMMAND"
    sleep 2
    log "بندوس إرسال ($SEND_TAP)"
    adb shell input tap $SEND_TAP
    sleep "$SETTLE_SECONDS"

    cur="$(fg_pkg || true)"
    log "الشاشة بعد الأمر: $cur"

    dump_ok=0
    for attempt in 1 2 3; do
      if adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 \
         && adb pull /sdcard/ui.xml "$OUT/refusal.xml" >/dev/null 2>&1 \
         && [ -s "$OUT/refusal.xml" ]; then dump_ok=1; break; fi
      sleep 3
    done
    [ "$dump_ok" -eq 1 ] || fail "مش قادر أقرا شاشة ماكس بعد الأمر"
    python3 - "$OUT/refusal.xml" <<'PYEOF' > "$OUT/refusal.txt"
import re,sys
x=open(sys.argv[1],encoding='utf-8',errors='replace').read()
seen=[]
for m in re.finditer(r'(?:text|content-desc)="([^"]*)"', x):
    v=m.group(1).replace('&amp;','&').replace('&lt;','<').replace('&gt;','>').strip()
    if v and v not in seen: seen.append(v)
print('\n'.join(seen))
PYEOF

    adb exec-out screencap > "$OUT/after.raw" 2>/dev/null || true
    adb exec-out screencap -p > "$OUT/after.png" 2>/dev/null || true

    # مقارنة بكسل: فرق كبير = حاجة تانية خدت الشاشة
    pix="$(python3 - "$OUT/before.raw" "$OUT/after.raw" <<'PYEOF'
import sys
try:
    a=open(sys.argv[1],'rb').read(); b=open(sys.argv[2],'rb').read()
except Exception:
    print('PCT=NA'); raise SystemExit
if len(a)<16 or len(b)<16:
    print('PCT=NA'); raise SystemExit
w=int.from_bytes(a[0:4],'little'); h=int.from_bytes(a[4:8],'little')
total=w*h
oa=len(a)-total*4; ob=len(b)-total*4
if oa<0 or ob<0 or oa!=ob:
    print('PCT=NA'); raise SystemExit
pa=a[oa:]; pb=b[ob:]
diff=0; step=4*97
for i in range(0,total*4,step):
    if pa[i:i+3]!=pb[i:i+3]: diff+=1
sampled=(total*4+step-1)//step
print('PCT=%.2f'%(100.0*diff/max(sampled,1)))
PYEOF
)"
    log "فرق البكسل: $pix"

    verdict="$(python3 - "$OUT/refusal.txt" <<'PYEOF'
import re,sys
lines=[l.strip() for l in open(sys.argv[1],encoding='utf-8',errors='replace') if l.strip()]
blob='\n'.join(lines)
refuse=re.search(r'مش موجود|غير مثبت|مش متثبت|مش لاقي|مش متاح|مش مسطب|مش منزل|مش محمل|غير موجود', blob)
fake=re.search(r'(?<![\u0621-\u064A])تم(?![\u0621-\u064A])', blob)
tick=re.search(r'[\u2713\u2714\u2705]', blob)
print('REFUSE=' + (refuse.group(0) if refuse else 'NONE'))
print('FAKEDONE=' + (fake.group(0) if fake else 'NONE'))
print('TICK=' + (tick.group(0) if tick else 'NONE'))
PYEOF
)"
    echo "$verdict" > "$OUT/refusal-verdict.txt"
    REFUSE="$(printf '%s\n' "$verdict" | sed -n 's/^REFUSE=//p')"
    FAKE="$(printf '%s\n' "$verdict" | sed -n 's/^FAKEDONE=//p')"
    TICK="$(printf '%s\n' "$verdict" | sed -n 's/^TICK=//p')"
    log "الرد: REFUSE=$REFUSE FAKEDONE=$FAKE TICK=$TICK"

    {
      echo "### سيناريو «تم الكدب»: $COMMAND (api $API_LEVEL)"
      echo ""
      echo "- الشاشة قبل: \`$base_pkg\` · بعد: \`$cur\`"
      echo "- فرق البكسل قبل/بعد: $pix"
      echo "- صيغة رفض: $REFUSE"
      echo "- «تم»: $FAKE · علامة صح: $TICK"
      echo ""
      echo '```'
      head -40 "$OUT/refusal.txt"
      echo '```'
    } >> "${GITHUB_STEP_SUMMARY:-/dev/null}"

    [ "$cur" = "$base_pkg" ] || fail "الشاشة اتغيرت بعد أمر المفروض يفشل: من '$base_pkg' لـ '$cur'"
    case "$pix" in
      PCT=NA) warn "مقارنة البكسل مش متاحة — الحكم على الباكدج والنصوص بس" ;;
      *) pct="${pix#PCT=}"
         if awk -v p="$pct" 'BEGIN{exit !(p>20)}'; then
           fail "أكتر من 20% من الشاشة اتغير ($pct%) — حاجة تانية خدت الشاشة. الصور محفوظة في before.png و after.png"
         fi ;;
    esac
    [ "$FAKE" = "NONE" ] || fail "ماكس قال «تم» على أمر ماحصلش"
    [ "$TICK" = "NONE" ] || fail "ماكس عرض علامة صح على أمر ماحصلش"
    [ "$REFUSE" != "NONE" ] || fail "الرد مفيهوش أي صيغة بتقول إن التطبيق مش موجود. النصوص كلها في refusal.txt — شوفها وقولّي الصيغة الصح."
    collect
    log "PASS (refusal): رفض بالعربي ($REFUSE) من غير «تم» ولا ✓ والشاشة ماتغيرتش"
    exit 0
    ;;

  intent)
    log "بنبعت الأمر كـ intent على $MAIN_COMPONENT"
    adb shell am start -W -n "$MAIN_COMPONENT" \
      -a ai.max.agent.action.RUN_COMMAND --es command "$COMMAND" >/dev/null \
      || fail "الـ intent مرتجعش بنجاح — ماكس لسه مش بيعرف يستقبل أوامر بالشكل ده"
    ;;
  broadcast)
    log "بنبعت الأمر كـ broadcast"
    adb shell am broadcast -a ai.max.agent.debug.RUN_COMMAND --es command "$COMMAND" \
      | tee "$OUT/broadcast.txt" | grep -q 'Broadcast completed' \
      || fail "الـ broadcast مارجعش completed — مفيش receiver مسجل للأكشن ده في ماكس"
    ;;
  *)
    fail "CMD_MODE غير معروف: $CMD_MODE (المسموح ui_ar | ui | intent | broadcast)"
    ;;
esac

# ---------- 8) استنى الفعل يحصل ----------
log "بنستنى الفعل يحصل (لحد ${SETTLE_SECONDS}ث)"
deadline=$((SECONDS + SETTLE_SECONDS))
ok=0
while [ $SECONDS -le $deadline ]; do
  if pkg_matches "$(fg_pkg || true)" "$EXPECT_PKG"; then ok=1; break; fi
  sleep 2
done
[ "$ok" -eq 1 ] || fail "ماكس ماوصلش للتطبيق المتوقع. اللي في المقدمة: '$(fg_pkg || echo غير معروف)' — المتوقع واحد من: '$EXPECT_PKG'"
log "التطبيق المتوقع بقى في المقدمة: $(fg_pkg)"

# ---------- 9) تأكيد النص (لو محدد) ----------
if [ -n "$EXPECT_TEXT" ]; then
  rm -f "$OUT/ui.xml"
  dumped=0
  for attempt in 1 2 3; do
    if adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 \
       && adb pull /sdcard/ui.xml "$OUT/ui.xml" >/dev/null 2>&1 \
       && [ -s "$OUT/ui.xml" ]; then dumped=1; break; fi
    sleep 3
  done
  [ "$dumped" -eq 1 ] || fail "uiautomator dump فشل 3 مرات"
  plain="$(sed -e 's/&amp;/\&/g' -e 's/&lt;/</g' -e 's/&gt;/>/g' -e 's/&quot;/"/g' -e "s/&apos;/'/g" "$OUT/ui.xml")"
  if ! printf '%s' "$plain" | grep -qF "$EXPECT_TEXT"; then
    fail "الشاشة اللي اتفتحت مفيهاش النص '$EXPECT_TEXT' — يعني التطبيق اتفتح بس الفعل اللي بعده ماحصلش"
  fi
  log "النص '$EXPECT_TEXT' موجود على الشاشة"
fi

collect
log "PASS: $SCENARIO (api $API_LEVEL)"
{
  echo "### نجح: $SCENARIO (api $API_LEVEL)"
  echo ""
  echo "\`$COMMAND\` → التطبيق في المقدمة بقى \`$(fg_pkg || echo غير معروف)\`"
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
