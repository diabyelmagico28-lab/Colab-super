from pathlib import Path
import ast, sys
import json, hashlib, base64, zlib, nbformat as nb

v = nb.v4
from backend.contract import BASE as commit, source_hash

source = source_hash()
out = Path("notebooks")
out.mkdir(exist_ok=True)
templates = Path("tools/notebooks")
files = {str(p): p.read_bytes() for p in sorted(Path("backend").glob("*")) if p.suffix in [".py", ".txt"]}
hashes = {k: hashlib.sha256(b).hexdigest() for k, b in files.items()}
bundle = base64.b64encode(
    zlib.compress(json.dumps({k: base64.b64encode(b).decode() for k, b in files.items()}).encode(), 9)
).decode()
for p in ["Colab", "Kaggle"]:
    intro = (
        "اختر GPU من Runtime ثم Change runtime type. استخدم نسخة مستقلة لكل حساب وجلسة."
        if p == "Colab"
        else "اختر GPU من Settings ثم Accelerator. فعّل Internet عند الحاجة لتثبيت التبعيات إذا كان مسموحًا. لا تحفظ نسخة بالمخرجات الخاصة."
    )
    cells = []

    def add(txt, code=False):
        cell = (v.new_code_cell if code else v.new_markdown_cell)(txt)
        cell.id = "cs-" + str(len(cells))
        cells.append(cell)

    add(f"""# Colab Super · {p}
{intro}

شغّل خلايا الفحص والتشغيل بالترتيب. دفتر واحد لكل Runtime حتى لو ظهر كرتان. لا تُشغّل الخلايا كلها تلقائيًا. الخلية الأخيرة توقف الخادم. لإتاحة المدير اختر كتالوجًا موثوقًا مسبقًا عبر متغيرات بيئة السيرفر COLAB_MODEL_MANIFEST وCOLAB_LLAMA_BIN وCOLAB_LLAMA_SHA256. لا تُدخل مفاتيح في الخلايا. الهوية والرمز عشوائيان وثابتان داخل نفس النواة فقط. عند فقدها أعد الربط. لا تعِد إرسال مهمة قديمة تلقائيًا.

الخدمات السحابية اختيارية ومقفلة افتراضيًا. لربط خدمة ضع مفتاحها في أسرار المنصة باسم GEMINI_API_KEY أو OPENROUTER_API_KEY. قبل التشغيل حدّد متغير البيئة COLAB_PROVIDERS بأسماء الخدمات المطلوبة فقط (gemini أو openrouter أو الاسمين مفصولين بفاصلة)، وحدد GEMINI_MODEL أو OPENROUTER_MODEL. يلزم إذن منفصل لتفعيل التوليد الخارجي عبر COLAB_ALLOW_GENERATION=1، وقد يستهلك رصيدًا. تغيير الإعدادات يتطلب إيقاف العملية وإعادة تشغيلها. اختياريًا اضبط COLAB_NTFY_ENABLED=1 وعنوان COLAB_NTFY_URL الخاص وضع COLAB_NTFY_TOKEN في أسرار المنصة؛ الإرسال عام النص فقط ولا يعمل إذا توقف السيرفر.

الدفتر يتضمن نسخة السيرفر المطابقة للتطبيق ببصمة {source} مبنية على [المصدر الأساسي {commit}](https://github.com/diabyelmagico28-lab/Colab-super/tree/{commit}/backend) يشمل ملفات التشغيل فقط. يقارن الدفتر SHA256 لكل ملف قبل التنفيذ. لا ينزّل أوزانًا ولا يفعّل مزودًا أو خدمة مدفوعة. الاتصال بالمشروع لا يعني توفر نموذج للشات أو تنفيذ تقسيم. أرقام CUDA هي تسميات التطبيق حسب nvidia-smi.
""")
    add(
        f"PLATFORM={p!r}\ncommit={commit!r}\nsource={source!r}\nhashes={hashes!r}\nbundle={bundle!r}\n"
        + (templates / "launcher.py.txt").read_text(),
        True,
    )
    add(
        "## تشغيل محلي وفحص كل كرت\nيستمع السيرفر على 127.0.0.1 بالمنفذ 8787. تكرار الخلية يفحص العملية الحالية. في حالة تعطلها أوقفها ثم أعد التشغيل. كل إعادة تشغيل تفقد مهام الذاكرة."
    )
    add((templates / "run.py.txt").read_text(), True)
    add(
        "## الربط السريع بالهاتف (الخطوة 3)\nاربط بوابة HTTPS موثوقة تملكها بالمنفذ المحلي 8787 أولًا. الدفتر لا ينشئ نفقًا أو يفعّل خدمة مدفوعة. الصق عنوان البوابة في الخلية التالية وأكد النطاق؛ تتحقق الخلية من الهوية والإصدار وWebSocket وHTTP، ثم تعرض رمز ربط واحدًا اختياريًا بعد تأكيد أن الجلسة خاصة. انسخه إلى زر لصق رمز الربط في التطبيق. عند تغير الرابط استخدم تحديث الرابط لنفس المضيف. لا ترسل الرمز أو تحفظ المخرجات."
    )
    add((templates / "public.py.txt").read_text(), True)
    add(
        "## إعادة عرض رمز الربط (اختياري)\nإذا انتهت مهلة العرض، شغّل هذه الخلية فقط. رمز الربط يعادل كلمة مرور؛ لا تشارك الشاشة أو تحفظ المخرجات. قد تحفظ المنصة المخرجات تلقائيًا. استخدم جلسة خاصة فقط."
    )
    add("await show_pairing()", True)
    add(
        "## إيقاف يدوي\nانتظر انتهاء المهام أولًا. تُغلق اتصالات العملية وتُحرر الحجوزات المحلية. أي بوابة خارجية مستقلة تظل تحت إدارتك. لبدء جلسة جديدة بهوية ورمز جديدين أعد تشغيل النواة بعد الإيقاف."
    )
    add("stop()\nprint('تم إيقاف الخادم المحلي')", True)
    doc = v.new_notebook(
        cells=cells,
        metadata={"kernelspec": dict(name="python3", display_name="Python 3", language="python")},
    )
    nb.validate(doc)
    dest = out / (p + "Super_Launcher.ipynb")
    if "--check" not in sys.argv:
        nb.write(doc, dest)
        continue
    saved = nb.read(dest, as_version=4)
    nb.validate(saved)
    # Different zlib versions can encode the same source differently. Check
    # every embedded byte and the entire notebook without executing it.
    code = saved.cells[1].source
    raw = code.splitlines()[4]
    if not raw.startswith("bundle="):
        raise SystemExit(f"{p} missing embedded source")
    contents = json.loads(zlib.decompress(base64.b64decode(ast.literal_eval(raw[7:]), validate=True)))
    actual = {name: base64.b64decode(value, validate=True) for name, value in contents.items()}
    saved.cells[1].source = code.replace(raw, f"bundle={bundle!r}", 1)
    if actual != files or saved != doc:
        raise SystemExit(f"{p} launcher or embedded source differs from local backend")
