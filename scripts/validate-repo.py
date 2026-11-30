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

קוד יציאה 0 כשהכול תקין, 1 כשיש שגיאה. כל שגיאה מודפסת עם הקובץ והסיבה.
"""
import glob
import json
import os
import re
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

errors = []


def err(path, msg):
    errors.append((os.path.relpath(path, ROOT), msg))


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
    return data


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


def main():
    plugins = sorted(d for d in glob.glob(os.path.join(ROOT, "plugins", "*")) if os.path.isdir(d))
    n_skills = 0
    for pdir in plugins:
        if os.path.basename(pdir) == TEMPLATE:
            continue
        check_plugin(pdir)
        for sk in sorted(glob.glob(os.path.join(pdir, "skills", "*", "SKILL.md"))):
            n_skills += 1
            check_skill(sk)
    check_marketplace()
    if errors:
        print(f"נמצאו {len(errors)} שגיאות:\n")
        for path, msg in errors:
            print(f"✗ {path}\n    {msg}")
        return 1
    print(f"✓ הכול תקין: {len(plugins) - 1} חבילות, {n_skills} סקיילים, marketplace.json")
    return 0


if __name__ == "__main__":
    sys.exit(main())
