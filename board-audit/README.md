# Read-only board audit

Which closed issues still have active cards? Which open issues are missing,
parked or blocked? Compare repository issues with project cards without
editing a project. The command never applies a preview.

## Start offline

From the repository root with Stack 3.11.1 and GHC 9.10.3, run

```sh
stack test board-audit
stack run board-audit -- offline board-audit/example/scope.json board-audit/example
```

Stack may fetch build dependencies. The offline executable reads only its
scope and numbered local files. The [synthetic report](example/report.txt)
distinguishes issue 1 in two repositories. One is closed and the other is
open. Only the open blocker appears beside the demo. Try removing the last
page of a **copy** of [03.json](example/03.json). The command prints the
issue summary, rejects the partial project inventory and exits 1.

## Read a live scope

Keep the scope and any real responses outside the checkout. Titles, project
membership and dependencies can be private even for public packages. Use
an authenticated GitHub CLI with read access to the relevant repositories
and organization projects. Only use live mode when authorized to read them.

```sh
stack run board-audit -- live /path/to/scope.json
```

Start from [scope.json](example/scope.json). Set the organization login in
`owner` and list the short repository names in `repositories`. Each family
has a project number and a repository prefix. For instance, `sample` selects
`sample-*` for its membership totals. The optional `delivery` project adds
a queue, missing issue lists and the open blockers of one parent's children.
Its `label` names the parent in the report. Use the short repository name
and issue number in `parentRepository` and `parentIssue`. A delivery project
requires Status options Ready, In Progress, In testing and Done, plus a
Horizon field with Parked. Family projects require Done only.

Live mode calls the two fixed [GraphQL queries](app/GitHub.hs) through
`gh api graphql --paginate --slurp`. It reads repositories in scope order,
then family projects in order, then delivery if configured. Offline mode uses
one JSON array of those response pages per request, starting at `01.json`.
Keep the same order and scope as the capture. The files are trusted inputs.
The audit cannot prove that a project response came from the intended board.

### Live read deadline and cancellation on Linux

Each launched `gh` request has 60 seconds to deliver stdout and stderr and
exit. Set `BOARD_AUDIT_GH_TIMEOUT_SECONDS` to an integer from 1 to 3600 to
adjust this budget. The threaded collector drains both streams concurrently
and checks child exit after EOF. A deadline failure stops the audit.

Live mode handles SIGINT and SIGTERM directed at the audit process. The
first signal cancels the owner. Cleanup sends SIGKILL to an outstanding
direct child and polls for its exit for up to two additional seconds.
Repeated cancellation signals leave that cleanup running. Success requires
every request to finish, the last child to be reaped, and stdout to flush.
A signal delivered after that point can race with normal process exit.
Treat partial output from a failed or interrupted audit as diagnostic only.

The deadline starts after local process creation. If the kernel cannot
complete child exit within the cleanup window, the audit reports a cleanup
error. Use a supervising service or container to cover process creation,
forced termination of the audit itself, or descendants started by helpers.

A failed GitHub command reports its exit status and stderr. Undecodable bytes
in that diagnostic appear as replacement characters. Empty stderr gets a
description of the query type. A successful command must supply valid UTF-8
on stdout before the audit interprets its JSON.

## Read the result

- A family preview requires a matching closed issue, a recorded reason and
  an unarchived card outside Done. Preserve duplicate and declined dispositions.
  Archived cards count toward membership. Drafts and PRs stay separate.
- A delivery queue excludes parked, archived, closed and outside work. The
  separate dependency section can still show blocked children outside the queue.
- Exit zero means collection and comparison finished. Check the report for
  exceptions. A closed issue provides no evidence about landed CI. Use the
  [workflow replay](../workflow-replay/README.md) for that separate question.
- On a failed read, incomplete pages, duplicate identities or inconsistent
  issue data, discard the entire report and read again. Reads are sequential.
  A family or delivery card for an explicitly inventoried repository must
  match an issue in that inventory, even when the repository returned zero
  issues. Projects can also contain cards from repositories outside the scope.
  The command keeps any preceding output for diagnosis. The final diagnostic
  goes to stderr. More than 100 blockers for a reported issue exceeds the
  query window and stops the audit. Each reported blocker must appear once by
  repository and issue number, carry an OPEN or CLOSED state, and agree with
  the repository inventory when present. External blockers are supported.

The [tests](test/Spec.hs) cover an unchanged report, an active card,
an archived card, concurrent drift, missing and repeated pages or items,
GraphQL errors and an empty response. CI runs only on synthetic data.

The CLI flushes stdout before reporting success. A write or flush failure,
including a closed pipe, produces a diagnostic on stderr and exit status 1.
