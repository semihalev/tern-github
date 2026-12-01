# tern-github

GitHub in a [Tern](https://stencil.so/tern) pane: your inbox across repositories, and a repository's pull requests, issues and Actions runs, with reviews, merges, comments and re-runs done in place. It is a plugin block drawn from Tern's own kinds, so it follows your theme and works in every Tern window, the web client and the iPhone app.

Everything goes through the [GitHub CLI](https://cli.github.com) on the machine that runs your panes. The plugin never sees a token: `gh` keeps it.

## Install

Install `gh` where your panes run and sign in with `gh auth login`, then:

```sh
tern plugin install github.com/semihalev/tern-github/plugin
```

Open it from the command palette with **GitHub: open beside** (`alt+shift+cmd+g`), **GitHub: open in a new tab** or **New GitHub block**. It shows the repository of the focused pane's folder; `p` switches to another one.

## What it does

- **Inbox**: unread notifications across your repositories, pull requests waiting for your review, your own open pull requests, or every notification. Opening a pull request or an issue marks it read and shows it here; other kinds open in the browser. `m` marks one read, `shift+m` all.
- **Pull requests**: open, merged, closed or all, with each open one's checks and review state. A pull request shows its description, reviews and comments, its files with a highlighted diff per file, and its checks. Comment, approve, request changes, mark a draft ready, close or reopen, and merge (squash, merge commit or rebase, deleting the branch or not) after a confirm strip.
- **Issues**: open, closed or all, with labels. An issue shows its description and comments; comment, close and reopen it, or create a new one.
- **Actions**: workflow runs (all, failed or in progress). A run shows its jobs and each job's steps; `l` or Enter loads the job's log (its failed steps when the job failed, else all of it, the last 400 lines) with its colors. Re-run failed jobs, re-run every job, or cancel a run in progress. A check on a pull request opens its run at that job.
- An open page with checks or a run in progress refreshes every 20 seconds; the list in view every two minutes.

Markdown from GitHub is shown without Run buttons on its code blocks.

## Keys

| Key | Lists | Pages |
| --- | --- | --- |
| `tab`, `shift+tab`, `1`-`4` | switch view | switch section (pull request) |
| `↑` `↓`, `j` `k` | select | select a file, check or job |
| `enter` | open | open a check's run, load a job's log |
| `s` | next filter | |
| `n` | new issue | |
| `c`, `a`, `x` | | comment, approve, request changes |
| `m` | mark read (inbox) | merge |
| `shift+x` | | close or reopen; cancel a run |
| `f`, `shift+f` | | re-run failed jobs, every job |
| `o` | open in the browser | open in the browser |
| `p` | switch repository | |
| `r` | refresh | refresh |
| `esc` | | back |

In a comment box `ctrl+enter` (or `cmd+enter`) sends and `esc` cancels.

## License

Apache License 2.0.
