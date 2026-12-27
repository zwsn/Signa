<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/assets/hero-dark.png">
    <img src=".github/assets/hero-light.png" alt="Signa — أداة مفتوحة المصدر لتوقيع ملفات iOS IPA مباشرة على iPhone و iPad" width="100%">
  </picture>
</p>

<h1 align="center" dir="rtl">Signa — أداة مفتوحة المصدر لتوقيع ملفات iOS IPA مباشرة على الجهاز</h1>

<p align="center" dir="rtl">
  وقّع وثبّت تطبيقات <code>.ipa</code> مباشرة على iPhone و iPad (iOS 17.0+) باستخدام أي شهادة <code>.p12</code> — بدون كمبيوتر، وبدون <code>backloop.dev</code>، ودون رفع أي ملف.
</p>

<p align="center">
  <a href="./README.md">English</a> · <a href="./README_ZH.md">简体中文</a> · <strong>العربية</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/iOS-17.0%2B-1558BF?style=flat-square" alt="iOS 17.0+">
  <img src="https://img.shields.io/badge/Swift-5.9-F05138?style=flat-square" alt="Swift 5.9">
  <img src="https://img.shields.io/badge/License-GPL--3.0-2AA69A?style=flat-square" alt="License GPL-3.0">
  <img src="https://img.shields.io/badge/Languages-EN%20%C2%B7%20%E7%AE%80%E4%BD%93%E4%B8%AD%E6%96%87%20%C2%B7%20%D8%A7%D9%84%D8%B9%D8%B1%D8%A8%D9%8A%D8%A9-3B4252?style=flat-square" alt="EN / 简体中文 / العربية">
</p>

<div dir="rtl">

> **هل تحتاج إلى شهادة توقيع؟** يعمل Signa مع أي ملف `.p12` و `.mobileprovision` قياسي. وإذا لم تكن تملك شهادة بعد، يوفّر [UDIDSign](https://udidsign.com/ar/p12-certificate) شهادات `.p12` مرتبطة بجهازك بصلاحيات كاملة وتسليم فوري، مع مزامنة مباشرة بنقرة واحدة داخل Signa عبر رمز QR أو رقم الطلب.

---

## لماذا Signa؟

Signa أداة مفتوحة المصدر لتوقيع ملفات `.ipa` مباشرة على أجهزة **iOS 17.0+**، تركز على التوازن بين واجهة أنيقة، وسرعة سلسة، وتفاصيل دقيقة في التوقيع والتثبيت.

- **واجهة iOS أصلية متقنة** — مبنية بـ SwiftUI لتنسجم مع نظام iOS الحديث، مع الوضعين الفاتح والداكن، وترويسة مصادر تتمدد بالسحب، وأنشطة حية في الجزيرة التفاعلية وشاشة القفل، واهتزازات تفاعلية من 5 مراحل، ودعم أصلي للغات **الإنجليزية** و**الصينية المبسطة** و**العربية (RTL كامل)**.
- **توقيع محلي سريع وتثبيت دون رفع** — يعتمد على `zsign` و OpenSSL 3 واستنساخ APFS للتوقيع السريع على الجهاز، مع خدمة Cloudflare Worker خفيفة وعديمة الحالة ([`signa-ota-worker`](https://github.com/zwsn/signa-ota-worker) بترخيص MIT) للتثبيت المحلي عبر الحلقة الداخلية — بدون `backloop.dev` ودون أن يغادر ملف `.ipa` جهازك.
- **مفتوح المصدر بالكامل** — تطبيق iOS مفتوح المصدر بترخيص GPL-3.0، وخدمة بيان التثبيت مستقلة بترخيص MIT. تُحفظ مفاتيح `.p12` وكلمات المرور حصرياً في سلسلة مفاتيح iOS (Keychain)، بينما تظهر مجلدات `Library/` و `Signed/` مباشرة داخل تطبيق **الملفات**.
- **عناية دقيقة بتفاصيل التوقيع** — يميّز تلقائياً بين ملفات التعريف كاملة الصلاحيات وملفات Wildcard مع خيارات واضحة للتعامل مع الإضافات `.appex`، ويدعم حقن وإزالة مكتبات `.dylib`، ويفحص سلامة التوقيع تلقائياً قبل تسليم التطبيق إلى iOS.
- **متوافق مع مصادر AltStore والمجتمع** — يتضمن المصدر الرسمي القابل للإزالة لإصدارات Signa (`https://udidsign.com/repo/signa.json`)، ويدعم مصادر HTTPS القياسية بصيغة JSON مثل AltStore v2 و ESign و Feather و Scarlet مع التنزيل في الخلفية، وسجل الإصدارات، والبحث الفوري داخل المصدر.

</div>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/assets/showcase-dark.png">
    <img src=".github/assets/showcase-light.png" alt="شاشات Signa لتوقيع iOS IPA: مكتبة التطبيقات، خيارات التوقيع مع التحكم في .appex، التثبيت المحلي دون رفع مع الجزيرة التفاعلية، ومصادر AltStore v2" width="100%">
  </picture>
</p>

<div dir="rtl">

## التنزيل والتثبيت

- **تنزيل IPA مباشرة**: احصل على أحدث إصدار من [GitHub Releases](https://github.com/zwsn/Signa/releases) ووقّعه بشهادة `.p12` الخاصة بك.
- **المصدر الرسمي**: أضف `https://udidsign.com/repo/signa.json` داخل AltStore أو SideStore أو Feather أو ESign أو Signa (يتوفر مع إطلاق الإصدار `v0.1.0`).
- **دليل الإعداد الكامل**: راجع [دليل Signa لتوقيع ملفات iOS IPA](https://udidsign.com/guides/signa-ios-open-source-ipa-signer-guide) *(باللغة الإنجليزية حالياً)*.

## نظرة سريعة

| الميزة | التفاصيل |
| --- | --- |
| **النظام** | iOS 17.0+ (iPhone و iPad)، بدون جيلبريك وبدون كمبيوتر |
| **محرك التوقيع** | `zsign` محلياً + OpenSSL 3 + استنساخ APFS |
| **طريقة التثبيت** | خادم محلي (`127.0.0.1`) + Cloudflare Worker عديم الحالة (بيان بحجم `~1 KB` دون رفع `.ipa`) |
| **دعم الشهادات** | أي ملف `.p12` + `.mobileprovision` قياسي (كامل الصلاحيات و Wildcard) |
| **المصادر المدعومة** | المصدر الرسمي القابل للإزالة + مصادر HTTPS بصيغة JSON لـ AltStore v2 و ESign و Feather و Scarlet |
| **اللغات** | English، 简体中文، العربية (RTL كامل) |
| **الترخيص** | GPL-3.0 (تطبيق iOS) · MIT ([`signa-ota-worker`](https://github.com/zwsn/signa-ota-worker)) |

## كيف يعمل التثبيت المحلي دون رفع

</div>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/assets/architecture-dark.svg">
    <img src=".github/assets/architecture-light.svg" alt="معمارية التثبيت المحلي لتطبيقات iOS دون رفع باستخدام Cloudflare Worker عديم الحالة وخادم الحلقة الداخلية" width="100%">
  </picture>
</p>

<div dir="rtl">

1. **خادم محلي داخل الجهاز**: بعد انتهاء التوقيع، يقدّم Signa ملف `.ipa` مؤقتاً عبر العنوان المحلي `http://127.0.0.1:<port>/app.ipa` داخل جهازك.
2. **بيان HTTPS عديم الحالة**: يستدعي Signa بروتوكول `itms-services://` متوجهاً إلى `https://signa-ota.udidsign.com` (أو نسختك المستضافة ذاتياً)، ليرجع Cloudflare Worker ملف `manifest.plist` بحجم نحو 1 KB فقط عبر HTTPS متجدد تلقائياً.
3. **التثبيت المباشر على الجهاز**: يقرأ النظام `installd` البيان الصغير ويسحب ملف `.ipa` مباشرة من `127.0.0.1` — فلا يغادر تطبيقك الجهاز أبداً، بدون `backloop.dev`، وبدون شهادات TLS مشتركة تنتهي صلاحيتها، وبدون تخزين سحابي.

## استضافة خدمة التثبيت ذاتياً

يأتي Signa مضبوطاً مسبقاً على نقطة نهاية عديمة الحالة (`https://signa-ota.udidsign.com`)، ويمكنك أيضاً نشر نسختك الخاصة من المستودع المستقل [`signa-ota-worker`](https://github.com/zwsn/signa-ota-worker) (بترخيص MIT) على الباقة المجانية في Cloudflare بنقرة واحدة:

</div>

<p align="center">
  <a href="https://deploy.workers.cloudflare.com/?url=https://github.com/zwsn/signa-ota-worker"><img src="https://deploy.workers.cloudflare.com/button" alt="Deploy to Cloudflare"></a>
</p>

<div dir="rtl">

أو عبر Wrangler من الطرفية:

</div>

<div dir="ltr">

```sh
git clone https://github.com/zwsn/signa-ota-worker.git
cd signa-ota-worker
bun test
npx wrangler deploy
```

</div>

<div dir="rtl">

بعد النشر، أدخل رابط Worker بصيغة HTTPS في **Signa ← الإعدادات ← خدمة التثبيت**.

**الأدلة والمراجع** *(باللغة الإنجليزية حالياً)*:
- [شرح استضافة Cloudflare Worker ذاتياً](https://udidsign.com/guides/signa-self-host-cloudflare-worker)
- [دليل Signa الشامل لتوقيع ملفات iOS IPA](https://udidsign.com/guides/signa-ios-open-source-ipa-signer-guide)
- تفاصيل نقاط النهاية والتحقق: [`signa-ota-worker`](https://github.com/zwsn/signa-ota-worker)

## الأسئلة الشائعة

**هل يحتاج Signa إلى كمبيوتر أو جيلبريك أو `backloop.dev`؟**  
لا. يوقّع Signa ملفات `.ipa` ويثبّتها مباشرة على أجهزة iPhone و iPad غير المكسورة حمايتها بنظام iOS 17.0+ باستخدام أي شهادة `.p12` وملف تعريف صالحين، دون الاعتماد على `backloop.dev`.

**هل يمكنني توقيع عدة تطبيقات أو تكرار التطبيقات باستخدام شهادة كاملة الصلاحيات (Explicit)؟**  
نعم. يمكنك تثبيت عدة تطبيقات مستقلة أو إنشاء نسخ مكررة بمعرّفات حزمة مخصصة مع الاحتفاظ بالصلاحيات الكاملة. وإذا كان التطبيق يتضمن إضافات `.appex` (مثل الأدوات المصغّرة أو إضافات المشاركة)، يتيح لك Signa إزالتها بمفتاح واحد أو الاحتفاظ بها عند التوقيع بملف Wildcard.

**هل يرفع Signa ملفات `.ipa` أو مفاتيح `.p12` إلى أي خادم؟**  
أبداً. تبقى مفاتيح `.p12` وكلمات المرور محصورة في سلسلة مفاتيح iOS (Keychain)، وتتم عملية التوقيع محلياً على جهازك، بينما يكتفي Worker بإنشاء ملف XML صغير (`manifest.plist` بحجم ~1 KB) يشير إلى عنوان جهازك المحلي فقط.

## البناء من المصدر

المتطلبات: نظام macOS مع Xcode 26+ (حزمة iOS 26+ SDK، مع بقاء الحد الأدنى للتشغيل iOS 17.0+) و [XcodeGen](https://github.com/yonaskolb/XcodeGen) و SwiftPM.

</div>

<div dir="ltr">

```sh
brew install xcodegen
xcodegen generate
open Signa.xcodeproj
```

</div>

<div dir="rtl">

اختر فريق المطوّر الخاص بك داخل إعدادات Signing & Capabilities في Xcode (أو مرّر القيم عبر `xcodebuild`: `DEVELOPMENT_TEAM=<YOUR_TEAM> SIGNA_BUNDLE_ID_BASE=<YOUR_BUNDLE_ID>`). تتوافق معرّفات الحزمة الافتراضية (`com.signa.app` و `com.signa.app.live-activity`) مع ملفات التعريف بصيغة `com.*`.

تشغيل الاختبارات:

</div>

<div dir="ltr">

```sh
swift test --package-path Packages/SignaCore
swift test --package-path Packages/SignaEngine
swift test --package-path Packages/SignaInstall
```

</div>

<div dir="rtl">

## الأمان والخصوصية

- تُحفظ مفاتيح `.p12` الخاصة وكلمات المرور حصرياً داخل **iOS Keychain** ولا تُكتب أبداً في ملفات الحالة أو مجلدات مشاركة الملفات.
- تتاح مجلدات `Documents/Library` و `Documents/Signed` داخل تطبيق **الملفات** لإدارة الحزم بسهولة، بينما تبقى بيانات الحالة وملفات التعريف وذاكرة الأيقونات في المسار الخاص `Application Support/Signa/`.
- المزامنة الاختيارية للشهادات لا تسحب ملفات `.p12` باستخدام رمز UDID وحده، بل تقتصر على رموز استخدام واحد لمدة 120 ثانية (`POST /api/cert-sync/v1/exchange`) أو أرقام الطلبات عالية العشوائية التي تبدأ بـ `P12-` (`POST /api/cert-sync/v1/order`)، مع التحقق المحلي عبر SHA-256 و CMS.
- تفرض جميع طلبات المصادر وإعادة التوجيه والتنزيلات وجلب الصور استخدام بروتوكول **HTTPS** فقط.

## الترخيص والمكتبات المستخدمة

- **تطبيق Signa لنظام iOS (`SignaApp/` و `SignaLiveActivity/` و `Packages/`)**: [GPL-3.0](./LICENSE)
- **خدمة بيان التثبيت المرافقة**: مستودع مستقل [`zwsn/signa-ota-worker`](https://github.com/zwsn/signa-ota-worker) بترخيص **MIT**

مبني بالاعتماد على [zsign](https://github.com/zhlynn/zsign) (MIT) و OpenSSL 3 (Apache-2.0) و zlib / minizip.

</div>
