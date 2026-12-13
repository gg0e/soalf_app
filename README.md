# سوالف

تطبيق دردشة مع مجهول للآيفون. واجهته SwiftUI، والسيرفر Firebase.

```
ios/        تطبيق iOS (SwiftUI، iOS 17+). المشروع يتولد بـ XcodeGen من project.yml
backend/    Cloud Functions + قواعد الأمان + اختبارات الأمان (15 اختبار قواعد + 4 اختبارات وحدة)
web/        صفحات الشروط والخصوصية والإرشادات (Firebase Hosting)
brand/      الأيقونة (SVG و PNG 1024)
```

## التشغيل لأول مرة

1. **Firebase:** سوّ مشروع بـ console.firebase.google.com، وفعّل:
   - Authentication: Apple و Google
   - Firestore و Storage
   - App Check: App Attest
   - Cloud Vision API (لفحص الصور)

   حمّل `GoogleService-Info.plist` وحطه بـ `ios/Soalef/Resources/`. وبدّل `soalef-app` بـ `backend/.firebaserc` بـ id مشروعك.
2. **السيرفر:**
   ```bash
   cd backend
   ./scripts/fetch-apple-certs.sh                    # شهادات Apple للتحقق من المشتريات
   firebase functions:secrets:set CLOUDFLARE_TURN_KEY_ID
   firebase functions:secrets:set CLOUDFLARE_TURN_API_TOKEN
   # رنين المكالمات والتطبيق مسكّر (CallKit/PushKit): مفتاح APNs ‎.p8 من Apple Developer ‹ Keys
   firebase functions:secrets:set APNS_KEY_ID
   firebase functions:secrets:set APNS_TEAM_ID
   firebase functions:secrets:set APNS_AUTH_KEY   # الصق محتوى ملف ‎.p8 كامل
   printf "APP_APPLE_ID=1234567890\nDEMO_BOT=on\n" > functions/.env   # رقم التطبيق من App Store Connect
   firebase deploy        # الدوال + القواعد + صفحات الويب
   ```
   - **مهم للأمان:** بـ Firebase Console ‹ App Check ‹ APIs فعّل **Enforce** لـ Cloud Firestore و Cloud Storage. بدونها أي سكربت يملك حساب حقيقي يگدر يكتب مباشرة بدون التطبيق.
   - بـ Firebase Console ‹ Firestore ‹ TTL: فعّل سياسة TTL على مجموعتي `usage` و `deletedMessages` بالحقل `expireAt`.
   - **CallKit والصين:** Apple ما تسمح بـ CallKit بمتجر الصين. بـ App Store Connect ‹ Pricing and Availability شيل الصين من الدول.
   - بـ Hosting اربط الدومين `soalef.app`، حتى تشتغل روابط الشروط والخصوصية.
   - لحساب خدمة الدوال (Service Account) انطي صلاحية **Service Account Token Creator**. يحتاجها حتى يسوي روابط الصور السرية.
3. **التطبيق** (يحتاج Mac):
   ```bash
   brew install xcodegen
   cd ios && xcodegen
   open Soalef.xcodeproj
   ```
   - حط Team ID بـ `project.yml`.
   - حط `REVERSED_CLIENT_ID` من ملف Google بقيمة `GOOGLE_REVERSED_CLIENT_ID`.
   - للتجربة بدون App Store Connect: Scheme ‹ Run ‹ Options ‹ StoreKit Configuration = `Products.storekit`.
4. **App Store Connect:**
   - سوّ المنتجات بنفس الـ IDs اللي بـ `backend/functions/src/config.ts`.
   - حط رابط دالة `appStoreNotifications` بخانة App Store Server Notifications (Version 2).
   - حط قيمة `APP_APPLE_ID` بمتغيرات الدوال.

## الحماية (المجوهرات والاشتراكات)

- التطبيق **ما يگدر يكتب** على الرصيد أو الاشتراك أو المطابقة. قواعد Firestore ترفض أي كتابة، والسيرفر بس يكتب. عندنا 10 اختبارات تثبت هذا: `cd backend/tests && npm test`.
- كل شراء ينبعث لـ Apple موقّع (JWS)، والسيرفر يتحقق من التوقيع بشهادات Apple، ومن الـ bundle id، ومن `appAccountToken` المربوط بالحساب.
- كل عملية تنحسب **مرة وحدة** بس (`transactions/{id}`)، وكل حركة رصيد إلها سجل ثابت (`ledger`).
- الاسترجاع (Refund) والإلغاء يوصلون من Apple مباشرة، والسيرفر يسحب المجوهرات أو الاشتراك.
- App Check (App Attest) يمنع أي نسخة معدّلة أو سكربت من استدعاء السيرفر.
- الملف الشخصي ما يتعرض بقائمة (get فقط)، فما أحد يگدر يسحب بيانات المستخدمين.
- مشتريات بيئة التجربة (TestFlight) سقفها 200 مجوهرة لكل حساب.
- الاسترجاع يسحب المجوهرات كاملة، حتى لو الرصيد يصير سالب.
- الرسائل محدودة برسالة كل 0.6 ثانية بقواعد السيرفر، ورسالة وحدة بالطلب، والرفع محدود بـ 60 ملف بالساعة. الملفات اليتيمة تنمسح كل ساعة.
- النصوص تنفحص: الكلام الجنسي والأرقام والروابط وحسابات التواصل تنخفى.
- المحظور أو الموقوف إذا حذف حسابه، الحظر يبقى على هوية Apple أو Google مالته (نخزنها مشفرة بـ hash).
- إشعارات Apple تنطبق حسب التاريخ، فالمتأخرة ما تلغي اشتراك أحدث.
- كل صورة تنفحص **قبل** ما تنفتح للطرف الثاني، لأن القواعد تمنع القراءة لحد ما يخلص الفحص.
- الوسائط تنقرأ عن طريق القواعد بكل مرة، وماكو روابط عامة دائمة.
- الإيقاف التلقائي يحسب بس بلاغات الحسابات اللي عمرها أكثر من 24 ساعة، ومن أشخاص مختلفين.

## ضوابط Apple

| الشرط | وين انطبق |
|---|---|
| 1.2 محتوى المستخدمين: فلترة، إبلاغ، حظر، تواصل | فحص الصور (Vision)، فلترة الأسماء، إبلاغ وحظر بكل محادثة، إيقاف تلقائي، إيميل دعم |
| موافقة على الشروط وعدم التسامح مع الإساءة | شاشة الملف (تفعيل إلزامي) وشاشة الترحيب |
| 4.8 تسجيل الدخول بـ Apple | موجود، بجانب Google |
| 5.1.1(v) حذف الحساب من داخل التطبيق | حسابي ‹ حذف الحساب نهائياً، حتى للحساب الموقوف. يلغي رمز Apple قبل الحذف |
| 2.1 التطبيق كامل وقت المراجعة | «سوالف بوت» يرد إذا ماكو أحد متصل. اسمه واضح إنه بوت (`DEMO_BOT=on`) |
| 2.5.4 الخلفية | بس `remote-notification` |
| دردشة عشوائية (1.2) | الصور والصوت مقفولة لحد ما كل طرف يرسل 5 رسائل، وكل صورة تنفحص قبل ما تنعرض، والنصوص تنفلتر |
| 3.1.1 المشتريات عن طريق Apple فقط | StoreKit 2، وما كو أي دفع خارجي |
| 3.1.2 شروط الاشتراك | نص التجديد والشروط والخصوصية بالمتجر، وزر الاسترجاع |
| العمر | 18+ يتحقق منه السيرفر، وتصنيف App Store المطلوب **18+** |
| الخصوصية | `PrivacyInfo.xcprivacy` وأوصاف الأذونات بالعربي |

**ملاحظات للمراجعة (App Review Notes)، انسخها:**
> Soalef is an 18+ text-first anonymous chat. Tap «ابدأ سالفة»: if no other user is online, a clearly labelled demo bot («سوالف بوت 🤖») answers after ~12 seconds, so the full chat can be tested with one device. Photos and voice notes unlock after both people sent 5 messages, text is filtered for sexual content and contact details,, and every image is checked automatically (Cloud Vision) before the other person can see it. Every chat has Report and Block in the ⋯ menu, a long-press on a message reports it, and reports are reviewed within 24 hours. Account deletion: حسابي › حذف الحساب نهائياً. Gems are consumables used only for match filters; Plus is an auto-renewable subscription.

## قبل الرفع، لازم تكمّلها أنت

- صفحات الشروط والخصوصية والإرشادات جاهزة بـ `web/`. تنشر ويه `firebase deploy`، وتحتاج تربط الدومين.
- إيميل `support@soalef.app` لازم يشتغل.
- لوحة مشرفين لمراجعة مجموعة `reports` (لهسه تتراجع من Firebase Console). للحظر النهائي حط `bannedForever: true` بـ `private/{uid}`.
- تصنيف العمر بـ App Store Connect: **18+**.
