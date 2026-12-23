package diri

import "core:fmt"
import "core:os"
import "core:strings"

// The History tab of the Changes pane (vkarcher fork, see git_history.odin): a bar with the branch
// checked out, Fetch and Pull; under it the graph, or the branches and stashes when the branch is clicked.
// Beside the diff in a wide pane, above it in a narrow one. Everything else is in the right-click menus.

GIT_ROW_H :: f32(28)
GIT_BAR_H :: f32(38)
GIT_LANE_W :: f32(12)
GIT_FIELD_PAD :: f32(8)

Git_Act :: enum { // Ctx_Action.Git_Act's arg
	Open, // the tab, for a session
	Switch,
	Merge,
	New_Branch,
	Rename,
	Delete,
	Cherry_Pick,
	Revert,
	Undo_Commit,
	Copy_Id,
	Copy_Name,
	Stash,
	Stash_Apply,
	Stash_Pop,
	Stash_Drop,
}

Git_Menu_On :: enum u8 { // Ctx_Menu_State.target_idx of a .Git menu
	Commit,
	Branch,
	Stash,
	Changes,
}

Git_Naming :: enum u8 {
	None,
	New_Branch, // from g_gh.name_from
	Rename,     // the branch g_gh.name_from
}

@(private = "file")
Git_Row_Kind :: enum u8 {
	Header,
	Branch, // at = in refs
	Stash,  // at = in stashes
	Note,
}

@(private = "file")
Git_Row :: struct {
	kind:  Git_Row_Kind,
	at:    int,
	label: string,
}

@(private = "file")
Git_Text :: struct {
	b: [512]u8,
	n: int,
}

@(private = "file")
Git_History_UI :: struct {
	cwd:        Git_Text, // the folder all this is about
	branches:   bool, // the list of branches instead of the graph
	away:       f32, // scroll offset of the one not shown
	find:       Text_Field,
	find_store: [128]u8,
	find_on:    bool,
	naming:     Git_Naming,
	name:       Text_Field,
	name_store: [200]u8,
	name_from:  Git_Text,
	name_at:    Git_Text, // git_here when it was asked, as ask_at and menu_at
	ime:        [4]f32,
	ask:        Git_Op, // waiting for a yes
	ask_a:      Git_Text,
	ask_b:      Git_Text,
	ask_at:     Git_Text,
	ask_busy:   bool, // because a session is working in the folder
	// What the open menu is about: the list may be read again under it
	menu_ref:   Git_Text, // a branch's full name, or stash@{n}
	menu_hash:  Git_Text,
	menu_at:    Git_Text,
	stamp:      i64, // when the repository last changed
	stamp_at:   f64,
	// The last frame's geometry
	area:       Rect,
	branch_r:   Rect,
	fetch_r:    Rect,
	pull_r:     Rect,
	find_r:     Rect,
	new_r:      Rect,
	name_ok_r:  Rect,
	name_no_r:  Rect,
	yes_r:      Rect,
	no_r:       Rect,
	hover_r:    Rect, // the Switch or Apply button of the row under the pointer
}

@(private = "file") g_gh: Git_History_UI

@(private = "file") git_text :: proc(t: ^Git_Text) -> string {return string(t.b[:t.n])}
@(private = "file") git_text_set :: proc(t: ^Git_Text, s: string) {t.n = copy(t.b[:], s)}

git_history_shown :: proc() -> bool {return g_dv.scope == .Commits && g_dv.mode == .Changes}

// The history read for the folder on screen; nil while another one's is still there.
git_history_of :: proc() -> ^Git_History {
	return g_dc.log != nil && g_dc.log.cwd == diff_view_cwd() ? g_dc.log.hist : nil
}

git_history_reset :: proc() { // tests
	g_gh = {}
	git_repos_reset()
}

// ── Opening ──────────────────────────────────────────────────────────────────

GIT_OPEN_LABEL := [Locale]string {
	.EN = "Git history and branches",
	.ES = "Historial y ramas de Git",
	.ZH = "Git 历史与分支",
}

// The local folder session `idx` is in: under git, or perhaps holding repositories (git_repos.odin).
git_session_dir :: proc(app: ^App_State, idx: int) -> string {
	if idx < 0 || idx >= app.agent_count do return ""
	a := &app.agents[idx]
	if (row_kind(a) != .Chat && row_kind(a) != .Terminal) || len(remote_agent_host(a)) > 0 do return ""
	was := app.active_agent
	app.active_agent = idx
	dir, _ := prt_thread_location(app)
	app.active_agent = was
	return strings.trim_right(dir, "/")
}

git_session_ctx_item :: proc(app: ^App_State, idx: int, out: ^[CTX_MENU_MAX]Ctx_Menu_Item, n: ^int) {
	if len(git_session_dir(app, idx)) == 0 do return
	out[n^] = Ctx_Menu_Item{.Git_Act, GIT_OPEN_LABEL[app.locale], false, int(Git_Act.Open)}
	n^ += 1
}

git_cmd_append :: proc(app: ^App_State, query: string, out: ^[48]Cmd_Entry, n: int) -> int {
	lbl := GIT_OPEN_LABEL[app.locale]
	if n >= len(out) || !contains_ci(lbl, query) || len(git_session_dir(app, app.active_agent)) == 0 do return n
	out[n] = Cmd_Entry{kind = .Git_History, agent_idx = -1, label = lbl}
	return n + 1
}

git_history_open :: proc(app: ^App_State, idx: int) {
	dir := strings.clone(git_session_dir(app, idx), context.temp_allocator)
	if len(dir) == 0 do return
	if app.active_agent != idx {
		if si, pi := find_split_for_agent(app, idx); si >= 0 do focus_split_pane(app, si, pi)
		else do select_agent(app, idx)
	}
	git_repos_reset() // the list is read again
	diff_view_open(app, dir, false)
	diff_view_set_mode(app, .Changes)
	diff_view_set_scope(.Commits)
}

// Shows `full` in the graph too, though it is neither local nor followed by a local branch.
git_show_ref :: proc(full: string) {
	limit, _ := git_history_wanted()
	git_history_want(limit, full)
}

// ── Changes made elsewhere ───────────────────────────────────────────────────

// An agent or a terminal commits, switches or fetches: git's own files say so. The index is left out,
// because reading the status writes it.
@(private = "file")
git_watch :: proc(app: ^App_State, h: ^Git_History) {
	g := &g_gh
	if app.elapsed_sec - g.stamp_at < 2 || len(h.git_dir) == 0 do return
	g.stamp_at = app.elapsed_sec
	s: i64
	common := len(h.common) > 0 ? h.common : h.git_dir
	for f in ([?]string{"HEAD", "logs/HEAD", "MERGE_HEAD", "FETCH_HEAD"}) do s = s * 31 + git_mtime(h.git_dir, f)
	for f in ([?]string{"packed-refs", "logs/refs/stash", "refs/heads"}) do s = s * 31 + git_mtime(common, f)
	was := g.stamp
	g.stamp = s
	if was == 0 || was == s do return
	git_reread(diff_view_cwd())
}

@(private = "file")
git_mtime :: proc(dir, f: string) -> i64 {
	t, err := os.modification_time_by_path(fmt.tprintf("%s/%s", dir, f))
	return err == nil ? t._nsec : 0
}

// ── Drawing ──────────────────────────────────────────────────────────────────

git_history_side_w :: proc(w: f32) -> f32 {return clamp(w * 0.42, 300, 560)}
git_history_top_h :: proc(h: f32) -> f32 {return git_repos_listing() ? h : max(min(h, 170), h * 0.5)}

// diff_view_draw: nothing of the tab is on screen until it is drawn.
git_history_hide :: proc() {
	g := &g_gh
	g.area, g.branch_r, g.fetch_r, g.pull_r, g.find_r, g.new_r = {}, {}, {}, {}, {}, {}
	g.name_ok_r, g.name_no_r, g.yes_r, g.no_r, g.hover_r = {}, {}, {}, {}, {}
	git_repos_hide()
}

@(private = "file")
git_button :: proc(dl: ^Draw_List, th: ^Theme, right, cy: f32, label: string, mx, my: f32, blocked: bool, filled := false) -> Rect {
	w := measure_text(label, 12.0, .Regular) + 20
	r := Rect{right - w, cy - 12, w, 24}
	hov := !blocked && rect_contains(r, mx, my)
	if filled {
		draw_rect(dl, r, hov ? Color{th.primary_bg[0], th.primary_bg[1], th.primary_bg[2], 0.9} : th.primary_bg, 12)
		draw_text_center(dl, label, r, 12.0, th.primary_fg, .Regular)
	} else {
		draw_rect(dl, r, hov ? th.active_fill : th.hover_fill, 12, th.border, 1)
		draw_text_center(dl, label, r, 12.0, hov ? th.text : th.text_secondary, .Regular)
	}
	return r
}

git_history_draw :: proc(dl: ^Draw_List, th: ^Theme, app: ^App_State, area: Rect, mx, my: f32, focused, blocked: bool, dt: f32, out_ime: ^[4]f32) -> (anim: bool) {
	g := &g_gh
	if cwd := diff_view_cwd(); git_text(&g.cwd) != cwd[:min(len(cwd), len(g.cwd.b))] {
		g^ = {} // a question or a name typed for another repository must not act on this one
		git_text_set(&g.cwd, cwd)
	}
	g.area = area
	g_dc.list_r = {}
	if shown, moving := git_repos_draw(dl, th, app, area, mx, my, blocked, dt); shown do return moving
	h := git_history_of()
	if h == nil || area.h < GIT_BAR_H {
		reading := g_dc.log == nil || g_dc.log.cwd != diff_view_cwd()
		draw_text_center(dl, reading ? "Loading…" : g_dc.log.err, area, 12.0, th.text_muted)
		return reading
	}
	git_watch(app, h)
	h = git_history_of() // read again at once in the tests
	if h == nil do return true
	old := clip_push(dl, area)
	defer dl.clip = old
	y := area.y
	if g.naming != .None do git_draw_naming(dl, th, Rect{area.x, y, area.w, GIT_BAR_H}, mx, my, focused, blocked, out_ime)
	else do git_draw_bar(dl, th, h, Rect{area.x, y, area.w, GIT_BAR_H}, mx, my, blocked)
	y += GIT_BAR_H
	y += git_draw_strip(dl, th, h, Rect{area.x, y, area.w, GIT_BAR_H}, mx, my, blocked)
	if g.branches {
		git_draw_find(dl, th, Rect{area.x, y, area.w, GIT_BAR_H - 4}, mx, my, focused, blocked, out_ime)
		y += GIT_BAR_H - 4
	}
	lr := Rect{area.x, y, area.w, max(0, area.y + area.h - y)}
	g_dc.list_r = lr
	rows := g.branches ? git_rows(h) : nil
	first_row := git_changes_shown() ? 1 : 0
	count := g.branches ? len(rows) : len(h.nodes) + first_row
	if !g.branches && len(h.nodes) == 0 do draw_text_center(dl, "No commits yet", Rect{lr.x, lr.y, lr.w, 60}, 12.0, th.text_muted)
	sa := &g_dc.scroll
	sa.content_h = f32(count) * GIT_ROW_H + 8
	scroll_area_clamp(sa, lr.h)
	anim |= scroll_area_step(sa, lr.h, dt)
	lold := clip_push(dl, lr)
	hov_list := !blocked && rect_contains(lr, mx, my)
	first := max(0, int(scroll_shown(sa) / GIT_ROW_H) - 1)
	last := min(count, first + int(lr.h / GIT_ROW_H) + 3)
	graph_w := git_graph_width(h, lr.w)
	for i in first ..< last {
		r := Rect{lr.x, lr.y + 4 + f32(i) * GIT_ROW_H - scroll_shown(sa), lr.w, GIT_ROW_H}
		hov := hov_list && rect_contains(r, mx, my)
		if g.branches do git_draw_branch_row(dl, th, app, h, rows[i], r, mx, my, hov)
		else if i < first_row do git_draw_changes_row(dl, th, h, r, graph_w, hov)
		else do git_draw_commit_row(dl, th, app, h, i - first_row, r, graph_w, hov)
	}
	dl.clip = lold
	anim |= draw_overlay_scrollbar(dl, lr, sa, mx, my, th, dt)
	if !g.branches && h.more && last == count && !diff_commits_loading() {
		limit, ref := git_history_wanted()
		if limit <= len(h.nodes) { // the end is in sight: read further back
			git_history_want(limit + GIT_HISTORY_STEP, ref)
			diff_commits_request(diff_view_cwd())
		}
	}
	return
}

@(private = "file")
git_draw_bar :: proc(dl: ^Draw_List, th: ^Theme, h: ^Git_History, r: Rect, mx, my: f32, blocked: bool) {
	g := &g_gh
	cy := r.y + r.h * 0.5
	right := r.x + r.w - 10
	g.fetch_r, g.pull_r = {}, {}
	if g_dga.busy_op == .None {
		cur: Git_Ref
		if h.cur >= 0 do cur = h.refs[h.cur]
		if cur.behind > 0 {
			g.pull_r = git_button(dl, th, right, cy, fmt.tprintf("Pull ↓%d", cur.behind), mx, my, blocked, true)
			right = g.pull_r.x - 6
		}
		for ref in h.refs do if ref.kind == .Remote {
			g.fetch_r = git_button(dl, th, right, cy, "Fetch", mx, my, blocked)
			right = g.fetch_r.x - 6
			break
		}
	}
	name := h.cur >= 0 ? h.refs[h.cur].name : len(h.head) > 0 ? fmt.tprintf("No branch, at %s", h.head[:min(7, len(h.head))]) : "No commits yet"
	left := r.x + git_repos_draw_back(dl, th, r, mx, my, blocked)
	w := min(measure_text(name, 12.5, .Medium) + 46, right - left - 14)
	g.branch_r = Rect{left + 6, cy - 13, w, 26}
	hov := !blocked && rect_contains(g.branch_r, mx, my)
	if hov || g.branches do draw_rect(dl, g.branch_r, g.branches ? th.active_fill : th.hover_fill, 7)
	draw_ui_icon(dl, .Git_Branch_02, g.branch_r.x + 14, cy, 13, th.text_secondary)
	draw_text_ellipsized(dl, name, g.branch_r.x + 26, g.branch_r, w - 44, 12.5, th.text, .Medium)
	draw_ui_icon(dl, g.branches ? .Chevron_Up : .Chevron_Down, g.branch_r.x + w - 11, cy, 11, th.text_muted)
	tip_hov(hov, g.branch_r, g.branches ? "Back to the graph" : "Branches and stashes")
	draw_rect(dl, Rect{r.x, r.y + r.h - 1, r.w, 1}, th.border)
}

@(private = "file")
git_draw_naming :: proc(dl: ^Draw_List, th: ^Theme, r: Rect, mx, my: f32, focused, blocked: bool, out_ime: ^[4]f32) {
	g := &g_gh
	cy := r.y + r.h * 0.5
	g.branch_r, g.fetch_r, g.pull_r = {}, {}, {}
	g.name_ok_r = git_button(dl, th, r.x + r.w - 10, cy, g.naming == .Rename ? "Rename" : "Create", mx, my, blocked, true)
	g.name_no_r = git_button(dl, th, g.name_ok_r.x - 6, cy, "Cancel", mx, my, blocked)
	in_r := Rect{r.x + 8, cy - 13, max(40, g.name_no_r.x - 8 - (r.x + 8)), 26}
	draw_rect(dl, in_r, th.hover_fill, 6, focused ? th.border_strong : th.border, 1)
	_ = ff_line_draw(dl, Rect{in_r.x + GIT_FIELD_PAD, in_r.y, in_r.w - 2 * GIT_FIELD_PAD, in_r.h}, &g.name, "Branch name", focused && !blocked, th, &g.ime, 12.5)
	if focused && !blocked && out_ime != nil do out_ime^ = g.ime
	draw_rect(dl, Rect{r.x, r.y + r.h - 1, r.w, 1}, th.border)
}

@(private = "file")
git_draw_find :: proc(dl: ^Draw_List, th: ^Theme, r: Rect, mx, my: f32, focused, blocked: bool, out_ime: ^[4]f32) {
	g := &g_gh
	cy := r.y + r.h * 0.5 + 2
	g.new_r = g.naming == .None && g_dga.busy_op == .None ? git_button(dl, th, r.x + r.w - 10, cy, "New branch", mx, my, blocked) : Rect{}
	right := g.new_r.w > 0 ? g.new_r.x - 8 : r.x + r.w - 10
	g.find_r = Rect{r.x + 8, cy - 13, max(40, right - r.x - 8), 26}
	on := g.find_on && focused
	draw_rect(dl, g.find_r, th.hover_fill, 6, on ? th.border_strong : th.border, 1)
	draw_ui_icon(dl, .Search_Md, g.find_r.x + 14, cy, 12, th.text_muted)
	_ = ff_line_draw(dl, Rect{g.find_r.x + 26, g.find_r.y, g.find_r.w - 34, g.find_r.h}, &g.find, "Find a branch", on && !blocked, th, &g.ime, 12.5)
	if on && !blocked && out_ime != nil do out_ime^ = g.ime
}

// Under the bar when something waits for the person: a question, or a merge left half done. Its height.
@(private = "file")
git_draw_strip :: proc(dl: ^Draw_List, th: ^Theme, h: ^Git_History, r: Rect, mx, my: f32, blocked: bool) -> f32 {
	g := &g_gh
	g.yes_r, g.no_r = {}, {}
	words, yes, no: string
	if g.ask != .None {
		a := git_ref_short(git_text(&g.ask_a))
		no = "Cancel"
		#partial switch g.ask {
		case .Delete_Force: words, yes = fmt.tprintf("%s is not merged", a), "Delete anyway"
		case .Stash_Drop:   words, yes = "Delete this stash for good?", "Delete"
		case .Abort:        words, yes = "Drop what was resolved so far?", "Abort"
		case .Abort_Force:  words, yes = fmt.tprintf("Lose the changes to %s too?", a), "Abort"
		}
		if g.ask_busy do words, yes = "A session is working in this folder", "Go on"
	} else if h.pending != .None || h.conflicts > 0 {
		names := [Git_Pending]string{.None = "", .Merge = "Merge", .Cherry_Pick = "Cherry-pick", .Revert = "Revert", .Rebase = "Rebase"}
		files := fmt.tprintf("%d %s in conflict", h.conflicts, h.conflicts == 1 ? "file" : "files")
		if h.pending == .None do words = files
		else if h.conflicts > 0 do words = fmt.tprintf("%s stopped: %s", names[h.pending], files)
		else do words = fmt.tprintf("%s ready to finish", names[h.pending])
		if h.pending != .None && g_dga.busy_op == .None {
			no = "Abort"
			if h.conflicts == 0 do yes = "Finish"
		}
	} else {
		return 0
	}
	cy := r.y + r.h * 0.5
	right := r.x + r.w - 10
	draw_rect(dl, r, th.hover_fill)
	if len(yes) > 0 {
		g.yes_r = git_button(dl, th, right, cy, yes, mx, my, blocked, true)
		right = g.yes_r.x - 6
	}
	if len(no) > 0 {
		g.no_r = git_button(dl, th, right, cy, no, mx, my, blocked)
		right = g.no_r.x - 6
	}
	tr := Rect{r.x + 14, r.y, max(0, right - r.x - 20), r.h}
	draw_text_ellipsized(dl, words, tr.x, tr, tr.w, 12.0, th.text, .Regular)
	if measure_text(words, 12.0, .Regular) > tr.w do tip(tr, words, "", 9500, blocked)
	draw_rect(dl, Rect{r.x, r.y + r.h - 1, r.w, 1}, th.border)
	return r.h
}

// ── The graph's rows ─────────────────────────────────────────────────────────

// Far enough apart to follow a line, muted as the folder tints are (project_sections.odin).
@(private = "file") GIT_COLORS := [8]int{6, 3, 5, 2, 4, 8, 7, 1}
@(private = "file") git_color :: proc(c: u8, alpha: f32 = 1) -> Color {return psec_tint_color(GIT_COLORS[c % 8], alpha)}

@(private = "file")
git_graph_width :: proc(h: ^Git_History, w: f32) -> f32 {
	return f32(clamp(h.lanes, 1, max(3, int(w * 0.28 / GIT_LANE_W)))) * GIT_LANE_W + 10
}

@(private = "file") git_lane_x :: proc(x: f32, lane: i16) -> f32 {return x + 12 + f32(lane) * GIT_LANE_W}

// A line from the middle of the row whose centre is `cy` to the middle of the next: straight, or bent
// close to the commit that it leaves or reaches.
@(private = "file")
git_draw_seg :: proc(dl: ^Draw_List, x, cy: f32, s: Git_Seg) {
	a, b := git_lane_x(x, s.from), git_lane_x(x, s.to)
	c := git_color(s.color)
	if s.from == s.to {
		draw_rect(dl, Rect{a - 0.75, cy, 1.5, GIT_ROW_H}, c)
		return
	}
	STEPS :: 10
	p := [2]f32{a, cy}
	for k in 1 ..= STEPS {
		t := f32(k) / STEPS
		q := [2]f32{a + (b - a) * t * t * (3 - 2 * t), cy + GIT_ROW_H * t}
		draw_line_piece(dl, p, q, 1.5, 1.5, 0, 0, 0, c)
		p = q
	}
}

@(private = "file")
git_changes_shown :: proc() -> bool {
	return g_dga.status.loaded && g_dga.status.dirty_count > 0 && dga_shown_cwd() == diff_view_cwd()
}

// First row: what is not committed yet, on top of the commit checked out.
@(private = "file")
git_draw_changes_row :: proc(dl: ^Draw_List, th: ^Theme, h: ^Git_History, r: Rect, graph_w: f32, hov: bool) {
	cy := r.y + r.h * 0.5
	if hov do draw_rect(dl, Rect{r.x + 4, r.y + 1, r.w - 8, r.h - 2}, th.hover_fill, 6)
	lane: i16 = h.head_row >= 0 ? h.nodes[h.head_row].lane : 0
	x := git_lane_x(r.x, lane)
	if h.head_row == 0 do for y := cy + 5; y < cy + GIT_ROW_H - 5; y += 5 do draw_rect(dl, Rect{x - 0.75, y, 1.5, 2.5}, th.text_muted)
	draw_rect(dl, Rect{x - 4, cy - 4, 8, 8}, {}, 4, th.text_muted, 1.5)
	tx := r.x + graph_w + 6
	n := g_dga.status.dirty_count
	draw_text_ellipsized(dl, fmt.tprintf("%d uncommitted %s", n, n == 1 ? "file" : "files"), tx, r, r.x + r.w - 12 - tx, 12.5, th.text_secondary, .Regular)
}

@(private = "file")
git_draw_commit_row :: proc(dl: ^Draw_List, th: ^Theme, app: ^App_State, h: ^Git_History, i: int, r: Rect, graph_w: f32, hov: bool) {
	c := &g_dc.log.commits[i]
	node := h.nodes[i]
	cy := r.y + r.h * 0.5
	bg := Rect{r.x + 4, r.y + 1, r.w - 8, r.h - 2}
	sel := i == g_dc.selected
	if sel do draw_rect(dl, bg, th.active_fill, 6)
	else if hov do draw_rect(dl, bg, th.hover_fill, 6)

	// The lines come from the rows above and leave below: both halves, cut at the row and the graph's width.
	old := clip_push(dl, Rect{r.x, r.y, graph_w, r.h})
	for s in git_node_segs(h, i - 1) do git_draw_seg(dl, r.x, cy - GIT_ROW_H, s)
	for s in git_node_segs(h, i) do git_draw_seg(dl, r.x, cy, s)
	x := git_lane_x(r.x, node.lane)
	col := git_color(node.color)
	if i == h.head_row { // the commit the folder is on
		draw_rect(dl, Rect{x - 5.5, cy - 5.5, 11, 11}, th.surfaces[1], 5.5, col, 2)
		draw_rect(dl, Rect{x - 2, cy - 2, 4, 4}, col, 2)
	} else {
		d: f32 = node.merge ? 6 : 8
		draw_rect(dl, Rect{x - d * 0.5, cy - d * 0.5, d, d}, col, d * 0.5)
	}
	dl.clip = old

	tx := r.x + graph_w + 6
	right := r.x + r.w - 12
	ab: [16]u8
	draw_text_right(dl, sbg_age_label(ab[:], diri_now_unix(), h.ts[i], app.locale), Rect{r.x, r.y, right - r.x, r.h}, 0, 11.0, th.text_muted, .Regular)
	right -= 34
	if r.w > 480 {
		draw_text_ellipsized(dl, c.author, right - 104, r, 104, 11.5, th.text_muted, .Regular)
		right -= 114
	}
	tx = git_draw_chips(dl, th, h, c.hash, node.color, tx, tx + (right - tx) * 0.55, r)
	draw_text_ellipsized(dl, c.subject, tx, r, max(0, right - tx), 12.5, sel || i == h.head_row ? th.text : th.text_secondary, .Regular)
	if hov && r.w <= 480 do tip_hov(true, bg, fmt.tprintf("%s, %s", c.author, c.rel_date), "", i)
}

// The names on a commit: the branch checked out first. A remote's branch that its local one is level with
// is not repeated. What does not fit is counted. Returns where the subject starts.
@(private = "file")
git_draw_chips :: proc(dl: ^Draw_List, th: ^Theme, h: ^Git_History, hash: string, color: u8, x0, limit: f32, r: Rect) -> f32 {
	x := x0
	left := 0
	for pass in 0 ..< 2 do for ref in h.refs {
		if ref.hash != hash || ref.head != (pass == 0) do continue
		if ref.kind == .Remote {
			level := false
			for b in h.refs do if b.kind == .Local && b.hash == hash && b.upstream == ref.full do level = true
			if level do continue
		}
		w := min(measure_text(ref.name, 11.0, .Regular) + 14, 150)
		if x + w > limit && (x > x0 || limit - x < 50) {
			left += 1
			continue
		}
		w = min(w, limit - x)
		cr := Rect{x, r.y + 5, w, r.h - 10}
		if ref.kind == .Local do draw_rect(dl, cr, git_color(color, th.dark ? 0.28 : 0.24), 5, ref.head ? git_color(color) : Color{}, ref.head ? 1 : 0)
		else do draw_rect(dl, cr, {}, 5, th.border_strong, 1)
		draw_text_ellipsized(dl, ref.name, cr.x + 7, cr, cr.w - 12, 11.0, ref.kind == .Local ? th.text : th.text_secondary, .Regular)
		x += w + 4
	}
	if left > 0 {
		lbl := fmt.tprintf("+%d", left)
		draw_text_ellipsized(dl, lbl, x, r, 30, 11.0, th.text_muted, .Regular)
		x += measure_text(lbl, 11.0, .Regular) + 4
	}
	return x > x0 ? x + 4 : x
}

// ── The branches' rows ───────────────────────────────────────────────────────

@(private = "file")
git_rows :: proc(h: ^Git_History) -> []Git_Row {
	out := make([dynamic]Git_Row, context.temp_allocator)
	find := strings.trim_space(field_str(&g_gh.find))
	section :: proc(out: ^[dynamic]Git_Row, label: string, from: int) {
		if len(out) == from do return
		inject_at(out, from, Git_Row{.Header, 0, label})
	}
	from := len(out)
	for pass in 0 ..< 2 do for r, i in h.refs do if r.kind == .Local && r.head == (pass == 0) && contains_ci(r.name, find) do append(&out, Git_Row{.Branch, i, ""})
	section(&out, "Branches", from)
	from = len(out)
	for s, i in h.stashes do if contains_ci(s.subject, find) do append(&out, Git_Row{.Stash, i, ""})
	section(&out, "Stashes", from)
	from = len(out)
	for r, i in h.refs do if r.kind == .Remote && !r.followed && contains_ci(r.name, find) do append(&out, Git_Row{.Branch, i, ""})
	section(&out, "Only on the remote", from)
	if len(out) == 0 do append(&out, Git_Row{.Note, 0, len(find) > 0 ? "No branch has this name" : "No branches yet"})
	return out[:]
}

@(private = "file")
git_draw_branch_row :: proc(dl: ^Draw_List, th: ^Theme, app: ^App_State, h: ^Git_History, row: Git_Row, r: Rect, mx, my: f32, hov: bool) {
	g := &g_gh
	if row.kind == .Header || row.kind == .Note {
		draw_text_ellipsized(dl, row.label, r.x + 14, row.kind == .Header ? Rect{r.x, r.y + 5, r.w, r.h - 5} : r, r.w - 28, row.kind == .Header ? 11.0 : 12.0, th.text_muted, .Regular)
		return
	}
	cy := r.y + r.h * 0.5
	if hov do draw_rect(dl, Rect{r.x + 4, r.y + 1, r.w - 8, r.h - 2}, th.hover_fill, 6)
	right := r.x + r.w - 12
	ab: [16]u8
	if row.kind == .Stash {
		s := &h.stashes[row.at]
		if hov && g_dga.busy_op == .None && h.pending == .None {
			g.hover_r = git_button(dl, th, right, cy, "Apply", mx, my, false)
			right = g.hover_r.x - 8
		} else {
			draw_text_right(dl, sbg_age_label(ab[:], diri_now_unix(), s.ts, app.locale), Rect{r.x, r.y, right - r.x, r.h}, 0, 11.0, th.text_muted, .Regular)
			right -= 34
		}
		draw_ui_icon(dl, .Archive, r.x + 20, cy, 12, th.text_muted)
		draw_text_ellipsized(dl, s.subject, r.x + 32, r, right - r.x - 32, 12.5, s.row == g_dc.selected ? th.text : th.text_secondary, .Regular)
		return
	}
	b := &h.refs[row.at]
	if hov && !b.head && len(b.worktree) == 0 && g_dga.busy_op == .None && h.pending == .None {
		g.hover_r = git_button(dl, th, right, cy, "Switch", mx, my, false)
		right = g.hover_r.x - 8
	} else {
		draw_text_right(dl, sbg_age_label(ab[:], diri_now_unix(), b.ts, app.locale), Rect{r.x, r.y, right - r.x, r.h}, 0, 11.0, th.text_muted, .Regular)
		right -= 34
		note := ""
		if b.ahead > 0 && b.behind > 0 do note = fmt.tprintf("↑%d ↓%d", b.ahead, b.behind)
		else if b.ahead > 0 do note = fmt.tprintf("↑%d", b.ahead)
		else if b.behind > 0 do note = fmt.tprintf("↓%d", b.behind)
		if len(b.worktree) > 0 do note = fmt.tprintf("open in %s", b.worktree[strings.last_index_byte(b.worktree, '/') + 1:])
		if len(note) > 0 {
			w := min(measure_text(note, 11.0, .Regular), r.w * 0.4)
			draw_text_ellipsized(dl, note, right - w, r, w, 11.0, th.text_muted, .Regular)
			right -= w + 8
		}
	}
	if b.head do draw_ui_icon(dl, .Check, r.x + 20, cy, 12, th.text)
	else do draw_ui_icon(dl, .Git_Branch_02, r.x + 20, cy, 12, th.text_muted)
	draw_text_ellipsized(dl, b.name, r.x + 32, r, right - r.x - 32, 12.5, b.head ? th.text : th.text_secondary, .Regular)
}

// ── Presses and keys ─────────────────────────────────────────────────────────

@(private = "file")
git_show_branches :: proc(on: bool) {
	g := &g_gh
	if g.branches == on do return
	g.branches = on
	g.away, g_dc.scroll.offset = g_dc.scroll.offset, g.away
	g.find_on = on
	g.find.ext = g.find_store[:]
	field_clear(&g.find)
	if on do g_dc.scroll.offset = 0
}

@(private = "file")
git_row_at :: proc(y: f32) -> int {
	return int((y - g_dc.list_r.y - 4 + scroll_shown(&g_dc.scroll)) / GIT_ROW_H)
}

// Brings commit `row` of the history into view, and shows its diff.
@(private = "file")
git_reveal :: proc(row: int) {
	diff_commits_select(row)
	at := f32(row + (git_changes_shown() ? 1 : 0)) * GIT_ROW_H
	sa := &g_dc.scroll
	if at < sa.offset || at + GIT_ROW_H > sa.offset + g_dc.list_r.h do sa.offset = max(0, at - g_dc.list_r.h * 0.4)
}

// diff_view_event, a press in the pane. True when the tab took it.
git_history_press :: proc(app: ^App_State, x, y: f32) -> bool {
	g := &g_gh
	if !git_history_shown() || !rect_contains(g.area, x, y) {
		g.find_on, g.naming = false, .None
		return false
	}
	if g_dc.list_r.w > 0 && scroll_area_pointer_down(&g_dc.scroll, g_dc.list_r, x, y) do return true
	if g.naming == .None && git_repos_press(x, y) do return true
	h := git_history_of()
	if h == nil do return true
	hit :: proc(r: Rect, x, y: f32) -> bool {return r.w > 0 && rect_contains(r, x, y)}
	g_df.focused = false
	if g_dga.mode != .None do diff_git_cancel_input()
	if g.naming != .None {
		if hit(g.name_ok_r, x, y) do git_name_done(app)
		else if hit(g.name_no_r, x, y) || !rect_contains(Rect{g.area.x, g.area.y, g.area.w, GIT_BAR_H}, x, y) do g.naming = .None
		return true
	}
	g.find_on = hit(g.find_r, x, y)
	switch {
	case g.find_on:
	case hit(g.yes_r, x, y):
		if g.ask != .None {
			op := g.ask
			g.ask = .None
			git_op_start(op, git_text(&g.ask_a), git_text(&g.ask_b), git_text(&g.ask_at))
		} else {
			git_start(app, .Finish, "", fmt.tprint(h.pending))
		}
	case hit(g.no_r, x, y):
		if g.ask != .None do g.ask = .None
		else do git_ask(.Abort, "", fmt.tprint(h.pending), git_here(h))
	case hit(g.branch_r, x, y):
		git_show_branches(!g.branches)
	case hit(g.fetch_r, x, y):
		git_start(app, .Fetch)
	case hit(g.pull_r, x, y):
		git_start(app, .Pull)
	case hit(g.new_r, x, y):
		git_name_start(.New_Branch, "", git_here(h))
	case rect_contains(g_dc.list_r, x, y):
		git_press_row(app, h, git_row_at(y), hit(g.hover_r, x, y))
	}
	return true
}

@(private = "file")
git_press_row :: proc(app: ^App_State, h: ^Git_History, i: int, button: bool) {
	if i < 0 do return
	if !g_gh.branches {
		first := git_changes_shown() ? 1 : 0
		if i < first do diff_view_set_scope(.Uncommitted)
		else if i - first < len(h.nodes) do diff_commits_select(i - first)
		return
	}
	rows := git_rows(h)
	if i >= len(rows) do return
	#partial switch rows[i].kind {
	case .Stash:
		s := h.stashes[rows[i].at]
		if button do git_start(app, .Stash_Apply, s.ref, s.hash)
		else do diff_commits_select(s.row)
	case .Branch:
		r := h.refs[rows[i].at]
		if button {
			git_start(app, .Switch, r.full)
			return
		}
		git_show_branches(false)
		for c, k in g_dc.log.commits[:len(h.nodes)] do if c.hash == r.hash {
			git_reveal(k)
			return
		}
		// Not in the list yet: read it again with this branch, and stay on its last commit.
		git_show_ref(r.full)
		ws_set(g_dc.sel_hash[:], &g_dc.sel_hash_len, r.hash)
		diff_commits_request(diff_view_cwd())
	}
}

// The field that takes the keys, if one does.
git_history_field :: proc() -> ^Text_Field {
	if !git_history_shown() || g_gh.area.w == 0 || g_df.focused do return nil
	if g_gh.naming != .None do return &g_gh.name
	return g_gh.branches && g_gh.find_on ? &g_gh.find : nil
}

git_history_key :: proc(app: ^App_State, ev: Event) -> bool {
	g := &g_gh
	f := git_history_field()
	if f == nil {
		if git_history_shown() && g.branches && ev.kind == .Key_Down && ev.key == .Escape {
			git_show_branches(false)
			return true
		}
		return false
	}
	if ev.kind == .Key_Down {
		if (ev.mods & MOD_CMD) != 0 do return false // ⌘C, ⌘V… go through edit_commands.odin
		#partial switch ev.key {
		case .Escape:
			if g.naming != .None do g.naming = .None
			else if f.len > 0 do field_clear(f)
			else do git_show_branches(false)
			return true
		case .Enter:
			if g.naming != .None do git_name_done(app)
			return true
		}
	}
	_ = field_handle_event(f, ev)
	if f == &g.find do g_dc.scroll.offset = 0
	return true
}

// ── Names, questions, changes ────────────────────────────────────────────────

@(private = "file")
git_name_start :: proc(what: Git_Naming, from, at: string) {
	g := &g_gh
	g.naming = what
	git_text_set(&g.name_from, from)
	git_text_set(&g.name_at, at)
	g.name.ext = g.name_store[:]
	field_clear(&g.name)
	if g_dga.mode != .None do diff_git_cancel_input()
	g_df.focused = false
	if what != .Rename do return
	_ = field_append_text(&g.name, from)
	field_select_all(&g.name)
}

@(private = "file")
git_name_done :: proc(app: ^App_State) {
	g := &g_gh
	typed := strings.trim_space(field_str(&g.name))
	if len(typed) == 0 || g_dga.busy_op != .None do return
	name, _ := strings.replace_all(typed, " ", "-", context.temp_allocator)
	from := git_text(&g.name_from)
	if g.naming == .Rename {
		if name != from do git_op_start(.Rename, from, name)
	} else {
		git_start(app, .Create, name, from, git_text(&g.name_at))
	}
	g.naming = .None
	git_show_branches(false)
}

// Asks before `op`: over the list, not in a window.
git_ask :: proc(op: Git_Op, a, b, at: string, busy := false) {
	g_gh.ask, g_gh.ask_busy = op, busy
	git_text_set(&g_gh.ask_a, a)
	git_text_set(&g_gh.ask_b, b)
	git_text_set(&g_gh.ask_at, at)
}

// Starts `op`, or asks first when it changes files under a session that is working on them.
@(private = "file")
git_start :: proc(app: ^App_State, op: Git_Op, a := "", b := "", from := "") {
	h := git_history_of()
	if h == nil do return
	at := len(from) > 0 ? from : git_here(h)
	if op in GIT_OP_TOUCHES_FILES {
		for i in 0 ..< app.agent_count {
			if !row_working(&app.agents[i]) do continue
			// The pane's own session may work here from a folder above. git gives h.top with its links followed.
			if agent_id(&app.agents[i]) != diff_view_tid() && !wtc_inside(wtc_realpath(git_session_dir(app, i)), h.top) do continue
			git_ask(op, a, b, at, true)
			return
		}
	}
	git_op_start(op, a, b, at)
}

// What is checked out as the tab shows it: a change is refused when that is no longer so.
@(private = "file")
git_here :: proc(h: ^Git_History) -> string {return h.cur >= 0 ? h.refs[h.cur].full : h.head}

// ── Menus ────────────────────────────────────────────────────────────────────

// A right-click in the tab picks its menu. True when it did.
git_ctx_target :: proc(app: ^App_State, x, y: f32) -> bool {
	g := &g_gh
	h := git_history_of()
	if h == nil || app.beh.overlay_count > 0 || !git_history_shown() || !g_dv.drawn || !rect_contains(g_dc.list_r, x, y) do return false
	if di := diff_agent_idx(app); di < 0 || !is_agent_visible(app, di) do return false
	on: Git_Menu_On
	i := git_row_at(y)
	if g.branches {
		rows := git_rows(h)
		if i < 0 || i >= len(rows) do return false
		#partial switch rows[i].kind {
		case .Branch:
			on = .Branch
			git_text_set(&g.menu_ref, h.refs[rows[i].at].full)
			git_text_set(&g.menu_hash, h.refs[rows[i].at].hash)
		case .Stash:
			on = .Stash
			git_text_set(&g.menu_ref, h.stashes[rows[i].at].ref)
			git_text_set(&g.menu_hash, h.stashes[rows[i].at].hash)
		case:
			return false
		}
	} else {
		first := git_changes_shown() ? 1 : 0
		if i < 0 || i - first >= len(h.nodes) do return false
		if i < first {
			on = .Changes
		} else {
			on = .Commit
			git_text_set(&g.menu_hash, g_dc.log.commits[i - first].hash)
			diff_commits_select(i - first)
		}
	}
	git_text_set(&g.menu_at, git_here(h))
	app.ctx_menu = Ctx_Menu_State{target_kind = .Git, target_idx = int(on), pos_x = x, pos_y = y}
	return true
}

git_ctx_items :: proc(app: ^App_State, out: ^[CTX_MENU_MAX]Ctx_Menu_Item, n: ^int) {
	g := &g_gh
	h := git_history_of()
	if h == nil do return
	add :: proc(out: ^[CTX_MENU_MAX]Ctx_Menu_Item, n: ^int, act: Git_Act, label: string, destructive := false) {
		out[n^] = Ctx_Menu_Item{.Git_Act, label, destructive, int(act)}
		n^ += 1
	}
	idle := g_dga.busy_op == .None && h.pending == .None
	cur := h.cur >= 0 ? h.refs[h.cur].name : "here"
	hash := git_text(&g.menu_hash)
	switch Git_Menu_On(app.ctx_menu.target_idx) {
	case .Changes:
		if idle && len(h.nodes) > 0 do add(out, n, .Stash, "Stash changes")
	case .Commit:
		row := -1
		for c, i in g_dc.log.commits[:len(h.nodes)] do if c.hash == hash do row = i
		if row < 0 do return
		if idle {
			add(out, n, .New_Branch, "New branch from here")
			if hash == h.head {
				if git_can_undo(h) do add(out, n, .Undo_Commit, "Undo this commit")
			} else if !h.nodes[row].merge {
				add(out, n, .Cherry_Pick, fmt.tprintf("Copy onto %s", cur))
			}
			if !h.nodes[row].merge do add(out, n, .Revert, "Add a commit that reverts it")
		}
		add(out, n, .Copy_Id, "Copy commit ID")
	case .Branch:
		r: ^Git_Ref
		for &x in h.refs do if x.full == git_text(&g.menu_ref) do r = &x
		if r == nil do return
		if idle {
			if !r.head {
				if len(r.worktree) == 0 do add(out, n, .Switch, "Switch to this branch")
				if h.cur >= 0 do add(out, n, .Merge, fmt.tprintf("Merge into %s", cur))
			}
			add(out, n, .New_Branch, "New branch from here")
			if r.kind == .Local do add(out, n, .Rename, "Rename")
		}
		add(out, n, .Copy_Name, "Copy name")
		if idle && r.kind == .Local && !r.head && len(r.worktree) == 0 do add(out, n, .Delete, "Delete branch", true)
	case .Stash:
		if !idle do return
		add(out, n, .Stash_Apply, "Apply")
		add(out, n, .Stash_Pop, "Apply and delete")
		add(out, n, .Stash_Drop, "Delete", true)
	}
}

// Whether the last commit is still only here, and has one before it.
@(private = "file")
git_can_undo :: proc(h: ^Git_History) -> bool {
	if h.cur < 0 || h.head_row < 0 || h.nodes[h.head_row].merge do return false
	has_parent := false
	for s in git_node_segs(h, h.head_row) do if s.from == h.nodes[h.head_row].lane do has_parent = true
	for r in h.refs do if r.kind != .Local && r.hash == h.head do return false
	return has_parent && (len(h.refs[h.cur].upstream) == 0 || h.refs[h.cur].ahead > 0)
}

// fork_ctx_action: an item of the tab's menus, or of a session's.
git_ctx_act :: proc(app: ^App_State, act: Git_Act) {
	g := &g_gh
	ref, hash, at := git_text(&g.menu_ref), git_text(&g.menu_hash), git_text(&g.menu_at)
	switch act {
	case .Open:        git_history_open(app, app.ctx_menu.target_idx)
	case .Switch:      git_start(app, .Switch, ref, "", at)
	case .Merge:       git_start(app, .Merge, ref, "", at)
	case .New_Branch:  git_name_start(.New_Branch, hash, at)
	case .Rename:      git_name_start(.Rename, git_ref_short(ref), at)
	case .Delete:      git_start(app, .Delete, git_ref_short(ref))
	case .Cherry_Pick: git_start(app, .Cherry_Pick, hash, "", at)
	case .Revert:      git_start(app, .Revert, hash, "", at)
	case .Undo_Commit: git_start(app, .Undo_Commit, hash, "", at)
	case .Copy_Id:     diri_os_clipboard_set(raw_data(hash), i32(len(hash)))
	case .Copy_Name:
		name := git_ref_short(ref)
		diri_os_clipboard_set(raw_data(name), i32(len(name)))
	case .Stash:       git_start(app, .Stash, "", "", at)
	case .Stash_Apply: git_start(app, .Stash_Apply, ref, hash, at)
	case .Stash_Pop:   git_start(app, .Stash_Pop, ref, hash, at)
	case .Stash_Drop:  git_ask(.Stash_Drop, ref, hash, at)
	}
}

// ── For the tests ────────────────────────────────────────────────────────────

git_name_of_head :: proc(h: ^Git_History) -> string {return h != nil && h.cur >= 0 ? h.refs[h.cur].name : ""}
git_bar_y :: proc() -> f32 {return g_gh.area.y + GIT_BAR_H * 0.5}
git_yes_at :: proc() -> (x, y: f32) {return g_gh.yes_r.x + 8, g_gh.yes_r.y + 8}
git_row_name :: proc(h: ^Git_History, i: int) -> (name: string, ok: bool) {
	rows := git_rows(h)
	if i >= len(rows) || rows[i].kind != .Branch do return
	return h.refs[rows[i].at].name, true
}
