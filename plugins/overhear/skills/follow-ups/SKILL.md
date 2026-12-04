---
name: follow-ups
description: Collect what the user promised and what others asked of them across recent Overhear meetings. Use when the user asks "what did I commit to this week", "what do I owe people", or wants a follow-up list from calls.
---

# Follow-ups across meetings

1. Choose the period: the user's words, otherwise the last 7 days. Call `list_meetings` with `since` (YYYY-MM-DD) and a limit high enough to cover it.
2. For each meeting with status `done`, call `get_transcript`. Skip meetings that are still recording, queued or failed, and say which ones were skipped.
3. Extract two lists:
   - **I promised**: commitments in the user's own lines (their name, often "Me"): "I'll send...", "let me check...", "I can do that by Friday".
   - **Asked of me**: requests in the other side's lines that the user accepted or did not refuse.
4. For each item give: the task in one line, who it is for if the text says, the deadline if any, and the source as `meeting title [mm:ss]`.
5. Group by deadline (overdue, this week, later, no date). Keep it short; merge duplicates mentioned in several meetings and cite all sources.
