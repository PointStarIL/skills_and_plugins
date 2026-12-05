#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
pair_edits.py - מזווג פסקאות בין הטיוטה שהגשנו לנוסח שחזר מהיו"ר.

הסקריפט אינו מסווג עריכות. הוא מחזיר את חומר הגלם לסיווג: אילו פסקאות נמחקו,
אילו נוספו, ואילו שונו, עם הנוסח המלא של "היה" ו"נהיה" ומספר המילים בכל צד.
הסיווג לקטגוריות נעשה ב-SKILL.md, פסקה-פסקה, מול הרשימה הסגורה.

הקריאה, הנורמליזציה ומדד הדמיון נלקחים מ-preservation_check.py של
verify-decision-unchanged, כדי שלא יהיו שני מימושים שמתחילים להיפרד.

שימוש:
  python3 pair_edits.py <הטיוטה שהגשנו> <הנוסח של היו"ר> [--json]

קודי יציאה: 0 הושלם, 2 שגיאת קלט.
"""

import difflib
import os
import sys
from pathlib import Path

_HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(_HERE.parents[1] / "verify-decision-unchanged" / "scripts"))

import preservation_check as pc  # noqa: E402

# מתחת לסף הזה שתי פסקאות אינן "אותה פסקה שנערכה" אלא מחיקה ותוספת.
PAIR_THRESHOLD = 0.50
# מעל הסף הזה הפסקה נחשבת זהה.
SAME_THRESHOLD = 0.999


def words(text):
    return len(pc.normalize(text).split())


def pair(orig, new):
    """זיווג אחד-לאחד, מהזוג הדומה ביותר כלפי מטה."""
    candidates = []
    for i, a in enumerate(orig):
        for j, b in enumerate(new):
            r = difflib.SequenceMatcher(None, pc.normalize(a), pc.normalize(b)).quick_ratio()
            if r < PAIR_THRESHOLD:
                continue
            s = pc.similarity(a, b)
            if s >= PAIR_THRESHOLD:
                candidates.append((s, i, j))
    candidates.sort(reverse=True)
    used_o, used_n, pairs = set(), set(), []
    for s, i, j in candidates:
        if i in used_o or j in used_n:
            continue
        used_o.add(i)
        used_n.add(j)
        pairs.append((i, j, s))
    return pairs, used_o, used_n


def build(orig, new):
    pairs, used_o, used_n = pair(orig, new)
    items = []
    # העברה: זוג שמיקומו היחסי התהפך ביחס לזוגות שלפניו.
    by_orig = sorted(pairs)
    max_j = -1
    moved = set()
    for i, j, _ in by_orig:
        if j < max_j:
            moved.add(i)
        max_j = max(max_j, j)

    for i, j, s in by_orig:
        if s >= SAME_THRESHOLD and i not in moved:
            continue
        items.append({
            "type": "moved" if (i in moved and s >= SAME_THRESHOLD) else "modified",
            "moved": i in moved,
            "orig_index": i + 1,
            "new_index": j + 1,
            "similarity": round(s, 3),
            "was": orig[i],
            "now": new[j],
            "words_was": words(orig[i]),
            "words_now": words(new[j]),
        })
    for i, p in enumerate(orig):
        if i not in used_o:
            items.append({"type": "deleted", "orig_index": i + 1, "was": p,
                          "now": "", "words_was": words(p), "words_now": 0})
    for j, p in enumerate(new):
        if j not in used_n:
            items.append({"type": "added", "new_index": j + 1, "was": "",
                          "now": p, "words_was": 0, "words_now": words(p)})
    items.sort(key=lambda x: (x.get("orig_index") or 10**6, x.get("new_index") or 0))
    return items


_LABEL = {"modified": "שונתה", "moved": "הועברה", "deleted": "נמחקה", "added": "נוספה"}


def report(orig, new, items):
    total_o = sum(words(p) for p in orig)
    total_n = sum(words(p) for p in new)
    out = ["זיווג עריכות: הטיוטה שהגשנו מול נוסח היו\"ר", "=" * 62,
           "פסקאות: {0} -> {1}   מילים: {2} -> {3}".format(len(orig), len(new), total_o, total_n),
           "פסקאות זהות: {0}".format(len(orig) - sum(1 for x in items if x["type"] in ("modified", "moved", "deleted"))),
           ""]
    counts = {}
    for x in items:
        counts[x["type"]] = counts.get(x["type"], 0) + 1
    out.append("   ".join("{0}: {1}".format(_LABEL[k], counts.get(k, 0)) for k in _LABEL))
    out.append("")
    for n, x in enumerate(items, 1):
        head = "[{0}] {1}".format(n, _LABEL[x["type"]])
        if x.get("moved") and x["type"] == "modified":
            head += " והועברה"
        if "orig_index" in x:
            head += "  (פסקה {0} בטיוטה".format(x["orig_index"])
            head += ", פסקה {0} אצל היו\"ר)".format(x["new_index"]) if "new_index" in x else ")"
        elif "new_index" in x:
            head += "  (פסקה {0} אצל היו\"ר)".format(x["new_index"])
        head += "  מילים: {0} -> {1}".format(x["words_was"], x["words_now"])
        out.append(head)
        if x["was"]:
            out.append("  היה: " + x["was"])
        if x["now"]:
            out.append("  נהיה: " + x["now"])
        out.append("")
    return "\n".join(out)


def main(argv=None):
    import argparse
    import json

    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8")
        except (AttributeError, ValueError):
            pass

    ap = argparse.ArgumentParser(description="זיווג פסקאות בין הטיוטה שהגשנו לנוסח היו\"ר.")
    ap.add_argument("submitted", help="הטיוטה שהגשנו (DOCX או טקסט)")
    ap.add_argument("chair", help="הנוסח שחזר מהיו\"ר (DOCX או טקסט)")
    ap.add_argument("--json", action="store_true", help="פלט JSON")
    args = ap.parse_args(argv)

    for path in (args.submitted, args.chair):
        if not os.path.isfile(path):
            sys.stderr.write("לא נמצא קובץ: {0}\n".format(path))
            return 2
    try:
        orig = pc.read_paragraphs(args.submitted)
        new = pc.read_paragraphs(args.chair)
    except SystemExit:
        raise
    except Exception as e:  # noqa: BLE001
        sys.stderr.write("שגיאת קריאה: {0}\n".format(e))
        return 2
    if not orig or not new:
        sys.stderr.write("לא חולצו פסקאות מאחד הקבצים. אם זה PDF סרוק, הרץ OCR תחילה.\n")
        return 2

    items = build(orig, new)
    if args.json:
        print(json.dumps({"paragraphs_submitted": len(orig), "paragraphs_chair": len(new),
                          "edits": items}, ensure_ascii=False, indent=2))
    else:
        print(report(orig, new, items))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
