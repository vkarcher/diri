package diri

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"

// The Claude account, through ccp (~/.local/bin/ccp, a Claude Code profile switcher; vkarcher fork).
// ccp keeps one CLAUDE_CONFIG_DIR per account under ~/.claude-profiles, names the active one in
// `active` and the switching order in `ring`; the shell's `claude` function launches the active
// one. The sidebar footer shows it and switches it with `ccp use <name>`, so every terminal where
// Claude is typed follows. Folder mappings (`ccp map`) are left to ccp's own commands, as the
// `claude` function does. Without ccp, nothing shows.
//
// ⌘K with a conversation id offers to resume it: a terminal in the conversation's folder, with
// `claude --resume <id>` typed into its shell, so the active account runs it.

CCP_MAX :: 8
@(private = "file") CCP_NAME_CAP :: 32

Ccp_State :: struct {
	names:      [CCP_MAX][CCP_NAME_CAP]u8,
	name_len:   [CCP_MAX]int,
	count:      int,
	active:     [CCP_NAME_CAP]u8,
	active_len: int,
	read_at:    f32, // app.elapsed_sec of the last read; 0 = read again
	busy_at:    f32, // app.elapsed_sec when `ccp use` started; 0 = not running
	err:        [160]u8, // why the last switch failed, "" = it did not
	err_len:    int,
	resume_id:  [36]u8, // ⌘K: the conversation id the query holds
}

g_ccp: Ccp_State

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

// Footer menu: the other accounts.
ccp_ctx_items :: proc(app: ^App_State, out: ^[CTX_MENU_MAX]Ctx_Menu_Item, n: ^int) {
	for i in 0 ..< g_ccp.count {
		if ccp_name(i) == ccp_active() || n^ >= CTX_MENU_MAX do continue
		out[n^] = Ctx_Menu_Item{.Use_Account, fmt.tprintf(CCP_USE_LABEL[app.locale], ccp_name(i)), false, i}
		n^ += 1
	}
}

// ── Resuming a conversation by id ────────────────────────────────────────────

// ⌘K: a query that is a conversation id offers to resume it.
ccp_resume_cmd_append :: proc(app: ^App_State, query: string, out: ^[48]Cmd_Entry, n: int) -> int {
	id := strings.trim_space(query)
	if !claude_id_ok(id) || n >= len(out) do return n
	copy(g_ccp.resume_id[:], id)
	out[n] = Cmd_Entry{kind = .Resume_Conversation, agent_idx = -1, label = CCP_RESUME_LABEL[app.locale]}
	return n + 1
}

// A terminal in the conversation's folder (the home folder when its transcript is not found), with
// the command typed into its shell.
ccp_resume_open :: proc(app: ^App_State) {
	id := strings.clone(string(g_ccp.resume_id[:]), context.temp_allocator)
	if !claude_id_ok(id) do return
	// shortcut: only rows Diri itself resumes are found; a conversation typed by hand into a shell
	// gets a second tab. Match the running Claude's session id if that bites.
	if i := term_row_resuming(app, id); i >= 0 {
		if app.agents[i].archived do toggle_archive_session(app, i)
		select_agent(app, i)
		return
	}
	cwd := ""
	if path, _ := dup_transcript_find(.Claude, id, ""); len(path) > 0 {
		buf := make([]u8, 65536, context.temp_allocator)
		if c, ok := extract_json_cwd(read_file_head(path, buf)); ok {
			// Claude files a conversation under the folder it started in and resumes it from there;
			// the transcript may name a folder below it, such as a worktree.
			want := os.base(os.dir(path))
			d := c
			for {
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
	idx := create_terminal_session(app, history_group_for_path(app, cwd), .Shell, cwd)
	if idx < 0 do return
	if ts := ensure_terminal_spawned(app, idx); ts != nil do term_write_str(ts, fmt.tprintf("claude --resume %s\r", id))
	select_agent(app, idx)
}

// ── Words ────────────────────────────────────────────────────────────────────

CCP_USE_LABEL := [Locale]string {
	.EN = "Use %s",
	.ES = "Usar %s",
	.ZH = "使用 %s",
}

CCP_RESUME_LABEL := [Locale]string {
	.EN = "Resume conversation",
	.ES = "Reanudar conversación",
	.ZH = "恢复对话",
}

CCP_TIP := [Locale]string {
	.EN = "Claude account for new sessions",
	.ES = "Cuenta de Claude para sesiones nuevas",
	.ZH = "新会话使用的 Claude 账户",
}
