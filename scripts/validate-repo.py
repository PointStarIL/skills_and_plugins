#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""בדיקת תקינות של ה-marketplace לפני מיזוג: frontmatter של כל סקיל, plugin.json ו-marketplace.json.

רץ אוטומטית ב-GitHub על כל PR ועל כל push ל-main (.github/workflows/validate.yml),
ואפשר להריץ אותו גם מקומית:  python3 scripts/validate-repo.py

מה נבדק:
  1. frontmatter של כל SKILL.md נפתח ב---- ונסגר ב----, ונפענח כ-YAML תקין.
     (סקיל שה-YAML שלו שבור נטען בלי שם ובלי תיאור, בלי שום הודעה. כך קרה עם
     גרשיים לא מוסלשים ב-יו"ר, ועם "כאשר: " בתיאור שלא היה במירכאות.)
  2. יש name ו-description, description הוא מחרוזת עד 1024 תווים, ו-name תואם לשם התיקייה.
  3. אין מפתחות שאינם במפרט (name, description, license, compatibility, metadata, allowed-tools).
     בפרט אין version ברמה העליונה; הגרסה של הסקיל נשמרת ב-metadata.version.
  4. לכל חבילה ב-plugins/ יש .claude-plugin/plugin.json תקין, name שתואם לתיקייה, ו-version מפורש.
  5. marketplace.json תקין, כל source קיים, אין שמות כפולים, ואין version ברשומות.
  6. לכל SKILL.md יש metadata.version.
  7. קישור יחסי לקובץ references/ מתוך SKILL.md מצביע על קובץ קיים.
  8. הספירה "כוללת N סקיילים" בתיאור ב-plugin.json וב-marketplace.json תואמת למספר תיקיות
     הסקיל. תיאור בלי ספירה: אזהרה בלבד.
  9. מקף ארוך (U+2014) או מקף בינוני (U+2013) ב-SKILL.md של חבילות marcus-law-*: אזהרה בלבד, כי ב-main
     יש עדיין קבצים כאלה.
 10. מול origin/main (נקודת ההתפצלות, כשיש git ו-origin/main):
     א. שינוי בקובץ תחת plugins/<p>/ בלי שינוי version ב-plugin.json הוא שגיאה.
     ב. version שהשתנה חייב כותרת "## [X.Y.Z]" תואמת ב-plugins/<p>/CHANGELOG.md.
     ג. אין הורדת גרסה ואין דילוג (1.0.0 עובר ל-1.0.1, 1.1.0 או 2.0.0 בלבד).
     החבילה klear מדולגת בבדיקות האלה (ה-CHANGELOG שלה מנוהל בכלי הבנייה של Klear),
     וכך גם _template-plugin. בלי git או בלי origin/main הבדיקות האלה מדולגות בהודעה.
     אפשר להחליף את הבסיס במשתנה הסביבה VALIDATE_BASE_REF.
 11. קובצי references משותפים (SHARED_REFS, למשל external-content.md) זהים בכל החבילות שבהן הם
     קיימים, כי חבילה לא יכולה לקרוא קובץ מחבילה אחרת וכל חבילה מחזיקה עותק.
 12. הפניה ב-${CLAUDE_PLUGIN_ROOT}/references/... מצביעה על קובץ בחבילה עצמה, לא בחבילה אחרת.
 13. סוכן ב-agents/ בלי בלוק <example> בתיאור: אזהרה בלבד (הדוגמאות משפרות את ההפעלה האוטומטית).

קוד יציאה 0 כשהכול תקין (גם כשיש אזהרות), 1 כשיש שגיאה. כל שגיאה ואזהרה מודפסת עם הקובץ והסיבה.
"""
import glob
import json
import os
import re
import subprocess
import sys

try:
    import yaml
except ImportError:
    print("חסרה הספרייה PyYAML (pip install pyyaml)")
    sys.exit(2)

try:
    sys.stdout.reconfigure(encoding="utf-8")
except Exception:
    pass

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
ALLOWED = {"name", "description", "license", "compatibility", "metadata", "allowed-tools"}
FRONTMATTER = re.compile(r"\A---\r?\n(.*?)\r?\n---\r?\n", re.S)
TEMPLATE = "_template-plugin"
# חבילות שה-CHANGELOG והגרסה שלהן מנוהלים בכלי בנייה חיצוני, ולכן מדולגות בבדיקות מול main
EXTERNAL_VERSIONING = {"klear"}
# קבצים שיש מהם עותק זהה בכל חבילה שקוראת תוכן חיצוני
SHARED_REFS = ("external-content.md",)
DASHES = ("\u2014", "\u2013")  # מקף ארוך, מקף בינוני
REF_LINK = re.compile(r"(?:\$\{CLAUDE_PLUGIN_ROOT\}/)?(?:[A-Za-z0-9_.-]+/)*references/[A-Za-z0-9_./-]*[A-Za-z0-9_-]")
COUNT = re.compile(r"כוללת\s+(?:(\d+)\s+(?:סקיילים|סקילים)|(סקיל אחד|סקייל אחד))")

errors = []
warnings = []
dash_hits = {}


def err(path, msg):
    errors.append((os.path.relpath(path, ROOT), msg))


def warn(path, msg):
    warnings.append((os.path.relpath(path, ROOT), msg))


def check_skill(path):
    with open(path, encoding="utf-8") as f:
        text = f.read()
    m = FRONTMATTER.match(text)
    if not m:
        err(path, "אין frontmatter: הקובץ חייב להתחיל ב---- ולסגור את ה-frontmatter ב----")
        return
    try:
        data = yaml.safe_load(m.group(1))
    except yaml.YAMLError as e:
        mark = getattr(e, "problem_mark", None)
        where = f" (שורה {mark.line + 2})" if mark else ""
        err(path, f"ה-YAML ב-frontmatter לא מפוענח{where}. בדרך כלל: גרשיים בתוך description שעטוף "
                  f"בגרשיים (יו\"ר, ע\"א), או נקודתיים ורווח בתיאור בלי מירכאות. עוטפים בגרש בודד: '...'")
        return
    if not isinstance(data, dict):
        err(path, "ה-frontmatter אינו מבנה של מפתחות וערכים")
        return
    extra = set(data) - ALLOWED
    if "version" in extra:
        err(path, "version ברמה העליונה אסור (מפיל העלאה). הגרסה נשמרת ב-metadata.version")
        extra.discard("version")
    if extra:
        err(path, f"מפתחות שאינם במפרט: {', '.join(sorted(extra))}")
    name, desc = data.get("name"), data.get("description")
    if not name:
        err(path, "חסר name")
    elif name != os.path.basename(os.path.dirname(path)):
        err(path, f"name ({name}) שונה משם התיקייה ({os.path.basename(os.path.dirname(path))})")
    if not isinstance(desc, str) or not desc.strip():
        err(path, "חסר description, או שהוא אינו מחרוזת")
    elif len(desc) > 1024:
        err(path, f"description ארוך מ-1024 תווים ({len(desc)})")
    meta = data.get("metadata")
    if not isinstance(meta, dict) or not str(meta.get("version") or "").strip():
        err(path, "חסר metadata.version (CLAUDE.md, סעיף 3: גרסת הסקיל נשמרת תחת metadata)")
    check_skill_body(path, text)


def check_skill_body(path, text):
    skill_dir = os.path.dirname(path)
    skills_dir = os.path.dirname(skill_dir)
    plugin_dir = os.path.dirname(skills_dir)
    if os.path.basename(plugin_dir).startswith("marcus-law-"):
        n = sum(text.count(d) for d in DASHES)
        if n:
            dash_hits[os.path.relpath(path, ROOT)] = n
    seen = set()
    for m in REF_LINK.finditer(text):
        ref = m.group(0)
        if ref in seen:
            continue
        seen.add(ref)
        if ref.startswith("${CLAUDE_PLUGIN_ROOT}/"):
            own = os.path.normpath(os.path.join(plugin_dir, ref.split("/", 1)[1]))
            if not os.path.exists(own):
                err(path, f"קישור שבור: {ref} לא נמצא בחבילה עצמה. ${{CLAUDE_PLUGIN_ROOT}} מצביע על "
                          f"החבילה המותקנת, ועותק בחבילה אחרת אינו נגיש בזמן ריצה")
            continue
        else:
            candidates = [os.path.join(skill_dir, ref), os.path.join(skills_dir, ref), os.path.join(plugin_dir, ref)]
        if any(os.path.exists(os.path.normpath(c)) for c in candidates):
            continue
        # הפניה לקובץ של סקיל אחר (גם בחבילה אחרת), למשל references/template.docx של hebrew-docx-engine
        tail = ref[ref.index("references/"):]
        if glob.glob(os.path.join(ROOT, "plugins", "*", "skills", "*", tail)) or \
                glob.glob(os.path.join(ROOT, "plugins", "*", tail)):
            continue
        err(path, f"קישור שבור: {ref} לא נמצא (לא בסקיל, לא בחבילה ולא בסקיל אחר)")


def check_shared_refs(plugins):
    for name in SHARED_REFS:
        copies = {}
        for pdir in plugins:
            f = os.path.join(pdir, "references", name)
            if os.path.isfile(f):
                with open(f, "rb") as fh:
                    copies[f] = fh.read()
        if len(set(copies.values())) > 1:
            first = sorted(copies)[0]
            for f in sorted(copies):
                if copies[f] != copies[first]:
                    err(f, f"שונה מהעותק ב-{os.path.relpath(first, ROOT)}. {name} הוא עותק זהה בכל "
                           f"חבילה; משנים את כל העותקים באותו PR")


def check_agents(pdir):
    for f in sorted(glob.glob(os.path.join(pdir, "agents", "*.md"))):
        with open(f, encoding="utf-8") as fh:
            text = fh.read()
        m = FRONTMATTER.match(text)
        if not m:
            err(f, "לסוכן אין frontmatter")
            continue
        try:
            data = yaml.safe_load(m.group(1)) or {}
        except yaml.YAMLError:
            err(f, "ה-YAML ב-frontmatter של הסוכן לא מפוענח")
            continue
        if "<example>" not in str(data.get("description", "")):
            warn(f, "לסוכן אין בלוק <example> בתיאור. שתיים או שלוש דוגמאות בעברית משפרות את ההפעלה האוטומטית")


def check_plugin(pdir):
    pj = os.path.join(pdir, ".claude-plugin", "plugin.json")
    if not os.path.isfile(pj):
        err(pdir, "חסר .claude-plugin/plugin.json")
        return None
    try:
        with open(pj, encoding="utf-8") as f:
            data = json.load(f)
    except json.JSONDecodeError as e:
        err(pj, f"JSON לא תקין: {e}")
        return None
    if data.get("name") != os.path.basename(pdir):
        err(pj, f"name ({data.get('name')}) שונה משם התיקייה ({os.path.basename(pdir)})")
    if not data.get("version"):
        err(pj, "חסר version. כל חבילה חייבת גרסה מפורשת (CLAUDE.md, סעיף 3)")
    check_count(pj, os.path.basename(pdir), data.get("description", ""), count_skills(pdir))
    return data


def count_skills(pdir):
    return len(glob.glob(os.path.join(pdir, "skills", "*", "SKILL.md")))


def check_count(path, name, desc, actual):
    m = COUNT.search(desc or "")
    if not m:
        warn(path, f"{name}: אין ספירה בנוסח \"כוללת N סקיילים\" בתיאור, ולכן הספירה לא נבדקה (יש {actual})")
        return
    stated = int(m.group(1)) if m.group(1) else 1
    if stated != actual:
        err(path, f"{name}: התיאור אומר {stated} סקיילים, ובתיקייה skills/ יש {actual}")


def check_marketplace():
    mp = os.path.join(ROOT, ".claude-plugin", "marketplace.json")
    try:
        with open(mp, encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, json.JSONDecodeError) as e:
        err(mp, f"לא נקרא: {e}")
        return
    seen = set()
    for p in data.get("plugins", []):
        n = p.get("name")
        if n in seen:
            err(mp, f"שם כפול: {n}")
        seen.add(n)
        if "version" in p:
            err(mp, f"{n}: אסור version ברשומת ה-marketplace (קובע plugin.json)")
        src = os.path.normpath(os.path.join(ROOT, p.get("source", "")))
        if not os.path.isdir(src):
            err(mp, f"{n}: התיקייה {p.get('source')} לא קיימת")
            continue
        check_count(mp, n, p.get("description", ""), count_skills(src))


def git(*args):
    r = subprocess.run(["git", "-C", ROOT, *args], capture_output=True, text=True, encoding="utf-8")
    if r.returncode != 0:
        raise RuntimeError(r.stderr.strip() or f"git {' '.join(args)} נכשל")
    return r.stdout


def parse_version(v):
    m = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", str(v or "").strip())
    return tuple(int(x) for x in m.groups()) if m else None


def check_against_base(plugins):
    """בדיקות מול origin/main: שינוי בלי גרסה, גרסה בלי CHANGELOG, הורדה ודילוג."""
    ref = os.environ.get("VALIDATE_BASE_REF", "origin/main")
    try:
        git("rev-parse", "--verify", "--quiet", ref + "^{commit}")
        base = git("merge-base", "HEAD", ref).strip()
        changed = set(git("diff", "--name-only", base).split("\n"))
        changed |= set(git("ls-files", "--others", "--exclude-standard").split("\n"))
    except (OSError, RuntimeError) as e:
        print(f"ℹ בדיקות הגרסה מול {ref} דולגו: {e or 'אין git'}")
        return
    changed.discard("")
    for pdir in plugins:
        name = os.path.basename(pdir)
        if name == TEMPLATE or name in EXTERNAL_VERSIONING:
            continue
        pj = os.path.join(pdir, ".claude-plugin", "plugin.json")
        try:
            with open(pj, encoding="utf-8") as f:
                cur = json.load(f).get("version")
        except (OSError, json.JSONDecodeError):
            continue  # כבר דווח ב-check_plugin
        rel_pj = f"plugins/{name}/.claude-plugin/plugin.json"
        try:
            old = json.loads(git("show", f"{base}:{rel_pj}")).get("version")
        except (RuntimeError, json.JSONDecodeError):
            old = None  # חבילה חדשה, או plugin.json לא קריא בבסיס
        touched = sorted(f for f in changed if f.startswith(f"plugins/{name}/"))
        if old is not None and cur == old:
            if touched:
                more = f" ועוד {len(touched) - 3}" if len(touched) > 3 else ""
                err(pj, f"{name}: יש שינויים מול {ref} ({', '.join(touched[:3])}{more}) בלי העלאת version "
                        f"(נשאר {cur}). שינוי בלי העלאת גרסה לא מגיע לאף מחשב (CLAUDE.md, סעיף 3)")
            continue
        # הגרסה השתנתה, או שזו חבילה חדשה
        cl = os.path.join(pdir, "CHANGELOG.md")
        try:
            with open(cl, encoding="utf-8") as f:
                cl_text = f.read()
        except OSError:
            cl_text = None
        if cl_text is None:
            err(cl, f"{name}: הגרסה {cur} חדשה, ואין CHANGELOG.md בחבילה")
        elif not re.search(r"^## \[" + re.escape(str(cur)) + r"\]", cl_text, re.M):
            err(cl, f"{name}: הגרסה עלתה ל-{cur}, ואין רשומה \"## [{cur}]\" ב-CHANGELOG.md")
        if old is None:
            continue
        o, c = parse_version(old), parse_version(cur)
        if not o or not c:
            continue
        if c < o:
            err(pj, f"{name}: הגרסה ירדה מ-{old} ל-{cur} (מול {ref}). אסור להוריד גרסה")
        elif c not in {(o[0], o[1], o[2] + 1), (o[0], o[1] + 1, 0), (o[0] + 1, 0, 0)}:
            err(pj, f"{name}: דילוג גרסה מ-{old} ל-{cur}. הבאות המותרות: "
                    f"{o[0]}.{o[1]}.{o[2] + 1}, {o[0]}.{o[1] + 1}.0 או {o[0] + 1}.0.0")


def main():
    plugins = sorted(d for d in glob.glob(os.path.join(ROOT, "plugins", "*")) if os.path.isdir(d))
    n_skills = 0
    for pdir in plugins:
        if os.path.basename(pdir) == TEMPLATE:
            continue
        check_plugin(pdir)
        check_agents(pdir)
        for sk in sorted(glob.glob(os.path.join(pdir, "skills", "*", "SKILL.md"))):
            n_skills += 1
            check_skill(sk)
    check_shared_refs(plugins)
    check_marketplace()
    check_against_base(plugins)
    if dash_hits:
        total = sum(dash_hits.values())
        warnings.append(("plugins/marcus-law-*/skills/*/SKILL.md",
                         f"{total} מקפים ארוכים או בינוניים ב-{len(dash_hits)} קבצים: " +
                         ", ".join(f"{p} ({n})" for p, n in sorted(dash_hits.items()))))
    if warnings:
        print(f"{len(warnings)} אזהרות (לא חוסמות):\n")
        for path, msg in warnings:
            print(f"⚠ {path}\n    {msg}")
        print()
    if errors:
        print(f"נמצאו {len(errors)} שגיאות:\n")
        for path, msg in errors:
            print(f"✗ {path}\n    {msg}")
        return 1
    print(f"✓ הכול תקין: {len(plugins) - 1} חבילות, {n_skills} סקיילים, marketplace.json")
    return 0


if __name__ == "__main__":
    sys.exit(main())
