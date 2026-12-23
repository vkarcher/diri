package diri

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"

// The Claude account, through ccp (~/.local/bin/ccp, a Claude Code profile switcher; vkarcher fork).
// ccp keeps one CLAUDE_CONFIG_DIR per account under ~/.claude-profiles, names the active one in
// `active` and the switching order in `ring`; the shell's `claude` function launches the active
// one. The sidebar footer shows it and switches it with `ccp use <name>`, so every terminal where
// Claude is typed follows, and so does every chat on its next message. Folder mappings (`ccp map`) are left to ccp's own commands, as the
// `claude` function does. Without ccp, nothing shows.

CCP_MAX :: 8
@(private = "file") CCP_NAME_CAP :: 32

Ccp_State :: struct {
	names:      [CCP_MAX][CCP_NAME_CAP]u8,
	name_len:   [CCP_MAX]int,
	count:      int,
	active:     [CCP_NAME_CAP]u8,
	active_len: int,
	read_at:    f64, // app.elapsed_sec of the last read; 0 = read again
	busy_at:    f64, // app.elapsed_sec when `ccp use` started; 0 = not running
	err:        [160]u8, // why the last switch failed, "" = it did not
	err_len:    int,
}

when ODIN_TEST {
	@(thread_local) g_ccp: Ccp_State // tests run side by side
} else {
	g_ccp: Ccp_State
}

ccp_name :: proc(i: int) -> string {return string(g_ccp.names[i][:g_ccp.name_len[i]])}
ccp_active :: proc() -> string {return string(g_ccp.active[:g_ccp.active_len])}
ccp_error :: proc() -> string {return string(g_ccp.err[:g_ccp.err_len])}
// shortcut: a `ccp use` that never returns (proc_exec has no timeout) is forgotten after 30 s, its
// thread left running; give proc_exec a deadline if that happens.
ccp_busy :: proc(app: ^App_State) -> bool {return g_ccp.busy_at > 0 && app.elapsed_sec - g_ccp.busy_at < 30}

@(private = "file")
ccp_bin :: proc() -> string {
	return fmt.tprintf("%s/.local/bin/ccp", os.get_env("HOME", context.temp_allocator))
}

// Reads the active account and the list again, at most every two seconds: `ccp use` and `ccp next`
// typed in a terminal show up here too.
ccp_refresh :: proc(app: ^App_State) {
	when ODIN_TEST do return
	if g_ccp.read_at > 0 && app.elapsed_sec - g_ccp.read_at < 2 do return
	g_ccp.read_at = max(app.elapsed_sec, 0.001)
	g_ccp.count, g_ccp.active_len = 0, 0
	if !os.exists(ccp_bin()) do return
	root := fmt.tprintf("%s/.claude-profiles", os.get_env("HOME", context.temp_allocator))
	active, aerr := os.read_entire_file_from_path(fmt.tprintf("%s/active", root), context.temp_allocator)
	ring, rerr := os.read_entire_file_from_path(fmt.tprintf("%s/ring", root), context.temp_allocator)
	if aerr != nil || rerr != nil do return
	g_ccp.active_len = copy(g_ccp.active[:], strings.trim_space(string(active)))
	it := string(ring)
	for line in strings.split_lines_iterator(&it) {
		n := strings.trim_space(line)
		if !ccp_name_ok(n) || g_ccp.count >= CCP_MAX do continue
		g_ccp.name_len[g_ccp.count] = copy(g_ccp.names[g_ccp.count][:], n)
		g_ccp.count += 1
	}
}

// A name ccp could have made: it goes into a shell command line.
@(private = "file")
ccp_name_ok :: proc(n: string) -> bool {
	if len(n) == 0 || len(n) > CCP_NAME_CAP do return false
	for ch in n do if !((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '-' || ch == '_' || ch == '.') do return false
	return true
}

// ── Switching ────────────────────────────────────────────────────────────────

@(private = "file")
Ccp_Job :: struct {
	name: string,
	code: int,
	msg:  string, // the last line ccp printed when it failed
}

// Runs `ccp use <name i>` off the main thread. ccp may also move a team seat (its seat mode), as it
// does when typed.
ccp_use :: proc(app: ^App_State, i: int) {
	if ccp_busy(app) || i < 0 || i >= g_ccp.count || ccp_name(i) == ccp_active() do return
	g_ccp.busy_at, g_ccp.err_len = max(app.elapsed_sec, 0.001), 0
	job := new(Ccp_Job, runtime.heap_allocator())
	job.name = strings.clone(ccp_name(i), runtime.heap_allocator())
	diri_os_dispatch_async_bg(ccp_use_work, ccp_use_done, job)
}

@(private = "file")
ccp_use_work :: proc "c" (ud: rawptr) {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	job := (^Ccp_Job)(ud)
	shell := os.get_env("SHELL", context.temp_allocator)
	if len(shell) == 0 do shell = "/bin/zsh"
	// A login shell: ccp needs jq and curl from the PATH the person's terminals have.
	st, stdout, stderr, err := proc_exec(os.Process_Desc{command = {shell, "-lc", fmt.tprintf("'%s' use %s", ccp_bin(), job.name)}}, context.temp_allocator)
	job.code = err != nil ? -1 : st.exit_code
	if job.code == 0 do return
	out := strings.trim_space(string(stderr))
	if len(out) == 0 do out = strings.trim_space(string(stdout))
	if k := strings.last_index_byte(out, '\n'); k >= 0 do out = out[k + 1:]
	if len(out) == 0 do out = err != nil ? "ccp could not start" : fmt.tprintf("ccp stopped (%d)", job.code)
	job.msg = strings.clone(out, runtime.heap_allocator())
}

@(private = "file")
ccp_use_done :: proc "c" (ud: rawptr) {
	context = runtime.default_context()
	job := (^Ccp_Job)(ud)
	g_ccp.busy_at = 0
	g_ccp.read_at = 0
	g_ccp.err_len = job.code == 0 ? 0 : copy(g_ccp.err[:], clip_utf8(job.msg, len(g_ccp.err)))
	delete(job.name, runtime.heap_allocator())
	delete(job.msg, runtime.heap_allocator())
	free(job, runtime.heap_allocator())
	diri_os_request_render_after(0)
}

// ── In the sidebar footer ────────────────────────────────────────────────────

// compute_sidebar_geom_in_box, once the footer is laid out: the account takes the right end of the usage
// summary, left of the gear and of whatever else is there.
ccp_footer_layout :: proc(app: ^App_State, sg: ^Sidebar_Geom, sm: Size_Metrics) {
	ccp_refresh(app)
	if g_ccp.count == 0 || g_ccp.active_len == 0 do return
	u := &sg.usage_r
	w := min(measure_text(ccp_active(), sm.cap_pt, .Regular) + 16.0, (sg.settings_r.x - u.x) * 0.4, u.w)
	sg.account_r = Rect{u.x + u.w - w, u.y, w, u.h}
	u.w = max(0, u.w - w - 4.0)
	g_un.usage_w = max(0, g_un.usage_w - w - 4.0) // update_ready.odin decides from it what of the usage fits
}

ccp_footer_draw :: proc(dl: ^Draw_List, app: ^App_State, sg: ^Sidebar_Geom, th: ^Theme, sm: Size_Metrics, mx, my: f32, blocked, tip_clear: bool) {
	r := sg.account_r
	if r.w <= 0 do return
	hov := !blocked && rect_contains(r, mx, my)
	if hov do draw_rect(dl, r, th.hover_fill, 10.0)
	col := g_ccp.err_len > 0 ? th.status_waiting : (hov ? th.text : th.text_secondary)
	draw_text_ellipsized(dl, ccp_busy(app) ? "…" : ccp_active(), r.x + 8.0, r, r.w - 16.0, sm.cap_pt, col, .Regular)
	tip_hov(hov && tip_clear, r, g_ccp.err_len > 0 ? ccp_error() : CCP_TIP[app.locale])
}

// ── Starting Claude under the active account ─────────────────────────────────

// create_terminal_session for the launcher. With ccp, Claude is typed into a plain shell, so the `claude`
// function picks the active account; session_restore.odin brings its conversation back after a restart.
ccp_create_terminal :: proc(app: ^App_State, group: int, agent: Tui_Agent_Kind) -> int {
	if agent == .Claude do ccp_refresh(app) // the footer reads it too, but may not have been laid out
	if agent != .Claude || g_ccp.active_len == 0 do return create_terminal_session(app, group, agent)
	idx := create_terminal_session(app, group, .Shell)
	if idx < 0 do return idx
	if ts := ensure_terminal_spawned(app, idx); ts != nil {
		term_write_str(ts, "claude\r")
	} else if td := row_terminal(&app.agents[idx]); td != nil && td.wt_pending {
		td.type_claude = true
	}
	return idx
}

// bg_wt_launch_done: the worktree a session waited for is ready.
ccp_type_pending :: proc(app: ^App_State, idx: int, td: ^Terminal_Data) {
	if !td.type_claude do return
	td.type_claude = false
	if ts := ensure_terminal_spawned(app, idx); ts != nil do term_write_str(ts, "claude\r")
}

// The account a chat's next turn runs under, as "ccp:<name>"; "" without ccp. Asked in the daemon, which
// keeps the environment it was started with and so reads the active account each time.
@(private = "file")
ccp_turn_account :: proc(s: ^Accounts_Store) -> string {
	home := accounts_home(s)
	if !os.exists(fmt.tprintf("%s/.local/bin/ccp", home)) do return ""
	b, err := os.read_entire_file_from_path(fmt.tprintf("%s/.claude-profiles/active", home), context.temp_allocator)
	name := strings.trim_space(string(b))
	if err != nil || !ccp_name_ok(name) do return ""
	if name != "default" && !os.is_dir(fmt.tprintf("%s/.claude-profiles/%s", home, name)) do return ""
	return fmt.tprintf("ccp:%s", name)
}

// accounts_apply_argv, when Diri has no account of its own: the turn runs under ccp's.
ccp_apply_argv :: proc(s: ^Accounts_Store, p: Agent_Provider, argv: ^[dynamic]cstring) -> string {
	if p != .Claude do return ""
	acct := ccp_turn_account(s)
	if len(acct) == 0 do return ""
	name := acct[len("ccp:"):]
	if name == "default" { // ~/.claude, which Claude uses when the variable is not set
		inject_at(argv, 0, cstring("/usr/bin/env"), cstring("-u"), cstring("CLAUDE_CONFIG_DIR"))
	} else {
		env := fmt.tprintf("CLAUDE_CONFIG_DIR=%s/.claude-profiles/%s", accounts_home(s), name)
		inject_at(argv, 0, cstring("/usr/bin/env"), strings.clone_to_cstring(env, context.temp_allocator))
	}
	return acct
}

// prewarm_take: the process waiting for a prompt was started under an account that is no longer the active one.
ccp_prewarm_stale :: proc(s: ^Accounts_Store, acct: string) -> bool {
	return strings.has_prefix(acct, "ccp:") && acct != ccp_turn_account(s)
}

// Footer menu: the other accounts.
ccp_ctx_items :: proc(app: ^App_State, out: ^[CTX_MENU_MAX]Ctx_Menu_Item, n: ^int) {
	for i in 0 ..< g_ccp.count {
		if ccp_name(i) == ccp_active() || n^ >= FORK_MENU_MAX do continue
		out[n^] = Ctx_Menu_Item{.Use_Account, ccp_name(i), false, i}
		n^ += 1
	}
}

// ── Words ────────────────────────────────────────────────────────────────────

CCP_TIP := [Locale]string {
	.EN = "Claude account for new sessions",
	.ES = "Cuenta de Claude para sesiones nuevas",
	.ZH = "新会话使用的 Claude 账户",
}

// ── Claude processes ─────────────────────────────────────────────────────────

// A running Claude keeps <its account's folder>/sessions/<pid>.json up to date with the conversation it is
// in now, which its command line does not say after /clear or /resume.
Claude_Proc :: struct {
	id:       string, // the conversation
	pid:      i32,
	idle:     bool,
	terminal: bool, // typed in a terminal, not a chat's turn
}

// Process `pid`, or every one in conversation `id`, whichever account runs it. Temp allocator.
ccp_claude_procs :: proc(pid: i32, id := "") -> []Claude_Proc {
	out := make([dynamic]Claude_Proc, context.temp_allocator)
	home := os.get_env("HOME", context.temp_allocator)
	dirs := make([dynamic]string, context.temp_allocator)
	append(&dirs, fmt.tprintf("%s/.claude/sessions", home))
	root := fmt.tprintf("%s/.claude-profiles", home)
	if ents, err := os.read_all_directory_by_path(root, context.temp_allocator); err == nil {
		for e in ents do append(&dirs, fmt.tprintf("%s/%s/sessions", root, e.name))
	}
	for d in dirs {
		if pid > 0 {
			if p, ok := ccp_claude_proc(fmt.tprintf("%s/%d.json", d, pid)); ok do append(&out, p)
			continue
		}
		ents, err := os.read_all_directory_by_path(d, context.temp_allocator)
		if err != nil do continue
		for e in ents do if strings.has_suffix(e.name, ".json") {
			if p, ok := ccp_claude_proc(fmt.tprintf("%s/%s", d, e.name)); ok && p.id == id do append(&out, p)
		}
	}
	return out[:]
}

@(private = "file")
ccp_claude_proc :: proc(path: string) -> (p: Claude_Proc, ok: bool) {
	data, err := os.read_entire_file_from_path(path, context.temp_allocator)
	if err != nil || len(data) > 64 * 1024 do return
	v, perr := json.parse(data, allocator = context.temp_allocator)
	if perr != .None do return
	o := v.(json.Object) or_return
	p = {json_obj_str(o, "sessionId", ""), i32(json_obj_i64(o, "pid", 0)), json_obj_str(o, "status", "idle") == "idle", json_obj_str(o, "entrypoint", "cli") == "cli"}
	// A file left by a crash names a pid that is another program's by now: the start times differ.
	start := p.pid > 0 ? diri_proc_start_us(p.pid) : 0
	return p, claude_id_ok(p.id) && start > 0 && abs(start / 1_000_000 - json_obj_i64(o, "startedAt", 0) / 1000) <= 30
}

// daemon_launch_thread_turn: conversation `id` is open in a terminal, so a chat must not go on with it.
ccp_terminal_holds :: proc(id: string) -> bool {
	if len(id) == 0 do return false
	for p in ccp_claude_procs(0, id) do if p.terminal do return true
	return false
}

CCP_HELD :: "This conversation is open in a terminal. Quit it there, then send again."
