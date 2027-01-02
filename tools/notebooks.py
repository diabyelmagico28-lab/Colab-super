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
managed_run=(templates/"tunnel.py.txt").read_text()+"\n"+(templates/"run.py.txt").read_text()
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

وضع الدفتر الافتراضي محلي ولا ينتظر أي عنوان أو رمز. Colab المجاني للاستخدام التفاعلي داخل الدفتر؛ لا تستخدم نفقًا لتجاوز قيوده. الربط المباشر اختياري لبيئة تشغيل تسمح به ويتطلب بوابة HTTPS موثوقة. يمكنك إعداد COLAB_PUBLIC_HTTPS_ORIGIN مرة واحدة وتفعيل COLAB_PAIRING_PRIVATE=1 فقط في دفتر خاص تملكه لتجنب إدخال البيانات مجددًا. النفق مغلق افتراضيًا (COLAB_TUNNEL_MODE=off). فقط حيث يُسمح بذلك، اختر quick للتجربة أو named لبوابة ثابتة مع سر COLAB_CLOUDFLARE_TUNNEL_TOKEN. للتوصيل التلقائي اضبط COLAB_AUTO_PAIR=1 في جلسة خاصة مؤكدة. للتجديد شغّل await refresh_pairing(). لا تحفظ المخرجات. إذا لم تتوفر بوابة مسموح بها فاستخدم مسار الدفاتر الرسمي أو التشغيل المحلي. لا تشارك رموز الربط أو تحفظ المخرجات.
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
            add(managed_run,True)
            add("## حالة الربط\nالتشغيل المحلي لا يعني اتصال الهاتف. الربط المباشر اختياري في البيئة المسموح بها.")
            add((templates/"public.py.txt").read_text(),True)
            add("## رمز الربط اليدوي الاحتياطي\nلا تعرضه إلا في جلسة خاصة؛ يعادل كلمة مرور ولا يُحفظ.")
            add("await show_pairing()",True)
            add("## إيقاف يدوي\nانتظر انتهاء المهام. أي بوابة خارجية مستقلة تظل تحت إدارتك.")
            add("stop()\nprint('تم إيقاف الخادم المحلي')",True)
            dest=out/(p+"Super_Offline.ipynb")
        else:
            add(header+f"\n**دفتر تشغيل خفيف:** بعد اختيار الكارت فعّل prepare_models إذا أردت تجهيز محرك النماذج (حوالي 840 MB بدون أوزان) ثم اضغط Run مرة واحدة. للرندر فقط اتركه غير محدد. تُحمّل حزمة المصدر المثبتة من GitHub وتتحقق من SHA256 قبل التشغيل. إذا تعذر التحميل استخدم النسخة المحمولة {p}Super_Offline.ipynb من مجلد notebooks نفسه.\n")
            add(common+f"blob_sha={blob_sha!r}\nbundle_sha={bundle_sha!r}\nbundle_size={len(packed)}\n"+
                (templates/"launcher.py.txt").read_text()+"\n"+managed_run+"\n"+(templates/"public.py.txt").read_text(),True)
            add("## الربط المباشر الاختياري (بيئة تسمح به فقط)\nشغّل هذه الخلية إذا كنت تملك بوابة HTTPS مسموحًا بها؛ أو لإعادة إصدار زر الاتصال المنتهي. لا تحفظ المخرجات.")
            add("await setup_public(interactive=True)",True)
            add("## رمز يدوي احتياطي\nإذا لم يستجب الهاتف للزر، اعرض الرمز القديم في جلسة خاصة والصقه يدويًا.")
            add("await show_pairing()",True)
            add("## إيقاف يدوي\nانتظر انتهاء المهام. تُغلق العملية وتحرر الحجوزات؛ أي بوابة خارجية تحت إدارتك.")
            add("stop()\nprint('تم إيقاف الخادم المحلي')",True)
            dest=out/(p+"Super_Launcher.ipynb")
        if embedded:
            add("## الربط المباشر الاختياري (بيئة تسمح به فقط)\nشغّل هذه الخلية فقط إذا كانت لديك بوابة HTTPS مسموح بها.",False)
            add("await setup_public(interactive=True)",True)
        add("## تجهيز محرك النماذج (اختياري)\nلا يلزم للرندر أو فتح الدفتر. أوقف الخادم بعد انتهاء المهام، ثم شغّل هذه الخلية وأكّد تنزيل محرك CUDA المثبت. لا تُنزّل أوزانًا. بعدها شغّل الخادم كالعادة.")
        add("await prepare_model_engine()",True)
        add("## محادثة داخل الدفتر المجاني (بدون نفق)\nاختر معرف نموذج معتمد ونصًا، فعّل الموافقة وشغّل الخلية. التنزيل والتشغيل هنا في الدفتر فقط، لا يعني ربط تطبيق الهاتف.")
        add((templates/"local_chat.py.txt").read_text()+"\nmodel_id = 'qwen2-5-coder-7b' #@param {type:\"string\"}\nprompt = '' #@param {type:\"string\"}\napprove_model_and_chat = False #@param {type:\"boolean\"}\nawait notebook_model_chat(model_id,prompt,approved=approve_model_and_chat)",True)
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

# Separate owner-operated flow retains its independent runtime guard.
p = "OwnedServer"
cells = []
def add(txt,code=False):
    cell=(v.new_code_cell if code else v.new_markdown_cell)(txt)
    cell.id="owned-"+str(len(cells));cells.append(cell)
add("""# Colab Super · سيرفر تملكه
**ليس لـ Colab/Kaggle المجانيين.** هذا دفتر تطوير مؤقت لسيرفر Linux amd64 مستقل تملكه ويسمح مزوده بالربط الخارجي. فعّل موافقة السيرفر المملوك والجلسة الخاصة في الخلية التالية مرة واحدة. يتحقق الدفتر من إصدار cloudflared 2026.12.2 الرسمي ويجهزه تلقائيًا عند الحاجة. لا تضع أي مفاتيح داخل الدفتر. فعّل prepare_models داخل الخلية إن كنت تريد تجهيز محرك النماذج الموثق (~840 MB دون أوزان)، ثم شغّل الخلية التالية: تُشغّل الخادم ثم تنشئ عنوان HTTPS مؤقتًا تلقائيًا وتعرض زر الربط بعد المصادقة والتحقق. النفق العام المؤقت للتطوير فقط؛ لا ضمان للاستمرارية. لا تحفظ المخرجات أو تشارك الرابط. استخدم خلية الإيقاف عند الانتهاء.
""")
common=f"PLATFORM={p!r}\ncommit={commit!r}\nsource={source!r}\nhashes={hashes!r}\n"
# Reuse the exact content-addressed bundle; no arbitrary dependency source.
guard="""import os
from pathlib import Path
owned_host_confirmed = False #@param {type:"boolean"}
private_session = False #@param {type:"boolean"}
if (any(os.getenv(k) for k in ('COLAB_RELEASE_TAG','COLAB_BACKEND_VERSION','COLAB_GPU',
        'KAGGLE_KERNEL_RUN_TYPE','KAGGLE_URL_BASE','KAGGLE_KERNEL_INTEGRATIONS'))
    or Path('/kaggle/input').exists()):
    raise RuntimeError('هذا الدفتر لسيرفر مملوك يسمح بالنفق فقط، وليس لبيئة Colab/Kaggle المستضافة')
if owned_host_confirmed and private_session:
    os.environ['COLAB_OWNED_TUNNEL_ALLOWED']='1'
    os.environ['COLAB_PAIRING_PRIVATE']='1'
if os.getenv('COLAB_OWNED_TUNNEL_ALLOWED')!='1' or os.getenv('COLAB_PAIRING_PRIVATE')!='1':
    raise RuntimeError('أكّد ملكية السيرفر والسماح بالنفق وخصوصية الجلسة أولًا')
"""
public=(templates/"public.py.txt").read_text()
assert public.endswith("await setup_public()\n")
add(guard+common+f"blob_sha={blob_sha!r}\nbundle_sha={bundle_sha!r}\nbundle_size={len(packed)}\n"+(templates/"launcher.py.txt").read_text()+"\n"+
    (templates/"run.py.txt").read_text()+"\n"+public.removesuffix("await setup_public()\n")+
    (templates/"owned_tunnel.py.txt").read_text()+"\nawait start_owned_tunnel()",True)
add("## إعادة إصدار زر الربط المؤقت\nأعد تشغيل هذه الخلية فقط إذا انتهت صلاحية الزر.")
add("await start_owned_tunnel()",True)
add("## إيقاف النفق والسيرفر\nانتظر انتهاء المهام أولاً.")
add("await stop_owned_tunnel()\nstop()",True)
doc=v.new_notebook(cells=cells,metadata={"kernelspec":dict(name="python3",display_name="Python 3",language="python")})
nb.validate(doc)
dest=out/"SelfHosted_QuickConnect.ipynb"
if "--check" in sys.argv:
    saved=nb.read(dest,as_version=4);nb.validate(saved)
    if saved!=doc:raise SystemExit("Owned-server notebook differs from verified local source")
else:
    nb.write(doc,dest)

# Kaggle Lite uses the exact same source pins, checks, tunnel and one-use grants.
from textwrap import indent
lite_runtime = (
    f"PLATFORM='Kaggle'\ncommit={commit!r}\nsource={source!r}\nhashes={hashes!r}\n"
    f"blob_sha={blob_sha!r}\nbundle_sha={bundle_sha!r}\nbundle_size={len(packed)}\n"
    + (templates/"launcher.py.txt").read_text() + "\n" + managed_run + "\n"
    + public.removesuffix("await setup_public()\n")
    + "\nclear_output(wait=True)\nawait setup_public()\n"
)
lite = (templates/"lite.py.txt").read_text().replace("    # GENERATED_RUNTIME", indent(lite_runtime, "    "))
renew = """# 🔄 ٢ · تجديد الربط لمدة 60 ثانية
if globals().get('cs_runtime',{}).get('public'):
    _ = await refresh_pairing()
else:
    print('شغّل الخلية الأولى وانتظر ظهور الكارت.')"""
shutdown = """# 🔴 ٣ · إيقاف النفق والسيرفر
if '_lite_task' in globals() and not _lite_task.done():
    _lite_task.cancel()
    await asyncio.gather(_lite_task,return_exceptions=True)
if '_lite_stop' in globals():_lite_stop()
print('السيرفر والنفق متوقفان. أنهِ جلسة Kaggle لإيقاف استهلاك حصة GPU.')"""
cells = []
for i, code in enumerate((lite, renew, shutdown), 1):
    compile(code, "lite", "exec", ast.PyCF_ALLOW_TOP_LEVEL_AWAIT)
    cell = v.new_code_cell(code)
    cell.id = f"lite-{i}"
    cell.metadata.update(jupyter={"source_hidden": True}, tags=["hide-input"])
    cells.append(cell)
doc = v.new_notebook(cells=cells, metadata={"kernelspec":dict(name="python3",display_name="Python 3",language="python")})
nb.validate(doc)
dest = out/"ColabSuper_Lite.ipynb"
if "--check" in sys.argv:
    if nb.read(dest,4) != doc:raise SystemExit("Kaggle Lite differs from verified sources")
else:
    nb.write(doc,dest)

# Tiny mobile entry points pin the full notebooks rather than embedding long code.
from tools.compact_notebooks import generate as generate_compact
generate_compact('--check' in sys.argv)
