package diri

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:strings"

// A Git page for each project (vkarcher fork). Upstream has one Changes pane, whose state is g_dv, and moves
// it from project to project. Here each project has a row of its own; g_dv shows one of them at a time, and
// the others wait as a record of what they showed. diff_agent_idx is the row g_dv shows.

Diff_Page :: struct { // heap
	id:       string, // its row
	cwd, tid: string,
	scope:    Diff_Scope,
	mode:     Diff_Mode,
	file:     string, // open in Files, or still loading
	commit:   string, // picked in the graph
	code:     bool, // and its code was open
	form:     Diff_Git_Input_Mode, // the commit or pull request being written
	typed:    string,
}

when ODIN_TEST {
	@(thread_local)
	g_diff_pages: [dynamic]Diff_Page
} else {
	g_diff_pages: [dynamic]Diff_Page
}

@(private = "file")
diff_page_find :: proc(id: string) -> int {
	for &p, i in g_diff_pages do if p.id == id do return i
	return -1
}

@(private = "file")
diff_page_free :: proc(p: Diff_Page) {
	for s in ([]string{p.id, p.cwd, p.tid, p.file, p.commit, p.typed}) do delete(s, runtime.heap_allocator())
}

// Closed for good: nothing to come back to.
diff_page_forget :: proc(id: string) {
	if i := diff_page_find(id); i >= 0 {
		diff_page_free(g_diff_pages[i])
		unordered_remove(&g_diff_pages, i)
	}
}

// The row is about to close. What it shows is kept for as long as the close can be undone.
diff_page_closing :: proc(app: ^App_State, idx: int, undo: bool) {
	if row_kind(&app.agents[idx]) != .Diff do return
	if !undo do diff_page_forget(agent_id(&app.agents[idx]))
	else if !diff_page_parked(app, idx) do diff_page_keep(diff_page_of(app, idx))
}

// Undoing a close: the project may have opened another page since, and that one is shown.
diff_page_replaced :: proc(app: ^App_State, a: ^Agent_Thread) -> bool {
	if row_kind(a) != .Diff || a.group < 0 do return false
	for i in 0 ..< app.agent_count do if row_kind(&app.agents[i]) == .Diff && app.agents[i].group == a.group {
		diff_page_forget(agent_id(a))
		select_agent(app, i)
		return true
	}
	return false
}

diff_pages_reset :: proc() { // tests
	for p in g_diff_pages do diff_page_free(p)
	delete(g_diff_pages)
	g_diff_pages = {}
}

diff_page_parked :: proc(app: ^App_State, idx: int) -> bool {
	return len(g_diff_pages) > 0 && diff_page_find(agent_id(&app.agents[idx])) >= 0
}

// What row `idx` shows, whether g_dv has it or not. The strings are only borrowed.
diff_page_of :: proc(app: ^App_State, idx: int) -> Diff_Page {
	id := agent_id(&app.agents[idx])
	if i := diff_page_find(id); i >= 0 do return g_diff_pages[i]
	return {
		id     = id,
		cwd    = diff_view_cwd(),
		tid    = diff_view_tid(),
		scope  = g_dv.scope,
		mode   = g_dv.mode,
		file   = g_fv.doc != nil ? g_fv.doc.rel : string(g_fv.want_rel[:g_fv.want_rel_len]),
		commit = g_dv.scope == .Commits ? diff_commits_selected_hash() : "",
		code   = git_code_open(),
		form   = g_dga.mode,
		typed  = field_str(&g_dga.input),
	}
}

@(private = "file")
diff_page_keep :: proc(p: Diff_Page) {
	h := runtime.heap_allocator()
	k := p
	for s in ([]^string{&k.id, &k.cwd, &k.tid, &k.file, &k.commit, &k.typed}) do s^ = strings.clone(s^, h)
	if g_diff_pages == nil do g_diff_pages = make([dynamic]Diff_Page, 0, 8, h)
	append(&g_diff_pages, k)
}

// The row g_dv shows, if any, waits, and nothing of it is left for the next one.
@(private = "file")
diff_page_park :: proc(app: ^App_State) {
	if live := diff_agent_idx(app); live >= 0 do diff_page_keep(diff_page_of(app, live))
	g_dv.mode = .Changes
	g_fv.doc, g_fv.want_rel_len, g_fv.find_open = nil, 0, false // a document stays loaded, with any unsaved edit
	g_dga.mode = .None
	field_clear(&g_dga.input)
}

// A git action worked in `cwd` while its page waits: the form it came from is done with.
diff_pages_action_done :: proc(cwd: string) {
	for &p in g_diff_pages do if p.cwd == cwd do p.form = .None
}

// Row `idx` has g_dv; the one that had it waits.
diff_page_show :: proc(app: ^App_State, idx: int) {
	i := diff_page_find(agent_id(&app.agents[idx]))
	if i < 0 do return
	diff_page_park(app)
	p := g_diff_pages[i]
	unordered_remove(&g_diff_pages, i)
	defer diff_page_free(p)
	g_dv.mode = p.mode
	diff_view_retarget(p.cwd, p.tid, p.scope)
	if p.scope == .Commits do git_history_back_to(p.cwd, p.commit, p.code) // git_history_ui.odin
	if p.form != .None {
		diff_git_open_input(p.form)
		g_dga.input.len = copy(field_bytes(&g_dga.input), p.typed)
	}
	if p.mode == .Files do fv_index_request(p.cwd)
	if len(p.file) > 0 do fv_open(strings.clone(p.file, context.temp_allocator))
	diff_title_sync(app)
}

// Before a page opens on `cwd` for a session of project `group`: g_dv goes to that project's row, or to none
// when it has no row yet. A session outside projects has a page of its own. Returns the row, -1 = none.
diff_page_pick :: proc(app: ^App_State, group: int, cwd, tid: string) -> int {
	is_it :: proc(app: ^App_State, i, group: int, cwd, tid: string) -> bool {
		if group >= 0 || app.agents[i].group >= 0 do return app.agents[i].group == group
		p := diff_page_of(app, i)
		return p.cwd == cwd || (len(tid) > 0 && p.tid == tid)
	}
	live := diff_agent_idx(app)
	if live >= 0 && is_it(app, live, group, cwd, tid) do return live
	for i in 0 ..< app.agent_count do if row_kind(&app.agents[i]) == .Diff && i != live && is_it(app, i, group, cwd, tid) {
		diff_page_show(app, i)
		return i
	}
	diff_page_park(app)
	return -1
}

// Once a frame, between the events and the drawing: the page on screen is the one g_dv shows.
diff_page_follow :: proc(app: ^App_State) {
	if len(g_diff_pages) == 0 || app.active_agent < 0 || app.active_agent >= app.agent_count do return
	if row_kind(&app.agents[app.active_agent]) == .Diff {
		diff_page_show(app, app.active_agent)
		return
	}
	if live := diff_agent_idx(app); live >= 0 && is_agent_visible(app, live) do return
	for i in 0 ..< app.agent_count do if row_kind(&app.agents[i]) == .Diff && is_agent_visible(app, i) {
		diff_page_show(app, i)
		return
	}
}

// Beside another page in a split: a press brings it up.
diff_page_draw_waiting :: proc(dl: ^Draw_List, app: ^App_State, idx: int, r: Rect, th: ^Theme) {
	p := diff_page_of(app, idx)
	name := p.cwd[strings.last_index_byte(p.cwd, '/') + 1:]
	draw_ui_icon(dl, .Git_Branch_02, r.x + r.w * 0.5, r.y + r.h * 0.5 - 16, 18, th.text_muted)
	draw_text_center(dl, name, Rect{r.x, r.y + r.h * 0.5, r.w, 24}, 13, th.text_secondary, .Regular)
}

// ── Rows ─────────────────────────────────────────────────────────────────────

diff_page_new_id :: proc(app: ^App_State) -> string {
	for n := 1; ; n += 1 {
		id := n == 1 ? DIFF_AGENT_ID : fmt.tprintf("%s-%d", DIFF_AGENT_ID, n)
		if find_agent_idx_by_id(app, id) < 0 && diff_page_find(id) < 0 do return id // a record: its close can be undone
	}
}

// A page just opened belongs where the person is, not where a closed page of the same id was filed.
diff_page_file_here :: proc(app: ^App_State, idx: int) {
	id := agent_id(&app.agents[idx])
	if id in g_prof.sessions do g_prof.sessions[id] = g_prof.active
	if psec_list_find_session(g_psec[:], id) >= 0 do psec_move_session(app, idx, -1)
}

// In a split with another project's session, a page says whose it is.
diff_page_title :: proc(app: ^App_State, idx: int, title: string) -> string {
	a := &app.agents[idx]
	if row_kind(a) != .Diff || a.named || a.group < 0 || a.group >= app.group_count do return title
	si, _ := find_split_for_agent(app, idx)
	if si < 0 do return title
	for p in app.splits[si].panes[:app.splits[si].pane_count] do if p >= 0 && p < app.agent_count && app.agents[p].group != a.group {
		return fmt.tprintf("%s · %s", group_label(&app.groups[a.group], app.locale), title)
	}
	return title
}

// The row's own name, as diff_pane_title for the page g_dv shows.
diff_page_name :: proc(app: ^App_State, idx: int) -> string {
	if !diff_page_parked(app, idx) do return diff_pane_title()
	p := diff_page_of(app, idx)
	if p.mode != .Files do return "Git"
	return len(p.file) > 0 ? p.file[strings.last_index_byte(p.file, '/') + 1:] : "Files"
}

diff_page_icon :: proc(app: ^App_State, idx: int) -> UI_Icon {
	if idx < 0 || !diff_page_parked(app, idx) do return diff_pane_icon()
	p := diff_page_of(app, idx)
	if p.mode != .Files do return .Git_Branch_02
	return len(p.file) > 0 ? .File_06 : .Folder
}

// ── layout.json ──────────────────────────────────────────────────────────────

// The id a row had, so that its place in a folder and its profile are found again.
diff_page_take_id :: proc(app: ^App_State, idx: int, id: string) {
	if !strings.has_prefix(id, DIFF_AGENT_ID) || find_agent_idx_by_id(app, id) >= 0 do return
	a := &app.agents[idx]
	ws_set(a.id_buf[:], &a.id_len, id)
}

// The pages neither on screen nor in a split, which upstream does not keep.
diff_pages_write_json :: proc(app: ^App_State, sb: ^strings.Builder) {
	n := 0
	for i in 0 ..< app.agent_count {
		if row_kind(&app.agents[i]) != .Diff || i == app.active_agent do continue
		if si, _ := find_split_for_agent(app, i); si >= 0 do continue
		strings.write_string(sb, n == 0 ? `,"git_pages":[` : ",")
		layout_write_agent(app, sb, i)
		n += 1
	}
	if n > 0 do strings.write_byte(sb, ']')
}

// They come back waiting: nothing is read until one is shown.
diff_pages_read_json :: proc(app: ^App_State, root: json.Object) {
	arr, _ := root["git_pages"].(json.Array)
	for v in arr {
		o, ok := v.(json.Object)
		cwd := json_obj_str(o, "cwd", "")
		project := json_obj_str(o, "project", "")
		group := layout_group_by_path(app, project)
		if !ok || len(cwd) == 0 || (group < 0 && len(project) > 0) do continue
		diff_page_park(app)
		di := diff_agent_alloc(app, group)
		if di < 0 do return
		diff_page_take_id(app, di, json_obj_str(o, "row", ""))
		a := &app.agents[di]
		if json_obj_bool(o, "named", false) {
			a.title_len = set_buf(a.title_buf[:], json_obj_str(o, "title", ""))
			a.named = a.title_len > 0
		}
		diff_page_keep({
			id    = agent_id(a),
			cwd   = cwd,
			tid   = json_obj_str(o, "src", ""),
			scope = Diff_Scope(clamp(json_obj_int(o, "scope", 0), 0, int(max(Diff_Scope)))),
			mode  = json_obj_str(o, "mode", "") == "files" ? .Files : .Changes,
			file  = json_obj_str(o, "file", ""),
		})
		if !a.named do a.title_len = set_buf(a.title_buf[:], diff_page_name(app, di))
	}
}
