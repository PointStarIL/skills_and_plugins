#!/usr/bin/env python3
"""בדיקה מכנית של מסמך לפני הגשה או שליחה.

קורא DOCX (גוף, טבלאות, כותרות עליונות ותחתונות) או קובץ טקסט, ומדווח על:
מקף ארוך או בינוני, מציין-מקום שנשאר, תאריך בפורמט שגוי, מספר בן 9 ספרות
(אולי מספר זהות), מספרי הליך שונים זה מזה או מהמספר שנמסר, ושם צד שלא מופיע.

אינו מתקן דבר. קוד יציאה: 0 אין ממצאים, 1 יש ממצאים, 2 שגיאת קלט.
"""

import json
import os
import re
import sys

PLACEHOLDER_PATTERNS = [
    (r"\[[^\]\n]{0,40}(השלם|להשלמה|למלא|ATTACH|TODO|TBD|לבדיקה)[^\]\n]{0,40}\]", "סוגריים מרובעים להשלמה"),
    (r"\{\{[^}\n]{1,60}\}\}", "משתנה תבנית {{...}}"),
    (r"<[^<>\n]{1,60}>", "סוגריים זוויתיים <...>"),
    (r"(?<![A-Za-z])X{3,}(?![A-Za-z])|\?{3,}|_{5,}", "XXX, ??? או קו להשלמה"),
]

DATE_BAD = [
    (r"(?<![\d.])0\d\.\d{1,2}\.\d{2,4}(?![\d.])", "אפס מוביל ביום"),
    (r"(?<![\d.])\d{1,2}\.0\d\.\d{2,4}(?![\d.])", "אפס מוביל בחודש"),
    (r"(?<![\d.])\d{1,2}\.\d{1,2}\.(19|20)\d{2}(?![\d.])", "שנה בארבע ספרות"),
    (r"(?<![\d/])\d{1,2}/\d{1,2}/\d{2,4}(?![\d/])", "לוכסנים במקום נקודות"),
]

CASE_NO = r"(?<![\d-])\d{3,6}-\d{2}-\d{2}(?![\d-])"
ID9 = r"(?<!\d)\d{9}(?!\d)"


def read_text(path):
    ext = os.path.splitext(path)[1].lower()
    if ext == ".docx":
        import docx  # python-docx
        d = docx.Document(path)
        parts = [p.text for p in d.paragraphs]
        for t in d.tables:
            for row in t.rows:
                for cell in row.cells:
                    parts.extend(p.text for p in cell.paragraphs)
        for s in d.sections:
            for hf in (s.header, s.footer):
                parts.extend(p.text for p in hf.paragraphs)
        return parts
    with open(path, encoding="utf-8") as f:
        return f.read().splitlines()


def snippet(line, start, end, width=25):
    a = max(0, start - width)
    b = min(len(line), end + width)
    return line[a:b].strip()


def check(lines, case=None, parties=()):
    findings = []

    def add(kind, msg, i, line, m):
        findings.append({"kind": kind, "msg": msg, "line": i + 1,
                         "context": snippet(line, m.start(), m.end())})

    case_numbers = {}
    for i, line in enumerate(lines):
        for m in re.finditer("[—–]", line):
            add("מקף ארוך", "מקף ארוך או בינוני", i, line, m)
        for pat, label in PLACEHOLDER_PATTERNS:
            for m in re.finditer(pat, line):
                add("מציין-מקום", label, i, line, m)
        for pat, label in DATE_BAD:
            for m in re.finditer(pat, line):
                add("תאריך", label, i, line, m)
        for m in re.finditer(ID9, line):
            add("מספר זהות?", "מספר בן 9 ספרות: לוודא שהמסמך דורש אותו", i, line, m)
        for m in re.finditer(CASE_NO, line):
            case_numbers.setdefault(m.group(0), []).append(i + 1)

    if case:
        for num, where in sorted(case_numbers.items()):
            if num != case:
                findings.append({"kind": "מספר הליך", "msg": "מספר הליך שונה מ-" + case,
                                 "line": where[0], "context": num})
    elif len(case_numbers) > 1:
        for num, where in sorted(case_numbers.items()):
            findings.append({"kind": "מספר הליך", "msg": "יותר ממספר הליך אחד במסמך",
                             "line": where[0], "context": num})

    full = "\n".join(lines)
    for name in parties:
        if name and name not in full:
            findings.append({"kind": "צד", "msg": "השם לא מופיע במסמך", "line": 0,
                             "context": name})
    return findings, case_numbers


def report(path, findings, case_numbers):
    out = ["בדיקה לפני הגשה: " + os.path.basename(path)]
    if not findings:
        out.append("לא נמצאו ממצאים מכניים.")
    groups = {}
    for f in findings:
        groups.setdefault(f["kind"], []).append(f)
    for kind, items in groups.items():
        out.append("")
        out.append("{0} ({1})".format(kind, len(items)))
        for f in items[:15]:
            where = "שורה {0}: ".format(f["line"]) if f["line"] else ""
            out.append("  " + where + f["msg"] + " | " + f["context"])
        if len(items) > 15:
            out.append("  ... ועוד {0}".format(len(items) - 15))
    if case_numbers:
        out.append("")
        out.append("מספרי הליך שנמצאו: " + ", ".join(sorted(case_numbers)))
    return "\n".join(out)


def self_test():
    lines = [
        "בבית הדין האזורי לעבודה, ב\"ל 12345-01-25",
        "התובע: ישראל ישראלי, ת\"ז 012345678",
        "ביום 08.05.2026 ניתנה החלטה — ראו נספח [להשלמה]",
        "ביום 8.5.26 התקיים דיון. <שם השופט>",
        "ב\"ל 12345-01-52",
    ]
    f, cn = check(lines, case="12345-01-25", parties=["ישראל ישראלי", "המוסד לביטוח לאומי"])
    kinds = sorted({x["kind"] for x in f})
    expected = sorted(["מקף ארוך", "מציין-מקום", "תאריך", "מספר זהות?", "מספר הליך", "צד"])
    assert kinds == expected, kinds
    clean, _ = check(["ביום 8.5.26 התקיים דיון בתיק 12345-01-25."], case="12345-01-25")
    assert clean == [], clean
    print("self-test: ok")
    return 0


def main(argv=None):
    import argparse
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8")
        except (AttributeError, ValueError):
            pass
    ap = argparse.ArgumentParser(description="בדיקה מכנית לפני הגשה. 0 תקין, 1 ממצאים, 2 שגיאת קלט.")
    ap.add_argument("doc", nargs="?", help="DOCX או קובץ טקסט")
    ap.add_argument("--case", help="מספר ההליך הנכון, למשל 12345-01-25")
    ap.add_argument("--party", action="append", default=[], help="שם צד שחייב להופיע (אפשר כמה)")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--self-test", action="store_true")
    a = ap.parse_args(argv)
    if a.self_test:
        return self_test()
    if not a.doc or not os.path.isfile(a.doc):
        sys.stderr.write("לא נמצא קובץ\n")
        return 2
    try:
        lines = read_text(a.doc)
    except Exception as e:  # noqa: BLE001
        sys.stderr.write("לא ניתן לקרוא: {0}\n".format(e))
        return 2
    findings, cn = check(lines, a.case, a.party)
    if a.json:
        print(json.dumps({"findings": findings, "case_numbers": cn}, ensure_ascii=False, indent=2))
    else:
        print(report(a.doc, findings, cn))
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main())
