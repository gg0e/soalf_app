# سوالف

تطبيق دردشة مع مجهول للآيفون. واجهته SwiftUI، والسيرفر Firebase.

```
ios/        تطبيق iOS (SwiftUI، iOS 17+). المشروع يتولد بـ XcodeGen من project.yml
backend/    Cloud Functions + قواعد الأمان + اختبارات الأمان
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
   firebase deploy
   ```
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

## ضوابط Apple

| الشرط | وين انطبق |
|---|---|
| 1.2 محتوى المستخدمين: فلترة، إبلاغ، حظر، تواصل | فحص الصور (Vision)، فلترة الأسماء، إبلاغ وحظر بكل محادثة، إيقاف تلقائي، إيميل دعم |
| موافقة على الشروط وعدم التسامح مع الإساءة | شاشة الملف (تفعيل إلزامي) وشاشة الترحيب |
| 4.8 تسجيل الدخول بـ Apple | موجود، بجانب Google |
| 5.1.1(v) حذف الحساب من داخل التطبيق | حسابي ‹ حذف الحساب نهائياً |
| 3.1.1 المشتريات عن طريق Apple فقط | StoreKit 2، وما كو أي دفع خارجي |
| 3.1.2 شروط الاشتراك | نص التجديد والشروط والخصوصية بالمتجر، وزر الاسترجاع |
| العمر | 18+ يتحقق منه السيرفر، وتصنيف App Store المطلوب **18+** |
| الخصوصية | `PrivacyInfo.xcprivacy` وأوصاف الأذونات بالعربي |

**ملاحظات للمراجعة (App Review Notes):** سوّ حسابين تجريبيين، واكتب إن الدردشة عشوائية بين بالغين، ومعها إبلاغ وحظر وفحص تلقائي للصور، وفريق يراجع البلاغات خلال 24 ساعة.

## قبل الرفع، لازم تكمّلها أنت

- صفحات `soalef.app/terms`، `privacy` و `guidelines` لازم تكون منشورة.
- إيميل `support@soalef.app` لازم يشتغل.
- لوحة مشرفين لمراجعة مجموعة `reports` (لهسه تتراجع من Firebase Console).
