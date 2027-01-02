"""Generate tiny mobile launchers from the existing content-addressed notebooks."""
import ast
import hashlib
import json
from pathlib import Path
import sys

ROOT = Path('notebooks')
REPO = 'diabyelmagico28-lab/Colab-super'


def loader(path, index):
    data = path.read_bytes()
    sha = hashlib.sha1(f'blob {len(data)}\0'.encode() + data).hexdigest()
    digest = hashlib.sha256(data).hexdigest()
    return f'''import asyncio, ast, base64, hashlib, json, os, shutil
from urllib.request import Request, build_opener, HTTPRedirectHandler
class _NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        raise RuntimeError('تغير رابط المصدر؛ أوقف التشغيل.')
def _read_launcher(cell_index={index}):
    url = 'https://api.github.com/repos/{REPO}/git/blobs/{sha}'
    with build_opener(_NoRedirect()).open(Request(url, headers={{'Accept':'application/vnd.github+json'}}), timeout=30) as response:
        if response.geturl() != url: raise RuntimeError('رابط غير مطابق')
        raw = response.read({2*len(data)+4096})
    doc = json.loads(raw)
    if doc.get('sha') != '{sha}' or doc.get('size') != {len(data)} or doc.get('encoding') != 'base64':
        raise RuntimeError('هوية المصدر غير مطابقة')
    data = base64.b64decode(''.join(doc['content'].split()), validate=True)
    if len(data) != {len(data)} or hashlib.sha256(data).hexdigest() != '{digest}':
        raise RuntimeError('بصمة المصدر غير مطابقة')
    return ''.join(json.loads(data)['cells'][cell_index]['source'])
'''


def cell(code, identity, form=False):
    compile(code, identity, 'exec', ast.PyCF_ALLOW_TOP_LEVEL_AWAIT)
    meta = {'jupyter':{'source_hidden': True}, 'tags':['hide-input']}
    if form:
        meta['cellView'] = 'form'
    return dict(cell_type='code', id=identity, metadata=meta, source=code.splitlines(keepends=True), outputs=[], execution_count=None)


def markdown(text, identity):
    return dict(cell_type='markdown', id=identity, metadata={},source=text.splitlines(keepends=True))


KAGGLE_START = '''# 🟢 تشغيل فوري بأسلوب ColabDeck Lab على Kaggle (GPU T4 x2 / T4)
# فعّل prepare_models فقط إذا أردت تجهيز محرك النماذج على GPU (نحو 840 MB).
prepare_models = False
keep_alive = False
if os.getenv('KAGGLE_KERNEL_RUN_TYPE','').lower() != 'interactive':
    print('افتح جلسة تفاعلية خاصة أولًا؛ لا تشغيل في Batch.')
elif not shutil.which('nvidia-smi'):
    print('لا يوجد GPU؛ اختر T4 x2 من Accelerator ثم أعد التشغيل.')
elif globals().get('_lite_task') is not None and not _lite_task.done():
    print('التشغيل جارٍ بالفعل.')
elif globals().get('cs_runtime',{}).get('public'):
    await refresh_pairing()
else:
    code = await asyncio.to_thread(_read_launcher)
    marker = "\\nif os.getenv('KAGGLE_KERNEL_RUN_TYPE','').lower()!='interactive':\\n"
    model_marker = 'prepare_models = False #'+ '@param {type:"boolean"}'
    if code.count(model_marker) != 1: raise RuntimeError('واجهة المحرك تغيرت')
    code = code.replace(model_marker, 'prepare_models = '+repr(bool(prepare_models)), 1)
    definitions, sep, entry = code.rpartition(marker)
    if not sep or 'try:_lite_prompt()' not in entry: raise RuntimeError('واجهة المصدر تغيرت')
    exec(compile(definitions, '<Lite verified definitions>', 'exec'), globals())
    if '_lite_button' in globals(): _lite_button.disabled = True
    os.environ['COLAB_KEEP_ALIVE'] = '1' if keep_alive else '0'
    await _lite_start()
'''

COLAB_START = '''#@title 🚀 ١ · تشغيل Colab Super v3 (زر الاتصال + QR)
prepare_models = False #@param {type:"boolean"}
tunnel_provider = "cloudflared" #@param ["cloudflared", "off"]
keep_alive = True #@param {type:"boolean"}
private_permitted_gateway = False #@param {type:"boolean"}
if not shutil.which('nvidia-smi'):
    print('لا يوجد GPU؛ اختر T4 من Runtime ثم أعد التشغيل.')
else:
    code = await asyncio.to_thread(_read_launcher)
    marker = 'prepare_models = False #'+ '@param {type:"boolean"}'
    if code.count(marker) != 1: raise RuntimeError('واجهة المصدر تغيرت')
    code = code.replace(marker, 'prepare_models = '+repr(bool(prepare_models)), 1)
    if '_compact_colab_previous' not in globals():
        _compact_colab_previous = {k:os.getenv(k) for k in ('COLAB_TUNNEL_MODE','COLAB_AUTO_PAIR','COLAB_PAIRING_PRIVATE','COLAB_PUBLIC_HTTPS_ORIGIN','COLAB_KEEP_ALIVE')}
    os.environ.update(COLAB_TUNNEL_MODE='off', COLAB_AUTO_PAIR='0', COLAB_PAIRING_PRIVATE='0', COLAB_KEEP_ALIVE='0')
    gateway = os.getenv('COLAB_PUBLIC_HTTPS_ORIGIN') or _compact_colab_previous.get('COLAB_PUBLIC_HTTPS_ORIGIN')
    if tunnel_provider == 'cloudflared':
        os.environ.pop('COLAB_PUBLIC_HTTPS_ORIGIN',None)
        try: await asyncio.to_thread(_ensure_qr)
        except Exception: print('تعذر تجهيز QR؛ سيظل زر الربط المباشر متاحًا.')
        os.environ.update(COLAB_TUNNEL_MODE='quick', COLAB_AUTO_PAIR='1', COLAB_PAIRING_PRIVATE='1', COLAB_KEEP_ALIVE='1' if keep_alive else '0')
    elif private_permitted_gateway and gateway:
        os.environ['COLAB_PUBLIC_HTTPS_ORIGIN'] = gateway
        os.environ['COLAB_PAIRING_PRIVATE'] = '1'
        os.environ['COLAB_KEEP_ALIVE'] = '1' if keep_alive else '0'
        try: await asyncio.to_thread(_ensure_qr)
        except Exception: print('تعذر تجهيز QR؛ قد يظل زر الربط متاحًا.')
    else:
        os.environ.pop('COLAB_PUBLIC_HTTPS_ORIGIN',None)
    old = globals().get('cs_runtime',{})
    if old.get('public') and (os.getenv('COLAB_PAIRING_PRIVATE')!='1' or (os.getenv('COLAB_TUNNEL_MODE')=='off' and old['public']!=os.getenv('COLAB_PUBLIC_HTTPS_ORIGIN'))):
        old.update(public=None,private_confirmed=False)
        if old.get('pairing_view') is not None:
            from IPython.display import HTML
            old['pairing_view'].update(HTML('<p>تم إلغاء بطاقة الربط السابقة.</p>'))
            old['pairing_view']=None
            old['pairing_render_id']=old.get('pairing_render_id',0)+1
    await eval(compile(code, '<Colab verified launcher>', 'exec', ast.PyCF_ALLOW_TOP_LEVEL_AWAIT), globals())
    if not globals().get('cs_runtime',{}).get('public'):
        print('السيرفر يعمل محليًا. لتفعيل الربط المباشر اختر cloudflared أو شغّل الخلية ٢. للمحادثة داخل الدفتر استخدم ٤.')
'''

COLAB_CHAT = '''#@title 💬 ٤ · محادثة داخل الدفتر (بدون نفق)
import asyncio
model_id = 'qwen2-5-coder-0-5b' #@param {type:"string"}
prompt = '' #@param {type:"string"}
approve_model_and_chat = False #@param {type:"boolean"}
if not approve_model_and_chat:
    print('اختر نموذجًا واكتب سؤالك وفعّل الموافقة؛ لا تنزيل تلقائي.')
elif '_read_launcher' not in globals() or not globals().get('S',{}).get('epoch'):
    print('شغّل الخلية الأولى مع تجهيز المحرك ثم أعد المحاولة.')
else:
    code = await asyncio.to_thread(_read_launcher, 11)
    definitions, sep, _ = code.partition("\\nmodel_id = ")
    if not sep: raise RuntimeError('واجهة المحادثة تغيرت')
    exec(compile(definitions, '<Colab verified notebook chat>', 'exec'), globals())
    await notebook_model_chat(model_id,prompt,approved=True)
'''

QR_INSTALL = '''def _ensure_qr():
    import importlib.util, pathlib, subprocess, sys, tempfile
    if importlib.util.find_spec('qrcode') is not None: return
    with tempfile.TemporaryDirectory() as folder:
        req=pathlib.Path(folder)/'qr.txt'
        req.write_text('qrcode==8.2 --hash=sha256:16e64e0716c14960108e85d853062c9e8bba5ca8252c0b4d0231b9df4060ff4f')
        subprocess.run([sys.executable,'-m','pip','install','--no-deps','--only-binary=:all:',
                       '--require-hashes','-q','-r',str(req)],check=True,timeout=45,capture_output=True)
'''

RENEW = '''# 🔄 ٢ · تجديد بطاقة الربط (5 دقائق / 300 ثانية)
if globals().get('cs_runtime',{}).get('public'):
    await refresh_pairing()
else:
    print('لا يوجد ربط مؤكد؛ شغّل الخلية الأولى في البيئة المناسبة.')
'''
COLAB_CONNECT = '''#@title 📱 ٢ · تجديد زر الاتصال وQR (5 دقائق) أو ربط ببوابة مخصصة
async def _connect_phone():
    state = globals().get('cs_runtime', {})
    proc = state.get('process')
    if not state.get('epoch') or not proc or proc.poll() is not None:
        print('شغّل خلية السيرفر الأولى في هذا الدفتر أولًا.')
        return
    if state.get('tunnel_mode') and not state.get('public'):
        print('أعد تشغيل الخلية الأولى للتحقق من النفق.')
        return
    if state.get('public'):
        await refresh_pairing()
        return
    address = input('أدخل بوابة HTTPS موثوقة لهذا السيرفر، أو اتركها فارغة للمحادثة داخل الدفتر: ').strip()
    if not address:
        print('الهاتف غير متصل. اختر tunnel_provider="cloudflared" في الخلية ١ أو استخدم الخلية ٤ للمحادثة.')
        return
    origin = _https_origin(address)
    host = urlsplit(origin).hostname
    if input('لتأكيد خصوصية الدفتر وملكية البوابة والسماح بالاتصال اكتب اسم المضيف '+host+' فقط: ').strip() != host:
        print('لم يتأكد العنوان. لم يبدأ الاتصال.')
        return
    await asyncio.to_thread(_ensure_qr)
    await link(origin)
    state['private_confirmed'] = True
    try:
        await show_quick_pairing(verified=True)
    except BaseException:
        state.update(public=None, private_confirmed=False)
        raise
await _connect_phone()
'''

COLAB_STOP = '''# 🔴 ٣ · إيقاف السيرفر والنفق
if 'stop' in globals(): stop()
_old=globals().get('cs_runtime',{})
if _old.get('pairing_view') is not None:
    from IPython.display import HTML
    _old['pairing_view'].update(HTML('<p>تم إيقاف الربط.</p>'))
    _old['pairing_view']=None
    _old['pairing_render_id']=_old.get('pairing_render_id',0)+1
for _key,_value in globals().pop('_compact_colab_previous',{}).items():
    if _value is None: os.environ.pop(_key,None)
    else: os.environ[_key] = _value
print('تم إيقاف السيرفر والنفق. أنهِ Runtime لتحرير حصة GPU.')
'''


def generate(check=False):
    lite = ROOT/'ColabSuper_Lite.ipynb'
    colab = ROOT/'ColabSuper_Launcher.ipynb'
    original_lite=json.loads(lite.read_bytes())
    kaggle_stop=''.join(original_lite['cells'][2]['source'])
    cases=[
        ('Kaggle', lite, 0, KAGGLE_START, kaggle_stop,
         '# 🚀 Colab Super v3 · Kaggle (GPU T4 × 2 / T4)\nاختر **Accelerator: GPU T4 x2** وفعّل **Internet: On** ثم اضغط تشغيل الخلية الأولى (`▶`). يشتغل سيرفر Colab Super الموثّق (Contract v3) مع نفق Cloudflare ويعرض **زر الاتصال + QR** مباشرة لمدة 5 دقائق (300 ثانية). الخلية ٢ لتجديد البطاقة، والخلية ٣ للإيقاف. لا تحفظ المخرجات.\n'),
        ('Colab', colab, 1, QR_INSTALL+COLAB_START, COLAB_STOP,
         '# 🚀 Colab Super v3 · Google Colab (GPU)\nاختر **Runtime → Change runtime type → T4 GPU** ثم اضغط تشغيل الخلية الأولى (`▶`). يبدأ سيرفر Colab Super الموثّق (Contract v3) مع نفق Cloudflare تلقائيًا (في البيئات التي تسمح بذلك) ويعرض **زر الاتصال المباشر + QR** لمدة 5 دقائق مع متابعة حيّة للخادم والنفق. فعّل `prepare_models` إذا أردت محرك النماذج المحلي، أو اختر `tunnel_provider = "off"` للعمل المحلي فقط والمحادثة داخل الخلية ٤. الخلية ٢ لتجديد البطاقة، والخلية ٣ للإيقاف. لا تحفظ المخرجات.\n'),
    ]
    for platform,path,index,start,stop,intro in cases:
        prefix='# 🟢 ١ · تشغيل Colab Super '+platform+'\n'
        src=prefix+loader(path,index)+'\n'+start
        cells=[markdown(intro,'compact-intro'),cell(src,'compact-start',form=(platform=='Colab')),cell(COLAB_CONNECT if platform == 'Colab' else RENEW,'compact-renew'),cell(stop,'compact-stop')]
        if platform == 'Colab': cells.append(cell(COLAB_CHAT,'compact-chat',form=True))
        doc=dict(cells=cells,metadata={'kernelspec':{'name':'python3','display_name':'Python 3','language':'python'},'accelerator':'GPU'},nbformat=4,nbformat_minor=5)
        dest=ROOT/f'{platform}Super_Compact.ipynb'
        raw=(json.dumps(doc, ensure_ascii=False, indent=1)+'\n').encode()
        if check:
            if dest.read_bytes()!=raw: raise SystemExit(f'{dest}: compact launcher differs')
        else: dest.write_bytes(raw)

if __name__ == '__main__':
    generate('--check' in sys.argv)
