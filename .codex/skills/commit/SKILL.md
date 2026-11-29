---
name: commit
description: Use when the user asks Codex to prepare a commit from staged changes; show the full conventional commit message and wait for approval before committing.
---

# Commit Staged Changes

Start with the staged changes and commit only after the user approves the exact proposed commit message.

## Workflow

1. Inspect the staged change set:

   ```bash
   git status --short
   git diff --cached --stat
   git diff --cached
   ```

1. If nothing is staged, stop and tell the user there are no staged changes to commit.

1. Draft a concise conventional commit message:

   - Format: `<type>[optional (scope)][!]: <subject>`. If included, put the scope in parentheses.
   - Use the repository's allowed types from `AGENTS.md`.
   - Mark a breaking change with `!` after the type or scope, or include a `BREAKING CHANGE: <description>` footer.
   - Use a lowercase subject. Write the body in sentence case and end it with a period.
   - Include a body in every commit, explaining the motivation and summarizing meaningful included changes.
   - Wrap body paragraphs, bullets, and footer lines so each line is 72 characters or fewer.
   - If the user supplied a rationale, incorporate it as the "why".
   - Prefer bullet points when they make multiple meaningful changes easier to scan. Bullets are optional; use prose when it reads better.
   - Do not describe the iterative workflow of implementation, review, or revision.

1. Show the complete proposed commit message, including the subject and entire body, to the user in a code block. Ask for explicit approval of the exact message and, in the same request, approval to stage acceptable hook edits and retry once with that message if hooks modify files. The initial request to commit authorizes preparation only. Wait for approval of the message before committing, and use the retry workflow only with approval for staging and retrying.

1. Before the first attempt, record `git status --short` and `git diff` to identify pre-existing unstaged edits. Run `git commit` with exactly the approved message. Keep hooks enabled for every attempt.

1. Review the commit result.

   - If the commit succeeds, report the resulting commit hash and subject.
   - If pre-commit reports that hooks modified files, compare the status and diff with the recorded baseline. Confirm that the hook edits stay within the intended commit scope, preserve its intent, and can be staged separately from any pre-existing unstaged edits. Check the hook output for other failures that require developer attention.
   - If the edits are acceptable and the developer approved the retry workflow, stage only the reviewed hook edits. Verify the staged diff, then retry once with the exact approved message. If the message needs to change, show the revised message and wait for approval before retrying.
   - If any edit is unacceptable or uncertain, stop before staging and ask the developer to review the relevant diff and hook output. If approval for the retry workflow is missing, request it before staging. If the failure has no hook edits, another failure requires attention, or the retry fails, report the result and ask the developer to review.

## Message Shape

Use this shape for every generated commit. Write the body in prose, bullet points, or both. Prefer bullets when they improve readability, but they are not required:

```text
<type>[optional (scope)][!]: <subject>

<Why this change is being made and what it changes, as prose and/or bullets, wrapped to 72 columns.>

BREAKING CHANGE: <Description, when applicable>
```

Every generated commit message must include a body. Body paragraphs and bullets must use sentence case, and the body must end with a period. Wrap body and footer lines so no individual line exceeds 72 characters.
