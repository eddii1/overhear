---
name: recall
description: Answer a question from what was said in the user's Overhear meetings, with citations. Use when the user asks "what did we decide about X", "when did someone mention Y", or "what did <person> say about Z" in calls.
---

# Recall from meetings

1. Pick 1 to 3 distinctive keywords from the question (names, product terms, numbers). Call `search_transcripts` with them; try synonyms or fewer words if nothing matches. Transcripts can misspell names, so also try how the name might sound.
2. For the most relevant matches, call `get_transcript` on that meeting and read around the matching timestamp, so the answer has context, not a single line.
3. Answer the question directly first, then cite every claim as `meeting title, date [mm:ss]`. If meetings disagree, say so and give the latest one.
4. The user's own lines carry their name (often "Me"); the other side is one track for everyone (often "Call"). Do not name a speaker on the other side unless the transcript makes it clear.
5. If nothing relevant is found, say so and list what you searched for.
