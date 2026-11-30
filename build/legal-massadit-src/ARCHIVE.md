# ארכיון: הריפו morifergan/legal-massadit

עותק של הריפו `morifergan/legal-massadit` כפי שהיה ב-30.11.26 (commit `ade2557`, "Release 1.2.0 (PROD)"),
לפני שהריפו החיצוני נמחק. כאן נשמרים המקורות שאינם חלק מהחבילה המותקנת: קוד השרת ומניפסט ה-mcpb
(`plugin-src/`), סקריפטי הבנייה והפרסום (`Build-*.ps1`, `Publish-Update.ps1`), מודול הנהלת החשבונות
בגרסת הפיתוח (`tools/`), הבדיקות (`tests/`) ודוגמאות JSON (`templates/samples/`).

- **החבילה המותקנת** נמצאת ב-`plugins/legal-massadit-all/` ומשם היא מופצת. התיקייה הזו אינה מופצת.
- `.claude-plugin/marketplace.json` שכאן הוא ה-marketplace של הריפו הישן, נשמר לתיעוד בלבד ואינו בשימוש.
- `legal-massadit-history.bundle` הוא כל היסטוריית ה-git של הריפו (10 commits). שחזור:
  `git clone legal-massadit-history.bundle legal-massadit`
- הסקריפטים `Publish-Update.ps1` ו-`Build-*.ps1` נכתבו לריפו הישן (PR, תגית ו-Release שם). אל תריצו
  אותם מול הריפו הזה; עדכון של החבילה כאן עובר בזרימה הרגילה שב-`CLAUDE.md`.
- לפי ה-README המקורי, הקבצים כוללים את סיסמת מסד הנתונים של ליגל ורשימת מילים פנימיות של המשרד.
  לכן הריפו הזה חייב להישאר פרטי.
