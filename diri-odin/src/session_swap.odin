package diri

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:time"
import "../sysport/posix"

// Swapping a conversation between a terminal and a chat, from its row's menu (vkarcher fork).
// One conversation runs in one process at a time, so the side being left ends first, and only when it
// is idle. To a chat: Claude is asked to quit, the transcript is read, and the chat takes the
// terminal's place once the service lists it; until then the terminal stays, so a failure loses nothing.
// To a terminal: the chat moves to the history and the resume command is typed into a new shell, as from
// the home screen (resume_by_id.odin). Folder, profile, pin, split pane, chosen name and full access follow.

@(private = "file") SWAP_QUIT_S :: 8 // how long the agent has to quit
@(private = "file") SWAP_LIST_S :: 10.0 // how long the service has to list the new chat

// The options that skip every permission question.
@(private = "file") SWAP_FULL_CLAUDE :: "--dangerously-skip-permissions"
@(private = "file") SWAP_FULL_CODEX :: "--dangerously-bypass-approvals-and-sandbox"

Swap_Conv :: struct {
	id:    string, // the conversation, "" = nothing to swap
	agent: Tui_Agent_Kind,
	pid:   i32, // the agent running it in the terminal, 0 = none
	busy:  bool,
	full:  bool, // runs without asking for permissions
}

Swap_State :: struct {
	running: bool, // a swap to a chat is under way: one at a time
	ended:   bool, // the agent has quit
	pid:     i32,
	start:   i64,
	full:    bool,
	named:   bool,
	pinned:  bool,
	source:  int,
	row, conv, tid, path, title, cwd, gname, gpath: string, // heap
	msgs:    [dynamic]Imported_Msg,
	until:   f64, // when to stop waiting for the chat, 0 = not asked for yet
}

g_swap: Swap_State // filled on a background thread while `running`

// ── What a row runs ──────────────────────────────────────────────────────────

// The conversation row `idx` holds, when it can be swapped. Temp allocator.
swap_conversation :: proc(app: ^App_State, idx: int) -> (c: Swap_Conv) {
	if idx < 0 || idx >= app.agent_count do return
	a := &app.agents[idx]
	if len(agent_id(a)) == 0 || remote_agent_is(a) do return
	#partial switch row_kind(a) {
	case .Terminal:
		if row_terminal(a).wt_pending || len(row_d1_sid(a)) > 0 || row_terminal(a).dup_ext_pid > 0 do return
		ts := row_term(app, a)
		c.busy = row_working(a)
		if ts != nil && !ts.exited && ts.tn.valid && ts.tn.prog.agent == .Claude {
			c.agent, c.pid = .Claude, ts.tn.pid
			for p in ccp_claude_procs(c.pid) do c.id, c.busy = p.id, c.busy || !p.idle // ccp_account.odin
			buf := make([]u8, TERM_ARGS_MAX, context.temp_allocator)
			argv: [64]string
			_, n := term_pid_argv(c.pid, buf, argv[:])
			for w in argv[:clamp(n, 0, len(argv))] do if w == SWAP_FULL_CLAUDE || w == "bypassPermissions" do c.full = true
			return
		}
		// shortcut: a running Codex is not offered, as nothing it keeps names its conversation by process;
		// find the rollout file it holds open if that is missed.
		if ts != nil && len(term_prog_running(&ts.tn.prog)) > 0 do return // another program is in front
		if cmd := term_resume_command(app, idx); len(cmd) > 0 { // Claude has quit and printed it
			id, _ := resume_parse(cmd)
			return {id = id, agent = .Claude}
		}
	case .Chat:
		ti := store_find_thread(&app.client.state, agent_id(a))
		if ti < 0 do return
		th := &app.client.state.threads[ti]
		if len(th.host) > 0 do return
		for &s in g_sandbox.cfg.instances do if s.session_id == th.id do return // its agent runs in there, a terminal would not
		p := th.last_provider.? or_else .Claude
		if p != .Claude && p != .Codex do return
		sid := thread_provider_sid(th, p)
		if !claude_id_ok(sid) do return
		c = {id = sid, agent = p == .Codex ? .Codex : .Claude, full = perm_mode_for_thread(&app.client.state, th) == .Full}
		c.busy = row_working(a) || th.running || th.background || len(th.queued) > 0
	}
	return
}

// The row menu's item.
swap_ctx_item :: proc(app: ^App_State, idx: int, out: ^[CTX_MENU_MAX]Ctx_Menu_Item, n: ^int) {
	if g_swap.running || !daemon_client_connected(&app.client) || len(swap_conversation(app, idx).id) == 0 do return
	out[n^] = Ctx_Menu_Item{.Swap_Session, row_kind(&app.agents[idx]) == .Chat ? SWAP_TERMINAL[app.locale] : RESUME_CHAT[app.locale], false, 0}
	n^ += 1
}

// ── Swapping ─────────────────────────────────────────────────────────────────

swap_session :: proc(app: ^App_State, idx: int) {
	c := swap_conversation(app, idx)
	if g_swap.running || len(c.id) == 0 || !daemon_client_connected(&app.client) do return
	resume_find(c.id, "", true)
	if !g_resume.found {
		swap_notice(SWAP_EMPTY[app.locale])
		return
	}
	if row_kind(&app.agents[idx]) == .Terminal {
		for i in 0 ..< app.agent_count do if o := swap_conversation(app, i); i != idx && o.id == c.id do c.busy ||= o.busy || o.pid > 0
		if c.busy || (c.pid == 0 && dup_resume_live_any(c.id)) do swap_notice(SWAP_BUSY[app.locale]) // or it was resumed elsewhere since
		else do swap_to_chat(app, idx, &c)
		return
	}
	thread_draft_leave(app) // what is in the composer counts as this chat's draft
	unsent := thread_draft_has(app, idx)
	thread_draft_bind(app)
	if unsent do swap_notice(SWAP_UNSENT[app.locale])
	else if c.busy || dup_resume_live_any(c.id) do swap_notice(SWAP_BUSY[app.locale])
	else do swap_to_terminal(app, idx, &c)
}

@(private = "file")
swap_to_terminal :: proc(app: ^App_State, idx: int, c: ^Swap_Conv) {
	was := app.agents[idx]
	cmd := c.agent == .Codex ? "codex resume" : "claude --resume"
	if c.full do cmd = c.agent == .Codex ? "codex " + SWAP_FULL_CODEX + " resume" : "claude " + SWAP_FULL_CLAUDE + " --resume"
	resume_find(c.id, fmt.tprintf("%s %s", cmd, c.id))
	at := resume_open(app, was.group)
	if at < 0 do return
	a := &app.agents[at]
	a.pinned = was.pinned
	id := strings.clone(agent_id(a), context.temp_allocator)
	if was.named do session_rename(app, at, string(was.title_buf[:was.title_len]))
	swap_keep_place(app, agent_id(&was), id)
	swap_take_pane(app, agent_id(&was), id)
	swap_drop_chat(app, agent_id(&was))
	select_agent(app, find_agent_idx_by_id(app, id)) // in its pane now
	sbg_mark_dirty(app, true)
}

@(private = "file")
swap_to_chat :: proc(app: ^App_State, idx: int, c: ^Swap_Conv) {
	a := &app.agents[idx]
	context.allocator = runtime.heap_allocator()
	r := &g_resume
	title := agent_title(a, app.locale)
	if !a.named do for &h in g_hist.tr_rows do if h.sid == c.id && len(h.title) > 0 do title = h.title
	g_swap = {
		running = true,
		pid     = c.pid,
		start   = c.pid > 0 ? diri_proc_start_us(c.pid) : 0,
		full    = c.full,
		named   = a.named,
		pinned  = a.pinned,
		source  = c.agent == .Codex ? SRC_CODEX : SRC_CLAUDE,
		row     = strings.clone(agent_id(a)),
		conv    = strings.clone(c.id),
		tid     = fmt.aprintf("rs-%s-%d", c.id, diri_now_unix()), // a new chat each time: the last one is in the history as it was
		path    = strings.clone(string(r.path[:r.path_len])),
		title   = strings.clone(title),
		cwd     = strings.clone(string(r.cwd[:r.cwd_len])),
	}
	if g := a.group; g >= 0 && g < app.group_count { // it stays in its project, wherever it was started
		g_swap.gpath = strings.clone(string(app.groups[g].path_buf[:app.groups[g].path_len]))
		g_swap.gname = strings.clone(group_full_name(&app.groups[g], app.locale))
	}
	diri_os_dispatch_async_bg(swap_work, swap_done, nil)
}

swap_work :: proc "c" (_: rawptr) {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	s := &g_swap
	alive :: proc(s: ^Swap_State) -> bool {return s.pid > 0 && s.start != 0 && diri_proc_start_us(s.pid) == s.start}
	if alive(s) do _ = posix.kill(posix.pid_t(s.pid), .SIGTERM)
	for _ in 0 ..< SWAP_QUIT_S * 20 {
		if !alive(s) do break
		time.sleep(50 * time.Millisecond)
	}
	s.ended = !alive(s)
	if !s.ended do return
	cwd: string
	s.msgs, cwd = transcript_read_conversation(s.path, s.source, sid = s.conv)
	delete(cwd)
	if len(s.gpath) > 0 do return
	delete(s.gname)
	root := resolve_canonical_repo_root(s.cwd)
	name: [96]u8
	s.gpath = strings.clone(root)
	s.gname = strings.clone(string(name[:resolve_project_display_name(root, name[:])]))
}

swap_done :: proc "c" (_: rawptr) {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	s := &g_swap
	app := &g_app
	if !s.ended {
		swap_notice(SWAP_STUCK[app.locale])
		swap_clear()
		return
	}
	// Chats already on this conversation stopped where the terminal took over: to the history.
	for i := app.agent_count - 1; i >= 0; i -= 1 {
		if row_kind(&app.agents[i]) != .Chat do continue
		ti := store_find_thread(&app.client.state, agent_id(&app.agents[i]))
		if ti < 0 do continue
		if th := &app.client.state.threads[ti]; th.claude_sid == s.conv || th.codex_sid == s.conv do swap_drop_chat(app, strings.clone(th.id, context.temp_allocator))
	}
	swap_keep_place(app, s.row, s.tid)
	c := &app.client
	_ = daemon_client_resume_session(c, s.tid, s.source == SRC_CODEX ? "codex" : "claude", s.conv, s.title, s.cwd, s.gname, s.gpath, s.msgs[:])
	// A terminal that asks does not become a chat that does not, whatever new chats start in.
	ask_less := c.state.perm_default == .Full
	for &g in c.state.groups do ask_less ||= g.perm_mode == .Full && g.path == s.gpath
	if s.full || ask_less do _ = daemon_client_set_perm_mode(c, s.tid, s.full ? .Full : .Auto)
	if s.pinned do _ = daemon_client_set_thread_flags(c, s.tid, true, false)
	s.until = app.elapsed_sec + SWAP_LIST_S
	diri_os_request_render()
}

// Each frame: once the service lists the new chat, it takes the terminal's place.
swap_tick :: proc(app: ^App_State) {
	s := &g_swap
	if s.until == 0 do return
	at := find_agent_idx_by_id(app, s.tid)
	if at < 0 {
		if app.elapsed_sec < s.until do return
		swap_keep_place(app, s.tid, s.row)
		swap_notice(SWAP_STUCK[app.locale])
		swap_clear()
		return
	}
	if s.named do session_rename(app, at, s.title)
	swap_take_pane(app, s.row, s.tid)
	if at = find_agent_idx_by_id(app, s.tid); at >= 0 do select_agent(app, at)
	if old := find_agent_idx_by_id(app, s.row); old >= 0 {
		if row_term_agent(&app.agents[old]) == .Shell {
			close_session_at(app, old) // the shell and what it showed come back with ⌘Z
		} else {
			term_row_end(app, &app.agents[old])
			close_session_at(app, old, false)
		}
	}
	sbg_mark_dirty(app, true)
	swap_clear()
}

@(private = "file")
swap_clear :: proc() {
	context.allocator = runtime.heap_allocator()
	s := &g_swap
	for v in ([]string{s.row, s.conv, s.tid, s.path, s.title, s.cwd, s.gname, s.gpath}) do delete(v)
	for m in s.msgs do delete(m.text)
	delete(s.msgs)
	s^ = {}
}

// Folder, place in it and profile go from session `old` to session `new`.
@(private = "file")
swap_keep_place :: proc(app: ^App_State, old, new: string) {
	psec_replace_session(app, old, new)
	prof_replace_session(old, new)
	card_replace_session(old, new)
}

// Session `new` shows in the split pane `old` is in.
@(private = "file")
swap_take_pane :: proc(app: ^App_State, old, new: string) {
	at := find_agent_idx_by_id(app, new)
	si, pi := find_split_for_agent(app, find_agent_idx_by_id(app, old))
	if at < 0 || si < 0 do return
	if osi, _ := find_split_for_agent(app, at); osi >= 0 do return
	sp := &app.splits[si]
	leads := sp.lead == split_key(sp, pi)
	sp.panes[pi] = at
	split_set_pane_id(sp, pi, new)
	if leads do sp.lead = split_key(sp, pi)
	if split_active_index(app) == si {
		app.split_vis.pane_scrolls[pi] = {}
		app.split_vis.pane_auto_scroll[pi] = true
	}
}

// Chat `id` leaves the list for the history. No ⌘Z: it would come back beside the terminal that runs it.
@(private = "file")
swap_drop_chat :: proc(app: ^App_State, id: string) {
	i := find_agent_idx_by_id(app, id)
	if i < 0 do return
	thread_draft_closed(app, td_key_agent(app, i), true)
	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(&sb, `{"op":"delete_thread","undo":false,"thread_id":`)
	json_write_str(&sb, id)
	strings.write_byte(&sb, '}')
	_ = daemon_client_write_line(&app.client, strings.to_string(sb))
	send_instant_forget(&app.client, id)
	agent_row_remove(app, i)
}

// The service: ⌘Z skips chat `tid`, just closed. It stays in the history.
swap_forget_undo :: proc(d: ^Daemon, tid: string) {
	n := len(d.closed_undo)
	if n == 0 || d.closed_undo[n - 1].thread.id != tid do return
	e := pop(&d.closed_undo)
	store_thread_destroy(&e.thread)
}

// One line at the top of the window, for a few seconds.
swap_notice :: proc(text: string) {
	@(static) buf: [160]u8
	g_keys.notice, g_keys.notice_t = string(buf[:copy(buf[:], text)]), 4
	diri_os_request_render()
}

// ── Words ────────────────────────────────────────────────────────────────────

@(private = "file")
SWAP_TERMINAL := [Locale]string {
	.EN = "Open in a terminal",
	.ES = "Abrir en una terminal",
	.ZH = "在终端中打开",
}

@(private = "file")
SWAP_BUSY := [Locale]string {
	.EN = "Still working. Try again when it has finished.",
	.ES = "Sigue trabajando. Vuelve a intentarlo cuando termine.",
	.ZH = "仍在运行，请在完成后重试。",
}

@(private = "file")
SWAP_UNSENT := [Locale]string {
	.EN = "Send or clear your message first.",
	.ES = "Envía o borra antes tu mensaje.",
	.ZH = "请先发送或清空您的消息。",
}

@(private = "file")
SWAP_EMPTY := [Locale]string {
	.EN = "Nothing to open yet. Send a message first.",
	.ES = "Aún no hay nada que abrir. Envía antes un mensaje.",
	.ZH = "还没有内容，请先发送一条消息。",
}

@(private = "file")
SWAP_STUCK := [Locale]string {
	.EN = "The chat did not open. Carry on in the terminal.",
	.ES = "El chat no se abrió. Continúa en la terminal.",
	.ZH = "聊天未能打开，请在终端中继续。",
}
