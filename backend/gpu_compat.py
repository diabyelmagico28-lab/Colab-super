"""Pure, deterministic GPU compatibility, VRAM estimation, and tier helpers."""

import math

GPU_TIERS = (
    "cpu_small",
    "t4_16g",
    "l4_24g",
    "dual_t4_30g",
    "a100_40g",
)

_QUANT_PREFERENCE = (
    "Q4_K_M",
    "IQ4_XS",
    "Q5_K_M",
    "Q4_K_S",
    "Q4_K",
    "Q6_K",
    "Q5_K_S",
    "Q8_0",
    "Q3_K_M",
    "IQ3_M",
    "Q4_0",
    "Q3_K_S",
    "Q2_K",
)

_COMPAT_RANK = {
    "optimal": 0,
    "tight": 1,
    "multi_gpu": 2,
}


def classify_gpu_tier(required_mib: int) -> str:
    """Classify a model or GPU memory budget (in MiB) into a stable tier key."""
    if required_mib <= 4096:
        return "cpu_small"
    if required_mib <= 15872:
        return "t4_16g"
    if required_mib <= 24064:
        return "l4_24g"
    if required_mib <= 30720:
        return "dual_t4_30g"
    return "a100_40g"


def estimate_gguf_required_mib(
    size_bytes: int,
    context: int = 4096,
    kv_bytes_per_token: int | None = None,
    overhead_mib: int | None = None,
) -> int:
    """Conservatively estimate VRAM required in MiB, matching hub.allocation."""
    gib = 1024**3
    if kv_bytes_per_token is None:
        if size_bytes <= 2 * gib:
            kv_bytes_per_token = 131072
        elif size_bytes <= 6 * gib:
            kv_bytes_per_token = 262144
        elif size_bytes <= 12 * gib:
            kv_bytes_per_token = 393216
        else:
            kv_bytes_per_token = 524288
    if overhead_mib is None:
        overhead_mib = 1024 if size_bytes <= 6 * gib else 1536
    return math.ceil((size_bytes + context * kv_bytes_per_token) / 2**20 + overhead_mib)


def live_cards_snapshot(pool, allowed=None) -> list[dict]:
    """Return sorted snapshot of connected GPUs with usable MiB after 15% headroom."""
    occupied = pool.occupied()
    rows = []
    for index in sorted(pool.cards):
        card = pool.cards[index]
        is_occupied = index in occupied
        is_allowed = allowed is None or index in allowed
        usable = (
            0
            if is_occupied or not is_allowed
            else max(0, int(card["freeMiB"] - card["totalMiB"] * 0.15))
        )
        rows.append(
            {
                "index": index,
                "name": card["name"],
                "uuid": card["uuid"],
                "totalMiB": card["totalMiB"],
                "freeMiB": card["freeMiB"],
                "usedMiB": max(0, card["totalMiB"] - card["freeMiB"]),
                "occupied": is_occupied,
                "usableMiB": usable,
            }
        )
    return rows


def gpu_summary(pool, allowed=None) -> dict:
    """Summarize total/free/usable VRAM across connected GPUs."""
    cards = live_cards_snapshot(pool, allowed)
    total_mib = sum(c["totalMiB"] for c in cards)
    free_mib = sum(c["freeMiB"] for c in cards)
    usable_mib = sum(c["usableMiB"] for c in cards)
    free_count = sum(1 for c in cards if not c["occupied"] and (allowed is None or c["index"] in allowed))
    return {
        "count": len(cards),
        "freeCount": free_count,
        "totalMiB": total_mib,
        "freeMiB": free_mib,
        "usableMiB": usable_mib,
        "tier": classify_gpu_tier(total_mib) if total_mib > 0 else "cpu_small",
    }


def _fmt_gib(mib: int) -> str:
    return f"{mib / 1024:.1f} GiB"


def evaluate_compatibility(pool, required_mib: int, allowed=None) -> dict:
    """Evaluate how a model's required VRAM fits the connected GPU(s)."""
    tier = classify_gpu_tier(required_mib)
    if not pool.cards:
        return {
            "compatibility": "unknown",
            "requiredMiB": required_mib,
            "availableMiB": 0,
            "singleCardMaxMiB": 0,
            "totalFreeMiB": 0,
            "cardsNeeded": 0,
            "devices": [],
            "gpuTier": tier,
            "reasonAr": "لا توجد كروت شاشة متصلة حاليًا",
        }
    occupied = pool.occupied()
    candidates = sorted(
        (
            (int(c["freeMiB"] - c["totalMiB"] * 0.15), i)
            for i, c in pool.cards.items()
            if i not in occupied and (allowed is None or i in allowed)
        ),
        reverse=True,
    )
    candidates = [(usable, i) for usable, i in candidates if usable > 0]
    single_max = candidates[0][0] if candidates else 0
    total_usable = sum(usable for usable, _ in candidates)

    if single_max >= required_mib:
        best_idx = candidates[0][1]
        if single_max >= required_mib + 1024 or single_max >= required_mib * 1.10:
            compat = "optimal"
            reason = f"ممتاز على كرت واحد (المطلوب {_fmt_gib(required_mib)} · المتاح {_fmt_gib(single_max)})"
        else:
            compat = "tight"
            reason = f"مناسب لكن الذاكرة ضيقة (المطلوب {_fmt_gib(required_mib)} · المتاح {_fmt_gib(single_max)})"
        return {
            "compatibility": compat,
            "requiredMiB": required_mib,
            "availableMiB": single_max,
            "singleCardMaxMiB": single_max,
            "totalFreeMiB": total_usable,
            "cardsNeeded": 1,
            "devices": [best_idx],
            "gpuTier": tier,
            "reasonAr": reason,
        }

    selected = []
    acc = 0
    for usable, idx in candidates:
        selected.append(idx)
        acc += usable
        if acc >= required_mib:
            return {
                "compatibility": "multi_gpu",
                "requiredMiB": required_mib,
                "availableMiB": total_usable,
                "singleCardMaxMiB": single_max,
                "totalFreeMiB": total_usable,
                "cardsNeeded": len(selected),
                "devices": selected,
                "gpuTier": tier,
                "reasonAr": f"يحتاج تقسيم على {len(selected)} كروت (المطلوب {_fmt_gib(required_mib)} · المتاح {_fmt_gib(total_usable)})",
            }

    return {
        "compatibility": "incompatible",
        "requiredMiB": required_mib,
        "availableMiB": total_usable,
        "singleCardMaxMiB": single_max,
        "totalFreeMiB": total_usable,
        "cardsNeeded": 0,
        "devices": [],
        "gpuTier": tier,
        "reasonAr": f"لا يكفي VRAM (المطلوب {_fmt_gib(required_mib)} · المتاح {_fmt_gib(total_usable)})",
    }


def pick_recommended_variant(variants: list[dict]) -> str | None:
    """Pick the best fitting GGUF variant favoring optimal fit and Q4_K_M."""
    fitting = [v for v in variants if v.get("compatibility") in _COMPAT_RANK]
    if not fitting:
        return None
    pref_index = {q: i for i, q in enumerate(_QUANT_PREFERENCE)}

    def _sort_key(v: dict):
        quant = str(v.get("quant", "")).upper()
        q_rank = pref_index.get(quant, len(_QUANT_PREFERENCE))
        size = int(v.get("size") or 0)
        return (_COMPAT_RANK[v["compatibility"]], q_rank, size)

    best = min(fitting, key=_sort_key)
    return best.get("file") or best.get("id")
