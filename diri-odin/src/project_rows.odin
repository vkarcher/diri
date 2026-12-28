package diri

import "core:hash"
import "core:strings"

// How a project reads in the sidebar (vkarcher fork): called by its repository's name alone. With one
// session, that session is the project's own line: the project's icon and name, the agent's logo and what it
// is doing at the right, the Git page under it. With several, the name is a header and they are set in under
// it, the Git page last. Folded, what is on screen goes away with the rest.

PROJ_ROW_INSET :: f32(16)
PROJ_AGENT_W   :: f32(22) // the agent's logo, at the right end of a project's line
PROJ_ROW_H     :: f32(30)
PROJ_GAP       :: f32(4) // between two projects, over the space between two rows

// Upstream has a header over every session, and its folded project keeps the open one and what is at work;
// its tests expect that.
when ODIN_TEST {
	@(thread_local)
	g_proj_rows: bool
} else {
	g_proj_rows := true
}

// The sidebar's rows are closer together than upstream's.
proj_row_h :: proc(h: f32) -> f32 {return g_proj_rows ? min(h, PROJ_ROW_H) : h}
proj_gap :: proc() -> f32 {return g_proj_rows ? PROJ_GAP : SBG_PROJECT_GAP - SBG_FOLDER_GAP_IN}

// "owner/repo" without its owner.
proj_short_name :: proc(name: string) -> string {
	return name[strings.last_index_byte(name, '/') + 1:]
}

// Two projects whose repositories share a name keep their owners, to be told apart.
proj_names_mark :: proc(app: ^App_State) {
	groups := app.groups[:app.group_count]
	for &g, i in groups {
		g.with_owner = false
		for &o, j in groups do if i != j && proj_short_name(group_full_name(&o, app.locale)) == proj_short_name(group_full_name(&g, app.locale)) {
			g.with_owner = true
			break
		}
	}
}

// What a folded project still lists: a session off screen that asks something, failed or has finished.
// At work alone is not enough.
proj_has_news :: proc(status: Thread_Status) -> bool {
	#partial switch status {
	case .Pending_Approval, .Awaiting_Input, .Failed, .Plan_Ready, .Completed: return true
	}
	return false
}

// After the name: which way the project folds. Shown under the pointer, and while it is folded.
proj_draw_chevron :: proc(dl: ^Draw_List, folded, hov: bool, x, mid: f32, th: ^Theme) {
	if folded || hov do draw_ui_icon(dl, folded ? .Chevron_Right : .Chevron_Down, x, mid, 11.0, th.text_muted)
}

// ── A project with one session ───────────────────────────────────────────────

// The only session of project `grp`, when that is all it lists beside its Git page; else -1.
proj_solo :: proc(app: ^App_State, grp: int) -> int {
	if !g_proj_rows do return -1
	c := &app.sbg
	solo := -1
	for it in c.items[c.grp_start[grp]:][:c.grp_len[grp]] {
		kind := row_kind(&app.agents[it.idx])
		if kind == .Diff do continue
		if solo >= 0 || it.depth > 0 || (kind != .Chat && kind != .Terminal) do return -1
		solo = int(it.idx)
	}
	if solo >= 0 && (c.kids_n[solo] > 0 || split_row_of(app, solo) >= 0) do return -1
	return solo
}

// Whether `idx` is that session. Asked between two rebuilds, so from the sessions themselves.
proj_is_solo :: proc(app: ^App_State, idx: int) -> bool {
	g := app.agents[idx].group
	kind := row_kind(&app.agents[idx])
	if !g_proj_rows || g < 0 || (kind != .Chat && kind != .Terminal) || split_row_of(app, idx) >= 0 do return false
	for i in 0 ..< app.agent_count do if i != idx && app.agents[i].group == g && row_kind(&app.agents[i]) != .Diff && !sbg_closed_now(app, i) do return false
	return true
}

// The session whose line Git page `idx` is under; -1 = the page is a row like another.
proj_page_host :: proc(app: ^App_State, idx: int) -> int {
	a := &app.agents[idx]
	if !g_proj_rows || a.group < 0 || row_kind(a) != .Diff || split_row_of(app, idx) >= 0 do return -1
	for i in 0 ..< app.agent_count do if app.agents[i].group == a.group && row_kind(&app.agents[i]) != .Diff && !sbg_closed_now(app, i) do return app.sbg.section[i] == .Active && proj_is_solo(app, i) ? i : -1
	return -1
}

// Puts the project whose line is `idx`, or whose Git page it is, in folder `si` (-1 = in none), with all it
// has and will have. False when `idx` stands for itself only.
proj_move :: proc(app: ^App_State, idx, si: int) -> bool {
	at := proj_page_host(app, idx)
	if at < 0 && proj_is_solo(app, idx) do at = idx
	if at < 0 || len(psec_group_key(app, app.agents[at].group)) == 0 do return false
	psec_move_session(app, at, -1) // placed by hand, it would not follow its project
	psec_move(app, app.agents[at].group, si)
	return true
}

// The folder project `grp` is listed in, -1 = none, with its line held where it is being dragged.
proj_folder :: proc(app: ^App_State, grp: int) -> int {
	d := &app.sb_drag
	if g_folder_drop.on && d.kind == .Agent && sb_drag_lifted(d) && d.src_idx >= 0 && d.src_idx < app.agent_count && app.agents[d.src_idx].group == grp && proj_is_solo(app, d.src_idx) do return g_folder_drop.si
	return psec_of_group(app, grp)
}

// A project's place while its line is dragged: where it was, where it is, and which one it is.
Proj_Drag :: struct {
	on:       bool,
	from, at: int,
	key:      u64,
}

when ODIN_TEST {
	@(thread_local)
	g_proj_drag: Proj_Drag
} else {
	g_proj_drag: Proj_Drag
}

@(private = "file")
proj_key :: proc(app: ^App_State, grp: int) -> u64 {return hash.fnv64a(transmute([]u8)psec_group_key(app, grp))}

// sbo_drop: let go in the list, the project stays there.
proj_drag_keep :: proc(app: ^App_State) {
	p := g_proj_drag
	g_proj_drag = {}
	if p.on && p.from != p.at && daemon_client_connected(&app.client) do daemon_client_reorder_group(&app.client, p.from, p.at)
}

// sbo_check: the drag went elsewhere, or ended without a drop: back where it was.
proj_drag_check :: proc(app: ^App_State) {
	p := g_proj_drag
	if !p.on || (app.sb_drag.kind == .Agent && sb_drag_lifted(&app.sb_drag)) do return
	g_proj_drag = {}
	if p.from == p.at || p.at >= app.group_count || proj_key(app, p.at) != p.key do return // the daemon's list came in meanwhile
	reorder_project_group_local(app, p.at, p.from)
	if i := app.sb_drag.src_idx; app.sb_drag.phase != nil && app.sb_drag.kind == .Agent && i >= 0 && i < app.agent_count do app.sb_drag.src_group, app.sb_drag.orig_group = app.agents[i].group, app.agents[i].group
	sbg_mark_dirty(app, true)
}

// sbo_drag: outside folders a project's line trades places with the other projects. `mine` when it is one.
proj_drag :: proc(app: ^App_State, sg: ^Sidebar_Geom) -> (moved, mine: bool) {
	d := &app.sb_drag
	src := d.src_idx
	if d.kind != .Agent || !sb_drag_lifted(d) || app.sbsel.drag_multi || src < 0 || src >= app.agent_count || !split_hold_reorders(app) do return
	if app.sbg.section[src] != .Active || !proj_is_solo(app, src) || psec_row_folder(app, src) >= 0 do return
	from := app.agents[src].group
	mid := d.cur_y + d.block_h * 0.5
	for dir in ([2]int{-1, 1}) {
		to := from + dir
		for to >= 0 && to < sg.group_count && !sg.sbg.folder_vis[to] do to += dir
		if to < 0 || to >= sg.group_count do continue
		its := (sg.group_lbl_y[to] + sg.group_end_y[to]) * 0.5
		if dir < 0 ? mid >= its : mid <= its do continue
		if !g_proj_drag.on do g_proj_drag = {on = true, from = from, key = proj_key(app, from)}
		g_proj_drag.at = to
		reorder_project_group_local(app, from, to)
		d.src_group, d.orig_group = to, to
		sbg_mark_dirty(app, true)
		return true, true
	}
	return false, true
}

// The session of `items` on its project's line, then what is set in under it. Returns the y after them.
proj_solo_layout :: proc(app: ^App_State, sg: ^Sidebar_Geom, emit: Psec_Emit, emitted: ^[MAX_SPLITS]bool, items: []Sbg_Item, solo: int, folded: bool, x, w, y_in, row_h, row_step, top_y, scroll: f32, boxed := false) -> f32 {
	grp := app.agents[solo].group
	pages := 0
	for it in items do if int(it.idx) != solo && app.agents[it.idx].group == grp do pages += 1
	y := y_in
	for it in items do if int(it.idx) == solo {
		ri := sg.row_count
		emit(app, sg, emitted, it, true, x, w, &y, row_h, row_step, top_y, scroll)
		if sg.row_count == ri do break
		m := &sg.sbg.meta[ri]
		m.solo, m.git, m.boxed = true, pages > 0, boxed
		sg.sbg.act_r[ri].x -= PROJ_AGENT_W
	}
	if !boxed do y = home_draft_emit_row(app, sg, grp, folded, x + PROJ_ROW_INSET, w - PROJ_ROW_INSET, y, row_h, row_step) // a folder has its own place for it
	if !folded do for it in items do if int(it.idx) != solo && app.agents[it.idx].group == grp {
		ri := sg.row_count
		emit(app, sg, emitted, it, true, x + PROJ_ROW_INSET, w - PROJ_ROW_INSET, &y, row_h, row_step, top_y, scroll)
		if sg.row_count > ri do sg.sbg.meta[ri].boxed = boxed
	}
	return y
}

@(private = "file")
proj_solo_name :: proc(app: ^App_State, idx: int, r: Rect) -> (name: string, pt, w: f32) {
	name = group_label(&app.groups[app.agents[idx].group], app.locale)
	pt = size_metrics(app.size_tier).body_pt - 0.5
	return name, pt, min(measure_text(name, pt, .Medium), max(0, r.w - 32 - PROJ_AGENT_W - 36 - 20))
}

@(private = "file")
proj_fold_rect :: proc(app: ^App_State, idx: int, r: Rect) -> Rect {
	_, _, w := proj_solo_name(app, idx, r)
	return Rect{r.x + 32 + w + 1, r.y, 20, r.h}
}

// sbg_draw_row: the project's icon and name at the left, the agent's logo at the right end.
proj_solo_draw :: proc(dl: ^Draw_List, app: ^App_State, idx: int, m: Sbg_Row_Meta, r: Rect, hov, emph: bool, th: ^Theme) {
	a := &app.agents[idx]
	mid := r.y + r.h * 0.5
	sbg_draw_tile(dl, app, a.group, r.x + 16, mid, th, 1.0)
	if !rename_is(a) { // session_rename.odin: the session's own name is being typed here
		name, pt, w := proj_solo_name(app, idx, r)
		col := th.text
		if !emph do col[3] *= 0.92
		draw_text_ellipsized(dl, name, r.x + 32, r, w + 1, pt, col, .Medium)
		if f := proj_fold_rect(app, idx, r); m.git do proj_draw_chevron(dl, app.groups[a.group].collapsed, hov, f.x + 10, mid, th)
	}
	cx, col := r.x + r.w - 16, emph ? th.text : th.text_muted
	if row_kind(a) == .Terminal do term_row_draw_icon(dl, app, idx, cx, mid, col, 1, th)
	else if card_draw_session(dl, app, idx, cx, mid, 18, th) do return // agent_cards_ui.odin
	else if lid := app.sbg.logo[idx]; lid != .None do draw_agent_logo(dl, lid, cx, mid, 12.5, agent_logo_tint(lid, th))
	else do draw_ui_icon(dl, .Message_Chat_Circle, cx, mid, 13.0, col)
}

// A press on the chevron folds the Git page away, or brings it back.
proj_fold_click :: proc(app: ^App_State, sg: ^Sidebar_Geom, x, y: f32) -> bool {
	for ri in 0 ..< sg.row_count do if sg.sbg.meta[ri].git && sg.rows[ri].kind == .Agent {
		idx := sg.rows[ri].agent_idx
		if !rect_contains(proj_fold_rect(app, idx, sg.rows[ri].r), x, y) do continue
		toggle_project_collapsed(app, app.agents[idx].group)
		return true
	}
	return false
}

// A right-click on the icon of a project's line is about the project; on the rest of it, about the session.
proj_icon_ctx :: proc(app: ^App_State, sg: ^Sidebar_Geom, x, y: f32) -> bool {
	for ri in 0 ..< sg.row_count do if sg.sbg.meta[ri].solo && sg.rows[ri].kind == .Agent {
		r := sg.rows[ri].r
		if !rect_contains({r.x, r.y, 30, r.h}, x, y) do continue
		app.ctx_menu = Ctx_Menu_State{target_kind = .Group, target_idx = app.agents[sg.rows[ri].agent_idx].group, pos_x = x, pos_y = y}
		return true
	}
	return false
}

// The project menu's Change icon: a project's line has no tile to press.
proj_change_icon :: proc(app: ^App_State, grp: int) {
	if grp < 0 || grp >= app.group_count do return
	pg := &app.groups[grp]
	root := string(pg.path_buf[:pg.path_len])
	if len(root) == 0 do return
	for app.beh.overlay_count > 0 do behavior_dismiss_top(&app.beh)
	at := Rect{app.ctx_menu.pos_x, app.ctx_menu.pos_y, 22, 22}
	project_style_open(app, root, group_label(pg, app.locale), at, 0)
}
