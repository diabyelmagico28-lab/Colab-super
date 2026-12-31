# إعداد GitHub App للحساب diabyelmagico28-lab

تم التحقق من صلاحية إدارة المستودع عبر الموصل، بدون إنشاء تطبيق أو تعديل حساب. قبل إنشاء تطبيق جديد راجع [تطبيقاتك](https://github.com/settings/apps) لتجنب التكرار.

1. افتح [نموذج التسجيل المقترح](https://github.com/settings/apps/new?name=Colab-Super-diaby28&url=https%3A%2F%2Fgithub.com%2Fdiabyelmagico28-lab%2FColab-super&public=false&webhook_active=false&contents=read&actions=read). غيّر الاسم إذا كان محجوزًا. راجع المالك قبل الحفظ.
2. اختر Only on this account وفعّل Enable Device Flow. اترك Webhook غير نشط. ابدأ بصلاحية قراءة Contents وActions وMetadata. لا تمنح صلاحية إدارة أو كتابة. النموذج لا يضمن اختيار كل الحقول تلقائيًا.
3. بعد التسجيل من Install App اختر Only select repositories وحدد diabyelmagico28-lab/Colab-super فقط. الحفظ لاحقًا يتطلب تعديل Contents إلى Read and write ومراجعة موافقة التثبيت، وقد يشغل البناء التلقائي. لا تنفذ ذلك ضمن هذه الجولة.
4. في إعدادات التطبيق استخدم Client ID وأنشئ Client secret في لوحة GitHub الخاصة بك. خزّن القيمتين في مدير أسرار الخادم الخاص تحت COLAB_GITHUB_CLIENT_ID وCOLAB_GITHUB_CLIENT_SECRET. لا ترسل السر في المحادثة أو تحفظه في المستودع أو الهاتف أو الدفتر. لا يحتاج هذا المسار ملف مفتاح خاص.
5. على خادم خاص معزول باتصال HTTPS فقط، اضبط COLAB_REVIEW_PROJECT على معرّف مشروع التطبيق المطابق. الكود الحالي يشترط COLAB_AGENT_ACCESS=write حتى لطلب ربط الحساب. هذا يفعّل أدوات كتابة محلية، فلا تفعله على خادم مشترك. صلاحية GitHub مستقلة. استخدم مجلد COLAB_STATE_DIR خاصًا ودائمًا.
6. من جذر المشروع في نفس بيئة تشغيل الخادم شغّل python -m tools.github_app_check. الخروج 2 يعني نقصًا في الحقول أو صيغة غير مقبولة. الخروج 0 يعني اجتياز الفحص المحلي فقط. بعد تغيير البيئة أعد تشغيل الخادم عند ملاءمة ذلك. لا توجد اتصالات شبكية في الأداة.
7. عند تفويض الاختبار الحقيقي افتح المصنع ثم ربط حساب GitHub، أدخل الكود في https://github.com/login/device بعد مراجعة اسم التطبيق. تأكد من اسم الحساب والتثبيت والمستودع والفرع. اختبر قراءة ملف فقط ثم افصل الحساب. لا تستخدم إرسال أو بناء. لو تعذر الفصل راجع التفويض من GitHub.

[تسجيل التطبيق](https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/registering-a-github-app) · [حقول النموذج](https://docs.github.com/en/apps/sharing-github-apps/registering-a-github-app-using-url-parameters) · [تفويض الجهاز](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/generating-a-user-access-token-for-a-github-app)
