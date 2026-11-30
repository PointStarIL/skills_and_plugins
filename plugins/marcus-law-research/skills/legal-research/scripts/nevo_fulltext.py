#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""טקסט מלא מנבו: פיצול, קריאה בחלקים ושמירה, בלי להקליד את הטקסט מחדש.

כשתשובה של get_documents_full_text (או search_legal_context) ארוכה מדי, הסביבה
שומרת אותה לקובץ במקום להציג אותה. הסקריפט קורא את הקובץ הזה ישירות:

  split   - מפצל את תשובת get_documents_full_text לקובץ טקסט לכל מסמך,
            וכותב index.json עם documentId, אורך ושגיאה אם הייתה.
  chunks  - כמה חלקי קריאה יש בקובץ טקסט (ברירת מחדל 15,000 תווים לחלק).
  show    - מציג חלק אחד, עם כותרת "חלק N מתוך M". קוראים את כל החלקים, אחד אחרי השני.
  save    - שומר מסמך לתיקיית התיק: שורת מראה מקום, שורת קישור ומקור, ואז הטקסט
            כפי שהתקבל. קובץ קיים לא נדרס. מאמת שהטקסט נכתב במלואו.
  hits    - מסכם תוצאות search_legal_context: מסמך ייחודי, ערכאה, תאריך, מספר קטעים.
  verify  - כשהטקסט הוצג ישירות ונכתב לקובץ בידי Claude: בודק שהקובץ מתחיל ונגמר
            במחרוזות שהועתקו מתחילת הפלט ומסופו, ושאורכו סביר. אינו מוכיח שאין שגיאה
            באמצע, ולכן הקובץ מסומן בשורת מקור "הועתק מפלט מוצג".

שימוש:
  python nevo_fulltext.py split <tool-result-file> --out <dir>
  python nevo_fulltext.py chunks <txt> [--size N]
  python nevo_fulltext.py show <txt> <n> [--size N]
  python nevo_fulltext.py save <txt> --cite "<מראה מקום>" --link <url> --date <D.M.YY> --out <path> [--note "<הערה>"]
  python nevo_fulltext.py hits <tool-result-file>
  python nevo_fulltext.py verify <txt> --head "<תחילת הטקסט>" --tail "<סוף הטקסט>" [--min-chars N]
  python nevo_fulltext.py --selftest
"""
import contextlib
import io
import json
import os
import sys
import tempfile

try:
    sys.stdout.reconfigure(encoding="utf-8")
except Exception:
    pass

SIZE = 15000


def die(msg, code=2):
    print(msg, file=sys.stderr)
    sys.exit(code)


def load_result(path):
    """קורא קובץ תוצאה של כלי: JSON ישיר, או עטיפה [{type:text,text:...}]."""
    with open(path, encoding="utf-8") as f:
        raw = f.read()
    try:
        d = json.loads(raw)
    except json.JSONDecodeError:
        die("הקובץ אינו JSON תקין: " + path)
    if isinstance(d, list) and d and isinstance(d[0], dict) and "text" in d[0] and "documentId" not in d[0]:
        d = json.loads(d[0]["text"])
    return d


def cmd_split(path, out):
    d = load_result(path)
    if not isinstance(d, list):
        die("צפויה רשימת מסמכים (תשובת get_documents_full_text).")
    os.makedirs(out, exist_ok=True)
    index = []
    for i, x in enumerate(d, 1):
        row = {"n": i, "documentId": x.get("documentId"), "documentType": x.get("documentType")}
        if x.get("fullText"):
            p = os.path.join(out, f"doc{i}.txt")
            with open(p, "w", encoding="utf-8") as f:
                f.write(x["fullText"])
            row.update(file=p, chars=len(x["fullText"]), chunks=-(-len(x["fullText"]) // SIZE))
        else:
            row["error"] = x.get("error")
        index.append(row)
        print(json.dumps(row, ensure_ascii=False))
    with open(os.path.join(out, "index.json"), "w", encoding="utf-8") as f:
        json.dump(index, f, ensure_ascii=False, indent=1)
    return 0


def read_txt(p):
    with open(p, encoding="utf-8") as f:
        return f.read()


def cmd_chunks(p, size):
    t = read_txt(p)
    n = max(1, -(-len(t) // size))
    print(f"{len(t)} תווים, {n} חלקים")
    return 0


def cmd_show(p, n, size):
    t = read_txt(p)
    total = max(1, -(-len(t) // size))
    if not 1 <= n <= total:
        die(f"אין חלק {n}. יש {total} חלקים.")
    print(f"===== חלק {n} מתוך {total} =====")
    print(t[(n - 1) * size:n * size])
    print(f"===== סוף חלק {n} מתוך {total} =====")
    return 0


def cmd_save(p, cite, link, date, out, note=""):
    if os.path.exists(out):
        print(f"כבר היה בתיקייה: {out}")
        return 0
    text = read_txt(p)
    os.makedirs(os.path.dirname(out) or ".", exist_ok=True)
    with open(out, "w", encoding="utf-8") as f:
        f.write(f"{cite}\n{link} | נבו (קונקטור), נשלף {date}{' | ' + note if note else ''}\n\n{text}")
    body = read_txt(out)
    ok = body.endswith(text) and len(text) > 0
    size = os.path.getsize(out)
    print(f"{'נשמר' if ok else 'שגיאה'}: {out} ({size} בתים)")
    if size < 2048:
        print("אזהרה: קובץ קטן מ-2KB, חשוד. לבדוק.")
    return 0 if ok else 1


def cmd_hits(path):
    d = load_result(path)
    seen = {}
    for kind in ("verdict", "law", "literature"):
        for x in d.get(kind, []) if isinstance(d, dict) else []:
            key = (kind, x.get("title") or x.get("lawName") or x.get("bookName"))
            r = seen.setdefault(key, {"kind": kind, "name": key[1], "court": x.get("court", ""),
                                      "date": (x.get("date") or "")[:10], "chunks": 0, "first_id": x.get("id")})
            r["chunks"] += 1
    for r in seen.values():
        print(f"[{r['kind']}] {r['name']} | {r['court']} {r['date']} | {r['chunks']} קטעים | id: {r['first_id']}")
    print(f"סה\"כ {len(seen)} מקורות ייחודיים")
    return 0


def cmd_verify(p, head, tail, min_chars):
    t = read_txt(p).strip()
    problems = []
    if not t.startswith(head.strip()):
        problems.append("תחילת הקובץ אינה תואמת לתחילת הפלט")
    if not t.endswith(tail.strip()):
        problems.append("סוף הקובץ אינו תואם לסוף הפלט (ייתכן שנקטע)")
    if len(t) < min_chars:
        problems.append(f"הקובץ קצר מ-{min_chars} תווים ({len(t)})")
    if problems:
        print("נכשל: " + "; ".join(problems))
        return 1
    print(f"עבר: {len(t)} תווים, תחילה וסוף תואמים")
    return 0


def selftest():
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        res = os.path.join(d, "r.txt")
        doc = "א" * 32000
        with open(res, "w", encoding="utf-8") as f:
            json.dump([{"documentId": "x", "documentType": "verdict", "fullText": doc},
                       {"documentId": "y", "documentType": "verdict", "error": {"code": "E"}}], f)
        import io
        import contextlib
        with contextlib.redirect_stdout(io.StringIO()):
            cmd_split(res, os.path.join(d, "o"))
        idx = json.load(open(os.path.join(d, "o", "index.json"), encoding="utf-8"))
        assert idx[0]["chars"] == 32000 and idx[0]["chunks"] == 3 and "error" in idx[1]
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            cmd_show(idx[0]["file"], 3, SIZE)
        assert "חלק 3 מתוך 3" in buf.getvalue()
        out = os.path.join(d, "save", "x.txt")
        with contextlib.redirect_stdout(io.StringIO()):
            assert cmd_save(idx[0]["file"], "מראה מקום", "https://x", "1.12.26", out) == 0
        assert read_txt(out).endswith(doc)
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            cmd_save(idx[0]["file"], "אחר", "https://y", "1.12.26", out)
        assert "כבר היה" in buf.getvalue() and read_txt(out).startswith("מראה מקום")
        hits = os.path.join(d, "h.txt")
        with open(hits, "w", encoding="utf-8") as f:
            json.dump([{"type": "text", "text": json.dumps({"verdict": [
                {"id": "1", "title": "פלוני", "court": "עליון", "date": "2020-01-01T00"},
                {"id": "2", "title": "פלוני", "court": "עליון", "date": "2020-01-01T00"}], "law": []})}], f)
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            cmd_hits(hits)
        assert "2 קטעים" in buf.getvalue() and "סה\"כ 1" in buf.getvalue()
    with tempfile.TemporaryDirectory() as d:
        p = os.path.join(d, "v.txt")
        with open(p, "w", encoding="utf-8") as f:
            f.write("ראשית הטקסט " + "ב" * 3000 + " ניתן היום")
        with contextlib.redirect_stdout(io.StringIO()):
            assert cmd_verify(p, "ראשית הטקסט", "ניתן היום", 2000) == 0
            assert cmd_verify(p, "ראשית הטקסט", "חתימות השופטים", 2000) == 1
            assert cmd_verify(p, "ראשית", "ניתן היום", 9000) == 1
    print("selftest: 6 בדיקות עברו")
    return 0


def opt(args, name, default=None):
    if name in args:
        i = args.index(name)
        if i + 1 >= len(args):
            die(f"חסר ערך אחרי {name}")
        v = args[i + 1]
        del args[i:i + 2]
        return v
    return default


def main(argv):
    if not argv:
        print(__doc__)
        return 2
    if argv[0] == "--selftest":
        return selftest()
    cmd, args = argv[0], argv[1:]
    size = int(opt(args, "--size", SIZE))
    if cmd == "split":
        out = opt(args, "--out")
        if out and len(args) == 1:
            return cmd_split(args[0], out)
    elif cmd == "chunks" and len(args) == 1:
        return cmd_chunks(args[0], size)
    elif cmd == "show" and len(args) == 2:
        return cmd_show(args[0], int(args[1]), size)
    elif cmd == "save":
        cite, link, date, out = opt(args, "--cite"), opt(args, "--link"), opt(args, "--date"), opt(args, "--out")
        note = opt(args, "--note", "")
        if all([cite, link, date, out]) and len(args) == 1:
            return cmd_save(args[0], cite, link, date, out, note)
    elif cmd == "verify":
        head, tail = opt(args, "--head"), opt(args, "--tail")
        mc = int(opt(args, "--min-chars", 2048))
        if head and tail and len(args) == 1:
            return cmd_verify(args[0], head, tail, mc)
    elif cmd == "hits" and len(args) == 1:
        return cmd_hits(args[0])
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
