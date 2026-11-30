# CHANGELOG — legal-massadit-all

תיעוד השינויים בחבילה. הפורמט לפי [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
המספור לפי [Semantic Versioning](https://semver.org).

המספר כאן הוא גרסת **החבילה** ב-`.claude-plugin/plugin.json`, שהיא יחידת ההפצה.

---

## [1.1.0] - ממתין לאישור

### נוסף
- `legal-accounting`: סקיל חדש להנהלת חשבונות בליגל. דוחות וקריאה (חייבים, תזרים, הכנסות, מע"מ, פקדונות, כרטסת ועוד), מצב חשבון של תיק, ויצירת טיוטות של חשבונית מס, קבלה, קבלת פקדון וזיכוי, וחשבון עסקה. ההפקה, המספור והחתימה נשארים בליגל.
- `legal-organize-client`: סקיל חדש לסידור תיק לקוח בליגל מקצה לקצה, דרך `ScanClientFolder` ו-`OrganizeCase`.
- `legal-db`: עריכה והוספה של כל שדות הלקוח, יצירת לקוח ואיש קשר בלי תיק, גרסאות מסמך (`NewVersion`, `LinkVersion`), שינוי סוג מסמך, שאילתת `SELECT` לקריאה בלבד, קטלוג סוגים מלא, עריכת מסך פרטי התיק ואנשי קשר בתיק, ומפת מסכי ליגל מול עמודות המסד.
- שרת `Legal-Connector.mcpb`: גרסה חדשה עם מודול הנהלת החשבונות והפעולות החדשות.
- `tools/Setup-MasTmd.ps1`: הגדרת תיקיות מקור לייבוא קבצים (`-SourceRoot`).

### שונה
- כל תוכן החבילה עודכן לגרסה 1.2.0 של הריפו החיצוני `morifergan/legal-massadit` (commit `ade2557`), שנקלט במלואו לפני מחיקתו. המקורות שאינם חלק מהחבילה (קוד השרת, סקריפטי בנייה, בדיקות והיסטוריית git) נשמרו ב-`build/legal-massadit-src/`.
- `README.md`: עודכן לגרסה החדשה; נשמרה שורת ההתקנה מה-marketplace `marcus-law`.

## [1.0.4] - 2026-11-30

### נוסף
- החבילה נרשמה ב-marketplace `marcus-law` והחליפה את `legal-db`, שנמחקה מהריפו. ההשוואה ביניהן (30.11.26) העלתה שהחבילה מכילה את כל מה שהיה ב-`legal-db`: אותו סקיל `legal-db`, אותם כלים ב-`tools/`, אותם hooks ואותה פקודת הגדרה, כולל המסלול דרך `device_bash`. השרת שהיה ב-`legal-db/mcp/legal-mcp.ps1` ארוז כאן ב-`servers/Legal-Connector.mcpb` בגרסה חדשה יותר, עם כלי נוסף, `legal_list_users`.
- `README.md`: שורת התקנה מה-marketplace (`/plugin install legal-massadit-all@marcus-law`).

## [1.0.3]

### נוסף
- גרסת קובץ יחיד: השרת Legal-Connector ארוז בתוך החבילה. נכנסה לריפו בלי רישום ב-marketplace. ההיסטוריה שלפני גרסה זו נמצאת ב-`git log`.
