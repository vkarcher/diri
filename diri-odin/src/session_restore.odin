package diri

import "core:encoding/json"
import "core:fmt"
import "core:strings"

// Bringing agents back after the Mac restarts (vkarcher fork). Claude is typed into a shell, so that ccp
// picks the account (ccp_account.odin), and upstream only resumes the agents it started itself. The
// terminal service therefore keeps, for each shell, the command that resumes the conversation running in
// it, and types it when that shell comes back. An agent that had been quit gets its command typed without
// Enter: it is one key away, and does not start unasked.

@(private = "file") RESTORE_QUIT_MS :: 5_000 // an agent gone this shortly before the service stops went down with the Mac
@(private = "file") RESTORE_WAIT_S :: 20 // how long the window waits for the terminal service

Shell_Resume :: struct {
	cmd:     string, // "claude … --resume <id>", "" = nothing to bring back
	quit:    bool, // the agent has been quit since
	quit_ms: i64,
}

// Claude's options worth giving again. The others pick a conversation, or make sense only once.
@(private = "file")
RESTORE_FLAGS := []string{"--dangerously-skip-permissions", "--allow-dangerously-skip-permissions", "--chrome", "--no-chrome", "--ide", "--verbose", "--strict-mcp-config", "--disable-slash-commands", "--safe-mode", "--bare", "--restricted", "--brief", "--allow-account-switch", "--ax-screen-reader", "--exclude-dynamic-system-prompt-sections"}
@(private = "file")
RESTORE_VALUED := []string{"--model", "--fallback-model", "--effort", "--permission-mode", "--agent", "--agents", "--settings", "--setting-sources", "--system-prompt", "--append-system-prompt", "--system-prompt-file", "--append-system-prompt-file", "--system-prompt-snapshot", "--autocompact", "--plugin-dir", "--plugin-url", "--name", "-n", "--debug-file"}
@(private = "file")
RESTORE_LISTS := []string{"--add-dir", "--mcp-config", "--allowedTools", "--allowed-tools", "--disallowedTools", "--disallowed-tools", "--tools", "--betas", "--channels", "--remote-control"}

// The command that resumes Claude's conversation `id` with the options in `argv`, never its first prompt.
// `whole`: false when they could not be given again.
restore_claude_command :: proc(argv: []string, id: string) -> (cmd: string, whole: bool) #optional_ok {
	has :: proc(list: []string, w: string) -> bool {
		for o in list do if o == w do return true
		return false
	}
	out := make([dynamic]string, context.temp_allocator)
	append(&out, "claude")
	for i := 1; i < len(argv); i += 1 {
		w := argv[i]
		eq := strings.index_byte(w, '=')
		name := eq > 0 ? w[:eq] : w
		valued, list := has(RESTORE_VALUED, name), has(RESTORE_LISTS, name)
		if !valued && !list && !has(RESTORE_FLAGS, w) do continue
		append(&out, w)
		if eq > 0 do continue
		if valued && i + 1 < len(argv) {
			i += 1
			append(&out, argv[i])
		}
		for list && i + 1 < len(argv) && !strings.has_prefix(argv[i + 1], "-") {
			i += 1
			append(&out, argv[i])
		}
	}
	append(&out, "--resume", id)
	// Too long to type into a shell that is still starting, or not plain text. No option then: some of them
	// restrict what the others allow.
	ok, line := resume_parse(d1_sh_join(out[:]))
	if len(ok) == 0 do return fmt.tprintf("claude --resume %s", id), false
	return line, len(argv) > 0
}

// dterm_conversation_update and dt_fg_report: a turn ended, another program came to the front, or the
// service stops.
restore_note :: proc(t: ^Dterm) {
	if t.agent != .Shell || !t.running || t.d1 != nil || t.ts == nil || t.ts.master_fd < 0 do return
	r := &t.again
	pgid := tn_tcgetpgrp(t.ts.master_fd)
	if pgid <= 1 do return
	if pgid == t.ts.pid { // the shell itself
		if len(r.cmd) == 0 do return
		if g_dterm.stop {
			if r.quit && dterm_now_ms() - r.quit_ms < RESTORE_QUIT_MS do r.quit = false
		} else if !r.quit {
			r.quit, r.quit_ms = true, dterm_now_ms()
			g_dterm.index_dirty = true
		}
		return
	}
	cmd := ""
	agent := t.ts.tn.valid ? t.ts.tn.prog.agent : .Shell
	buf := make([]u8, TERM_ARGS_MAX, context.temp_allocator)
	argv: [64]string
	for p in ccp_claude_procs(pgid) do if p.terminal { // ccp_account.odin
		// Claude writes a conversation down at its first message: until then the one before is worth more.
		if path, _ := dup_transcript_find(.Claude, p.id, ""); len(path) == 0 do break
		_, n := term_pid_argv(pgid, buf, argv[:])
		cmd = restore_claude_command(argv[:clamp(n, 0, len(argv))], p.id)
	}
	if len(cmd) == 0 && agent == .Codex {
		if id := tc_conversation(.Codex, pgid, ""); len(id) > 0 {
			full := false
			_, n := term_pid_argv(pgid, buf, argv[:])
			for w in argv[:clamp(n, 0, len(argv))] do full ||= w == "--dangerously-bypass-approvals-and-sandbox"
			cmd = fmt.tprintf("codex%s resume %s", full ? " --dangerously-bypass-approvals-and-sandbox" : "", id)
		}
	}
	if len(cmd) == 0 {
		// An agent whose conversation is not known yet: the last one stays as it was. Another program: the
		// agent has gone without the shell being seen, or the shell has gone on to something else.
		if len(r.cmd) == 0 || agent == .Claude || agent == .Codex || g_dterm.stop do return
		if !r.quit {
			r.quit, r.quit_ms = true, dterm_now_ms()
			g_dterm.index_dirty = true
			return
		}
	} else if cmd == r.cmd && !r.quit do return
	kept := strings.clone(cmd)
	delete(r.cmd)
	r^ = {cmd = kept}
	g_dterm.index_dirty = true
}

// dt_mark_restored: the shell is about to start again. What is typed here waits for it.
restore_type :: proc(t: ^Dterm) {
	if t.agent != .Shell do return
	id, cmd := resume_parse(t.again.cmd) // resume_by_id.odin
	if len(id) == 0 { // the agent of a card is one key away too, without Enter
		append(&t.tin, ..transmute([]u8)card_command_of(t.id)) // agent_cards.odin
		return
	}
	append(&t.tin, ..transmute([]u8)cmd)
	// Not started beside a process that still runs it: resumed elsewhere, or slow to end.
	if !t.again.quit && !dup_resume_live_any(id) do append(&t.tin, '\r')
}

restore_write_index :: proc(sb: ^strings.Builder, t: ^Dterm) {
	if len(t.again.cmd) == 0 do return
	strings.write_string(sb, `,"again":`)
	json_write_str(sb, t.again.cmd)
	fmt.sbprintf(sb, `,"again_quit":%v`, t.again.quit)
}

restore_load :: proc(t: ^Dterm, o: json.Object) {
	t.again = {cmd = strings.clone(json_obj_str(o, "again", "")), quit = json_obj_bool(o, "again_quit", false)}
}

// layout_store_restore_once: true while the terminal service is still starting, as after the Mac restarts.
// Tabs restored before it answers would get new shells in the app, which nothing saves.
restore_waits :: proc(app: ^App_State) -> bool {
	if len(g_dterm_sock) == 0 || app.elapsed_sec >= RESTORE_WAIT_S do return false
	if daemon_client_connected(&app.client) && app.client.roster_version > 0 do return false // it has answered: it started its terminals first, or could not
	if fd := diri_uds_connect(strings.clone_to_cstring(g_dterm_sock, context.temp_allocator)); fd >= 0 {
		diri_fd_close(fd)
		return false
	}
	diri_os_request_render_after(50)
	return true
}

// app_frame: until its tabs are back, the window takes no input: it would land in whichever comes back.
restore_frame_begin :: proc(app: ^App_State, events: []Event) {
	ls := &app.layout_store
	if ls.restored || len(ls.path) == 0 || !app.prefs_synced_once || len(events) == 0 || !restore_waits(app) do return
	for &e in events do e.kind = .None
}
