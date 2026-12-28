package diri

import "core:strings"

// How a project reads in the sidebar (vkarcher fork): called by its repository's name alone. With one
// session, that session is the project's own line: the project's icon and name, the agent's logo and what it
// is doing at the right, the Git page under it. With several, the name is a header and they are set in under
// it, the Git page last. Folded, what is on screen goes away with the rest.

PROJ_ROW_INSET :: f32(16)
PROJ_AGENT_W   :: f32(22) // the agent's logo, at the right end of a project's line

// Upstream has a header over every session, and its folded project keeps the open one and what is at work;
// its tests expect that.
when ODIN_TEST {
	@(thread_local)
	g_proj_rows: bool
} else {
	g_proj_rows := true
}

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

// sbg_layout: the session on the project's line, then what is set in under it. Returns the y after them.
proj_solo_layout :: proc(app: ^App_State, sg: ^Sidebar_Geom, emit: Psec_Emit, emitted: ^[MAX_SPLITS]bool, grp, solo: int, x, w, y_in, row_h, row_step, top_y, scroll: f32) -> f32 {
	c := &app.sbg
	items := c.items[c.grp_start[grp]:][:c.grp_len[grp]]
	folded := app.groups[grp].collapsed
	y := y_in
	for it in items do if int(it.idx) == solo {
		ri := sg.row_count
		emit(app, sg, emitted, it, true, x, w, &y, row_h, row_step, top_y, scroll)
		if sg.row_count == ri do break
		m := &sg.sbg.meta[ri]
		m.solo, m.git = true, len(items) > 1
		sg.sbg.act_r[ri].x -= PROJ_AGENT_W
	}
	y = home_draft_emit_row(app, sg, grp, folded, x + PROJ_ROW_INSET, w - PROJ_ROW_INSET, y, row_h, row_step)
	if !folded do for it in items do if int(it.idx) != solo do emit(app, sg, emitted, it, true, x + PROJ_ROW_INSET, w - PROJ_ROW_INSET, &y, row_h, row_step, top_y, scroll)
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
