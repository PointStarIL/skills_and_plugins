#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""בדיקת טקסט מול סריקה ו-OCR למסמכי תיק, לפני מחקר משפטי.

ההרגל: טקסט ולא תמונה. עמוד סרוק נקרא פחות טוב, ועמוד שיצא כמעט ריק אחרי
המרה אינו עמוד ריק אלא המרה שנכשלה.

סדר העבודה שהסקיל אוכף:
  1. check   - לכל PDF: כמה תווים בכל עמוד, ואילו עמודים סרוקים (בלי שכבת טקסט).
  2. mistral - OCR דרך Mistral (ענן). זו ברירת המחדל לעמודים סרוקים.
  3. local   - OCR מקומי (Tesseract עברית+אנגלית). רק אחרי ש-Mistral נכשל,
               ורק אחרי שהמשתמש קיבל אזהרה ואישר.

פלט ה-OCR נכתב עם סמני עמוד "===== עמוד N =====", הפורמט ש-coverage.py של
nevo-question-distiller מזהה, כך שכל עמוד נספר כיחידת קריאה נפרדת.

שימוש:
  python doc_ocr.py check <file-or-folder> [...]
  python doc_ocr.py mistral <file> [--out <txt>]
  python doc_ocr.py local <file> [--out <txt>]
  python doc_ocr.py --selftest

קודי יציאה:
  0  הצליח (גם אם יש עמודים כמעט ריקים: הם מודפסים כאזהרה)
  2  שגיאת שימוש או קובץ
  3  Mistral לא זמין (אין מפתח, אין רשת, שגיאת API). עוצרים ומזהירים את המשתמש.
  4  OCR מקומי לא זמין (אין Tesseract או ספריות).

מפתח Mistral: משתני סביבה MISTRAL_API_KEY או API_KEY; מודל: MISTRAL_OCR_MODEL
או OCR_MODEL. המפתח לא נכתב לקובץ ולא מודפס.
"""
import base64
import json
import os
import re
import sys

try:
    sys.stdout.reconfigure(encoding="utf-8")
    sys.stderr.reconfigure(encoding="utf-8")
except Exception:
    pass

SCAN_MIN_CHARS = 40          # כמו coverage.py: עמוד עם פחות תווים נחשב סרוק / ריק
MISTRAL_ENDPOINT = "https://api.mistral.ai/v1/ocr"
PDF_EXT = {".pdf"}
IMG_EXT = {".png", ".jpg", ".jpeg"}
MARKER = "===== עמוד {n} ====="
MIME = {".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg"}


class MistralUnavailable(Exception):
    pass


class LocalUnavailable(Exception):
    pass


def die(msg, code=2):
    print(msg, file=sys.stderr)
    sys.exit(code)


# ---------- check ----------

def pdf_page_texts(path):
    try:
        from pypdf import PdfReader
    except ImportError:
        try:
            import pdfplumber
        except ImportError:
            die("אין כלי לקריאת PDF בסביבה (pypdf או pdfplumber).")
        with pdfplumber.open(path) as pdf:
            return [(p.extract_text() or "") for p in pdf.pages]
    return [(p.extract_text() or "") for p in PdfReader(path).pages]


def collect(paths):
    files = []
    for p in paths:
        if os.path.isdir(p):
            for root, _, names in os.walk(p):
                for n in sorted(names):
                    if os.path.splitext(n)[1].lower() in PDF_EXT | IMG_EXT:
                        files.append(os.path.join(root, n))
        elif os.path.isfile(p):
            files.append(p)
        else:
            die(f"לא נמצא: {p}")
    return files


def check_file(path):
    ext = os.path.splitext(path)[1].lower()
    if ext in IMG_EXT:
        return {"file": path, "type": "image", "pages": 1, "scanned_pages": [1]}
    if ext not in PDF_EXT:
        return {"file": path, "type": "other", "pages": 0, "scanned_pages": []}
    texts = pdf_page_texts(path)
    scanned = [i + 1 for i, t in enumerate(texts) if len(t.strip()) < SCAN_MIN_CHARS]
    return {"file": path, "type": "pdf", "pages": len(texts), "scanned_pages": scanned}


def cmd_check(paths):
    rows = [check_file(f) for f in collect(paths)]
    for r in rows:
        if r["type"] == "other":
            continue
        n, s = r["pages"], len(r["scanned_pages"])
        state = "טקסט" if s == 0 else ("סרוק כולו" if s == n else f"סרוק חלקית ({s} מתוך {n})")
        print(f"{os.path.basename(r['file'])}: {n} עמודים, {state}")
    need = [r for r in rows if r["scanned_pages"]]
    print(f"\nסיכום: {len(rows)} קבצים, {len(need)} צריכים OCR.")
    print("JSON:" + json.dumps(rows, ensure_ascii=False))
    return 0


# ---------- output ----------

def format_pages(pages, engine, source):
    head = f"# OCR: {engine} | {os.path.basename(source)}"
    body = [head]
    for i, t in enumerate(pages, 1):
        body.append(MARKER.format(n=i))
        body.append((t or "").strip())
    return "\n".join(body) + "\n"


def near_empty(pages):
    return [i for i, t in enumerate(pages, 1) if len((t or "").strip()) < SCAN_MIN_CHARS]


def default_out(src):
    stem = os.path.splitext(src)[0]
    out = f"{stem} - טקסט OCR.txt"
    k = 2
    while os.path.exists(out):
        out = f"{stem} - טקסט OCR ({k}).txt"
        k += 1
    return out


def write_result(pages, engine, src, out):
    if out and os.path.exists(out):
        die(f"הקובץ כבר קיים ולא יידרס: {out}")
    out = out or default_out(src)
    with open(out, "w", encoding="utf-8") as f:
        f.write(format_pages(pages, engine, src))
    print(f"נשמר: {out} ({len(pages)} עמודים, מנוע: {engine})")
    bad = near_empty(pages)
    if bad:
        print("אזהרה: עמודים כמעט ריקים אחרי ההמרה: " + ", ".join(map(str, bad))
              + ". זה לא עמוד ריק, זו כנראה המרה שנכשלה. לבדוק בעין מול המקור.")
    return out


# ---------- engines ----------

def mistral_pages(path):
    key = os.environ.get("MISTRAL_API_KEY") or os.environ.get("API_KEY")
    if not key:
        raise MistralUnavailable("חסר מפתח Mistral (MISTRAL_API_KEY או API_KEY)")
    model = os.environ.get("MISTRAL_OCR_MODEL") or os.environ.get("OCR_MODEL") or "mistral-ocr-latest"
    try:
        import requests
    except ImportError:
        raise MistralUnavailable("הספרייה requests אינה מותקנת")
    ext = os.path.splitext(path)[1].lower()
    with open(path, "rb") as f:
        b64 = base64.b64encode(f.read()).decode("ascii")
    if ext in IMG_EXT:
        doc = {"type": "image_url", "image_url": f"data:{MIME[ext]};base64,{b64}"}
    else:
        doc = {"type": "document_url", "document_url": f"data:application/pdf;base64,{b64}"}
    try:
        r = requests.post(MISTRAL_ENDPOINT, json={"model": model, "document": doc},
                          headers={"Authorization": f"Bearer {key}"}, timeout=300)
    except Exception as e:
        raise MistralUnavailable(f"אין חיבור ל-api.mistral.ai ({type(e).__name__})")
    if r.status_code != 200:
        raise MistralUnavailable(f"Mistral החזיר {r.status_code}: {r.text[:200]}")
    return [p.get("markdown", "") for p in r.json().get("pages", [])]


def local_pages(path):
    try:
        import pytesseract
    except ImportError:
        raise LocalUnavailable("pytesseract אינו מותקן")
    ext = os.path.splitext(path)[1].lower()
    try:
        if ext in IMG_EXT:
            from PIL import Image
            images = [Image.open(path)]
        else:
            from pdf2image import convert_from_path
            images = convert_from_path(path, dpi=300)
        return [pytesseract.image_to_string(im, lang="heb+eng") for im in images]
    except LocalUnavailable:
        raise
    except Exception as e:
        raise LocalUnavailable(f"OCR מקומי נכשל ({type(e).__name__}: {e})")


def run_engine(engine, path, out):
    if not os.path.isfile(path):
        die(f"לא נמצא: {path}")
    try:
        pages = mistral_pages(path) if engine == "mistral" else local_pages(path)
    except MistralUnavailable as e:
        print(f"MISTRAL_UNAVAILABLE: {e}", file=sys.stderr)
        print("לא הצלחתי להתחבר ל-Mistral. לא עוברים ל-OCR מקומי בלי אזהרה ואישור של המשתמש.",
              file=sys.stderr)
        return 3
    except LocalUnavailable as e:
        print(f"LOCAL_UNAVAILABLE: {e}", file=sys.stderr)
        return 4
    write_result(pages, engine, path, out)
    return 0


# ---------- selftest ----------

def selftest():
    import tempfile
    import contextlib
    import io
    ok = 0
    # 1. סמני עמוד תואמי coverage.py
    txt = format_pages(["עמוד ראשון עם הרבה טקסט משפטי לבדיקה ארוכה מספיק", ""], "mistral", "x.pdf")
    marks = re.findall(r"^=+\s*עמוד\s+\d+\s*=+\s*$", txt, flags=re.M)
    assert len(marks) == 2, "צריך סמן לכל עמוד, בפורמט של coverage.py"
    ok += 1
    # 2. עמוד כמעט ריק מזוהה
    assert near_empty(["x" * 100, "  ", "קצר"]) == [2, 3]
    ok += 1
    # 3. בלי מפתח: קוד 3 ולא נפילה שקטה למקומי
    saved = {k: os.environ.pop(k, None) for k in ("MISTRAL_API_KEY", "API_KEY")}
    with tempfile.TemporaryDirectory() as d:
        p = os.path.join(d, "a.pdf")
        with open(p, "wb") as f:
            f.write(b"%PDF-1.4\n")
        with contextlib.redirect_stderr(io.StringIO()) as err:
            code = run_engine("mistral", p, None)
        assert code == 3 and "MISTRAL_UNAVAILABLE" in err.getvalue()
        assert len(os.listdir(d)) == 1, "בכישלון לא נכתב קובץ פלט"
        ok += 1
        # 4. קובץ פלט קיים לא נדרס
        out = os.path.join(d, "o.txt")
        open(out, "w").close()
        try:
            with contextlib.redirect_stderr(io.StringIO()):
                write_result(["x" * 50], "mistral", p, out)
            raise AssertionError("דריסה של קובץ קיים")
        except SystemExit as e:
            assert e.code == 2
        ok += 1
        # 5. check: PDF ריק מסומן כסרוק
        try:
            from pypdf import PdfWriter
            w = PdfWriter()
            w.add_blank_page(width=200, height=200)
            bp = os.path.join(d, "blank.pdf")
            with open(bp, "wb") as f:
                w.write(f)
            assert check_file(bp)["scanned_pages"] == [1]
            ok += 1
        except ImportError:
            pass
    for k, v in saved.items():
        if v is not None:
            os.environ[k] = v
    print(f"selftest: {ok} בדיקות עברו")
    return 0


def main(argv):
    if not argv:
        print(__doc__)
        return 2
    if argv[0] == "--selftest":
        return selftest()
    cmd, rest = argv[0], argv[1:]
    out = None
    if "--out" in rest:
        i = rest.index("--out")
        if i + 1 >= len(rest):
            die("חסר נתיב אחרי --out")
        out = rest[i + 1]
        rest = rest[:i] + rest[i + 2:]
    if cmd == "check" and rest:
        return cmd_check(rest)
    if cmd in ("mistral", "local") and len(rest) == 1:
        return run_engine(cmd, rest[0], out)
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
