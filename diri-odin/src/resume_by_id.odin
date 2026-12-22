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
@(private = "file")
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
		if row_kind(a) == .Terminal && !row_dup_hidden(a) && row_resume_id(a) == sid do return i
	}
	return -1
}

// Opens the conversation in g_resume.
resume_open :: proc(app: ^App_State) {
	s := &g_resume
	id := string(s.id[:])
	if !claude_id_ok(id) do return
	// shortcut: only rows Diri itself resumes are found; a conversation typed by hand into a shell
	// gets a second tab. Match the running Claude's session id if that bites.
	if i := resume_row(app, id); i >= 0 {
		if app.agents[i].archived do toggle_archive_session(app, i)
		select_agent(app, i)
		return
	}
	cwd := string(s.cwd[:s.cwd_len])
	idx := create_terminal_session(app, history_group_for_path(app, cwd), .Shell, cwd)
	if idx < 0 do return
	cmd := string(s.cmd[:s.cmd_len])
	if len(cmd) == 0 do cmd = fmt.tprintf("%s %s", s.agent == .Codex ? "codex resume" : "claude --resume", id)
	if ts := ensure_terminal_spawned(app, idx); ts != nil do term_write_str(ts, fmt.tprintf("%s\r", cmd))
	select_agent(app, idx)
}

// Opens the conversation in g_resume as a chat, the way ⌘Y does: its messages are read from the
// transcript, and the next one sent continues it. While it still runs somewhere, its terminal opens.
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
	if dup_resume_live_any(r.sid) { // dup_resume.odin
		history_resume_in_terminal(app, &r)
		return
	}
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
	field_clear(&app.composer_field)
	home_draft_note_start(app)
	if chat do resume_open_chat(app)
	else do resume_open(app)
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

@(private = "file")
RESUME_CHAT := [Locale]string {
	.EN = "Open as a chat",
	.ES = "Abrir como chat",
	.ZH = "以聊天方式打开",
}

@(private = "file")
RESUME_NONE := [Locale]string {
	.EN = "No conversation with this id on this computer",
	.ES = "Ninguna conversación con este id en este ordenador",
	.ZH = "此电脑上没有该 ID 的对话",
}
