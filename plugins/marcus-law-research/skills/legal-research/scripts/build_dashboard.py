#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""לוח תוצאות מחקר (HTML, RTL) מתוך קובץ JSON של מסלול אחד, או השוואה בין שני מסלולים.

הלוח נבנה רק מהנתונים שב-JSON. הסקריפט לא מוסיף, לא משלים ולא מסכם תוכן משפטי.

שימוש:
  python build_dashboard.py <results.json> --out <dashboard.html>
  python build_dashboard.py --compare <nevo.json> <lawmate.json> --out <compare.html>
  --replace  דורס קובץ קיים (לעדכון לוח). בלעדיו קובץ קיים לא נדרס.
  python build_dashboard.py --selftest

מבנה ה-JSON: references/outputs.md בתיקיית הסקיל.
"""
import html
import json
import os
import re
import sys

try:
    sys.stdout.reconfigure(encoding="utf-8")
except Exception:
    pass

REPO_NAME = {"nevo": "נבו", "lawmate": "LawMate"}
STATUS = {
    "read": ("נקרא במלואו", "ok"),
    "unread": ("לא נקרא במלואו, לפתוח לפני שימוש", "warn"),
    "not_found": ("לא נמצא במאגר", "bad"),
}
WEIGHT = {"holding": "קביעה שפסק הדין נשען עליה", "dicta": "אמרת אגב", "doubt": "יש ספק אם הלכה או אמרת אגב"}
STAGE = {"done": "✓", "active": "⏳", "skipped": "–", "pending": ""}

CSS = """
:root{--bg:#f7f7f5;--card:#fff;--ink:#1d1d1f;--mute:#5f6368;--line:#dcdcd8;
--ok:#1e7d4f;--okbg:#e6f4ec;--warn:#9a5b00;--warnbg:#fff3df;--bad:#a8322d;--badbg:#fbe9e7;--acc:#2b4c7e;--accbg:#e8eef7}
@media (prefers-color-scheme:dark){:root{--bg:#161618;--card:#202023;--ink:#ececec;--mute:#a0a0a6;--line:#3a3a3f;
--ok:#6fd3a0;--okbg:#17352a;--warn:#f2b35c;--warnbg:#3a2c14;--bad:#f08a84;--badbg:#3d1d1b;--acc:#9bb8e6;--accbg:#1f2a3d}}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--ink);font-family:"Segoe UI",Arial,"David",sans-serif;line-height:1.55}
main{max-width:1100px;margin:0 auto;padding:24px 16px 48px}
h1{font-size:1.5rem;margin:0 0 4px}h2{font-size:1.15rem;margin:32px 0 12px;border-bottom:1px solid var(--line);padding-bottom:6px}
.meta{color:var(--mute);font-size:.92rem}
.stages{display:flex;flex-wrap:wrap;gap:8px;margin:18px 0}
.stage{border:1px solid var(--line);background:var(--card);border-radius:10px;padding:8px 12px;font-size:.9rem;min-width:110px;text-align:center}
.stage.done{border-color:var(--ok);background:var(--okbg)}.stage.active{border-color:var(--warn);background:var(--warnbg)}
.stage.skipped{opacity:.55}
.counts{display:flex;flex-wrap:wrap;gap:10px;margin:12px 0}
.count{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:10px 14px;min-width:140px}
.count b{display:block;font-size:1.4rem}
.grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(320px,1fr));gap:14px}
.card{background:var(--card);border:1px solid var(--line);border-radius:12px;padding:14px 16px}
.card h3{font-size:1rem;margin:0 0 6px}
.badge{display:inline-block;border-radius:999px;padding:2px 10px;font-size:.8rem;margin:2px 0 2px 6px}
.ok{color:var(--ok);background:var(--okbg)}.warn{color:var(--warn);background:var(--warnbg)}.bad{color:var(--bad);background:var(--badbg)}
.acc{color:var(--acc);background:var(--accbg)}
blockquote{margin:8px 0;padding:6px 12px;border-right:3px solid var(--acc);background:var(--accbg);border-radius:6px}
dl{margin:6px 0;font-size:.9rem}dt{color:var(--mute);float:right;clear:right;margin-left:6px}dd{margin:0 0 2px}
a{color:var(--acc);word-break:break-all}
ul{padding-right:20px}
table{width:100%;border-collapse:collapse;background:var(--card)}td,th{border:1px solid var(--line);padding:8px;vertical-align:top;text-align:right}
.cols{display:grid;grid-template-columns:repeat(auto-fit,minmax(280px,1fr));gap:14px}
"""


def e(x):
    return html.escape(str(x if x is not None else ""))


def link(u):
    u = (u or "").strip()
    if re.match(r"^https?://", u):
        return f'<a href="{e(u)}" target="_blank" rel="noopener">{e(u)}</a>'
    return '<span class="badge bad">אין קישור: לא קיים עד שנפתח במקור</span>'


def page(title, body):
    return (f'<!doctype html><html lang="he" dir="rtl"><head><meta charset="utf-8">'
            f'<meta name="viewport" content="width=device-width,initial-scale=1">'
            f'<title>{e(title)}</title><style>{CSS}</style></head><body><main>{body}</main></body></html>')


def stages_html(stages):
    if not stages:
        return ""
    items = []
    for s in stages:
        st = s.get("status", "pending")
        items.append(f'<div class="stage {e(st)}">{STAGE.get(st, "")} {e(s.get("name"))}</div>')
    return '<div class="stages">' + "".join(items) + "</div>"


def short_name(citation):
    """שם קצר למקור בטבלה: מראה המקום עד הצד השני ("נ'"), או עד 45 תווים."""
    c = (citation or "").strip()
    for sep in (" נ' ", " - "):
        if sep in c:
            return c.split(sep)[0].strip()
    return c if len(c) <= 45 else c[:45] + "…"


def source_card(s):
    label, cls = STATUS.get(s.get("status"), ("סטטוס לא ידוע", "bad"))
    badges = [f'<span class="badge {cls}">{e(label)}</span>']
    if s.get("verified"):
        badges.append('<span class="badge ok">אומת במאגר</span>')
    validity = s.get("validity") or "תוקף לא נבדק"
    badges.append(f'<span class="badge {"warn" if validity == "תוקף לא נבדק" else "acc"}">{e(validity)}</span>')
    parts = [f'<div class="card"><h3>{e(s.get("citation"))}</h3>', "".join(badges)]
    if s.get("status") == "read" and s.get("quote"):
        para = f' (פסקה {e(s.get("paragraph"))})' if s.get("paragraph") else ""
        parts.append(f"<blockquote>{e(s['quote'])}{para}</blockquote>")
    dl = []
    for key, name in (("court", "ערכאה"), ("date", "תאריך"), ("panel", "הרכב"), ("minority", "דעת מיעוט")):
        if s.get(key):
            dl.append(f"<dt>{name}:</dt><dd>{e(s[key])}</dd>")
    if s.get("weight"):
        dl.append(f"<dt>משקל:</dt><dd>{e(WEIGHT.get(s['weight'], s['weight']))}</dd>")
    if s.get("question_ids"):
        dl.append(f"<dt>שאלות:</dt><dd>{e(', '.join(map(str, s['question_ids'])))}</dd>")
    if dl:
        parts.append("<dl>" + "".join(dl) + "</dl>")
    if s.get("notes"):
        parts.append(f'<div class="meta">{e(s["notes"])}</div>')
    parts.append(f"<div>{link(s.get('link'))}</div></div>")
    return "".join(parts)


def build_single(d):
    repo = REPO_NAME.get(d.get("repo"), d.get("repo", ""))
    src = d.get("sources", [])
    n_read = sum(1 for s in src if s.get("status") == "read")
    n_unread = sum(1 for s in src if s.get("status") == "unread")
    n_valid = sum(1 for s in src if (s.get("validity") or "תוקף לא נבדק") != "תוקף לא נבדק")
    b = [f"<h1>מחקר {e(repo)}: {e(d.get('topic'))}</h1>",
         f'<div class="meta">{e(d.get("date"))} · מייצגים: {e(d.get("represent") or "לא צוין")} · '
         f'מטרה: {e(d.get("goal") or "לא צוינה")}</div>',
         stages_html(d.get("stages")),
         '<div class="counts">'
         f'<div class="count"><b>{len(src)}</b>מקורות</div>'
         f'<div class="count"><b>{n_read}</b>נקראו במלואם</div>'
         f'<div class="count"><b>{n_unread}</b>לא נקראו</div>'
         f'<div class="count"><b>{n_valid}</b>נבדק תוקף</div></div>']
    if d.get("questions"):
        b.append("<h2>השאלות שנחקרו</h2><table><tr><th>#</th><th>השאלה</th><th>מה נשלח למאגר</th></tr>")
        for q in d["questions"]:
            b.append(f"<tr><td>{e(q.get('id'))}</td><td>{e(q.get('text'))}</td><td>{e(q.get('query'))}</td></tr>")
        b.append("</table>")
    read = [s for s in src if s.get("status") == "read"]
    rest = [s for s in src if s.get("status") != "read"]
    if read:
        b.append("<h2>מקורות שנקראו במלואם</h2><div class='grid'>" + "".join(map(source_card, read)) + "</div>")
    if rest:
        b.append("<h2>נמצא ולא נקרא</h2><div class='grid'>" + "".join(map(source_card, rest)) + "</div>")
    names = {s.get("id"): s.get("citation", "") for s in src if s.get("id")}
    if d.get("counter"):
        b.append("<h2>הצד השני: למה זה עלול ליפול</h2><table><tr><th>הטענה</th><th>הסיכון</th><th>מקורות</th></tr>")
        for c in d["counter"]:
            b.append(f"<tr><td>{e(c.get('claim'))}</td><td>{e(c.get('risk'))}</td>"
                     f"<td>{e('; '.join(short_name(names.get(i, i)) for i in c.get('source_ids', [])))}</td></tr>")
        b.append("</table>")
    for key, title in (("gaps", "פערים והמשך"), ("limits", "מגבלות")):
        if d.get(key):
            b.append(f"<h2>{title}</h2><ul>" + "".join(f"<li>{e(x)}</li>" for x in d[key]) + "</ul>")
    return page(f"מחקר {repo}", "".join(b))


def norm(c):
    c = re.sub(r"[\"'״׳`]", "", c or "")
    c = re.sub(r"[\s\-–/\\.,()]+", "", c)
    return c


def bet(name):
    return ("ב-" if re.match(r"[A-Za-z]", name) else "ב") + name


def build_compare(a, b):
    na, nb = REPO_NAME.get(a.get("repo"), "א"), REPO_NAME.get(b.get("repo"), "ב")
    ia = {norm(s.get("citation")): s for s in a.get("sources", []) if s.get("citation")}
    ib = {norm(s.get("citation")): s for s in b.get("sources", []) if s.get("citation")}
    both = [k for k in ia if k in ib]
    only_a = [k for k in ia if k not in ib]
    only_b = [k for k in ib if k not in ia]

    def col(title, keys, src):
        rows = "".join(f"<li>{e(src[k].get('citation'))} "
                       f"<span class='badge {STATUS.get(src[k].get('status'), ('', 'bad'))[1]}'>"
                       f"{e(STATUS.get(src[k].get('status'), ('לא ידוע', ''))[0])}</span></li>" for k in keys)
        return f'<div class="card"><h3>{e(title)} ({len(keys)})</h3><ul>{rows or "<li>אין</li>"}</ul></div>'

    body = [f"<h1>השוואה: {e(na)} מול {e(nb)}</h1>",
            f'<div class="meta">{e(a.get("topic"))} · {e(a.get("date"))}</div>',
            '<p class="meta">ההשוואה היא בין רשימות המקורות בלבד, לפי מראה המקום. כל מסלול נשאר בקובץ שלו, '
            'והסטטוס של כל מקור הוא זה שנקבע במסלול שלו.</p>',
            '<div class="cols">', col("מופיע בשניהם", both, ia), col("רק " + bet(na), only_a, ia),
            col("רק " + bet(nb), only_b, ib), "</div>"]
    return page(f"השוואה {na} מול {nb}", "".join(body))


def load(p):
    with open(p, encoding="utf-8") as f:
        return json.load(f)


def write(out, text, replace=False):
    if os.path.exists(out) and not replace:
        print(f"הקובץ כבר קיים ולא יידרס: {out}", file=sys.stderr)
        sys.exit(2)
    with open(out, "w", encoding="utf-8") as f:
        f.write(text)
    print(f"נשמר: {out}")


def selftest():
    a = {"repo": "nevo", "topic": "בדיקה", "date": "30.11.26",
         "stages": [{"name": "קליטה", "status": "done"}, {"name": "חיפוש", "status": "active"}],
         "sources": [{"citation": 'ע"ע 1/00 פלוני', "status": "read", "quote": "<script>x</script>",
                      "paragraph": "12", "link": "https://example.org/a", "validity": "לא בוטל"},
                     {"citation": "בג\"ץ 2/00", "status": "unread", "link": "javascript:alert(1)"}]}
    b = {"repo": "lawmate", "topic": "בדיקה", "sources": [{"citation": "ע״ע 1/00 פלוני", "status": "unread"}]}
    a["counter"] = [{"claim": "ט", "risk": "ס", "source_ids": ["s1", "zz"]}]
    a["sources"][0]["id"] = "s1"
    h = build_single(a)
    assert "ע&quot;ע 1/00 פלוני" in h.split("הצד השני")[1] and ">s1<" not in h
    assert "<script>x" not in h and "&lt;script&gt;" in h, "escape"
    assert "javascript:" not in h, "קישור לא-http לא מוצג"
    assert "תוקף לא נבדק" in h and "נקרא במלואו" in h
    c = build_compare(a, b)
    assert "מופיע בשניהם (1)" in c and "רק בנבו (1)" in c and "רק ב-LawMate (0)" in c
    print("selftest: 5 בדיקות עברו")
    return 0


def main(argv):
    if argv[:1] == ["--selftest"]:
        return selftest()
    out = None
    replace = "--replace" in argv
    argv = [a for a in argv if a != "--replace"]
    if "--out" in argv:
        i = argv.index("--out")
        out = argv[i + 1] if i + 1 < len(argv) else None
        argv = argv[:i] + argv[i + 2:]
    if not out:
        print(__doc__)
        return 2
    if argv[:1] == ["--compare"] and len(argv) == 3:
        write(out, build_compare(load(argv[1]), load(argv[2])), replace)
        return 0
    if len(argv) == 1:
        write(out, build_single(load(argv[0])), replace)
        return 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
