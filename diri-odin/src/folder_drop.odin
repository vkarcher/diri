package diri

// Dragging a session into a sidebar folder, or out of the one it was placed in. Held over a folder it is
// listed there at once (psec_of_agent), so the rows make room and sidebar_order.odin finds its place among
// them. Letting go keeps it; dragging on, or into the workspace, puts it back.

Folder_Drop :: struct {
	on:   bool,
	si:   int, // the folder it is held over, -1 = out of the one it was placed in
	home: int, // the folder it is in until it is let go, -1 = none
}

@(private = "file") FOLDER_DROP_HOLD :: f32(8)

when ODIN_TEST {
	@(thread_local) g_folder_drop: Folder_Drop // tests run side by side
} else {
	g_folder_drop: Folder_Drop
}

// Where the drag in progress lists session `idx`. held = false when it is not being dragged to a folder or out of one.
folder_drop_of :: proc(app: ^App_State, idx: int) -> (si: int, held: bool) {
	if !g_folder_drop.on || app.sb_drag.kind != .Agent || !sb_drag_lifted(&app.sb_drag) || !sbo_moving(app, idx) do return -1, false
	return g_folder_drop.si, true
}

// A closed session held over the list goes back where it was before it closed (sidebar_drop_settle.odin).
@(private = "file")
folder_drop_takes :: proc(app: ^App_State, idx: int) -> bool {
	return psec_can_hold(app, idx) && !sbg_settled_now(app, idx) && proj_page_host(app, idx) < 0
}

// sbo_drag: follows the lifted row. True when it went in or out of a folder: the sidebar must be laid out again.
folder_drop_follow :: proc(app: ^App_State, sg: ^Sidebar_Geom) -> bool {
	d := &app.sb_drag
	src := d.src_idx
	was, now := g_folder_drop, Folder_Drop{}
	if d.kind == .Agent && sb_drag_lifted(d) && src >= 0 && src < app.agent_count && folder_drop_takes(app, src) && split_hold_reorders(app) {
		g_folder_drop = {}
		home, own := psec_shown_folder(app, src) // where it is without this drag
		g_folder_drop = was
		if was.on do home = was.home // held elsewhere, it is off its parent, whose folder may be its own
		over := -1
		mid := d.cur_y + d.block_h * 0.5
		for b, si in sg.sbg.psec_bg {
			// The rows shift a little as it goes in or out: what it is over then takes more to leave.
			pad: f32 = !was.on ? 0 : si == was.si ? FOLDER_DROP_HOLD : si == was.home ? -FOLDER_DROP_HOLD : 0
			if b.w > 0 && mid >= b.y - pad && mid < b.y + b.h + pad && (over < 0 || (was.on && si == was.si)) do over = si
		}
		if over >= 0 && (over != home || app.sbsel.drag_multi) do now = {true, over, home}
		else if over < 0 && (own || (home >= 0 && proj_is_solo(app, src))) do now = {true, -1, home}
	}
	if now == was do return false
	g_folder_drop = now
	app.sbg.order.n = 0 // its neighbours are others now
	sbg_mark_dirty(app, true)
	return true
}

// sbo_drop: let go in the list. sbo_drop then keeps the order: the one shown, even when nothing had to move for it.
folder_drop_keep :: proc(app: ^App_State) {
	if !g_folder_drop.on do return
	si := g_folder_drop.si
	g_folder_drop = {}
	c := &app.sbg
	if si >= 0 && c.order.n == 0 do for it in c.items[c.psec[si][0]:][:c.psec[si][1]] {
		sbsel_id_set(&c.order.ids[c.order.n], agent_id(&app.agents[it.idx]))
		c.order.n += 1
	}
	for i in 0 ..< app.agent_count do if sbo_moving(app, i) && folder_drop_takes(app, i) && !proj_move(app, i, si) do psec_move_session(app, i, si) // project_rows.odin
}

// sbo_check: the drag went elsewhere, or ended without a drop.
folder_drop_check :: proc(app: ^App_State) {
	if !g_folder_drop.on || (app.sb_drag.kind == .Agent && sb_drag_lifted(&app.sb_drag)) do return
	g_folder_drop = {}
	sbg_mark_dirty(app, true)
}

// sb_settle_target: a session let go in a folded folder lands on its header.
folder_drop_landing :: proc(app: ^App_State, sg: ^Sidebar_Geom, idx: int) -> (r: Rect, ok: bool) {
	si := psec_row_folder(app, idx)
	if si < 0 do return
	return sg.sbg.psec_r[si], sg.sbg.psec_r[si].w > 0
}
