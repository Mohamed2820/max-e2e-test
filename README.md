# max-e2e-test

اختبار آلي لماكس على محاكيات أندرويد متوازية على GitHub Actions، من غير تليفون ومن غير فلوس.

كل job بيقوم لوحده على runner مستقل (4 vCPU / 16GB / KVM)، بيثبت ماكس، بيفعّل اللي محتاجه، بيبعت أمر، وبعدين بيتأكد إن **الفعل حصل** — إن التطبيق التاني بقى فعلاً في المقدمة، مش إن ماكس رد بكلام.

## ليه الريبو public

على خطة GitHub المجانية:

| | ريبو public | ريبو private |
|---|---|---|
| دقايق Actions | مجانية بلا حدود | من رصيد $12 شهرياً (~2000 دقيقة لينكس) |
| مواصفات الـ runner | 4 vCPU / 16GB | 2 vCPU / 8GB |

الريبو ده فيه **كود الاختبار بس**. كود ماكس نفسه بيفضل في `max-android-v2` private، والـ APK بيتنزّل منه بتوكن.

## الـ workflows

| Job | بيعمل إيه | محتاج إيه |
|---|---|---|
| `prepare` | بيشوف لو فيه APK جاهز (سيكرت + artifact) | سيكرت `MAX_READ_TOKEN` |
| `smoke` | المحاكي بيقلع؟ KVM شغال؟ الـ accessibility بيتفعّل؟ | مفيش — بيشتغل من أول يوم |
| `e2e` | 5 سيناريوهات على ماكس، كل واحد محاكي | سيكرت + APK |

`e2e` بيتخطى لوحده لو مفيش APK، وبيقوله في صفحة الـ run.

## إيه اللي بيتختبر

- إن ماكس بيفتح تطبيق تاني لما يتقاله (Settings، Clock، Calculator، Contacts).
- إنه بينفذ أمرين ورا بعض بالترتيب (`open settings then tap About phone`).
- إن قراءة الشاشة شغالة (تسجيل الشاشة بيتاخد grant بـ appops، مش بدialog).
- إن خدمة الـ accessibility بتتفعّل وبتشتغل.

## إيه اللي **مش** بيتختبر هنا

- **الصوت.** مفيش ميكروفون على الـ runner (المحاكي بيقوم بـ `-no-audio`). حلقة الكلام العربي لازم تتجرب على تليفونه.
- **تطبيقات حقيقية زي واتساب.** محتاجة Play Store ورقم تليفون. المحاكي بيختبر على تطبيقات النظام.
- **الأداء والإحساس على جهاز حقيقي**، الشاشة المقفولة، والاشتغال فوق تطبيقات تانية (`SYSTEM_ALERT_WINDOW` بيتاخد grant بس مش بيتقاس).
- **موديل الـ AI بتاع ماكس** لو محتاج نت أو مفتاح — الـ runner مفيهوش مفاتيح.

## قبل أول run لـ e2e

1. **سيكرت `MAX_READ_TOKEN`** في Settings → Secrets → Actions: توكن fine-grained على `Mohamed2820/max-android-v2` بصلاحية **Actions: read** بس.
2. **artifact اسمه `max-apk`** في `max-android-v2` جواه ملف `.apk`.
3. **الـ APK لازم يكون فيه `lib/x86_64/`.** `app/build.gradle.kts` دلوقتي فيه `abiFilters += "arm64-v8a"` بس، والمحاكي هنا x86_64 — يعني التثبيت هيفشل بـ `INSTALL_FAILED_NO_MATCHING_ABIS`. الـ script بيكشف ده وبيفشل على طول برسالة واضحة بدل ما يضيّع 5 دقايق. الحل: `abiFilters += listOf("arm64-v8a", "x86_64")` في build الـ debug (أو flavor خاص بالاختبار).
4. **باكدج ماكس:** الـ debug build بياخد `applicationIdSuffix = ".debug"`، فالـ script بيدوّر على `ai.max.agent` وبعده `ai.max.agent.debug` وبياخد اللي متثبت.
5. **خدمة الـ accessibility** متسجلة في الـ manifest باسم `com.max.voicecontrol.service.MaxAccessibilityService` — الـ script بيركّبها على الباكدج اللي لقيّه.

## إزاي تشغله

من تبويب Actions → `max-e2e` → Run workflow:

- `apk_run_id`: سيبه فاضي = آخر artifact اسمه `max-apk`. أو حط run id معين.
- `cmd_mode`: `ui` (افتراضي) أو `intent` أو `broadcast`.

أو تلقائي على أي push على `main`.

## إزاي الأمر بيوصل لماكس

| الوضع | إيه اللي بيحصل | محتاج إيه من ماكس |
|---|---|---|
| `ui` (افتراضي) | بيدوس على خانة الكتابة، بيكتب الأمر، بيدوس إرسال | مفيش. بس `adb input text` بياخد ASCII بس، عشان كده الأوامر إنجليزي |
| `intent` | `am start -a ai.max.agent.action.RUN_COMMAND --es command "..."` | ماكس يستقبل الـ intent ده |
| `broadcast` | `am broadcast -a ai.max.agent.debug.RUN_COMMAND --es command "..."` | receiver مسجل، ومقفول على build الـ debug |

**توصية:** يتضاف لماكس نقطة دخول أوامر للـ debug بس (broadcast مقفول على `debuggable`). من غيرها الاختبار بيمشي على مسار الـ UI، وده بيتكسر أول ما تتغير إحداثيات الشاشة.

## لو فشل

الـ job بيطلع فاشل برسالة بتقول السبب، وفي تبويب الـ summary ملخص، وفي الـ artifacts:

`screen.png` · `ui.xml` · `activity.txt` · `accessibility.txt` · `window.txt` · `packages.txt` · `logcat.txt`

يعني الفشل بيقول **إيه اللي كان على الشاشة**، مش "test failed".

## إزاي تزوّد سيناريو

زوّد عنصر في `matrix.include` بتاع `e2e`:

```yaml
- id: alarm
  api: 34
  command: 'open the clock app then set an alarm for 7 am'
  expect_pkg: 'com.google.android.deskclock,com.android.deskclock'
  expect_text: 'Alarm'
```

## الأرقام

- 5 محاكيات متوازية، كل واحد 2 cores و2GB رام جوه runner بـ 4 vCPU.
- سقف الحساب المجاني: **20 job متوازي إجمالاً**. 20 محاكي = CI بتاع باقي المشاريع كله يقف.
- محاكي واحد على runner واحد هو الأنضف. اتنين على نفس الـ runner بينفعوا بس أبطأ. تلاتة = أبطأ من إنك تشغلهم ورا بعض.
