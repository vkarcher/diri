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
| OpenBot | Not now: it speaks neither ACP nor MCP. A browser tab to its web UI remains possible. | Custom ACP bridge |

References consulted (mobbin and refero): Linear collapsible teams and agent
assignment, Sana and TIDAL folders, Superlist work and personal lists, PlayAI agent
cards, Slack people directory. None tints a folder background; the tint is ours to test.
