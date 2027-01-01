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
compressed = zlib.compress(json.dumps({k: base64.b64encode(b).decode() for k, b in files.items()}).encode(), 9)
artifact=out / "backend-bundle.zlib"
if "--check" not in sys.argv:
    artifact.write_bytes(compressed)
packed=artifact.read_bytes()
actual={k:base64.b64decode(v,validate=True) for k,v in json.loads(zlib.decompress(packed)).items()}
if actual!=files:
    raise SystemExit("Published content-addressed backend bundle differs from local source")
blob_sha=hashlib.sha1(f"blob {len(packed)}\0".encode()+packed).hexdigest()
bundle_sha=hashlib.sha256(packed).hexdigest()
bundle=base64.b64encode(packed).decode()
for p in ["Colab", "Kaggle"]:
    intro = (
        "اختر GPU من Runtime ثم Change runtime type. استخدم نسخة مستقلة لكل حساب وجلسة."
        if p == "Colab"
        else "اختر GPU من Settings ثم Accelerator. فعّل Internet عند الحاجة لتثبيت التبعيات إذا كان مسموحًا. لا تحفظ نسخة بالمخرجات الخاصة."
    )
    header=f"""# Colab Super · {p}
{intro}

شغّل الخلايا عند الحاجة فقط. دفتر واحد لكل Runtime حتى لو ظهر كرتان. خلية الإيقاف توقف الخادم. المدير يعرض المكتبة المثبتة تلقائيًا بعد تجهيز محرك CUDA الاختياري، أو استخدم إعدادك المخصص عبر COLAB_MODEL_MANIFEST وCOLAB_LLAMA_BIN وCOLAB_LLAMA_SHA256. لا تُدخل مفاتيح في الخلايا. الهوية والرمز عشوائيان وثابتان داخل نفس النواة فقط. لا تعِد إرسال مهمة قديمة تلقائيًا.

الخدمات السحابية اختيارية ومقفلة افتراضيًا. ضع مفتاح الخدمة في أسرار المنصة باسم GEMINI_API_KEY أو OPENROUTER_API_KEY. حدّد COLAB_PROVIDERS وGEMINI_MODEL أو OPENROUTER_MODEL. يلزم إذن منفصل للتوليد الخارجي COLAB_ALLOW_GENERATION=1 وقد يستهلك رصيدًا. اختياريًا COLAB_NTFY_ENABLED وCOLAB_NTFY_URL وCOLAB_NTFY_TOKEN في أسرار المنصة. لا ينزّل الدفتر أوزانًا تلقائيًا ولا يفعّل خدمة مدفوعة.

الدفتر يثبت نسخة السيرفر ببصمة {source} مبنية على [المصدر الأساسي {commit}](https://github.com/diabyelmagico28-lab/Colab-super/tree/{commit}/backend). يتحقق من SHA256 لكل ملف قبل التنفيذ. لا يعني الاتصال توفر نموذج للشات أو تنفيذ تقسيم. أرقام CUDA مؤشرات حسب nvidia-smi.

الربط المباشر يتطلب بوابة HTTPS موثوقة تملكها ومسموحًا بها على بيئة التشغيل. يمكنك إعداد COLAB_PUBLIC_HTTPS_ORIGIN مرة واحدة وتفعيل COLAB_PAIRING_PRIVATE=1 فقط في دفتر خاص تملكه لتجنب إدخال البيانات مجددًا. لا ينشئ الدفتر نفقًا أو خدمة مدفوعة أو يتجاوز واجهة الدفتر الرسمية. إذا لم تتوفر بوابة مسموح بها فاستخدم مسار الدفاتر الرسمي أو التشغيل المحلي. لا تشارك رموز الربط أو تحفظ المخرجات.
"""
    common=f"PLATFORM={p!r}\ncommit={commit!r}\nsource={source!r}\nhashes={hashes!r}\n"
    for embedded in (False,True):
        cells=[]
        def add(txt,code=False):
            cell=(v.new_code_cell if code else v.new_markdown_cell)(txt)
            cell.id="cs-"+str(len(cells));cells.append(cell)
        if embedded:
            add(header+"\nهذه النسخة المحمولة تتضمن كل كود الخادم. شغّل خلايا الفحص والتشغيل والربط بالتتابع.")
            add(common+f"bundle={bundle!r}\n"+(templates/"launcher.py.txt").read_text(),True)
            add("## تشغيل محلي وفحص الكروت\nالاستماع محليًا على 127.0.0.1:8787. تكرار الخلية يفحص العملية الحالية.")
            add((templates/"run.py.txt").read_text(),True)
            add("## ربط HTTPS الموثوق\nأكّد النطاق؛ يظهر زر الربط المؤقت بعد التحقق.")
            add((templates/"public.py.txt").read_text(),True)
            add("## رمز الربط اليدوي الاحتياطي\nلا تعرضه إلا في جلسة خاصة؛ يعادل كلمة مرور ولا يُحفظ.")
            add("await show_pairing()",True)
            add("## إيقاف يدوي\nانتظر انتهاء المهام. أي بوابة خارجية مستقلة تظل تحت إدارتك.")
            add("stop()\nprint('تم إيقاف الخادم المحلي')",True)
            dest=out/(p+"Super_Offline.ipynb")
        else:
            add(header+f"\n**دفتر تشغيل خفيف:** بعد اختيار الكارت اضغط Run على الخلية التالية مرة واحدة. تُحمّل حزمة المصدر المثبتة من GitHub وتتحقق من SHA256 قبل التشغيل. إذا تعذر التحميل استخدم النسخة المحمولة {p}Super_Offline.ipynb من مجلد notebooks نفسه.\n")
            add(common+f"blob_sha={blob_sha!r}\nbundle_sha={bundle_sha!r}\nbundle_size={len(packed)}\n"+
                (templates/"launcher.py.txt").read_text()+"\n"+(templates/"run.py.txt").read_text()+"\n"+(templates/"public.py.txt").read_text(),True)
            add("## إعادة زر الاتصال (اختياري)\nإذا انتهت صلاحية الزر أعد تشغيل هذه الخلية. لا تحفظ المخرجات.")
            add("await show_quick_pairing()",True)
            add("## رمز يدوي احتياطي\nإذا لم يستجب الهاتف للزر، اعرض الرمز القديم في جلسة خاصة والصقه يدويًا.")
            add("await show_pairing()",True)
            add("## إيقاف يدوي\nانتظر انتهاء المهام. تُغلق العملية وتحرر الحجوزات؛ أي بوابة خارجية تحت إدارتك.")
            add("stop()\nprint('تم إيقاف الخادم المحلي')",True)
            dest=out/(p+"Super_Launcher.ipynb")
        add("## تجهيز محرك النماذج (اختياري)\nلا يلزم للرندر أو فتح الدفتر. أوقف الخادم بعد انتهاء المهام، ثم شغّل هذه الخلية وأكّد تنزيل محرك CUDA المثبت. لا تُنزّل أوزانًا. بعدها شغّل الخادم كالعادة.")
        add("await prepare_model_engine()",True)
        doc=v.new_notebook(cells=cells,metadata={"kernelspec":dict(name="python3",display_name="Python 3",language="python")})
        nb.validate(doc)
        if "--check" not in sys.argv:
            nb.write(doc,dest)
            continue
        saved=nb.read(dest,as_version=4);nb.validate(saved)
        if embedded:
            code=saved.cells[1].source
            declared=code.splitlines()[4]
            if not declared.startswith("bundle="):
                raise SystemExit(f"{p} missing portable source")
            content={k:base64.b64decode(v,validate=True) for k,v in json.loads(zlib.decompress(base64.b64decode(ast.literal_eval(declared[7:]),validate=True))).items()}
            if content!=files:
                raise SystemExit(f"{p} portable source mismatch")
            saved.cells[1].source=code.replace(declared,f"bundle={bundle!r}",1)
        if saved!=doc:
            raise SystemExit(f"{p} notebook differs from verified local backend: {dest}")
