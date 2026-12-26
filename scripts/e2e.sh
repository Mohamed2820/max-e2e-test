#!/usr/bin/env bash
# سيناريو واحد على محاكي واحد: ينزّل ماكس، يثبته، يفعّل اللي محتاجه، يبعت أمر،
# ويتأكد إن الفعل حصل فعلاً (مش إن التطبيق رد بكلام).
# أي فشل بيطلع مع أدلة (screenshot + UI dump + dumpsys + logcat) في artifacts/.
set -euo pipefail

: "${SCENARIO:?SCENARIO مش متحدد}"
: "${API_LEVEL:?API_LEVEL مش متحدد}"
: "${COMMAND:?COMMAND مش متحدد}"
CMD_MODE="${CMD_MODE:-ui}"
MAX_PKG="${MAX_PKG:-}"            # فاضي = يكتشف لوحده (release أو debug)
A11Y_CLASS="${A11Y_CLASS:-com.max.voicecontrol.service.MaxAccessibilityService}"
MAIN_ACTIVITY="${MAIN_ACTIVITY:-ai.max.agent.ui.MainActivity}"
MAIN_COMPONENT="${MAIN_COMPONENT:-}"
EXPECT_PKG="${EXPECT_PKG:-}"
EXPECT_TEXT="${EXPECT_TEXT:-}"
SETTLE_SECONDS="${SETTLE_SECONDS:-30}"
INPUT_TAP="${INPUT_TAP:-540 1900}"
SEND_TAP="${SEND_TAP:-980 1900}"
REPO="${REPO:-Mohamed2820/max-android-v2}"
ARTIFACT_NAME="${ARTIFACT_NAME:-max-apk}"
APK_RUN_ID="${APK_RUN_ID:-}"

OUT="artifacts/${SCENARIO}-api${API_LEVEL}"
mkdir -p "$OUT"

log()  { printf '\n[e2e] %s\n' "$*"; }
warn() { printf '\n[e2e][warn] %s\n' "$*" >&2; }

# ---------- أدلة ----------
collect() {
  adb exec-out screencap -p > "$OUT/screen.png" 2>/dev/null || true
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
  if [ -z "${GH_TOKEN:-}" ]; then
    fail "السيكرت MAX_READ_TOKEN مش موجود. لازم توكن fine-grained على $REPO بصلاحية Actions: read."
  fi
  local run_id
  if [ -n "$APK_RUN_ID" ]; then
    run_id="$APK_RUN_ID"
  else
    run_id="$(gh api "repos/$REPO/actions/artifacts?name=$ARTIFACT_NAME&per_page=1" \
                --jq '.artifacts[0].workflow_run.id // empty' || true)"
    [ -n "$run_id" ] || fail "مفيش artifact اسمه '$ARTIFACT_NAME' في $REPO. اتأكد إن البناء بيرفعه، أو ابعت run id."
  fi
  log "بننزل الـ APK من $REPO (run $run_id)"
  gh run download "$run_id" -R "$REPO" -n "$ARTIFACT_NAME" -D apk || fail "تنزيل الـ artifact فشل"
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

# ---------- 2) الـ APK: موجود ولا ننزّله ----------
if [ -z "${APK_PATH:-}" ]; then
  APK_PATH="$(find apk -name '*.apk' -type f 2>/dev/null | head -1 || true)"
fi
[ -n "${APK_PATH:-}" ] || { download_apk; APK_PATH="$(find apk -name '*.apk' -type f | head -1 || true)"; }
[ -n "${APK_PATH:-}" ] && [ -f "$APK_PATH" ] || fail "مفيش APK خالص"

# الـ APK بتاع ماكس متبني arm64 بس. المحاكي هنا x86_64، فالتثبيت هيفشل.
abis="$(unzip -l "$APK_PATH" 2>/dev/null | grep -oE 'lib/[^/]+/' | sort -u | tr '\n' ' ' || true)"
log "الـ ABIs اللي في الـ APK: ${abis:-مفيش libs أصلًا (تطبيق Java/Kotlin خالص)}"
if [ -n "$abis" ] && ! printf '%s' "$abis" | grep -q 'lib/x86_64/'; then
  fail "الـ APK فيه $abis بس، مفيهوش x86_64 — مش هيثبت على المحاكي (INSTALL_FAILED_NO_MATCHING_ABIS). لازم build بيطلع x86_64 كمان: زوّد \"x86_64\" في abiFilters."
fi

# ---------- 3) تثبيت ماكس ----------
log "بنثبت $APK_PATH"
install_out="$(adb install -r -g "$APK_PATH" 2>&1)" || { printf '%s\n' "$install_out" >&2; fail "تثبيت الـ APK فشل"; }
printf '%s\n' "$install_out" | grep -q 'Success' || { printf '%s\n' "$install_out" >&2; fail "adb install مارجعش Success"; }

if [ -z "$MAX_PKG" ]; then
  # debug build بياخد applicationIdSuffix .debug
  for cand in ai.max.agent ai.max.agent.debug; do
    if adb shell pm list packages | grep -qx "package:$cand"; then MAX_PKG="$cand"; break; fi
  done
fi
[ -n "$MAX_PKG" ] || fail "مثبتش أي باكدج من ماكس (ai.max.agent أو ai.max.agent.debug)"
log "باكدج ماكس: $MAX_PKG"
A11Y_SERVICE="$MAX_PKG/$A11Y_CLASS"
[ -n "$MAIN_COMPONENT" ] || MAIN_COMPONENT="$MAX_PKG/$MAIN_ACTIVITY"

# ---------- 4) الصلاحيات الخاصة ----------
log "بنظبط الصلاحيات الخاصة"
# تسجيل الشاشة: من غير ده ماكس مش هيقدر يقرأ الشاشة (dialog الموافقة مش هيتضغط لوحده)
adb shell appops set "$MAX_PKG" PROJECT_MEDIA allow || warn "appops PROJECT_MEDIA فشل"
# مؤشر الماوس فوق التطبيقات التانية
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
sleep 5
fg_pkg | grep -q "^$MAX_PKG$" || warn "ماكس مش في المقدمة بعد الفتح (اللي في المقدمة: $(fg_pkg || echo غير معروف))"

# ---------- 7) ابعت الأمر ----------
case "$CMD_MODE" in
  ui)
    # زي المستخدم بالظبط: يكتب في الخانة ويضغط إرسال.
    # adb input text بياخد ASCII بس، فالأوامر في المصفوفة إنجليزي.
    safe_cmd="$(printf '%s' "$COMMAND" | tr ' ' '%s' | LC_ALL=C tr -cd '\11\12\15\40-\176')"
    log "بندوس على خانة الكتابة ($INPUT_TAP)"
    adb shell input tap $INPUT_TAP
    sleep 1
    log "بنكتب: $safe_cmd"
    adb shell input text "$safe_cmd"
    sleep 1
    log "بندوس إرسال ($SEND_TAP)"
    adb shell input tap $SEND_TAP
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
    fail "CMD_MODE غير معروف: $CMD_MODE (المسموح ui | intent | broadcast)"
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
  # uiautomator بيفشل أحياناً أول محاولة (could not get idle state)، فبنعيد 3 مرات
  rm -f "$OUT/ui.xml"
  dumped=0
  for attempt in 1 2 3; do
    if adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 \
       && adb pull /sdcard/ui.xml "$OUT/ui.xml" >/dev/null 2>&1 \
       && [ -s "$OUT/ui.xml" ]; then dumped=1; break; fi
    sleep 3
  done
  [ "$dumped" -eq 1 ] || fail "uiautomator dump فشل 3 مرات"
  # الـ dump بيكتب النص ب XML entities (مثلاً &amp;) فبنفكها قبل المقارنة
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
