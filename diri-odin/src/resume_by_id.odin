package diri

import "core:fmt"
import "core:os"
import "core:strings"

// Resuming a conversation from its id, to bring one over from another terminal app (vkarcher fork).
// The id, or the whole command an agent prints when it exits ("claude --resume <id>"), goes into the
// home's box or into ⌘K. The home then offers the conversation in place of the agents, and Enter
// resumes it instead of sending the text. It runs in a terminal in the conversation's folder, with the
// command typed into the shell, so the active ccp account runs it (ccp_account.odin).

@(private = "file") RESUME_CHIP :: "fork:resume"

Resume_State :: struct {
	id:      [36]u8, // the conversation last looked up
	agent:   Tui_Agent_Kind,
	found:   bool, // its transcript is on this computer
	cwd:     [ROW_PATH_CAP]u8, // where it resumes; the home folder when its own is not known
	cwd_len: int,
}

when ODIN_TEST {
	@(thread_local) g_resume: Resume_State // tests run side by side
} else {
	g_resume: Resume_State
}

// The conversation id `text` holds: alone, or at the end of a command that resumes it. "" = neither.
resume_id_in :: proc(text: string) -> string {
	if len(text) > 512 do return "" // asked every frame
	f := strings.fields(text, context.temp_allocator)
	n := len(f)
	if n == 0 || !claude_id_ok(f[n - 1]) do return ""
	if n == 1 do return f[0]
	if n < 3 || (f[0] != "claude" && f[0] != "codex") do return ""
	return f[n - 2] == "--resume" || f[n - 2] == "-r" || f[n - 2] == "resume" ? f[n - 1] : ""
}

// Fills g_resume for `id`. It reads the disk, so the last answer is kept unless `again`.
@(private = "file")
resume_find :: proc(id: string, again := false) {
	s := &g_resume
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
	if ts := ensure_terminal_spawned(app, idx); ts != nil do term_write_str(ts, fmt.tprintf("%s %s\r", s.agent == .Codex ? "codex resume" : "claude --resume", id))
	select_agent(app, idx)
}

// ⌘K: a query that holds a conversation id offers to resume it.
resume_cmd_append :: proc(app: ^App_State, query: string, out: ^[48]Cmd_Entry, n: int) -> int {
	id := resume_id_in(query)
	if len(id) == 0 || n >= len(out) do return n
	resume_find(id)
	out[n] = Cmd_Entry{kind = .Resume_Conversation, agent_idx = -1, label = RESUME_LABEL[app.locale]}
	return n + 1
}

// ── On the home ──────────────────────────────────────────────────────────────

// The id in the home's box when it holds nothing else.
@(private = "file")
resume_home_id :: proc(app: ^App_State) -> string {
	if !hd_on_home(app) || len(app.composer_attachments) > 0 || g_paste_chips.n > 0 || g_secret_chips.n > 0 do return ""
	return resume_id_in(field_str(&app.composer_field))
}

// compute_launchpad_geom: the conversation takes the place of the agents.
resume_home_chip :: proc(app: ^App_State, lg: ^Launchpad_Geom) {
	id := resume_home_id(app)
	if len(id) == 0 || behavior_is_open(&app.beh, ID_CMD_MENU) do return // ⌘K may hold another id in g_resume
	resume_find(id)
	s := &g_resume
	cwd := string(s.cwd[:s.cwd_len])
	folder := cwd == os.get_env("HOME", context.temp_allocator) ? "~" : os.base(cwd)
	label := s.found ? fmt.tprintf(RESUME_IN[app.locale], folder) : RESUME_NONE[app.locale]
	lg.row1[0] = Launchpad_Chip{item = {kind = .Tui_Agent, tui_agent = s.agent, id = RESUME_CHIP, label = label, installed = true}}
	lg.row1_count = 1
}

// submit_prompt: true when the home's box held an id. One that is not on this computer stays in the box,
// under a button that says so.
resume_submit :: proc(app: ^App_State) -> bool {
	id := resume_home_id(app)
	if len(id) == 0 do return false
	resume_find(id, true)
	if !g_resume.found do return true
	field_clear(&app.composer_field)
	home_draft_note_start(app)
	resume_open(app)
	return true
}

// execute_launcher_item: a press on the conversation's button.
resume_launch :: proc(app: ^App_State, item: Launcher_Item) -> bool {
	return item.id == RESUME_CHIP && resume_submit(app)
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
RESUME_NONE := [Locale]string {
	.EN = "No conversation with this id on this computer",
	.ES = "Ninguna conversación con este id en este ordenador",
	.ZH = "此电脑上没有该 ID 的对话",
}
