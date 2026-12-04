---
name: summarize
description: Summarize a meeting recorded with Overhear - decisions, action items with owners, open questions. Use when the user asks to summarize their last meeting, a call from today, or a meeting by name. Defaults to the most recent meeting.
---

# Summarize a meeting

1. Find the meeting. If the user named one or gave a date, call `list_meetings` (with `query` or `since`) and pick it; ask only if several match equally well. Otherwise use `get_transcript` with id `latest`.
2. Read the whole transcript with `get_transcript`. Each line is `[mm:ss] Speaker: text`. The user's own name (often "Me") is their microphone. The other name (often "Call") is everyone else on the call together, so do not attribute those lines to one person unless the text makes the speaker clear (a name, "as the designer..."); say when attribution is inferred.
3. Write the summary in this order, in the language of the meeting unless the user asked otherwise:
   - **Title, date, app, length** in one line.
   - **Summary**: 3 to 5 sentences.
   - **Decisions**: what was agreed, with the timestamp where it was said.
   - **Action items**: owner, task, deadline if stated, timestamp. Mark the user's own commitments clearly.
   - **Open questions**: what was raised and not resolved.
4. Quote timestamps like `[12:40]` so the user can jump to the audio in Overhear. Never invent content that is not in the transcript; transcription errors are common, so flag words that look misheard instead of guessing silently.
