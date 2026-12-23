# Sidebar folders (vkarcher fork)

Decisions taken on 2026-12-17 for the fork's sidebar. Each one was chosen against
alternatives; do not reopen without a new reason.

| Topic | Decision | Rejected |
| --- | --- | --- |
| Grouping | Folders hold tabs (sessions) directly, like Warp tab groups. The project folder on disk only decides where an agent starts; it is not a sidebar row. | Sections over project rows; folders with the project as a subtitle |
| Sub-sessions | A session opened by an agent is listed flat in its folder, like any other tab. | Folded under the parent; hidden |
| Folder colour | Optional muted tint behind the whole folder block, about 16% opacity on the dark sidebar. Palette: ardoise, sauge, sable, brique, prune, brume, mousse, encre. Never a bright colour. Chosen from one row of round swatches in the folder's menu; the folder previews the one pointed at. | Header-only tint; no colour |
| Theme | Built-in Neutral. | Other presets and custom seeds |
| Agents | An agent is a card: name, face (picture or initials on a muted colour), role, launch command, folder. Faces show as a team row at the top of the sidebar and on each tab. | Face on tabs only; team row only |
| Sessions | Plain terminal tabs; Claude is started by hand. No automatic conversation resume: several Claude accounts change the ids (2026-12-19). The agent cards above are on hold with it. | Resuming a conversation by id |
| Folder names | Renamed in place: right-click › Rename, and a new folder opens with its name selected (2026-12-19). The header shows the folder's name, never the project's `owner/repo`. | Renaming the project row; editing sections.json by hand |
| Resume id | A terminal session's menu offers **Copy resume command**: `claude --resume <id>`, with the id of the last `claude … --resume <id>` line the terminal shows (the line's other options are dropped: any program can print one). Victor pastes it after choosing the account with ccp; Diri never runs it (2026-12-19). | Remembering the id in Diri's state |
| Claude account | One account for all of Diri: ccp's active profile, shown left of the gear in the sidebar footer. Choosing another runs `ccp use <name>`, so Victor's terminals follow; `ccp map` is ignored, as his `claude` shell function does (2026-12-19). | One account per folder or per session; Diri's own account list |
| Resume by id | ⌘K with a conversation id offers **Resume conversation**: a terminal tab in the folder the conversation was filed under, with `claude --resume <id>` typed into its shell, so the active account runs it (2026-12-19). | Diri launching Claude itself |
| Order in a folder | Sessions are dragged up or down within their folder; the order is kept in `sections.json` as the folder's `order` list, apart from which sessions it holds (2026-12-21). | Move up and down in the menu; keeping the order in the folder's session list (it would pin every session there) |
| Claude Code button | With ccp, the home and ⌘K **Claude Code** buttons open a plain terminal and type `claude`, so Victor's `claude` function picks the ccp account, and a restored tab does not relaunch Claude. Claude started this way does not get Diri's MCP tools (2026-12-21). | Passing the account to the daemon at spawn (`CLAUDE_CONFIG_DIR`) |
| Profiles | Two profiles, Pro and Perso, each a set of folders; the sidebar lists only the active one's folders and sessions. Sessions of the other profile keep running. A folder or a session outside folders belongs to one profile; anything without one is in Perso (2026-12-21). | One long list as in Warp; a separate window per profile |
| Profile switch | A row at the top of the sidebar (letter tile, name, up-down chevrons) opens a menu: every profile with its ⌃ digit and a check on the shown one, then New profile, Rename, Move up / down and Delete. ⌃1 to ⌃9 follow the list order; a two-finger sideways swipe on the sidebar works too (it replaces the row swipes; Settle and Mark unread stay in the row menu). Every switch slides like a page, both lists drawn side by side; during a swipe the next list follows the fingers, and letting go past half the sidebar switches, short of it springs back. Up to nine profiles. Deleting one closes nothing: its folders and sessions go to the profile before it. Each profile reopens its last session, else its most recent one; only an empty profile shows the home screen, whose draft row would otherwise land in the list mid-slide. Diri starts on the last profile used (2026-12-21; the segmented "Pro \| Perso" control was dropped the same day: it did not match the sidebar and could not grow). On Linux and Windows, Ctrl+digit already stands for ⌘+digit, so only the row switches there. | A segmented control; a modal picker (Runway); swipes kept on rows |
| Profile alerts | A session of the other profile that needs you puts a dot on that profile's part of the control and shows one passing notice; clicking it opens the session there (2026-12-21). | No signal across profiles |
| Profile and account | Not linked for now: one Claude account for both. Linking a ccp profile to a Diri profile waits for a second account (2026-12-21). | Switching ccp with the profile |
| Search | Search and ⌘K find sessions of both profiles; opening one switches to its profile (2026-12-21). | Active profile only |
| Terminal gaps | Option as Meta in terminals: decided, not built yet, because on a French keyboard Option types `{ [ \| \ ~`; the left Option key alone is the proposal. No copy on select; history stays at 2,000 lines (2026-12-21). | Copy on select; larger history |
| OpenBot | Not now: it speaks neither ACP nor MCP. A browser tab to its web UI remains possible. | Custom ACP bridge |

References consulted (mobbin and refero): Linear collapsible teams and agent
assignment, Sana and TIDAL folders, Superlist work and personal lists, PlayAI agent
cards, Slack people directory. None tints a folder background; the tint is ours to test.
