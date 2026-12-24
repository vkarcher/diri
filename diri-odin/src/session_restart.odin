package diri

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "../sysport/posix"

// Restarting a terminal's Claude on its own conversation (vkarcher fork): it is asked to quit, then the
// command that resumes it is typed into the same shell with the options it had. The shell's `claude` picks
// ccp's active account, so this moves a running conversation to the account just chosen. A chat needs none
// of it: each of its turns starts under the active account (ccp_account.odin).

@(private = "file") RESTART_QUIT_S :: 10.0 // how long Claude has to quit, up to three seconds, and its shell to be in front

@(private = "file")
Restart :: struct {
	row:   string, // the session
	cmd:   string,
	pid:   i32,
	start: i64, // when that process started: its number may be given again
	until: f64,
}

@(private = "file") g_restarts: [dynamic]Restart

@(private = "file")
restart_conversation :: proc(app: ^App_State, idx: int) -> (c: Swap_Conv) {
	if idx < 0 || idx >= app.agent_count || row_kind(&app.agents[idx]) != .Terminal do return
	if ts := row_term(app, &app.agents[idx]); ts == nil || ts.exited || ts.master_fd < 0 || ts.launch_agent != .Shell do return // without a shell under it, the terminal ends with Claude
	for r in g_restarts do if r.row == agent_id(&app.agents[idx]) do return
	return swap_conversation(app, idx) // session_swap.odin
}

restart_ctx_item :: proc(app: ^App_State, idx: int, out: ^[CTX_MENU_MAX]Ctx_Menu_Item, n: ^int) {
	c := restart_conversation(app, idx)
	if len(c.id) == 0 do return
	out[n^] = Ctx_Menu_Item{.Restart_Session, c.busy ? RESTART_STOP[app.locale] : RESTART_LABEL[app.locale], c.busy, c.busy ? 1 : 0}
	n^ += 1
}

restart_cmd_append :: proc(app: ^App_State, query: string, out: ^[48]Cmd_Entry, n: int) -> int {
	lbl := RESTART_LABEL[app.locale]
	if n >= len(out) || !contains_ci(lbl, query) || len(restart_conversation(app, app.active_agent).id) == 0 do return n
	out[n] = Cmd_Entry{kind = .Restart_Session, agent_idx = -1, label = lbl}
	return n + 1
}

// `stop`: the person was told that it is working.
restart_session :: proc(app: ^App_State, idx: int, stop: bool) {
	c := restart_conversation(app, idx)
	if len(c.id) == 0 do return
	switch {
	case ccp_switching(app): // it would start under the account being left
		swap_notice(RESTART_SWITCHING[app.locale])
		return
	case c.busy && !stop:
		swap_notice(RESTART_BUSY[app.locale])
		return
	case c.pid == 0 && dup_resume_live_any(c.id):
		swap_notice(RESTART_ELSEWHERE[app.locale])
		return
	}
	context.allocator = runtime.heap_allocator()
	r := Restart{row = strings.clone(agent_id(&app.agents[idx])), pid = c.pid, until = app.elapsed_sec + RESTART_QUIT_S}
	if c.pid > 0 {
		buf := make([]u8, TERM_ARGS_MAX, context.temp_allocator)
		argv: [64]string
		_, n := term_pid_argv(c.pid, buf, argv[:])
		cmd, whole := restore_claude_command(argv[:clamp(n, 0, len(argv))], c.id) // session_restore.odin
		if !whole || n >= len(argv) { // some options restrict what Claude may do
			delete(r.row)
			swap_notice(RESTART_OPTIONS[app.locale])
			return
		}
		// Claude writes a conversation down at its first message: before it there is none to resume.
		if path, _ := dup_transcript_find(.Claude, c.id, ""); len(path) == 0 do cmd = strings.trim_suffix(cmd, fmt.tprintf(" --resume %s", c.id))
		r.cmd = strings.clone(cmd)
		r.start = diri_proc_start_us(c.pid)
		if r.start != 0 do _ = posix.kill(posix.pid_t(c.pid), .SIGTERM)
	} else {
		cmd := restart_kept_command(row_dterm_id(&app.agents[idx]), c.id)
		resume_find(c.id, "", true)
		tn := &row_term(app, &app.agents[idx]).tn
		// Claude finds a conversation from the folder it started in, and the shell may have left it.
		if dir := string(g_resume.cwd[:g_resume.cwd_len]); g_resume.found && dir != string(tn.cwd_buf[:tn.cwd_len]) do cmd = fmt.tprintf("cd %s && %s", d1_sh_quote(dir), cmd)
		r.cmd = strings.clone(cmd)
	}
	append(&g_restarts, r)
	restart_tick(app)
}

// The command the terminal service keeps for an agent that has quit, which has its options.
@(private = "file")
restart_kept_command :: proc(term, id: string) -> string {
	plain := fmt.tprintf("claude --resume %s", id)
	data, err := os.read_entire_file_from_path(fmt.tprintf("%s/.diri-odin/terms/index.json", os.get_env("HOME", context.temp_allocator)), context.temp_allocator)
	if err != nil do return plain
	v, perr := json.parse(data, allocator = context.temp_allocator)
	root, ok := v.(json.Object)
	if perr != .None || !ok do return plain
	arr, _ := root["terms"].(json.Array)
	for e in arr {
		o := e.(json.Object) or_continue
		if json_obj_str(o, "id", "") != term do continue
		if kept, cmd := resume_parse(json_obj_str(o, "again", "")); kept == id && len(cmd) > 0 do return cmd
	}
	return plain
}

// Each frame: types the command once Claude has quit and its shell is in front again. A script that ran
// Claude, or what follows it on its line, must not get it.
restart_tick :: proc(app: ^App_State) {
	context.allocator = runtime.heap_allocator()
	for i := len(g_restarts) - 1; i >= 0; i -= 1 {
		r := &g_restarts[i]
		idx := find_agent_idx_by_id(app, r.row)
		ts := idx >= 0 ? row_term(app, &app.agents[idx]) : nil
		if ts != nil && !ts.exited {
			runs := r.pid > 0 && r.start != 0 && diri_proc_start_us(r.pid) == r.start
			if !runs && ts.master_fd >= 0 && ts.tn.valid && ts.tn.prog.at_shell && len(term_prog_running(&ts.tn.prog)) == 0 {
				term_write_str(ts, fmt.tprintf("\x15%s\r", r.cmd)) // ⌃U: what was half typed at the prompt goes first
			} else if app.elapsed_sec < r.until {
				diri_os_request_render_after(50)
				continue
			} else if runs {
				swap_notice(RESTART_STUCK[app.locale])
			} else {
				diri_os_clipboard_set(raw_data(r.cmd), i32(len(r.cmd)))
				swap_notice(RESTART_COPIED[app.locale])
			}
		}
		delete(r.row)
		delete(r.cmd)
		ordered_remove(&g_restarts, i)
	}
}

// ── Words ────────────────────────────────────────────────────────────────────

@(private = "file")
RESTART_LABEL := [Locale]string {
	.EN = "Restart conversation",
	.ES = "Reiniciar conversación",
	.ZH = "重启对话",
}

@(private = "file")
RESTART_STOP := [Locale]string {
	.EN = "Stop and restart",
	.ES = "Detener y reiniciar",
	.ZH = "停止并重启",
}

@(private = "file")
RESTART_BUSY := [Locale]string {
	.EN = "Still working. Restart it from its menu to stop it.",
	.ES = "Sigue trabajando. Reiníciala desde su menú para detenerla.",
	.ZH = "仍在运行。要停止它，请从其菜单中重启。",
}

@(private = "file")
RESTART_SWITCHING := [Locale]string {
	.EN = "The account is still changing. Try again in a moment.",
	.ES = "La cuenta aún está cambiando. Inténtalo en un momento.",
	.ZH = "账户仍在切换，请稍后重试。",
}

@(private = "file")
RESTART_ELSEWHERE := [Locale]string {
	.EN = "This conversation is already open elsewhere.",
	.ES = "Esta conversación ya está abierta en otro lugar.",
	.ZH = "此对话已在别处打开。",
}

@(private = "file")
RESTART_STUCK := [Locale]string {
	.EN = "Claude did not quit. Quit it in the terminal.",
	.ES = "Claude no se cerró. Ciérralo en la terminal.",
	.ZH = "Claude 未退出，请在终端中退出。",
}

@(private = "file")
RESTART_COPIED := [Locale]string {
	.EN = "The terminal is not at its prompt. Paste the copied command there.",
	.ES = "La terminal no está lista. Pega allí el comando copiado.",
	.ZH = "终端尚未回到提示符，命令已复制，请稍后粘贴。",
}

@(private = "file")
RESTART_OPTIONS := [Locale]string {
	.EN = "Its options are too long to type again. Restart it by hand.",
	.ES = "Sus opciones son demasiado largas. Reiníciala a mano.",
	.ZH = "其选项过长，无法重新输入，请手动重启。",
}
