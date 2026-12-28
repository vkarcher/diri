# The fork

What this fork (vkarcher) adds to Diri, where it lives, and how to take upstream's updates.

## Features

| Feature | File |
| --- | --- |
| Profiles (Pro, Perso, ...), swipe, ⌃1 to ⌃9, notice when another profile needs you | `src/profiles.odin` |
| Sidebar folders: made from nothing, tints, order by hand, sessions dragged in and out | `src/project_sections.odin`, `src/folder_tint.odin`, `src/folder_drop.odin` |
| Claude account (ccp) in the footer, Claude started under it in terminals and chats | `src/ccp_account.odin` |
| ccp's accounts read and changed through its commands; what a failure means | `src/ccp_manage.odin` |
| Settings › Accounts for ccp, and the card that says why a change failed | `src/ccp_settings.odin` |
| Resume a conversation from its id, on the home screen (as a terminal or a chat) or in ⌘K | `src/resume_by_id.odin` |
| Swap a session between a terminal and a chat, in its row's menu | `src/session_swap.odin` |
| Restart a terminal's Claude on its conversation, with its options, under the active account | `src/session_restart.odin` |
| Copy resume command in a terminal's menu | `src/term_resume.odin` |
| After the Mac restarts, an agent typed into a shell resumes its conversation; one that was quit gets its command typed, without Enter. Tabs wait for the terminal service. macOS only | `src/session_restore.odin` |
| Git history: the commit graph, branches, stashes and what can be done with them, in the Git page; its button in the toolbar, before the branch name | `src/git_history.odin` (reading), `src/git_history_ops.odin` (changes), `src/git_history_ui.odin`, `src/git_repos.odin` (a folder that holds several repositories) |
| Agent cards: name, face, role, command and folder; the faces in the sidebar and on the sessions | `src/agent_cards.odin` (data, sessions), `src/agent_cards_ui.odin` |
| Import skips scripted `codex exec` runs | one line in `src/discovery.odin` |
| The last project can be removed too; a project is not listed in a profile that has none of its sessions | one line in `src/main.odin`, `src/profiles.odin` |
| A project in the sidebar: with one session, that session is the project's line, with the agent's logo and what it is doing at the right; with several, a header and its rows set in. The Git page is under it, and folded it puts away the open session too | `src/project_rows.odin` |
| A Git page for each project, each as it was left, kept across a relaunch. Upstream has one Changes pane for the whole app, whose state (`g_dv` and the globals beside it) now shows one page at a time | `src/git_pages.odin` |
| A terminal's folder is the one its program is in, even when the shell does not announce it: its branch, its git history and a new terminal beside it follow a `cd` | `active_session_cwd` in `src/main.odin`, `git_term_moved` in `src/git_history_ui.odin` |
| A terminal without a project opens in the home folder, not `/` | one line in `src/main.odin` |

`src/fork_hooks.odin` joins them to upstream's code; `src/fork_tests.odin` tests them through the
real window code. Product decisions are in `docs/sidebar-folders.md`.

## Rules

- A feature gets its own file. An upstream file gets one line that calls it, with a comment naming the file.
- Never reformat, move or rename upstream code, and leave `website/` as upstream has it.
- A feature gets a `test_fork_*` test: it is what says that a merge kept it.
- Something useful to everyone is better offered upstream: what they take is no longer ours to carry.

## Taking an update

```sh
scripts/merge_upstream.sh --status   # what is new, and where it would conflict
scripts/merge_upstream.sh            # merge the latest release on a new branch, type check, test
scripts/install_fork.sh              # build it as a release and put it in Applications
```

`install_fork.sh` keeps running agents. Unlike upstream's release build, the fork's sends no usage
statistics to upstream and never looks for upstream's updates. `./build.sh --app` only builds.

It pushes nothing and leaves the previous branch as it was: to go back, switch to that branch and
build again. After solving a conflict, commit and run `scripts/merge_upstream.sh --check`.
