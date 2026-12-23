package diri

import "core:fmt"
import "core:os"
import "core:strings"

// Resuming a conversation from its id, to bring one over from another terminal app (vkarcher fork).
// The id, or the whole command an agent prints when it exits ("claude --resume <id>"), goes into the
// home's box or into ⌘K. The home then offers the conversation in place of the agents, and Enter
// resumes it instead of sending the text. It runs in a terminal in the conversation's folder, with the
// command typed into the shell as it was given, options included, so the active ccp account runs it
// (ccp_account.odin). Option-Enter, or the second button, opens it as a chat instead, as ⌘Y does.

@(private = "file") RESUME_CHIP :: "fork:resume"
@(private = "file") RESUME_CHAT_CHIP :: "fork:resume-chat"
@(private = "file") RESUME_TEXT_MAX :: 512

Resume_State :: struct {
	id:      [36]u8, // the conversation last looked up
	agent:   Tui_Agent_Kind,
	found:   bool, // its transcript is on this computer
	path:    [ROW_PATH_CAP]u8, // the transcript
	path_len: int,
	cwd:     [ROW_PATH_CAP]u8, // where it resumes; the home folder when its own is not known
	cwd_len: int,
	cmd:     [RESUME_TEXT_MAX]u8, // the command given with the id, "" = the id alone
	cmd_len: int,
}

when ODIN_TEST {
	@(thread_local) g_resume: Resume_State // tests run side by side
} else {
	g_resume: Resume_State
}

// The conversation id `text` holds: alone, or in a command that resumes it, then returned on one line
// too. "" = neither.
resume_parse :: proc(text: string) -> (id, cmd: string) {
	if len(text) > RESUME_TEXT_MAX do return // asked every frame
	f := strings.fields(text, context.temp_allocator)
	if len(f) == 1 && claude_id_ok(f[0]) do return f[0], ""
	if len(f) < 3 || (f[0] != "claude" && f[0] != "codex") do return
	for c in transmute([]u8)text do if c < ' ' && c != '\n' && c != '\r' && c != '\t' do return // it goes to a shell
	for w, i in f[:len(f) - 1] do if (w == "--resume" || w == "-r" || w == "resume") && claude_id_ok(f[i + 1]) {
		one, _ := strings.replace_all(strings.trim_space(text), "\r", "", context.temp_allocator)
		one, _ = strings.replace_all(one, "\n", " ", context.temp_allocator) // copied where the terminal wrapped it
		one, _ = strings.replace_all(one, "\t", " ", context.temp_allocator) // a tab would complete
		return f[i + 1], one
	}
	return
}

// Fills g_resume for `id` and its command. It reads the disk, so the last answer is kept unless `again`.
resume_find :: proc(id, cmd: string, again := false) {
	s := &g_resume
	defer s.cmd_len = copy(s.cmd[:], cmd)
	if !again && string(s.id[:]) == id do return
	s^ = {agent = .Claude}
	copy(s.id[:], id)
	cwd := ""
	path, _ := dup_transcript_find(.Claude, id, "")
	if len(path) == 0 {
		path, _ = dup_transcript_find(.Codex, id, "")
		if len(path) > 0 do s.agent = .Codex
	}
	s.found = len(path) > 0
	s.path_len = copy(s.path[:], path)
	if s.found {
		buf := make([]u8, 65536, context.temp_allocator)
		if c, ok := extract_json_cwd(read_file_head(path, buf)); ok {
			// Claude files a conversation under the folder it started in and resumes it from there;
			// the transcript may name a folder below it, such as a worktree.
			want := os.base(os.dir(path))
			d := c
			for s.agent == .Claude {
				if dup_claude_project_dir(d) == want {
					c = d
					break
				}
				up := os.dir(d)
				if up == d || up == "." do break // the root: "/" or "C:\\"
				d = up
			}
			if os.exists(c) do cwd = c
		}
	}
	if len(cwd) == 0 do cwd = os.get_env("HOME", context.temp_allocator)
	s.cwd_len = copy(s.cwd[:], cwd)
}

// The terminal row already resuming conversation `sid`, or -1.
@(private = "file")
resume_row :: proc(app: ^App_State, sid: string) -> int {
	for i in 0 ..< app.agent_count {
		a := &app.agents[i]
		if row_kind(a) == .Terminal && !row_dup_hidden(a) && dup_agent_resumes(row_term_agent(a)) && row_resume_id(a) == sid do return i // not one whose agent has quit to its shell
	}
	return -1
}

// Whether conversation `id` runs already: a second process on it would write over the first. The row that
// runs it is shown; when no row does, a line at the top says where it is.
@(private = "file")
resume_elsewhere :: proc(app: ^App_State, id: string) -> (live, shown: bool) {
	for i in 0 ..< app.agent_count {
		c := swap_conversation(app, i) // session_swap.odin
		if c.id != id || (c.pid == 0 && (!c.busy || row_kind(&app.agents[i]) != .Chat)) do continue
		if app.agents[i].archived do toggle_archive_session(app, i)
		select_agent(app, i)
		return true, true
	}
	r := dup_scan_live(id) // dup_resume.odin
	if r.odin_pid <= 0 && r.other_pid <= 0 do return
	swap_notice(r.app_len > 0 ? fmt.tprintf(RESUME_ELSEWHERE[app.locale], string(r.app_buf[:r.app_len])) : RESUME_OPEN[app.locale])
	return true, false
}

// Opens the conversation in g_resume, in project `group` when given. Returns its row, or -1.
resume_open :: proc(app: ^App_State, group := -1) -> int {
	s := &g_resume
	id := string(s.id[:])
	if !claude_id_ok(id) do return -1
	if live, _ := resume_elsewhere(app, id); live do return -1
	if i := resume_row(app, id); i >= 0 {
		if app.agents[i].archived do toggle_archive_session(app, i)
		select_agent(app, i)
		return i
	}
	cwd := string(s.cwd[:s.cwd_len])
	idx := create_terminal_session(app, group >= 0 ? group : history_group_for_path(app, cwd), .Shell, cwd)
	if idx < 0 do return -1
	cmd := string(s.cmd[:s.cmd_len])
	if len(cmd) == 0 do cmd = fmt.tprintf("%s %s", s.agent == .Codex ? "codex resume" : "claude --resume", id)
	if ts := ensure_terminal_spawned(app, idx); ts != nil do term_write_str(ts, fmt.tprintf("%s\r", cmd))
	select_agent(app, idx)
	return idx
}

// Opens the conversation in g_resume as a chat, the way ⌘Y does: its messages are read from the
// transcript, and the next one sent continues it.
@(private = "file")
resume_open_chat :: proc(app: ^App_State) {
	s := &g_resume
	r := Hist_Row {
		kind      = .Transcript,
		agent     = s.agent,
		source    = s.agent == .Codex ? SRC_CODEX : SRC_CLAUDE,
		resumable = true,
		sid       = string(s.id[:]),
		cwd       = string(s.cwd[:s.cwd_len]),
		path      = string(s.path[:s.path_len]),
	}
	for &h in g_hist.tr_rows do if h.sid == r.sid do r.title, r.prompt = h.title, h.prompt
	h := history_hit_for_row(&r)
	search_resume_hit(app, &h)
}

// ⌘K: a query that holds a conversation id offers to resume it.
resume_cmd_append :: proc(app: ^App_State, query: string, out: ^[48]Cmd_Entry, n: int) -> int {
	id, cmd := resume_parse(query)
	if len(id) == 0 || n >= len(out) do return n
	resume_find(id, cmd)
	out[n] = Cmd_Entry{kind = .Resume_Conversation, agent_idx = -1, label = RESUME_LABEL[app.locale]}
	return n + 1
}

// ── On the home ──────────────────────────────────────────────────────────────

// The id, and its command, in the home's box when it holds nothing else.
@(private = "file")
resume_home :: proc(app: ^App_State) -> (id, cmd: string) {
	if !hd_on_home(app) || len(app.composer_attachments) > 0 || g_paste_chips.n > 0 || g_secret_chips.n > 0 do return
	return resume_parse(field_str(&app.composer_field))
}

// compute_launchpad_geom: the conversation takes the place of the agents.
resume_home_chip :: proc(app: ^App_State, lg: ^Launchpad_Geom) {
	id, cmd := resume_home(app)
	if len(id) == 0 || behavior_is_open(&app.beh, ID_CMD_MENU) do return // ⌘K may hold another id in g_resume
	resume_find(id, cmd)
	s := &g_resume
	cwd := string(s.cwd[:s.cwd_len])
	folder := cwd == os.get_env("HOME", context.temp_allocator) ? "~" : os.base(cwd)
	label := s.found ? fmt.tprintf(RESUME_IN[app.locale], folder) : RESUME_NONE[app.locale]
	lg.row1[0] = Launchpad_Chip{item = {kind = .Tui_Agent, tui_agent = s.agent, id = RESUME_CHIP, label = label, installed = true}}
	lg.row1_count = 1
	if !s.found do return
	lg.row1[1] = Launchpad_Chip{item = {kind = .Gui_Chat, id = RESUME_CHAT_CHIP, label = RESUME_CHAT[app.locale], installed = true}}
	lg.row1_count = 2
}

// submit_prompt: true when the home's box held an id. One that is not on this computer stays in the box,
// under a button that says so.
resume_submit :: proc(app: ^App_State, chat := false) -> bool {
	id, cmd := resume_home(app)
	if len(id) == 0 do return false
	resume_find(id, cmd, true)
	if !g_resume.found || (chat && !daemon_client_connected(&app.client)) do return true
	live, shown := resume_elsewhere(app, id)
	if live && !shown do return true
	field_clear(&app.composer_field)
	home_draft_note_start(app)
	if live do return true
	if chat do resume_open_chat(app)
	else do _ = resume_open(app)
	return true
}

// Enter in the box: with Option, an id opens as a chat. False leaves the key to upstream.
resume_enter :: proc(app: ^App_State, mods: u32) -> bool {
	return (mods & (MOD_ALT | MOD_SHIFT | MOD_CMD | MOD_CTRL)) == MOD_ALT && resume_submit(app, chat = true)
}

// execute_launcher_item: a press on one of the conversation's buttons.
resume_launch :: proc(app: ^App_State, item: Launcher_Item) -> bool {
	return (item.id == RESUME_CHIP || item.id == RESUME_CHAT_CHIP) && resume_submit(app, chat = item.id == RESUME_CHAT_CHIP)
}

// ── Words ────────────────────────────────────────────────────────────────────

RESUME_LABEL := [Locale]string {
	.EN = "Resume conversation",
	.ES = "Reanudar conversación",
	.ZH = "恢复对话",
}

@(private = "file")
RESUME_IN := [Locale]string {
	.EN = "Resume in %s",
	.ES = "Reanudar en %s",
	.ZH = "在 %s 中恢复",
}

RESUME_CHAT := [Locale]string {
	.EN = "Open as a chat",
	.ES = "Abrir como chat",
	.ZH = "以聊天方式打开",
}

@(private = "file")
RESUME_ELSEWHERE := [Locale]string {
	.EN = "Still open in %s. Quit it there first.",
	.ES = "Sigue abierta en %s. Ciérrala allí primero.",
	.ZH = "仍在 %s 中打开，请先在那里退出。",
}

@(private = "file")
RESUME_OPEN := [Locale]string {
	.EN = "Still open in another tab. Quit it there first.",
	.ES = "Sigue abierta en otra pestaña. Ciérrala allí primero.",
	.ZH = "仍在其他标签页中打开，请先在那里退出。",
}

@(private = "file")
RESUME_NONE := [Locale]string {
	.EN = "No conversation with this id on this computer",
	.ES = "Ninguna conversación con este id en este ordenador",
	.ZH = "此电脑上没有该 ID 的对话",
}
