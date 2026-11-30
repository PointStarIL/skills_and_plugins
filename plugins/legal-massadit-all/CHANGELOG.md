# CHANGELOG — legal-massadit-all

תיעוד השינויים בחבילה. הפורמט לפי [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
המספור לפי [Semantic Versioning](https://semver.org).

המספר כאן הוא גרסת **החבילה** ב-`.claude-plugin/plugin.json`, שהיא יחידת ההפצה.

---

## [1.0.4] - 2026-11-30

### נוסף
- החבילה נרשמה ב-marketplace `marcus-law` והחליפה את `legal-db`, שנמחקה מהריפו. ההשוואה ביניהן (30.11.26) העלתה שהחבילה מכילה את כל מה שהיה ב-`legal-db`: אותו סקיל `legal-db`, אותם כלים ב-`tools/`, אותם hooks ואותה פקודת הגדרה, כולל המסלול דרך `device_bash`. השרת שהיה ב-`legal-db/mcp/legal-mcp.ps1` ארוז כאן ב-`servers/Legal-Connector.mcpb` בגרסה חדשה יותר, עם כלי נוסף, `legal_list_users`.
- `README.md`: שורת התקנה מה-marketplace (`/plugin install legal-massadit-all@marcus-law`).

## [1.0.3]

### נוסף
- גרסת קובץ יחיד: השרת Legal-Connector ארוז בתוך החבילה. נכנסה לריפו בלי רישום ב-marketplace. ההיסטוריה שלפני גרסה זו נמצאת ב-`git log`.
