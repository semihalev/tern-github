# tern-github

GitHub in a [Tern](https://stencil.so/tern) pane, laid out the way github.com lays it out: a repository's Code, Issues, Pull requests and Actions tabs, the pages they open, and your notifications. Reviews, merges, comments and re-runs happen in place. It is a plugin block drawn from Tern's own kinds with GitHub's Octicons and real avatars, so it follows your theme and works in every Tern window, the web client and the iPhone app.

Everything goes through the [GitHub CLI](https://cli.github.com) on the machine that runs your panes. The plugin never sees a token: `gh` keeps it.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/code-dark.png">
  <img src="docs/screenshots/code-light.png" alt="The Code tab of a repository in a Tern pane: the head with Search or jump to, Inbox, Fork, Star and Open on GitHub, the tabs, the file list with each file's latest commit, the README and the About box" width="100%">
</picture>

## Install

Install `gh` where your panes run and sign in with `gh auth login`, then:

```sh
tern plugin install github.com/semihalev/tern-github/plugin
```

Open it from the command palette with **GitHub: open beside** (`alt+shift+cmd+g`), **GitHub: open in a new tab** or **New GitHub block**. It shows the repository of the focused pane's folder.

**Search or jump to** (`p`, or the box in the head) opens any repository: type `owner/name`, paste `github.com/owner/name` or any GitHub link (a link to a pull request, issue, workflow run or the releases opens that page), or type words to search GitHub. With nothing typed it lists the repositories you opened recently and your own.

## What it shows

- **Head**: `owner / name` with its visibility, your unread notifications (Inbox), forks, and stars (click to star or unstar). The tabs carry the open issue and pull request counts.
- **Code**: a branch picker, the branch and tag counts, the latest commit with its checks, the files with each one's latest commit and age, the README, and the About box (description, website, topics, license, stars, watchers, forks, latest release). Folders open in place with a path trail; files open with line numbers and highlighting, Markdown rendered.
- **Issues** and **Pull requests**: GitHub's list, open or closed, with state icons, label chips, check results, review state, assignees and comment counts, 50 at a time with Load more. `/` filters with GitHub search syntax (`label:bug author:@me sort:updated-desc`).
- **A pull request**: its state, branches and commit count; Conversation (the description, comments, reviews, the merge box with checks, review and conflict state, Squash and merge / merge commit / rebase), Commits by day (a commit opens its own page: the message, author, and the files it changed beside each file's diff), Checks (each check's job steps and log beside the list), and Files changed (a file list beside each file's diff). Sidebar: reviewers with their verdicts, assignees, labels, milestone. Review changes opens Comment / Approve / Request changes.
- **An issue**: description, comments, close or reopen, comment, and the same sidebar. New issue from the Issues tab.
- **Actions**: runs of all workflows or one (sidebar), all, failed or in progress, with their total, each with what triggered it, its branch, age and duration. A run shows its jobs beside the selected job's steps and log (failed steps when it failed, else all of it, the last 400 lines, in color), and a failed run opens on the job that broke it; re-run failed jobs, re-run all, or cancel.
- **Releases** (`t`, or Releases in the About box): each release with its date, author, tag and target, its notes, Latest, Pre-release and Draft badges, and its assets with sizes and download counts. Draft a new release (tag, target, title, notes, pre-release, draft) with GitHub's generated release notes, edit one, publish a draft, or delete one.
- **Notifications** (`i`): unread, review requested, your pull requests, or all. Opening a pull request or issue marks it read and shows it here.

An open pull request whose checks are running, or a run in progress, refreshes every 20 seconds; the list in view and the unread count every two minutes. Markdown from GitHub shows shortcodes as emoji and offers no Run buttons on its code blocks; a README's relative images and links point at the repository, and an SVG logo that follows the color scheme follows Tern's.

## Keys

A click opens an issue, pull request, run, file, folder or notification, as a link on GitHub does. The keys below do the same from the keyboard; a list has no row selected until `↑` or `↓` selects its first.

| Key | Repository | Pages |
| --- | --- | --- |
| `1`-`4`, `tab`, `shift+tab` | Code, Issues, Pull requests, Actions | a pull request's sections; `1`-`4` the repository tabs on other pages |
| `↑` `↓`, `j` `k`, `g` `G` | select (`g` `G` the first and last) | select a commit, check, file, job or release |
| `enter` | open | open a check's run, load a job's log |
| `backspace`, `esc`, `h` | up a folder (Code) | back |
| `/`, `s`, `shift+l` | filter, open/closed, load more | |
| `n` | new issue | |
| `s`, `w` | status, workflow (Actions) | |
| `c`, `v`, `a`, `x` | | comment, review, approve, request changes |
| `m`, `w` | | merge, mark ready |
| `shift+x` | | close or reopen; cancel a run |
| `f`, `shift+f`, `l` | | re-run failed jobs, every job; load the log |
| `t` | releases | |
| `n`, `e`, `shift+p`, `shift+x`, `shift+l` | | new, edit, publish, delete a release; older releases |
| `i` | notifications | |
| `s`, `m`, `shift+m` | | notifications: filter, mark read, mark all read |
| `o` | open on GitHub | open on GitHub |
| `p`, `r` | search or jump to a repository, refresh | refresh |

In a dialog `ctrl+enter` (or `cmd+enter`) sends, `tab` moves between fields or switches the review type, and `esc` cancels.

## License

Apache License 2.0.
