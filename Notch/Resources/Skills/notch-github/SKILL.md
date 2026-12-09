---
name: notch-github
description: Use whenever the job touches GitHub through a connected GitHub tool: what needs the user's review, open issues and PRs, what changed in a repo this week, release notes, triage, or a proposed comment or issue.
---

# GitHub

Follow notch-connected-apps.

- Search issues and pull requests with qualifiers: `repo:owner/name`, `is:pr is:open`, `review-requested:@me`, `author:@me`, `label:bug`, `updated:>2026-12-01`. Narrow before listing.
- Pull requests are issues with code. Read the PR's files and checks separately from its conversation.
- "Needs my review" = open PRs requesting the user's review, oldest first, with check status.
- Weekly change summary: merged PRs by date (not opened), grouped by area, with links. Commits on the default branch fill gaps.
- Release notes: from merged PRs since the last tag, grouped as features, fixes and other, each line ending with the PR number.
- Lists are paged. Follow pages before counting.
- Comments, reviews, labels and new issues notify people. Write them as proposals unless the user asked and the tool is allowed. Never merge, close or delete.

Hand back: links for every PR and issue mentioned, and the exact query used.
