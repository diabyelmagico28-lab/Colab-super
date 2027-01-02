"""Extended curated Ollama and Uncensored/Abliterated open-weights catalog.

No automatic downloads occur from listing these entries. All tags are local
(never :cloud or -cloud) and validated against Provider's tag grammar.
"""
from copy import deepcopy
from .gpu_compat import classify_gpu_tier

_GIB = 1024**3


def _entry(
    id: str,
    name: str,
    tag: str,
    category: str,
    *,
    size_gb: float,
    min_vram_gb: float,
    parameters_b: float,
    quant: str = "Q4_K_M",
    uncensored: bool = False,
    arabic: bool = True,
    vision: bool = False,
    tools: bool = True,
    license: str = "community",
    summary_ar: str,
    tags: list[str],
) -> dict:
    required_mib = int(round(min_vram_gb * 1024))
    return {
        "id": id,
        "name": name,
        "source": "ollama",
        "runtime": "ollama",
        "repoOrTag": tag,
        "category": category,
        "uncensored": uncensored,
        "quant": quant,
        "parametersB": parameters_b,
        "sizeBytes": int(round(size_gb * _GIB)),
        "requiredMiB": required_mib,
        "gpuTier": classify_gpu_tier(required_mib),
        "supportsArabic": arabic,
        "supportsVision": vision,
        "supportsTools": tools,
        "license": license,
        "summaryAr": summary_ar,
        "tags": tags,
    }


_EXTENDED_MODELS = [
    # --- Fast / Small (CPU / <=4GB / T4) ---
    _entry(
        "ollama-llama3-2-3b", "Llama 3.2 3B", "llama3.2:3b", "fast",
        size_gb=2.0, min_vram_gb=3.0, parameters_b=3.0,
        license="llama-3.2", arabic=True, tools=True,
        summary_ar="نموذج محادثة سريع وخفيف جدًا للاستجابة الفورية والمهام اليومية.",
        tags=["fast", "chat", "lightweight", "ollama"],
    ),
    _entry(
        "ollama-qwen2-5-3b", "Qwen 2.5 3B", "qwen2.5:3b", "fast",
        size_gb=1.9, min_vram_gb=3.0, parameters_b=3.0,
        license="apache-2.0", arabic=True, tools=True,
        summary_ar="خفيف وسريع مع دعم عربي ممتاز للمهام السريعة.",
        tags=["fast", "arabic", "chat", "ollama"],
    ),
    _entry(
        "ollama-qwen3-4b", "Qwen 3 4B", "qwen3:4b", "reasoning",
        size_gb=2.6, min_vram_gb=3.8, parameters_b=4.0,
        license="apache-2.0", arabic=True, tools=True,
        summary_ar="تفكير ومحادثة مدمج بسرعة عالية يناسب الكروت الصغيرة.",
        tags=["fast", "reasoning", "arabic", "ollama"],
    ),
    _entry(
        "ollama-gemma3-4b", "Gemma 3 4B Vision", "gemma3:4b", "vision",
        size_gb=3.3, min_vram_gb=4.8, parameters_b=4.0,
        license="gemma", arabic=True, vision=True, tools=False,
        summary_ar="نموذج جوجل مع قراءة الصور والمحادثة متعددة اللغات والعربية.",
        tags=["vision", "arabic", "google", "ollama"],
    ),
    # --- Standard T4 16GB ---
    _entry(
        "ollama-qwen2-5-7b", "Qwen 2.5 7B", "qwen2.5:7b", "chat",
        size_gb=4.7, min_vram_gb=6.0, parameters_b=7.6,
        license="apache-2.0", arabic=True, tools=True,
        summary_ar="أداء ممتاز في العربية والكتابة والتحليل؛ متوازن مع كرت T4.",
        tags=["arabic", "chat", "recommended", "ollama"],
    ),
    _entry(
        "ollama-qwen2-5-coder-7b", "Qwen 2.5 Coder 7B", "qwen2.5-coder:7b", "coding",
        size_gb=4.7, min_vram_gb=6.0, parameters_b=7.6,
        license="apache-2.0", arabic=True, tools=True,
        summary_ar="متخصص في البرمجة وتصحيح الأكواد بلغات Python وDart وJS.",
        tags=["coding", "developer", "ollama"],
    ),
    _entry(
        "ollama-mistral-7b", "Mistral 7B", "mistral:7b", "chat",
        size_gb=4.1, min_vram_gb=5.5, parameters_b=7.0,
        license="apache-2.0", arabic=False, tools=True,
        summary_ar="نموذج عام سريع وموثوق للإجابات المباشرة.",
        tags=["chat", "fast", "ollama"],
    ),
    _entry(
        "ollama-llama3-1-8b", "Llama 3.1 8B", "llama3.1:8b", "chat",
        size_gb=4.9, min_vram_gb=6.5, parameters_b=8.0,
        license="llama-3.1", arabic=True, tools=True,
        summary_ar="محادثة قوية وسياق طويل للمشاريع اليومية.",
        tags=["chat", "meta", "ollama"],
    ),
    _entry(
        "ollama-deepseek-r1-8b", "DeepSeek R1 8B", "deepseek-r1:8b", "reasoning",
        size_gb=4.9, min_vram_gb=6.5, parameters_b=8.0,
        license="mit", arabic=True, tools=False,
        summary_ar="نموذج تفكير عميق (Reasoning) مناسب للتحليل والرياضيات على T4.",
        tags=["reasoning", "thinking", "recommended", "ollama"],
    ),
    _entry(
        "ollama-qwen3-5-9b", "Qwen 3.5 9B", "qwen3.5:9b", "chat",
        size_gb=7.6, min_vram_gb=8.6, parameters_b=9.0,
        license="apache-2.0", arabic=True, tools=True,
        summary_ar="جيل أحدث متوازن بين الجودة والسرعة مع دعم الأدوات.",
        tags=["chat", "arabic", "tools", "ollama"],
    ),
    _entry(
        "ollama-gemma3-12b", "Gemma 3 12B Vision", "gemma3:12b", "vision",
        size_gb=8.1, min_vram_gb=10.0, parameters_b=12.0,
        license="gemma", arabic=True, vision=True, tools=False,
        summary_ar="قراءة صور ومحادثة عربية بجودة أعلى على كرت T4.",
        tags=["vision", "arabic", "quality", "ollama"],
    ),
    _entry(
        "ollama-gemma4-12b", "Gemma 4 12B", "gemma4:12b", "chat",
        size_gb=7.7, min_vram_gb=8.7, parameters_b=12.0,
        license="gemma", arabic=True, tools=True,
        summary_ar="نموذج Gemma 4 بدعم الأدوات والمحادثة متعددة اللغات.",
        tags=["chat", "tools", "ollama"],
    ),
    _entry(
        "ollama-qwen2-5-14b", "Qwen 2.5 14B", "qwen2.5:14b", "chat",
        size_gb=9.0, min_vram_gb=11.0, parameters_b=14.7,
        license="apache-2.0", arabic=True, tools=True,
        summary_ar="دقة عالية في العربية والتحليل والتلخيص على T4.",
        tags=["arabic", "quality", "chat", "ollama"],
    ),
    _entry(
        "ollama-qwen2-5-coder-14b", "Qwen 2.5 Coder 14B", "qwen2.5-coder:14b", "coding",
        size_gb=9.0, min_vram_gb=11.0, parameters_b=14.7,
        license="apache-2.0", arabic=True, tools=True,
        summary_ar="قدرة برمجية عالية للمشاريع المعقدة والوكيل البرمجي.",
        tags=["coding", "developer", "tools", "ollama"],
    ),
    _entry(
        "ollama-qwen3-14b", "Qwen 3 14B", "qwen3:14b", "reasoning",
        size_gb=9.3, min_vram_gb=11.0, parameters_b=14.0,
        license="apache-2.0", arabic=True, tools=True,
        summary_ar="يجمع بين التفكير والبرمجة واللغة العربية.",
        tags=["arabic", "coding", "reasoning", "ollama"],
    ),
    _entry(
        "ollama-deepseek-r1-14b", "DeepSeek R1 14B", "deepseek-r1:14b", "reasoning",
        size_gb=9.0, min_vram_gb=11.0, parameters_b=14.7,
        license="mit", arabic=True, tools=False,
        summary_ar="تفكير رياضي ومنطقي متقدم يناسب T4 بذاكرة 16GB.",
        tags=["reasoning", "thinking", "math", "ollama"],
    ),
    _entry(
        "ollama-phi4-14b", "Phi-4 14B", "phi4:14b", "reasoning",
        size_gb=9.1, min_vram_gb=11.5, parameters_b=14.0,
        license="mit", arabic=False, tools=False,
        summary_ar="نموذج مايكروسوفت المتفوق في المنطق والبرمجة والرياضيات.",
        tags=["reasoning", "math", "microsoft", "ollama"],
    ),
    _entry(
        "ollama-deepseek-coder-v2-16b", "DeepSeek Coder V2 16B", "deepseek-coder-v2:16b", "coding",
        size_gb=8.9, min_vram_gb=11.0, parameters_b=16.0,
        license="deepseek", arabic=False, tools=False,
        summary_ar="نموذج MoE برمجي سريع وفعال على T4 واحد.",
        tags=["coding", "moe", "ollama"],
    ),
    # --- Uncensored / Abliterated (T4 16GB) ---
    _entry(
        "unc-dolphin3-8b", "Dolphin 3 8B (Uncensored)", "dolphin3:8b", "chat",
        size_gb=4.9, min_vram_gb=6.5, parameters_b=8.0,
        uncensored=True, license="llama-3.1", arabic=True, tools=True,
        summary_ar="نموذج مفتوح غير مقيد للمحادثة والبرمجة على كرت T4.",
        tags=["uncensored", "chat", "coding", "ollama"],
    ),
    _entry(
        "unc-huihui-dolphin3-8b", "Dolphin 3 Abliterated 8B", "huihui_ai/dolphin3-abliterated:8b", "chat",
        size_gb=4.9, min_vram_gb=6.2, parameters_b=8.0,
        uncensored=True, license="community", arabic=True, tools=True,
        summary_ar="نسخة Abliterated من Dolphin 3 خفيفة وسريعة على T4.",
        tags=["uncensored", "abliterated", "chat", "ollama"],
    ),
    _entry(
        "unc-huihui-qwen25-coder-7b", "Qwen 2.5 Coder Abliterated 7B", "huihui_ai/qwen2.5-coder-abliterate:7b", "coding",
        size_gb=4.7, min_vram_gb=6.0, parameters_b=7.6,
        uncensored=True, license="apache-2.0", arabic=True, tools=True,
        summary_ar="نموذج برمجة غير مقيد (Abliterated) سريع جدًا على T4.",
        tags=["uncensored", "abliterated", "coding", "ollama"],
    ),
    _entry(
        "unc-huihui-qwen35-9b", "Qwen 3.5 Abliterated 9B", "huihui_ai/qwen3.5-abliterated:9b", "chat",
        size_gb=6.6, min_vram_gb=7.8, parameters_b=9.0,
        uncensored=True, license="apache-2.0", arabic=True, tools=True,
        summary_ar="نسخة غير مقيدة متوازنة من Qwen 3.5 مع دعم الأدوات.",
        tags=["uncensored", "abliterated", "chat", "ollama"],
    ),
    _entry(
        "unc-huihui-gemma4-12b", "Gemma 4 Abliterated 12B", "huihui_ai/gemma-4-abliterated:12b", "chat",
        size_gb=7.6, min_vram_gb=8.8, parameters_b=12.0,
        uncensored=True, license="apache-2.0", arabic=True, tools=True,
        summary_ar="Gemma 4 غير مقيد بذاكرة مريحة على كرت T4.",
        tags=["uncensored", "abliterated", "chat", "ollama"],
    ),
    _entry(
        "unc-huihui-qwen3-14b", "Qwen 3 Abliterated 14B", "huihui_ai/qwen3-abliterated:14b", "reasoning",
        size_gb=9.0, min_vram_gb=10.5, parameters_b=14.0,
        uncensored=True, license="apache-2.0", arabic=True, tools=True,
        summary_ar="نموذج تفكير ومحادثة غير مقيد مناسب لكرت T4 واحد.",
        tags=["uncensored", "abliterated", "reasoning", "ollama"],
    ),
    _entry(
        "unc-huihui-qwen25-coder-14b", "Qwen 2.5 Coder Abliterated 14B", "huihui_ai/qwen2.5-coder-abliterate:14b", "coding",
        size_gb=9.0, min_vram_gb=10.5, parameters_b=14.7,
        uncensored=True, license="apache-2.0", arabic=True, tools=True,
        summary_ar="برمجة بدون قيود بجودة عالية على كرت T4.",
        tags=["uncensored", "abliterated", "coding", "ollama"],
    ),
    # --- L4 24GB / Kaggle T4x2 30GB ---
    _entry(
        "ollama-gpt-oss-20b", "GPT-OSS 20B", "gpt-oss:20b", "chat",
        size_gb=14.0, min_vram_gb=16.5, parameters_b=20.0,
        quant="MXFP4", license="apache-2.0", arabic=True, tools=True,
        summary_ar="نموذج 20B قوي يناسب L4 24GB أو Kaggle T4×2.",
        tags=["chat", "tools", "l4", "ollama"],
    ),
    _entry(
        "ollama-devstral-small-2-24b", "Devstral Small 2 24B", "devstral-small-2:24b", "coding",
        size_gb=15.0, min_vram_gb=17.5, parameters_b=24.0,
        license="apache-2.0", arabic=False, tools=True,
        summary_ar="نموذج وكيل برمجي احترافي لكرت L4 أو كارتين T4.",
        tags=["coding", "agent", "l4", "ollama"],
    ),
    _entry(
        "ollama-gemma4-26b", "Gemma 4 26B", "gemma4:26b", "chat",
        size_gb=16.0, min_vram_gb=18.5, parameters_b=26.0,
        license="gemma", arabic=True, tools=True,
        summary_ar="أداء فائق في المحادثة والتحليل على L4 أو T4×2.",
        tags=["chat", "tools", "l4", "ollama"],
    ),
    _entry(
        "ollama-qwen3-8-27b", "Qwen 3.8 27B", "qwen3.8:27b", "chat",
        size_gb=19.0, min_vram_gb=21.0, parameters_b=27.0,
        license="apache-2.0", arabic=True, tools=True,
        summary_ar="أداء قوي جدًا متعدد اللغات والأدوات على L4 أو T4×2.",
        tags=["chat", "arabic", "l4", "ollama"],
    ),
    _entry(
        "ollama-qwen3-coder-30b", "Qwen 3 Coder 30B", "qwen3-coder:30b", "coding",
        size_gb=19.0, min_vram_gb=21.0, parameters_b=30.0,
        license="apache-2.0", arabic=True, tools=True,
        summary_ar="نموذج برمجة ضخم بقدرة عالية على L4 أو T4×2.",
        tags=["coding", "large", "l4", "ollama"],
    ),
    _entry(
        "ollama-gemma4-31b", "Gemma 4 31B", "gemma4:31b", "chat",
        size_gb=19.0, min_vram_gb=21.5, parameters_b=31.0,
        license="gemma", arabic=True, tools=True,
        summary_ar="أعلى جودة من عائلة Gemma لكرت L4 أو كارتين T4.",
        tags=["chat", "large", "ollama"],
    ),
    _entry(
        "ollama-qwen2-5-32b", "Qwen 2.5 32B", "qwen2.5:32b", "chat",
        size_gb=19.8, min_vram_gb=22.5, parameters_b=32.5,
        license="apache-2.0", arabic=True, tools=True,
        summary_ar="مستوى احترافي للغة العربية والتحليل على L4 / T4×2 / A100.",
        tags=["pro", "arabic", "l4", "a100", "ollama"],
    ),
    _entry(
        "ollama-qwen2-5-coder-32b", "Qwen 2.5 Coder 32B", "qwen2.5-coder:32b", "coding",
        size_gb=20.0, min_vram_gb=22.5, parameters_b=32.5,
        license="apache-2.0", arabic=True, tools=True,
        summary_ar="قمة البرمجة المفتوحة على L4 أو Kaggle T4×2.",
        tags=["coding", "pro", "l4", "a100", "ollama"],
    ),
    # --- Uncensored / Abliterated (L4 / T4x2 / A100) ---
    _entry(
        "unc-huihui-gpt-oss-20b", "GPT-OSS Abliterated 20B", "huihui_ai/gpt-oss-abliterated:20b", "chat",
        size_gb=14.0, min_vram_gb=16.5, parameters_b=20.0,
        quant="MXFP4", uncensored=True, license="apache-2.0", arabic=True, tools=True,
        summary_ar="نسخة غير مقيدة قوية لكرت L4 أو Kaggle T4×2.",
        tags=["uncensored", "abliterated", "chat", "ollama"],
    ),
    _entry(
        "unc-huihui-qwen35-27b", "Qwen 3.5 Abliterated 27B", "huihui_ai/qwen3.5-abliterated:27b", "chat",
        size_gb=17.0, min_vram_gb=19.0, parameters_b=27.0,
        uncensored=True, license="apache-2.0", arabic=True, tools=True,
        summary_ar="نموذج 27B غير مقيد بجودة عالية على L4 أو T4×2.",
        tags=["uncensored", "abliterated", "chat", "ollama"],
    ),
    _entry(
        "unc-huihui-gemma4-26b", "Gemma 4 Abliterated 26B", "huihui_ai/gemma-4-abliterated:26b", "chat",
        size_gb=18.0, min_vram_gb=20.0, parameters_b=26.0,
        uncensored=True, license="apache-2.0", arabic=True, tools=True,
        summary_ar="نسخة غير مقيدة من Gemma 4 لكرت L4 أو T4×2.",
        tags=["uncensored", "abliterated", "chat", "ollama"],
    ),
    _entry(
        "unc-huihui-qwen3-coder-30b", "Qwen 3 Coder Abliterated 30B", "huihui_ai/qwen3-coder-abliterated:30b", "coding",
        size_gb=19.0, min_vram_gb=21.0, parameters_b=30.0,
        uncensored=True, license="apache-2.0", arabic=True, tools=True,
        summary_ar="برمجة بدون قيود بحجم 30B مناسب لكرت L4 أو T4×2.",
        tags=["uncensored", "abliterated", "coding", "ollama"],
    ),
    _entry(
        "unc-dolphin-mixtral-8x7b", "Dolphin Mixtral 8x7B (Uncensored)", "dolphin-mixtral:8x7b", "coding",
        size_gb=26.0, min_vram_gb=28.0, parameters_b=46.7,
        uncensored=True, license="apache-2.0", arabic=False, tools=False,
        summary_ar="نموذج MoE ضخم غير مقيد لـ Kaggle T4×2 أو A100.",
        tags=["uncensored", "moe", "large", "ollama"],
    ),
    _entry(
        "unc-hf-gemma4-26b-heretic", "Gemma 4 26B Heretic Uncensored (HF)",
        "hf.co/mradermacher/gemma-4-26B-A4B-it-uncensored-heretic-GGUF:Q4_K_M", "chat",
        size_gb=16.8, min_vram_gb=18.8, parameters_b=26.0,
        uncensored=True, license="community", arabic=True, tools=False,
        summary_ar="نموذج GGUF غير مقيد مباشر من Hugging Face عبر Ollama.",
        tags=["uncensored", "gguf", "hf", "ollama"],
    ),
    _entry(
        "unc-hf-qwen38-27b", "Qwen 3.8 27B Uncensored (HF)",
        "hf.co/orcarouter/Qwen3.8-27B-Uncensored-GGUF:Q4_K_M", "chat",
        size_gb=16.8, min_vram_gb=18.8, parameters_b=27.0,
        uncensored=True, license="community", arabic=True, tools=False,
        summary_ar="نسخة Qwen 3.8 غير مقيدة مباشرة من Hugging Face عبر Ollama.",
        tags=["uncensored", "gguf", "hf", "ollama"],
    ),
    # --- A100 40GB+ ---
    _entry(
        "ollama-llama3-3-70b-a100", "Llama 3.3 70B (A100)", "llama3.3:70b", "chat",
        size_gb=42.5, min_vram_gb=46.0, parameters_b=70.0,
        license="llama-3.3", arabic=True, tools=True,
        summary_ar="قدرة رائدة بحجم 70B مخصصة لكرت A100 بذاكرة 40–80GB.",
        tags=["pro", "a100", "large", "ollama"],
    ),
]


def extended_catalog() -> list[dict]:
    """Return an independent copy of the curated Ollama/Uncensored catalog."""
    return deepcopy(_EXTENDED_MODELS)
