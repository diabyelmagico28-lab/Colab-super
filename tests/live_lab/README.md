# Colab Super | مختبر مستقل للمرحلة السابعة

هذا المجلد ليس كود إنتاج، ولا يستورده التطبيق، ولا يدخل في دفتر التشغيل/حزمة Flutter. لا يتضمن workflow تلقائيا أو توكنًا أو بيانات شخصية. لا تختبر على المستودع الرئيسي. تشغيل الاختبارات الحية محصور صراحةً في RUN_LIVE_TESTS=1. بدون هذا العلم تُطبع SKIPPED.

- Dynamic web: RUN_LIVE_TESTS=1 python tests/live_lab/dynamic_browser_lab.py
  - خادم HTTP حقيقي مؤقت على 127.0.0.1 بمنفذ عشوائي وصفحات SPA/lazy-load/iframe/modal/canvas ونص injection وهمي. استثناء الـorigin للاختبار مُمرر من المختبر للاستدعاء الداخلي فقط؛ باقي loopback/metadata/file محظورة. يختبر وسيط GET ورفض POST وتنظيف الخادم فعليًا. في حال توفر Chromium وعزل bwrap، يتحقق من DOM والنقر المقيد والـiframe/scroll، سياقات بدون كوكيز مشتركة، لقطة canvas بالذاكرة والتنظيف. عند تعذر العزل أو عدم توفر الملف التنفيذي يطبع SKIPPED؛ لا fallback إلى المتصفح غير المعزول.
  - النموذج البصري الحقيقي يتطلب أيضًا ALLOW_LIVE_VISION=1، وCOLAB_ALLOW_GENERATION=1، وCOLAB_BROWSER_VISION_MODEL، ومفتاح Gemini مثبت ومتاح في متغير البيئة المصرح به. لا يتم إرسال إلا canvas اصطناعي من المختبر، استدعاء واحد. لا تضع المفاتيح في أمر محفوظ أو في المصدر. إن لم تتوفر الشروط فالنتيجة SKIPPED.
- Self-healing: RUN_LIVE_TESTS=1 python tests/live_lab/self_healing_lab.py
  - مشروع Git اصطناعي مستقل، اختبارات Python فاشلة ثم ناجحة على رقعة مكتوبة مسبقًا لا على مشروعك الحقيقي. تحقق التراجع وميزانية التعديل. مصنّف منفصل عن التنفيذ sandbox الحقيقي وعن النموذج المحلي. راجع SELF_HEALING.md.
- GitHub: RUN_LIVE_TESTS=1 python tests/live_lab/github_live_lab.py
  - منفصل تمامًا عن المشروع الرئيسي، لا توكن رئيسي، لا كتابة أو إنشاء دون الأعلام الخاصة، لا حذف مستودع موجود مسبقًا. اقرأ README-github.md. فحص fixtures فقط: python -m unittest discover -s tests/live_lab -p test_github_live_lab.py -v.

لا تعتبر أي نتيجة محاكاة إثباتًا للتكامل الخارجي. كل حالة غير منفذة أو مفتاح/بيئة/صلاحية غائبة تسجل SKIPPED. جميع النتائج تشير إلى بيئة الاختبار التي نُفذت فيها فقط.
