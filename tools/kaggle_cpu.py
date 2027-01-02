"""Generate a standalone CPU-only Kaggle notebook using the pinned backend."""
import base64
import hashlib
import json
from pathlib import Path
import sys
import zlib
import nbformat as nb
from backend.contract import BASE, source_hash

def template(name):
    return Path(f'tools/notebooks/{name}.py.txt').read_text()

def build():
    packed = Path('notebooks/backend-bundle.zlib').read_bytes()
    hashes = {}
    for name, content in json.loads(zlib.decompress(packed)).items():
        raw = base64.b64decode(content, validate=True)
        if raw != Path(name).read_bytes():
            raise ValueError(name)
        hashes[name] = hashlib.sha256(raw).hexdigest()
    blob = hashlib.sha1(f"blob {len(packed)}\0".encode()+packed).hexdigest()
    settings = dict(PLATFORM='Kaggle',commit=BASE,source=source_hash(),hashes=hashes,blob_sha=blob,
                    bundle_sha=hashlib.sha256(packed).hexdigest(),bundle_size=len(packed))
    code = ''.join(f'{k}={v!r}\n' for k,v in settings.items())
    boot = template('launcher')
    code += boot[:boot.index('def detect()')].replace('timeout=15','timeout=45') + 'def detect():return {}\n' + boot[boot.index('def dependencies()'):]
    code += '\n' + template('tunnel') + '\n'
    run = template('run')
    code += run[:run.index('        for i,(uuid')]+"""        key='ollama'
        state=data['channels'][key]['state']
        require(state['model']=='Qwen2.5-Coder-0.5B-CPU' and state['status']==('ready' if enable_model else 'offline'),'CPU model state mismatch')
        q={'epoch':epoch,'lastEventId':'0'}
        async with asyncio.timeout(10):
            async with client.ws_connect(base.replace('http','ws',1)+'/v1/ollama/ws',params=q) as ws:
                packet=await ws.receive_json()
                require(packet['channel']==key and packet['epoch']==epoch and packet['events'][-1]['state']==state,'WS failed')
                cursor=packet['events'][-1]['id']
        q['lastEventId']=str(cursor)
        p=await get(key+'/events',q)
        require(p['epoch']==epoch and p['channel']==key and not p['reset'],'Polling failed')
        return epoch

"""
    code += run[run.index('async def launch()'):run.index('    env={k:')]
    code += "    env={k:os.environ[k] for k in ('PATH','HOME','LANG') if k in os.environ}\n"
    code += run[run.index('    env.update(COLAB_STATE_DIR'):run.index('async def prepare_model_engine')].replace(
        "'-m','backend.server'", "'-B','cpu_worker.py',mode").replace('range(60)', 'range(450)')
    code += template('public').split('await setup_public()')[0].replace(
        "S['tunnel_mode']==os.getenv('COLAB_TUNNEL_MODE','off')", "S['tunnel_mode']=='quick' and pair_phone")
    code += '\ndef _lite_qr():'+template('lite').split('def _lite_qr():')[1].split('async def _lite_boot')[0]
    code += 'worker='+repr(template('cpu_worker'))+'\n'+template('cpu_start')
    intro = """# Colab Super · Kaggle CPU
اختار **Accelerator → None** وفعّل **Internet**. استخدم جلسة خاصة وشغّل الخليتين ١ و٢ بالترتيب.
للتجربة بنموذج Qwen2.5-Coder 0.5B غيّر enable_model إلى True. هينزل حوالي 516 MB على السيرفر فقط.
لإظهار الزر والـQR غيّر pair_phone إلى True فقط في دفتر خاص حيث يُسمح بفتح رابط Cloudflare مؤقت. ما تشاركش المخرجات.
بدون نموذج تقدر تختبر الربط فقط. لتغيير الوضع أوقف الجلسة من آخر خلية بعد انتهاء المهام."""
    cells = [nb.v4.new_markdown_cell(intro), nb.v4.new_code_cell('# ١ · الإعدادات\nenable_model = False\npair_phone = False'),
             nb.v4.new_code_cell('# ٢ · التشغيل والفحص\n'+code, metadata={'jupyter':{'source_hidden':True}}),
             nb.v4.new_code_cell('# ٣ · اختبار اختياري للنموذج\nawait cpu_chat("Write one short Python function to add two numbers.")'),
             nb.v4.new_code_cell('# ٤ · تجديد اختياري لزر الربط والرمز\nawait refresh_pairing()'),
             nb.v4.new_code_cell('# ٥ · إيقاف يدوي فقط\nif input("اكتب STOP للإيقاف ")=="STOP": stop()')]
    for i, cell in enumerate(cells):
        cell.id = f'cpu-{i}'
    return nb.writes(nb.v4.new_notebook(cells=cells, metadata={'kernelspec':dict(name='python3',display_name='Python 3',language='python')}))

if __name__ == '__main__':
    path = Path('notebooks/KaggleSuper_CPU.ipynb')
    result = build()
    if '--check' in sys.argv:
        if path.read_text() != result:
            raise SystemExit('Regenerate KaggleSuper_CPU')
    else:
        path.write_text(result)
