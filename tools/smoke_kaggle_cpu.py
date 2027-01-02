"""Opt-in CPU integration test. Downloads ~516 MB; no tunnel, no external inference."""
import argparse
import ast
import asyncio
from contextlib import redirect_stdout
import io
import json
from pathlib import Path
import shutil


async def smoke():
    cells = json.loads(Path('notebooks/KaggleSuper_CPU.ipynb').read_text())['cells']
    ns = {}
    exec(''.join(cells[1]['source']), ns)
    ns.update(enable_model=True, pair_phone=False)
    try:
        await eval(compile(''.join(cells[2]['source']), 'cpu', 'exec', ast.PyCF_ALLOW_TOP_LEVEL_AWAIT), ns)
        assert not ns['S'].get('tunnel_process')
        assert ns['detect']() == {}
        for prompt in ('Write a short Python function to add two numbers.',
                       'What is 3+4? Output only the number.'):
            out = io.StringIO()
            with redirect_stdout(out):
                await ns['cpu_chat'](prompt)
            assert out.getvalue().strip()
            print(out.getvalue())
    finally:
        if 'stop' in ns:
            ns['stop']()
        if 'S' in ns:
            shutil.rmtree(ns['S']['root'])


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--download', action='store_true', required=True)
    parser.parse_args()
    asyncio.run(smoke())
