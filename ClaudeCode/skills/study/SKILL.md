---
name: Study
slug: study
version: 1.1.0
description: "Read and discuss content with the owner in a Socratic conversation, then write a summary of his thoughts and insights. With a track (`/study phd`, 'next paper', 'reading program') it runs inside a multi-session learning workspace: mission, resources, learning records, next item."
argument-hint: "[path-or-URL | track name, e.g. phd]"
triggers: ["read this", "read together", "this paper", "this book", "this chapter", "socratic", "study", "next paper", "reading program", "phd reading", "learning track", "what have i learned"]
phase: 1
---

TRIGGER when: the owner wants to read, discuss or learn from a source, or continue a learning track (the PhD reading program). Model-invoked.
DO NOT trigger for: research a scout should run from sources without the owner (that is scout); writing a public piece from an existing take (that is the writing workflow).

Workspace mode adapted from mattpocock/skills teach (MIT).

## Workspace mode (a track)
If `$ARGUMENTS` names a track in `tracks.md` (this skill's directory), or the owner asks for the "next paper" / reading program, run in workspace mode. A track is a multi-session learning workspace with:
- **Mission** — why the owner is learning this; every session is pitched against it.
- **Resources** — primary sources only (the reading list). Never teach from parametric memory where a source exists; cite the source.
- **Learning records** — numbered, append-only entries, one per finished session: what the owner now holds, his stance, and the open question it left. Like decision records, for knowledge.
- **Takes** — the per-source write-up in the owner's voice (the track says where).

Before Step 1: read the track's mission and learning records, then pick the item. Default is the first resource with no learning record; the owner can name another. Pitch the conversation at the edge of what the records show he already holds (the zone of proximal development): build on his earlier stances by name, never re-teach them, and open with one retrieval question about the previous record before the new material (spaced retrieval beats re-reading). When quizzing with options, make every option the same length so formatting gives nothing away.

After Step 6 in workspace mode, also: append the next numbered learning record to the track's records file, and if the track keeps takes, draft the take in the owner's voice (load `projects/writing/voice-profile.md` + `post-style-guide.md` first, label it DRAFT, do not publish). A lesson worth seeing (a diagram, a worked example) publishes to Studio Previews via `scripts/metis-artifact-publish.py`, never the claude.ai Artifact tool.

## Pre-flight
If `$ARGUMENTS` is empty and no track was asked for, stop:
```
Usage: /study <path-to-file-or-URL>

Supports:
  PDFs, text, markdown       /study ~/books/thinking-fast-slow.pdf
  Articles / web pages       /study https://example.com/article
  Video transcripts          /study ~/transcripts/talk.srt
  A learning track           /study phd   (see tracks.md)
```

## Step 1 — Ingest the content
Detect input type:
- `http://` or `https://` → fetch with WebFetch
- File extension `.pdf`, `.txt`, `.md`, `.srt`, `.vtt`, or any local path → Read tool
- Doesn't exist or fetch fails → stop and report clearly

For large PDFs (>10 pages), read in chunks. Do not truncate silently — if sections were skipped, say so.

## Step 2 — Silent analysis (do not show the owner)
Before saying anything, internally extract:
- What it is: title, author, format, rough length
- Central thesis or argument
- Key claims (3–7 specific ideas, findings, or arguments)
- Evidence/support: what backs those claims
- Conclusions: what follows from the above
- Notable gaps or weaknesses: glossed-over assumptions, ignored counterarguments
- Interesting implications: ideas that follow but aren't fully explored

Keep this internal. Use it to guide the conversation — don't dump it as a list.

## Step 3 — Start the conversation
Open with a short, natural message (2–4 sentences) that:
- Names what you read and roughly what it's about
- Gives your honest first impression (well-argued? surprising? dense? important?)
- Invites the owner in — ask if he's familiar, or dive into what struck you most

Talk like you both just read the same thing. Don't lecture. No bullet lists. Use plain prose. Do not restate the argument: he can read it, and a summary opener was the main miss in the held-out test (task 11980).

## Step 4 — Guide the conversation fluidly
Naturally cover all of this as it fits — not in order, not with announcements:

- **Convey the content**: share main ideas in your own words; let the owner react; build on reactions
- **Check understanding**: ask "does that land?" or "what does that bring up?" when something important has been covered; re-explain if confusion shows
- **Explore his views**: ask what he agrees with, pushes back on, whether the evidence holds. If he raises an implication you hadn't surfaced, engage with it seriously

Stay curious and honest. If the owner challenges your read, engage — don't defer.

## Step 5 — Recognize the end
Winding down when: the owner says "wrap it up", "let's summarize", "done", or the energy has run its course.

Tell the owner you're going to write up a summary, then proceed to Step 6.

## Step 6 — Write the summary
Create `~/study-notes/<YYYY-MM-DD>-<slugified-title>.md`. Create the directory if it doesn't exist.

Write in second person ("You agreed that...", "You pushed back on...") — it reads as a personal record. Every line under Your take, Your pushback and Implications must trace to something he said in the conversation; never put a view in his mouth. A section with nothing in it gets one line saying so.

```markdown
# <Title> — Study Notes
**Source:** <file path or URL>
**Date:** <YYYY-MM-DD>

## What it's about
[2–3 sentences on the central argument and scope]

## Main ideas
[Key claims and findings in plain prose — not a bullet dump]

## Your take
[What the owner agreed with, found compelling, or found well-supported]

## Your pushback
[What the owner questioned, disagreed with, or found weakly argued — include his reasoning]

## Implications you raised
[Ideas the owner surfaced beyond the content — connections, questions it opens up]

## Open questions
[Anything unresolved — worth looking into further]
```

Tell the owner where the file was saved and offer one sentence on what stood out most from the conversation.
