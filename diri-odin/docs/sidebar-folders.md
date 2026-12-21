# Sidebar folders (vkarcher fork)

Decisions taken on 2026-12-17 for the fork's sidebar. Each one was chosen against
alternatives; do not reopen without a new reason.

| Topic | Decision | Rejected |
| --- | --- | --- |
| Grouping | Folders hold tabs (sessions) directly, like Warp tab groups. The project folder on disk only decides where an agent starts; it is not a sidebar row. | Sections over project rows; folders with the project as a subtitle |
| Sub-sessions | A session opened by an agent is listed flat in its folder, like any other tab. | Folded under the parent; hidden |
| Folder colour | Optional muted tint behind the whole folder block, about 9% opacity on the dark sidebar. Palette: ardoise, sauge, sable, brique, prune, brume, mousse, encre. Never a bright colour. | Header-only tint; no colour |
| Theme | Built-in Neutral. | Other presets and custom seeds |
| Agents | An agent is a card: name, face (picture or initials on a muted colour), role, launch command, folder. Faces show as a team row at the top of the sidebar and on each tab. | Face on tabs only; team row only |
| Sessions | Plain terminal tabs; Claude is started by hand. No automatic conversation resume: several Claude accounts change the ids (2026-12-19). The agent cards above are on hold with it. | Resuming a conversation by id |
| Folder names | Renamed in place: right-click › Rename, and a new folder opens with its name selected (2026-12-19). The header shows the folder's name, never the project's `owner/repo`. | Renaming the project row; editing sections.json by hand |
| Resume id | A terminal session's menu offers **Copy resume command**: `claude --resume <id>`, with the id of the last `claude … --resume <id>` line the terminal shows (the line's other options are dropped: any program can print one). Victor pastes it after choosing the account with ccp; Diri never runs it (2026-12-19). | Remembering the id in Diri's state |
| Claude account | One account for all of Diri: ccp's active profile, shown left of the gear in the sidebar footer. Choosing another runs `ccp use <name>`, so Victor's terminals follow; `ccp map` is ignored, as his `claude` shell function does (2026-12-19). | One account per folder or per session; Diri's own account list |
| Resume by id | ⌘K with a conversation id offers **Resume conversation**: a terminal tab in the folder the conversation was filed under, with `claude --resume <id>` typed into its shell, so the active account runs it (2026-12-19). | Diri launching Claude itself |
| Order in a folder | Sessions are dragged up or down within their folder; the order is kept in `sections.json` as the folder's `order` list, apart from which sessions it holds (2026-12-21). | Move up and down in the menu; keeping the order in the folder's session list (it would pin every session there) |
| Claude Code button | With ccp, the home and ⌘K **Claude Code** buttons open a plain terminal and type `claude`, so Victor's `claude` function picks the ccp account, and a restored tab does not relaunch Claude. Claude started this way does not get Diri's MCP tools (2026-12-21). | Passing the account to the daemon at spawn (`CLAUDE_CONFIG_DIR`) |
| OpenBot | Not now: it speaks neither ACP nor MCP. A browser tab to its web UI remains possible. | Custom ACP bridge |

References consulted (mobbin and refero): Linear collapsible teams and agent
assignment, Sana and TIDAL folders, Superlist work and personal lists, PlayAI agent
cards, Slack people directory. None tints a folder background; the tint is ours to test.
