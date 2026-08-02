---
name: tencent-meeting-transcript
description: Batch-extract original transcripts from password-protected Tencent Meeting cloud recording links and write separate timestamped Markdown files without browser interaction or media downloads. Use when the user asks to convert Tencent Meeting recordings to text, export a recording transcript or verbatim transcript, process multiple meeting.tencent.com/crm or /cw links concurrently, or generate Markdown transcripts from recording titles, dates, URLs, and access passwords.
---

# Tencent Meeting Transcript

Use the bundled script to resolve Tencent Meeting short links, validate access passwords, fetch every transcript page through the recording APIs, merge paragraphs, and write one Markdown file per recording.

## Requirements

Confirm that `zsh`, `curl`, `jq`, and `rg` are available. The script performs read-only HTTP requests and does not require a signed-in browser session.

## Prepare Jobs

Parse each recording into four fields:

1. Recording title
2. User-provided date and time
3. Recording URL, usually `https://meeting.tencent.com/crm/<code>` or `https://meeting.tencent.com/cw/<code>`
4. Access password

Treat adjacent pasted records as separate jobs even when there is no newline between one password and the next `录制：` label. Extract the raw URL from Markdown link syntax when necessary.

Encode jobs as tab-separated rows in this exact order:

```text
title<TAB>date<TAB>recording_url<TAB>password
```

Do not save passwords in a persistent manifest unless the user explicitly asks for one. Prefer piping the rows to the script through standard input.

## Run Concurrently

Resolve this Skill directory first, then run:

```zsh
printf '%s\t%s\t%s\t%s\n' \
  'Meeting A' '2026-06-23 21:04:14' 'https://meeting.tencent.com/crm/AAAA' 'PASS_A' \
  'Meeting B' '2026-06-22 21:04:58' 'https://meeting.tencent.com/crm/BBBB' 'PASS_B' \
  | "$SKILL_DIR/scripts/batch_transcribe.sh" - "$OUTPUT_DIR"
```

Set `OUTPUT_DIR` to the user's current workspace unless they requested another location. The script starts all rows as concurrent background workers and writes files atomically after each transcript is complete.

For a persistent TSV supplied by the user, run:

```zsh
"$SKILL_DIR/scripts/batch_transcribe.sh" "$JOBS_TSV" "$OUTPUT_DIR"
```

## Output Contract

Create one file per recording:

```text
<title>_逐字稿.md
```

Preserve Tencent Meeting's original recognized text. Do not summarize, rewrite, correct, translate, or download audio/video unless the user separately asks for that work.

Use this Markdown structure:

```markdown
# Meeting title

**日期：** 2026-06-23 21:04:14

[00:00:01] Speaker：Original transcript text.
```

## Verify

After execution:

1. Confirm every requested output file exists and is non-empty.
2. Count timestamped paragraphs with `rg -c '^\[[0-9]{2}:[0-9]{2}:[0-9]{2}\] ' <file>`.
3. Inspect the first and last timestamped paragraphs to detect truncated output.
4. Report failed jobs separately; do not hide partial failures behind successful jobs.

Return clickable absolute file links. Keep the response brief when the user asked only for transcripts.

## Failure Handling

- On `Could not resolve the share ID`, retry the recording's `/cw/<code>` URL once.
- On password validation failure, verify that the password was parsed separately from the following record.
- On API rejection or empty transcript data, report the affected recording. Do not fall back to slow browser interaction unless the user approves it.
- If Tencent changes the API contract, inspect and update `scripts/batch_transcribe.sh`; keep browser automation as a last-resort diagnostic path.
