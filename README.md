# Colab Super — النواة الأساسية المترابطة (Core v1)

بنية Flutter نظيفة ومقسّمة (`Thin Client`) مبنية من البداية لتكون الأساس المباشر لكل المراحل الـ 8، مع ترابط كامل بين جميع الأقسام بدون ملفات ضخمة متشابكة:

## الركائز الأساسية المدمجة من اليوم الأول (`lib/core/`)
- **منسّق مركزي واحد (`core/state/workspace_coordinator.dart`):** يربط الشات، المشروعات، الوكيل، المتصفحات، جلسات GPU، تقسيم النماذج الكبيرة، واستوديو الفيديو بمصدر حقيقة واحد.
- **اتصالان منفصلان من نفس السيرفر (`core/models/runtime_connection.dart`):** كل كرت (`CUDA:0` و`CUDA:1`) له `endpointUrl` وحالة ودور مستقل مع `hostGroupId` مشترك يعرّف النظام أنهما على نفس الجهاز الفعلي.
- **تقسيم النماذج المحلية الكبيرة (`core/models/model_sharding.dart` + `multi_gpu_pool.dart`):**
  - يفضّل التقسيم السريع داخل نفس السيرفر (`sameHostSplitConnections` عبر `127.0.0.1` / PCIe أو `sameHostTensorSplit`) قبل التقسيم الشبكي (`crossNodeRpcPipeline`).
  - **حماية تعارض الـ VRAM (`VRAM Conflict Guard`):** يمنع رندر الفيديو على الكروت المحجوزة لنموذج مقسّم، مع `Auto-Failover` فوري عند فصل أي كرت.
- **استوديو الفيديو الطويل (+10 دقائق) (`core/models/gpu_job.dart`):** تقسيم الحلقة إلى مشاهد مستقلة (`VideoSceneChunk`) بحفظ لحظي على Google Drive وتوزيع متوازٍ على الكروت الحرة.
- **الوكيل البرمجي الهجين (`core/models/agent_models.dart`):** عزل أدوات البرمجة عن الشات والفيديو، اختيار القالب (`Flutter` / `Kotlin` / `SwiftUI`)، فحص الجاهزية (`Preflight`)، التبديل الصريح بين `مراجعة` و`تنفيذ`، وحارس منع تسريب JSON خام (`ToolInvocationGuard`).
- **نظام المتصفحات المزدوج (`core/models/browser_profile.dart`):** فصل كامل بين **متصفح الشات** و**المتصفح المعزول متعدد الحسابات** مع ربط مباشر بكل كرت (`linkedNodeIds`).
- **نقل مقاوم للانقطاع (`core/models/transport_contract.dart`):** `WebSocket` مع `Resumable HTTP Polling` بـ `lastEventId` بدون SSE فوق `trycloudflare.com`.
- **طبقة تخزين قابلة للتبديل (`core/storage/workspace_storage.dart`):** جاهزة للتبديل الفوري بتخزين محلي دائم في المرحلة 2 دون تعديل الشاشات.
