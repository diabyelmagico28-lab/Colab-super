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
bundle_wrapped="\n".join(bundle[i:i+100] for i in range(0,len(bundle),100))
bundle_literal='bundle = """\n'+bundle_wrapped+'\n"""\n'
hashes_literal = "{\n" + "".join(f"    {k!r}: {v!r},\n" for k, v in hashes.items()) + "}"
managed_run=(templates/"tunnel.py.txt").read_text()+"\n"+(templates/"run.py.txt").read_text()
for p in ["Colab", "Kaggle"]:
    intro = (
        "اختر GPU من Runtime ثم Change runtime type. استخدم نسخة مستقلة لكل حساب وجلسة."
        if p == "Colab"
        else "اختر GPU من Settings ثم Accelerator (T4 x2 عند التوفر) وفعّل Internet. لا تحفظ نسخة بالمخرجات الخاصة."
    )
    header=f"""# Colab Super · {p} (Contract v3)
{intro}

شغّل الخلية الأولى للبدء المباشر بأسلوب ColabDeck Lab: تشغيل الخادم الجديد الموثّق، فحص GPU (كرت واحد أو كرتان)، فتح نفق Cloudflare الموثّق عند التفعيل، وعرض زر الاتصال ورمز QR لمدة 5 دقائق (300 ثانية) مع متابعة حيّة للخادم والنفق. دفتر واحد لكل Runtime حتى لو ظهر كرتان. خلية الإيقاف توقف الخادم والنفق معًا. المدير يعرض المكتبة المثبتة تلقائيًا بعد تجهيز محرك CUDA الاختياري، أو استخدم إعدادك المخصص عبر COLAB_MODEL_MANIFEST وCOLAB_LLAMA_BIN وCOLAB_LLAMA_SHA256. لا تُدخل مفاتيح في الخلايا. الهوية والرمز عشوائيان وثابتان داخل نفس النواة فقط. لا تعِد إرسال مهمة قديمة تلقائيًا.

الخدمات السحابية اختيارية ومقفلة افتراضيًا. ضع مفتاح الخدمة في أسرار المنصة باسم GEMINI_API_KEY أو OPENROUTER_API_KEY. حدّد COLAB_PROVIDERS وGEMINI_MODEL أو OPENROUTER_MODEL. يلزم إذن منفصل للتوليد الخارجي COLAB_ALLOW_GENERATION=1 وقد يستهلك رصيدًا. اختياريًا COLAB_NTFY_ENABLED وCOLAB_NTFY_URL وCOLAB_NTFY_TOKEN في أسرار المنصة. لا ينزّل الدفتر أوزانًا تلقائيًا ولا يفعّل خدمة مدفوعة.

الدفتر يثبت نسخة السيرفر ببصمة {source} (API 3) مبنية على [المصدر الأساسي {commit}](https://github.com/diabyelmagico28-lab/Colab-super/tree/{commit}/backend). يتحقق من SHA256 لكل ملف قبل التنفيذ. لا يعني الاتصال توفر نموذج للشات أو تنفيذ تقسيم. أرقام CUDA مؤشرات حسب nvidia-smi. للتجديد شغّل await refresh_pairing(). لا تحفظ المخرجات أو تشارك رموز الربط.
"""
    common=f"PLATFORM={p!r}\ncommit={commit!r}\nsource={source!r}\nhashes={hashes_literal}\n"
    for embedded in (False,True):
        cells=[]
        def add(txt,code=False,meta=None):
            cell=(v.new_code_cell if code else v.new_markdown_cell)(txt)
            cell.id="cs-"+str(len(cells))
            if meta:
                cell.metadata.update(meta)
            cells.append(cell)
        if embedded:
            add(header+"\nهذه النسخة المحمولة تتضمن كل كود الخادم (بصيغة أسطر قصيرة لمنع تجمّد Colab على الهاتف). شغّل خلايا الفحص والتشغيل والربط بالتتابع.")
            add(common+bundle_literal+(templates/"launcher.py.txt").read_text(),True)
            add("## تشغيل محلي وفحص الكروت\nالاستماع محليًا على 127.0.0.1:8787. تكرار الخلية يفحص العملية الحالية.")
            add(managed_run,True)
            add("## حالة الربط\nتُعرض بطاقة زر الاتصال وQR عند تفعيل النفق أو البوابة الموثوقة.")
            add((templates/"public.py.txt").read_text(),True)
            add("## رمز الربط اليدوي الاحتياطي\nلا تعرضه إلا في جلسة خاصة؛ يعادل كلمة مرور ولا يُحفظ.")
            add("await show_pairing()",True)
            add("## إيقاف يدوي\nانتظر انتهاء المهام. أي بوابة خارجية مستقلة تظل تحت إدارتك.")
            add("stop()\nprint('تم إيقاف الخادم المحلي')",True)
            dest=out/(p+"Super_Offline.ipynb")
        else:
            add(header+f"\n**دفتر التشغيل المباشر:** اختر GPU ثم اضغط Run مرة واحدة. فعّل prepare_models إذا أردت تجهيز محرك النماذج (حوالي 840 MB بدون أوزان). تُحمّل حزمة المصدر المثبتة من GitHub وتتحقق من SHA256 قبل التشغيل. إذا تعذر التحميل استخدم النسخة المحمولة {p}Super_Offline.ipynb من مجلد notebooks نفسه.\n")
            add(common+f"blob_sha={blob_sha!r}\nbundle_sha={bundle_sha!r}\nbundle_size={len(packed)}\n"+
                (templates/"launcher.py.txt").read_text()+"\n"+managed_run+"\n"+(templates/"public.py.txt").read_text(),True,meta={"cellView":"form"})
            add("## الربط المباشر أو تجديد الزر وQR\nشغّل هذه الخلية لإعادة إصدار زر الاتصال وQR (صالحة 5 دقائق). لا تحفظ المخرجات.")
            add("await setup_public(interactive=True)",True)
            add("## رمز يدوي احتياطي\nإذا لم يستجب الهاتف للزر، اعرض رمز COLABSUPER3 اليدوي في جلسة خاصة والصقه في التطبيق.")
            add("await show_pairing()",True)
            add("## إيقاف يدوي\nانتظر انتهاء المهام. تُغلق العملية وتحرر الحجوزات والنفق.")
            add("stop()\nprint('تم إيقاف الخادم المحلي')",True)
            dest=out/(p+"Super_Launcher.ipynb")
        if embedded:
            add("## الربط المباشر أو تجديد الزر وQR\nشغّل هذه الخلية لتفعيل الربط أو إعادة إصدار بطاقة الاتصال.",False)
            add("await setup_public(interactive=True)",True)
        add("## تجهيز محرك النماذج (اختياري)\nلا يلزم للرندر أو فتح الدفتر. أوقف الخادم بعد انتهاء المهام، ثم شغّل هذه الخلية وأكّد تنزيل محرك CUDA المثبت. لا تُنزّل أوزانًا. بعدها شغّل الخادم كالعادة.")
        add("await prepare_model_engine()",True)
        add("## محادثة داخل الدفتر (بدون نفق)\nاختر معرف نموذج معتمد ونصًا، فعّل الموافقة وشغّل الخلية. التنزيل والتشغيل هنا في الدفتر فقط، لا يعني ربط تطبيق الهاتف.")
        add((templates/"local_chat.py.txt").read_text()+"\nmodel_id = 'qwen2-5-coder-7b' #@param {type:\"string\"}\nprompt = '' #@param {type:\"string\"}\napprove_model_and_chat = False #@param {type:\"boolean\"}\nawait notebook_model_chat(model_id,prompt,approved=approve_model_and_chat)",True)
        doc=v.new_notebook(cells=cells,metadata={"kernelspec":dict(name="python3",display_name="Python 3",language="python"),"accelerator":"GPU"})
        nb.validate(doc)
        if "--check" not in sys.argv:
            nb.write(doc,dest)
            continue
        saved=nb.read(dest,as_version=4);nb.validate(saved)
        if embedded:
            code=saved.cells[1].source
            start=code.find('bundle = """\n')
            end=code.find('\n"""\n', start) if start!=-1 else -1
            if start==-1 or end==-1:
                raise SystemExit(f"{p} missing portable source")
            declared=code[start:end+5]
            b64_text=''.join(code[start+13:end].split())
            content={k:base64.b64decode(v,validate=True) for k,v in json.loads(zlib.decompress(base64.b64decode(b64_text,validate=True))).items()}
            if content!=files:
                raise SystemExit(f"{p} portable source mismatch")
            saved.cells[1].source=code.replace(declared,bundle_literal,1)
        if saved!=doc:
            raise SystemExit(f"{p} notebook differs from verified local backend: {dest}")

# Separate owner-operated flow retains its independent runtime guard.
p = "OwnedServer"
cells = []
def add(txt,code=False):
    cell=(v.new_code_cell if code else v.new_markdown_cell)(txt)
    cell.id="owned-"+str(len(cells));cells.append(cell)
add("""# Colab Super · سيرفر تملكه (Contract v3)
**ليس لـ Colab/Kaggle المجانيين.** هذا دفتر تطوير مؤقت لسيرفر Linux amd64 مستقل تملكه ويسمح مزوده بالربط الخارجي. فعّل موافقة السيرفر المملوك والجلسة الخاصة في الخلية التالية مرة واحدة. يتحقق الدفتر من إصدار cloudflared 2026.12.2 الرسمي ويجهزه تلقائيًا عند الحاجة. لا تضع أي مفاتيح داخل الدفتر. فعّل prepare_models داخل الخلية إن كنت تريد تجهيز محرك النماذج الموثق (~840 MB دون أوزان)، ثم شغّل الخلية التالية: تُشغّل الخادم ثم تنشئ عنوان HTTPS مؤقتًا تلقائيًا وتعرض زر الربط بعد المصادقة والتحقق. النفق العام المؤقت للتطوير فقط؛ لا ضمان للاستمرارية. لا تحفظ المخرجات أو تشارك الرابط. استخدم خلية الإيقاف عند الانتهاء.
""")
common=f"PLATFORM={p!r}\ncommit={commit!r}\nsource={source!r}\nhashes={hashes_literal}\n"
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
public_defs=public.split("await setup_public()\n",1)[0]
add(guard+common+f"blob_sha={blob_sha!r}\nbundle_sha={bundle_sha!r}\nbundle_size={len(packed)}\n"+(templates/"launcher.py.txt").read_text()+"\n"+
    (templates/"run.py.txt").read_text()+"\n"+public_defs+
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
    f"PLATFORM='Kaggle'\ncommit={commit!r}\nsource={source!r}\nhashes={hashes_literal}\n"
    f"blob_sha={blob_sha!r}\nbundle_sha={bundle_sha!r}\nbundle_size={len(packed)}\n"
    + (templates/"launcher.py.txt").read_text() + "\n" + managed_run + "\n"
    + public_defs
    + "\nclear_output(wait=True)\nawait setup_public()\n"
)
lite = (templates/"lite.py.txt").read_text().replace("    # GENERATED_RUNTIME", indent(lite_runtime, "    "))
renew = """# 🔄 ٢ · تجديد الربط لمدة 300 ثانية (5 دقائق)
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
doc = v.new_notebook(cells=cells, metadata={"kernelspec":dict(name="python3",display_name="Python 3",language="python"),"accelerator":"GPU"})
nb.validate(doc)
dest = out/"ColabSuper_Lite.ipynb"
if "--check" in sys.argv:
    if nb.read(dest,4) != doc:raise SystemExit("Kaggle Lite differs from verified sources")
else:
    nb.write(doc,dest)

# Tiny mobile entry points pin the full notebooks rather than embedding long code.
from tools.compact_notebooks import generate as generate_compact
generate_compact('--check' in sys.argv)
