#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""בונה לוח מצב (HTML עצמאי ב-RTL) וגרסת Markdown מקובץ JSON.

שימוש:
    python3 build_status_dashboard.py data.json --html out.html --md out.md

מבנה ה-JSON (כל השדות פרט ל-columns ו-rows אופציונליים):
{
  "title": "לוח מצב תיקים",
  "generated": "5.12.26",
  "summary": [{"label": "באיחור", "count": 2, "color": "red"}, ...],
  "summary_text": "32 תיקים פתוחים, 6 השבוע",
  "reviewer_note": {"read": ["..."], "not_read": ["..."], "check": ["..."]},
  "charts": [{"title": "...", "bars": [{"label": "...", "value": 3, "color": "orange"}]}],
  "columns": [{"key": "case", "label": "תיק"}, {"key": "url", "label": "קישור", "type": "link"}],
  "filter_key": "band",
  "rows": [{"case": "73", "band": "באיחור", "_color": "red", ...}],
  "next_steps": ["..."]
}

עקרונות האבטחה (ראה references/dashboard-layout.md):
- כל מחרוזת שמגיעה מבחוץ מקודדת ב-html.escape לפני שהיא נכנסת ל-HTML.
- נתוני הטבלה מוטמעים כ-JSON בתגית <script type="application/json">, כש-"</" מוחלף ב-"<\\/",
  "<!--" מקודד, ו-U+2028/U+2029 מקודדים. ה-JS קורא אותם ב-JSON.parse וכותב לתאים ב-textContent בלבד.
- קישור נשמר רק אם הסכמה שלו http, https או mailto. אחרת הוא מוסר כבר כאן, ונבדק שוב בדפדפן.
- צבעים רק מתוך הפלטה הקבועה. צבע אחר הופך לאפור.
- אין CDN, אין פונטים חיצוניים, אין אנימציות.
"""
import argparse
import html
import json
import sys
from urllib.parse import urlparse

PALETTE = {
    "red": "#c62828",
    "orange": "#ef6c00",
    "yellow": "#f9a825",
    "green": "#2e7d32",
    "gray": "#757575",
    "blue": "#1565c0",
}
EMOJI = {"red": "🔴", "orange": "🟠", "yellow": "🟡", "green": "🟢", "gray": "⚪", "blue": "🔵"}
SAFE_SCHEMES = {"http", "https", "mailto"}
MAX_CHARTS = 2
BAR_WIDTH = 20


def esc(value):
    return html.escape("" if value is None else str(value), quote=True)


def color_of(name):
    return name if name in PALETTE else "gray"


def safe_url(value):
    if not isinstance(value, str):
        return None
    v = value.strip()
    # תווי בקרה ורווחים בתוך הסכמה הם טריק מוכר לעקיפה ("java\tscript:")
    if any(ord(c) < 32 for c in v):
        return None
    try:
        scheme = urlparse(v).scheme.lower()
    except ValueError:
        return None
    return v if scheme in SAFE_SCHEMES else None


def json_for_script(obj):
    text = json.dumps(obj, ensure_ascii=False)
    text = text.replace("</", "<\\/").replace("<!--", "\\u003c!--")
    text = text.replace("\u2028", "\\u2028").replace("\u2029", "\\u2029")
    return text


def clean_rows(columns, rows):
    link_keys = {c["key"] for c in columns if c.get("type") == "link"}
    out = []
    for row in rows:
        r = {}
        for c in columns:
            k = c["key"]
            v = row.get(k)
            if k in link_keys:
                r[k] = safe_url(v)
            else:
                r[k] = "" if v is None else str(v)
        r["_color"] = color_of(row.get("_color"))
        out.append(r)
    return out


def svg_chart(chart):
    bars = chart.get("bars") or []
    if not bars:
        return ""
    maxv = max((b.get("value") or 0) for b in bars) or 1
    row_h, label_w, bar_max = 26, 160, 300
    height = row_h * len(bars) + 10
    width = label_w + bar_max + 60
    parts = [
        '<figure class="chart"><figcaption>%s</figcaption>' % esc(chart.get("title")),
        '<svg role="img" width="%d" height="%d" viewBox="0 0 %d %d" xmlns="http://www.w3.org/2000/svg">'
        % (width, height, width, height),
    ]
    for i, b in enumerate(bars):
        val = b.get("value") or 0
        w = int(bar_max * val / maxv) if val else 0
        y = 5 + i * row_h
        col = PALETTE[color_of(b.get("color"))]
        # RTL: התווית מימין, הפס גדל שמאלה
        parts.append(
            '<text x="%d" y="%d" text-anchor="end" font-size="13">%s</text>'
            % (width - 4, y + 16, esc(b.get("label")))
        )
        parts.append(
            '<rect x="%d" y="%d" width="%d" height="18" fill="%s"></rect>'
            % (width - label_w - w, y + 2, w, col)
        )
        parts.append(
            '<text x="%d" y="%d" text-anchor="end" font-size="12">%s</text>'
            % (width - label_w - w - 4, y + 16, esc(val))
        )
    parts.append("</svg></figure>")
    return "".join(parts)


def summary_html(data):
    items = data.get("summary") or []
    chips = []
    for it in items:
        col = PALETTE[color_of(it.get("color"))]
        chips.append(
            '<span class="chip" style="border-color:%s"><b style="color:%s">%s</b> %s</span>'
            % (col, col, esc(it.get("count")), esc(it.get("label")))
        )
    text = data.get("summary_text")
    line = '<p class="summary-text">%s</p>' % esc(text) if text else ""
    return '<section class="summary">%s%s</section>' % ("".join(chips), line)


def note_html(note):
    if not note:
        return ""
    blocks = []
    for key, title in (("read", "מה נקרא"), ("not_read", "מה לא נקרא"), ("check", "מה לבדוק לפני שמסתמכים")):
        vals = note.get(key) or []
        if vals:
            lis = "".join("<li>%s</li>" % esc(v) for v in vals)
            blocks.append("<h3>%s</h3><ul>%s</ul>" % (title, lis))
    return '<section class="note">%s</section>' % "".join(blocks)


def next_html(steps):
    if not steps:
        return ""
    lis = "".join("<li>%s</li>" % esc(s) for s in steps)
    return '<section class="next"><h2>מה הלאה</h2><ol>%s</ol></section>' % lis


CSS = """
body{font-family:Arial,"Segoe UI",sans-serif;margin:1.5rem;color:#212121;background:#fff}
h1{font-size:1.3rem;margin:0 0 .75rem}
h2{font-size:1.1rem}
h3{font-size:.95rem;margin:.4rem 0}
.summary{margin:.5rem 0 1rem}
.chip{display:inline-block;border:2px solid #757575;border-radius:4px;padding:.2rem .6rem;margin:0 0 .4rem .4rem;font-size:1rem}
.summary-text{font-size:1rem;margin:.4rem 0}
.note{background:#f5f5f5;border-right:4px solid #1565c0;padding:.5rem 1rem;margin-bottom:1rem}
.charts{display:flex;flex-wrap:wrap;gap:1.5rem}
.chart figcaption{font-weight:bold;margin-bottom:.3rem}
.controls{margin:1rem 0 .5rem}
.controls input,.controls select{font-size:.95rem;padding:.2rem .4rem;margin-left:.5rem}
table{border-collapse:collapse;width:100%;font-size:.9rem}
th,td{border:1px solid #e0e0e0;padding:.3rem .5rem;text-align:right;vertical-align:top}
th{background:#eeeeee;cursor:pointer;user-select:none}
td.mark{width:.4rem;padding:0}
td:last-child{max-width:28rem}
"""

JS = r"""
(function(){
  var data = JSON.parse(document.getElementById('dash-data').textContent);
  var palette = data.palette, cols = data.columns, rows = data.rows;
  var tbody = document.getElementById('rows'), head = document.getElementById('head');
  var q = document.getElementById('q'), sel = document.getElementById('f');
  var sortKey = null, sortDir = 1;
  function safeHref(v){
    if (typeof v !== 'string') return null;
    try { var u = new URL(v); } catch(e) { return null; }
    return (u.protocol === 'http:' || u.protocol === 'https:' || u.protocol === 'mailto:') ? u.href : null;
  }
  var trh = document.createElement('tr');
  trh.appendChild(document.createElement('th'));
  cols.forEach(function(c){
    var th = document.createElement('th');
    th.textContent = c.label;
    th.addEventListener('click', function(){
      if (sortKey === c.key) { sortDir = -sortDir; } else { sortKey = c.key; sortDir = 1; }
      render();
    });
    trh.appendChild(th);
  });
  head.appendChild(trh);
  if (data.filter_key && sel) {
    var seen = {};
    rows.forEach(function(r){ var v = r[data.filter_key]; if (v && !seen[v]) { seen[v] = 1;
      var o = document.createElement('option'); o.value = v; o.textContent = v; sel.appendChild(o); } });
  } else if (sel) { sel.style.display = 'none'; }
  function render(){
    var text = (q.value || '').toLowerCase(), fv = sel ? sel.value : '';
    var list = rows.filter(function(r){
      if (fv && r[data.filter_key] !== fv) return false;
      if (!text) return true;
      return cols.some(function(c){ return String(r[c.key] || '').toLowerCase().indexOf(text) !== -1; });
    });
    if (sortKey) list.sort(function(a,b){
      var x = String(a[sortKey] || ''), y = String(b[sortKey] || '');
      return x.localeCompare(y, 'he', {numeric:true}) * sortDir;
    });
    while (tbody.firstChild) tbody.removeChild(tbody.firstChild);
    list.forEach(function(r){
      var tr = document.createElement('tr');
      var m = document.createElement('td'); m.className = 'mark';
      m.style.background = palette[r._color] || palette.gray; tr.appendChild(m);
      cols.forEach(function(c){
        var td = document.createElement('td'), v = r[c.key];
        if (c.type === 'link') {
          var h = safeHref(v);
          if (h) { var a = document.createElement('a'); a.href = h; a.rel = 'noopener noreferrer';
            a.textContent = c.link_text || 'פתח'; td.appendChild(a); }
        } else { td.textContent = v == null ? '' : String(v); }
        tr.appendChild(td);
      });
      tbody.appendChild(tr);
    });
    document.getElementById('count').textContent = list.length + ' / ' + rows.length;
  }
  q.addEventListener('input', render);
  if (sel) sel.addEventListener('change', render);
  render();
})();
"""


def build_html(data):
    columns = [{"key": str(c["key"]), "label": str(c.get("label", c["key"])),
                **({"type": "link"} if c.get("type") == "link" else {}),
                **({"link_text": str(c["link_text"])} if c.get("link_text") else {})}
               for c in data.get("columns", [])]
    rows = clean_rows(columns, data.get("rows", []))
    payload = {"columns": columns, "rows": rows, "palette": PALETTE,
               "filter_key": data.get("filter_key") if data.get("filter_key") in {c["key"] for c in columns} else None}
    charts = (data.get("charts") or [])[:MAX_CHARTS]
    charts_html = '<section class="charts">%s</section>' % "".join(svg_chart(c) for c in charts) if charts else ""
    title = esc(data.get("title", "לוח מצב"))
    generated = esc(data.get("generated", ""))
    return """<!DOCTYPE html>
<html lang="he" dir="rtl">
<head>
<meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data:">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>%(title)s</title>
<style>%(css)s</style>
</head>
<body>
<h1>%(title)s · %(generated)s</h1>
%(summary)s
%(note)s
%(charts)s
<section>
<div class="controls"><input id="q" type="search" placeholder="סינון חופשי"><select id="f"><option value="">הכול</option></select><span id="count"></span></div>
<table><thead id="head"></thead><tbody id="rows"></tbody></table>
</section>
%(next)s
<script type="application/json" id="dash-data">%(data)s</script>
<script>%(js)s</script>
</body>
</html>
""" % {
        "title": title, "generated": generated, "css": CSS,
        "summary": summary_html(data), "note": note_html(data.get("reviewer_note")),
        "charts": charts_html, "next": next_html(data.get("next_steps")),
        "data": json_for_script(payload), "js": JS,
    }


def md_cell(v):
    s = "" if v is None else str(v)
    s = s.replace("\r", " ").replace("\n", " ").replace("|", "\\|")
    return s.replace("<", "&lt;").replace(">", "&gt;")


def bar_line(items):
    if not items:
        return ""
    maxv = max((it.get("count") or it.get("value") or 0) for it in items) or 1
    parts = []
    for it in items:
        v = it.get("count", it.get("value")) or 0
        n = max(1, round(BAR_WIDTH * v / maxv)) if v else 0
        parts.append("%s %s %s %s" % (EMOJI[color_of(it.get("color"))], md_cell(it.get("label")), "█" * n, v))
    return "  ".join(parts)


def build_md(data):
    out = ["# %s · %s" % (md_cell(data.get("title", "לוח מצב")), md_cell(data.get("generated", ""))), ""]
    if data.get("summary"):
        out += [bar_line(data["summary"]), ""]
    if data.get("summary_text"):
        out += [md_cell(data["summary_text"]), ""]
    note = data.get("reviewer_note") or {}
    for key, title in (("read", "מה נקרא"), ("not_read", "מה לא נקרא"), ("check", "מה לבדוק לפני שמסתמכים")):
        if note.get(key):
            out.append("**%s:**" % title)
            out += ["- %s" % md_cell(v) for v in note[key]]
            out.append("")
    for chart in (data.get("charts") or [])[:MAX_CHARTS]:
        bars = chart.get("bars") or []
        if not bars:
            continue
        out += ["**%s**" % md_cell(chart.get("title")), "", "```"]
        maxv = max((b.get("value") or 0) for b in bars) or 1
        for b in bars:
            v = b.get("value") or 0
            n = max(1, round(BAR_WIDTH * v / maxv)) if v else 0
            out.append("%s %s %s %s" % (EMOJI[color_of(b.get("color"))], "█" * n, v, md_cell(b.get("label"))))
        out += ["```", ""]
    cols = data.get("columns") or []
    if cols:
        out.append("| | " + " | ".join(md_cell(c.get("label", c["key"])) for c in cols) + " |")
        out.append("|---|" + "---|" * len(cols))
        for r in data.get("rows") or []:
            cells = []
            for c in cols:
                v = r.get(c["key"])
                if c.get("type") == "link":
                    u = safe_url(v)
                    cells.append("[%s](%s)" % (md_cell(c.get("link_text", "פתח")), u.replace(")", "%29").replace(" ", "%20")) if u else "")
                else:
                    cells.append(md_cell(v))
            out.append("| %s | %s |" % (EMOJI[color_of(r.get("_color"))], " | ".join(cells)))
        out.append("")
    if data.get("next_steps"):
        out.append("**מה הלאה:**")
        out += ["%d. %s" % (i + 1, md_cell(s)) for i, s in enumerate(data["next_steps"])]
        out.append("")
    return "\n".join(out)


def main():
    ap = argparse.ArgumentParser(description="לוח מצב HTML ו-Markdown מקובץ JSON")
    ap.add_argument("data")
    ap.add_argument("--html", required=True)
    ap.add_argument("--md")
    a = ap.parse_args()
    with open(a.data, encoding="utf-8") as f:
        data = json.load(f)
    if not isinstance(data.get("columns"), list) or not isinstance(data.get("rows"), list):
        print("חסרים columns או rows ב-JSON", file=sys.stderr)
        return 1
    if len(data.get("charts") or []) > MAX_CHARTS:
        print("אזהרה: יותר משני תרשימים; נשמרו רק השניים הראשונים", file=sys.stderr)
    with open(a.html, "w", encoding="utf-8") as f:
        f.write(build_html(data))
    if a.md:
        with open(a.md, "w", encoding="utf-8") as f:
            f.write(build_md(data))
    print("נכתב: %s%s" % (a.html, (" , " + a.md) if a.md else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
