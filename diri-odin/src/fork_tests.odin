#+build darwin
package diri

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:time"

// The fork's features through the real app_frame (headless Metal), on the made-up sessions of
// sidebar_close_tests.odin: a..f in the project "parser", g and h in "website". They say whether an
// upstream merge left the fork whole. DIRI_FORK_PNG=<dir> also writes the frames.


@(private = "file")
fk_clear :: proc() {
	h := runtime.heap_allocator()
	psec_clear(&g_psec)
	delete(g_psec)
	g_psec = {}
	for n in g_prof.names do delete(n, h)
	delete(g_prof.names)
	for l in g_prof.last do delete(l, h)
	for k in g_prof.sessions do delete(k, h)
	delete(g_prof.sessions)
	delete(g_prof.pending, h)
	g_prof, g_prof_swipe, g_prof_notice, g_ccp, g_ccpp, g_ccpn, g_resume = {}, {}, {}, {}, {}, {}, {}
	g_rename = {}
	g_folder_drop = {}
	git_history_reset()
	card_clear(&g_cards)
	g_card_form = {}
	g_proj_rows = false
	diff_pages_reset()
	g_proj_drag = {}
}

// Runs `body` with a scratch HOME, the fixture sessions, and the profiles Pro and Perso (shown).
@(private = "file")
fk_run :: proc(t: ^testing.T, name: string, body: proc(t: ^testing.T)) {
	sync.mutex_lock(&g_dterm_test_mu) // swaps HOME and app-wide state: one at a time
	defer sync.mutex_unlock(&g_dterm_test_mu)
	defer free_all(context.temp_allocator)
	context.allocator = runtime.default_allocator()
	saved := test_home_save()
	defer test_home_restore(saved)
	home := fmt.aprintf("%s/../build/test-homes/%s-%d", #directory, name, os.get_pid())
	wl_remove_tree(home)
	_ = os.make_directory_all(fmt.tprintf("%s/.diri-odin", home))
	defer {wl_remove_tree(home); delete(home)}
	png, has_png := os.lookup_env("DIRI_FORK_PNG", context.allocator)
	g_sc.png = has_png ? png : ""
	defer {
		g_sc.png = ""
		if has_png do delete(png)
	}
	diri_os_wake_owner_only(true)
	os.set_env("HOME", home)
	defer {
		diri_os_wake_owner_only(false)
		fk_clear()
		store_state_destroy(&g_app.client.state)
		g_app.client.state = {}
		g_app.client.has_state = false
		for k in g_app.ui_view.entries do delete(k, runtime.heap_allocator())
		delete(g_app.ui_view.entries)
		g_app.ui_view = {}
		g_app.sb_drag, g_app.ctx_menu, g_app.sidebar_scroll = {}, {}, {}
		for g_app.beh.overlay_count > 0 do behavior_dismiss_top(&g_app.beh)
	}
	if !testing.expect(t, diri_os_headless_init(2.0, 1.0), "Metal headless") do return
	g_sc.quads = diri_os_headless_quad_buf(&g_sc.qcap)
	fk_clear()
	context.allocator = runtime.heap_allocator()
	prof_parse(transmute([]u8)string(`{"version":1,"profiles":["Pro","Perso"],"active":"Perso"}`))
	context.allocator = runtime.default_allocator()
	if !sc_reset(t, home) do return
	body(t)
}

@(private = "file")
fk_press :: proc(x, y: f32, right := false) {
	sc_frame(Event{kind = .Mouse_Move, x = x, y = y})
	if right {
		sc_frame(Event{kind = .Right_Mouse_Down, x = x, y = y})
	} else {
		sc_frame(Event{kind = .Mouse_Down, x = x, y = y, key = Key_Code(1)})
		sc_frame(Event{kind = .Mouse_Up, x = x, y = y})
	}
	sc_settle(12)
}

@(private = "file")
fk_drag :: proc(x, y, dy: f32) {
	sc_frame(Event{kind = .Mouse_Move, x = x, y = y})
	sc_frame(Event{kind = .Mouse_Down, x = x, y = y, key = Key_Code(1)})
	for k in 1 ..= 12 do sc_frame(Event{kind = .Mouse_Move, x = x, y = y + dy * f32(k) / 12})
	sc_settle(4)
	sc_frame(Event{kind = .Mouse_Up, x = x, y = y + dy})
	sc_settle(40)
}

@(private = "file")
fk_profile_row :: proc() -> Rect {
	sg := sc_geom()
	for row in sg.rows[:sg.row_count] do if row.kind == .Profiles do return row.r
	return {}
}

// Clicks the open menu's item for `act` (and `arg`, when given) where it is drawn.
@(private = "file")
fk_pick :: proc(t: ^testing.T, act: Ctx_Action, arg := -9, loc := #caller_location) {
	items: [CTX_MENU_MAX]Ctx_Menu_Item
	n := build_ctx_menu_items(&g_app, &items)
	top, open := behavior_top_overlay(&g_app.beh)
	if !testing.expect(t, open && top.id == ID_CONTEXT_MENU, "a menu is open", loc = loc) do return
	for it, i in items[:n] do if it.action == act && (arg == -9 || it.arg == arg) {
		fk_press(top.bounds.x + 30, top.bounds.y + 6 + f32(i) * 30 + 14)
		return
	}
	testing.expectf(t, false, "no %v (%d) in the menu", act, arg, loc = loc)
}

@(private = "file")
fk_type_name :: proc(name: string) {
	sc_text(name) // the old name starts selected
	sc_key(.Enter)
	sc_settle(12)
}

@(private = "file")
fk_swipe :: proc(dx: f32) {
	sg := sc_geom()
	x, y := sg.list_vp_r.x + 100, sg.list_vp_r.y + sg.list_vp_r.h * 0.6
	sc_frame(Event{kind = .Scroll, x = x, y = y, phase = i32(Scroll_Phase.Began)})
	for _ in 0 ..< 10 do sc_frame(Event{kind = .Scroll, x = x, y = y, dx = dx / 10, phase = i32(Scroll_Phase.Changed)})
	sc_shot(fmt.tprintf("swipe%d", int(dx)))
	sc_frame(Event{kind = .Scroll, x = x, y = y, phase = i32(Scroll_Phase.Ended)})
	sc_settle(60)
}

// Profiles: listing, ⌃ digits, the menu (create, rename, move, delete) and moving a session.
@(test)
test_fork_profiles :: proc(t: ^testing.T) {
	fk_run(t, "fork-profiles", proc(t: ^testing.T) {
		testing.expect_value(t, sc_rows(), "abcdefgh") // what was there before profiles is in the shown one
		sc_shot("profiles")
		sc_key(.Num_1, MOD_CTRL)
		sc_settle(60)
		testing.expect_value(t, g_prof.active, 0)
		testing.expect_value(t, sc_rows(), "")
		testing.expect_value(t, sc_open(), "") // an empty profile shows the home screen
		sc_key(.Num_2, MOD_CTRL)
		sc_settle(60)
		testing.expect_value(t, sc_rows(), "abcdefgh")
		testing.expect_value(t, sc_open(), "a") // the session last open there
		testing.expect_value(t, home_draft_count(&g_app), 0) // no "Untitled" row left by the empty profile
		sc_key(.Num_1, MOD_CTRL)
		sc_settle(60)
		sc_text("keep me")
		sc_key(.Num_2, MOD_CTRL)
		sc_settle(60)
		testing.expect_value(t, home_draft_count(&g_app), 1) // one with words stays
		sc_key(.Num_1, MOD_CTRL)
		sc_settle(60)
		sc_key(.A, MOD_CMD)
		sc_key(.Backspace)
		chipped, _ := composer_paste_text(&g_app, strings.repeat("a long pasted line\n", 2000, context.temp_allocator), false)
		testing.expect(t, chipped && g_app.composer_field.len == 0, "a paste that shows as a chip")
		sc_key(.Num_2, MOD_CTRL)
		sc_settle(60)
		testing.expect_value(t, home_draft_count(&g_app), 1)
		testing.expect_value(t, g_paste_chips.n, 0)
		sc_key(.Num_1, MOD_CTRL)
		sc_settle(60)
		testing.expect_value(t, g_paste_chips.n, 1) // so does one with only a paste
		sc_key(.Num_2, MOD_CTRL)
		sc_settle(60)

		// A session sent to Pro takes the sidebar along when it is the open one, and stays put otherwise.
		x, y := sc_at("s-c")
		fk_press(x, y, right = true)
		sc_shot("session-menu")
		fk_pick(t, .Session_To_Profile, 0)
		testing.expect_value(t, sc_rows(), "abdefgh")
		testing.expect_value(t, g_prof.active, 1)
		select_agent(&g_app, find_agent_idx_by_id(&g_app, "s-c")) // as ⌘K does
		sc_settle(12)
		testing.expect_value(t, g_prof.active, 0)
		testing.expect_value(t, sc_rows(), "c")

		// The row's menu.
		r := fk_profile_row()
		fk_press(r.x + 40, r.y + r.h * 0.5)
		sc_shot("profile-menu")
		fk_pick(t, .New_Profile)
		if !testing.expect(t, len(g_prof.names) == 3 && g_prof.active == 2 && fork_rename_on()) do return // a crash here would keep the lock
		fk_type_name("Client")
		testing.expect_value(t, g_prof.names[2], "Client")
		testing.expect(t, !g_rename.on)
		r = fk_profile_row()
		fk_press(r.x + 40, r.y + r.h * 0.5, right = true)
		fk_pick(t, .Move_Up)
		testing.expect(t, g_prof.names[1] == "Client" && g_prof.active == 1)
		fk_press(r.x + 40, r.y + r.h * 0.5)
		fk_pick(t, .Rename_Profile)
		fk_type_name("Pro") // another profile's name: refused
		testing.expect_value(t, g_prof.names[1], "Client")
		fk_press(r.x + 40, r.y + r.h * 0.5)
		fk_pick(t, .Show_Profile, 2)
		sc_settle(60)
		testing.expect_value(t, sc_rows(), "abdefgh") // Perso moved down with its sessions
		fk_press(r.x + 40, r.y + r.h * 0.5)
		fk_pick(t, .Delete_Profile) // its sessions go to the one before it
		testing.expect(t, len(g_prof.names) == 2 && g_prof.names[g_prof.active] == "Client")
		testing.expect_value(t, sc_rows(), "abdefgh")
	})
}

// A sideways swipe: the neighbour's list comes in past half the sidebar, and goes back short of it.
@(test)
test_fork_profile_swipe :: proc(t: ^testing.T) {
	fk_run(t, "fork-swipe", proc(t: ^testing.T) {
		if sb_swipe_reduce_motion() do return
		fk_swipe(90) // of 260
		testing.expect_value(t, g_prof.active, 1)
		fk_swipe(170)
		testing.expect_value(t, g_prof.active, 0)
		fk_swipe(170) // nothing further that way
		testing.expect_value(t, g_prof.active, 0)
		fk_swipe(-170)
		testing.expect_value(t, g_prof.active, 1)
		testing.expect_value(t, sc_rows(), "abcdefgh")
		testing.expect(t, abs(prof_swipe_offset()) < 0.5, "the list is back in place")
	})
}

// Folders: create, rename, fold, order by hand, tint, move to a profile, remove; projects keep the rest.
@(test)
test_fork_folders :: proc(t: ^testing.T) {
	fk_run(t, "fork-folders", proc(t: ^testing.T) {
		sg := sc_geom()
		h := sg.group_hdr_r[1] // website
		fk_press(h.x + 60, h.y + h.h * 0.5, right = true)
		fk_pick(t, .New_Section)
		if !testing.expect_value(t, len(g_psec), 1) do return
		testing.expect(t, fork_rename_on(), "its name is ready to type")
		fk_type_name("Work")
		testing.expect_value(t, g_psec[0].name, "Work")
		testing.expect_value(t, sc_rows(), "ghabcdef") // folders first
		sg = sc_geom()
		testing.expect(t, !sg.sbg.folder_vis[1] && sg.sbg.quiet_r[1].w == 0, "no project header for what a folder lists")

		// One session of the other project, by hand; its project keeps the rest.
		x, y := sc_at("s-b")
		fk_press(x, y, right = true)
		fk_pick(t, .Move_To_Section, 0)
		testing.expect_value(t, sc_rows(), "bghacdef")

		// Rows trade places within the folder, and the order is kept.
		x, y = sc_at("s-b")
		_, y1 := sc_at("s-h")
		fk_drag(x, y, y1 - y + 6)
		testing.expect_value(t, sc_rows(), "ghbacdef")
		testing.expect(t, slice.equal(g_psec[0].order[:], []string{"s-g", "s-h", "s-b"}))
		testing.expect_value(t, sc_open(), "a") // a drag opens nothing
		// A project's own rows still do, without the folder's.
		x, y = sc_at("s-a")
		_, y1 = sc_at("s-c")
		fk_drag(x, y, y1 - y + 6)
		testing.expect_value(t, sc_rows(), "ghbcadef")
		sc_shot("folders")

		// Folded, it counts what it hides and keeps the open session.
		sg = sc_geom()
		hr := sg.sbg.psec_r[0]
		fk_press(hr.x + 60, hr.y + hr.h * 0.5)
		testing.expect_value(t, sc_rows(), "cadef")
		sg = sc_geom()
		testing.expect_value(t, sg.sbg.psec_n[0], 3)
		sc_shot("folded")

		// Among the rows it keeps, a drag still reorders, past the hidden ones.
		for id in ([]string{"s-h", "s-b"}) do g_app.agents[find_agent_idx_by_id(&g_app, id)].turn = .Working
		sbg_mark_dirty(&g_app, false)
		sc_settle(3)
		testing.expect_value(t, sc_rows(), "hbcadef")
		x, y = sc_at("s-b")
		_, y1 = sc_at("s-h")
		fk_drag(x, y, y1 - y - 6)
		testing.expect_value(t, sc_rows(), "bhcadef")
		for id in ([]string{"s-h", "s-b"}) do g_app.agents[find_agent_idx_by_id(&g_app, id)].turn = .Idle
		sbg_mark_dirty(&g_app, false)
		psec_set_order(&g_app, 0, []string{"s-g", "s-h", "s-b"})
		sc_settle(12)
		fk_press(hr.x + 60, hr.y + hr.h * 0.5)
		testing.expect_value(t, sc_rows(), "ghbcadef")

		// Its menu.
		fk_press(hr.x + 60, hr.y + hr.h * 0.5, right = true)
		swatch :: proc(t: int) -> (x, y: f32) {
			top, _ := behavior_top_overlay(&g_app.beh)
			r := tint_swatch_rect({top.bounds.x + 6, top.bounds.y + 6 + 30, top.bounds.w - 12, 28}, t)
			return r.x + r.w * 0.5, r.y + r.h * 0.5
		}
		// Pointing at a swatch colours the folder; leaving the menu puts its own colour back.
		x, y = swatch(4)
		sc_frame(Event{kind = .Mouse_Move, x = x, y = y})
		testing.expect(t, tint_shown(&g_app, 0) == 4 && g_psec[0].tint == 0, "a preview")
		if len(g_sc.png) > 0 do time.sleep(1200 * time.Millisecond) // the colour's name, in the frame only
		sc_settle(60)
		sc_shot("tint_preview")
		sc_key(.Escape)
		testing.expect_value(t, tint_shown(&g_app, 0), 0)
		for want in ([]int{2, 8, 0, 6}) {
			fk_press(hr.x + 60, hr.y + hr.h * 0.5, right = true)
			x, y = swatch(want)
			fk_press(x, y)
			testing.expect_value(t, g_psec[0].tint, want)
		}
		sc_shot("tint_set")
		// With the keys: down to the swatches, which start on its own colour, then along them.
		fk_press(hr.x + 60, hr.y + hr.h * 0.5, right = true)
		for k in ([]Key_Code{.Down, .Left, .Left}) do sc_key(k)
		sc_shot("tint_keys")
		testing.expect(t, tint_shown(&g_app, 0) == 4 && g_psec[0].tint == 6)
		sc_key(.Enter)
		testing.expect_value(t, g_psec[0].tint, 4)
		fk_press(hr.x + 60, hr.y + hr.h * 0.5, right = true)
		fk_pick(t, .Section_To_Profile, 0)
		testing.expect_value(t, sc_rows(), "cadef")
		sc_key(.Num_1, MOD_CTRL)
		sc_settle(60)
		testing.expect_value(t, sc_rows(), "ghb")
		sg = sc_geom()
		hr = sg.sbg.psec_r[0]
		fk_press(hr.x + 60, hr.y + hr.h * 0.5, right = true)
		fk_pick(t, .Remove_Section)
		testing.expect_value(t, len(g_psec), 0)
		listed := 0
		for a in g_app.agents[:g_app.agent_count] do if !a.archived do listed += 1
		testing.expect_value(t, listed, 8) // nothing closed
	})
}

// A folder made from nothing, from each place that offers it, then filled and emptied by dragging a session
// that has no project. An empty folder stays.
@(test)
test_fork_folder_from_nothing :: proc(t: ^testing.T) {
	fk_run(t, "fork-folder-new", proc(t: ^testing.T) {
		mid :: proc(r: Rect) -> (x, y: f32) {return r.x + r.w * 0.5, r.y + r.h * 0.5}
		alone := find_agent_idx_by_id(&g_app, "s-a")
		g_app.agents[alone].group = -1 // as a terminal opened outside any project
		sbg_mark_dirty(&g_app, false)
		sc_settle(6)
		testing.expect_value(t, sc_rows(), "abcdefgh")

		sg := sc_geom()
		b := sg.sbg.psec_new_r
		testing.expect(t, b.w > 0 && b.x + b.w <= sg.sbg.scope_r.x && !rect_contains(sg.sbg.sched_r, b.x + 1, b.y + 1), "left of the filter")
		fk_press(mid(b))
		if !testing.expect(t, len(g_psec) == 1 && fork_rename_on(), "one press makes it, its name ready to type") do return
		testing.expect_value(t, sc_open(), "a") // and starts no session
		fk_type_name("Clients")
		testing.expect(t, g_psec[0].name == "Clients" && g_psec[0].profile == "Perso")
		sg = sc_geom()
		testing.expect(t, sg.sbg.psec_r[0].w > 0 && sg.sbg.psec_hint[0].w > 0, "listed while empty")
		sc_shot("folder_empty")
		g_app.dark_mode = false
		sc_settle(20)
		sc_shot("folder_empty_light")
		g_app.dark_mode = true

		// The empty space below the list, and ⌘K.
		last := sg.group_end_y[1]
		fk_press(sg.list_vp_r.x + 80, last + 60, right = true)
		sc_shot("folder_space_menu")
		fk_pick(t, .New_Section)
		sc_key(.Escape) // the name proposed is kept
		testing.expect(t, len(g_psec) == 2 && g_psec[1].name == "New folder")
		out: [48]Cmd_Entry
		found := 0
		for e in out[:build_command_entries(&g_app, "new fold", &out)] do if e.kind == .New_Sidebar_Folder do found += 1
		testing.expect_value(t, found, 1)

		// The session without a project goes in by dragging it over the empty folder; the list shows it there at once.
		x, y := sc_at("s-a")
		_, y1 := mid(sc_geom().sbg.psec_hint[0])
		sc_frame(Event{kind = .Mouse_Move, x = x, y = y})
		sc_frame(Event{kind = .Mouse_Down, x = x, y = y, key = Key_Code(1)})
		for k in 1 ..= 12 do sc_frame(Event{kind = .Mouse_Move, x = x, y = y + (y1 - y) * f32(k) / 12})
		sc_settle(6)
		sc_shot("folder_drag")
		sg = sc_geom()
		testing.expect(t, sg.sbg.psec_hint[0].w == 0 && len(g_psec[0].sessions) == 0, "shown there, not kept yet")
		sc_frame(Event{kind = .Mouse_Up, x = x, y = y1})
		sc_settle(40)
		testing.expect(t, slice.equal(g_psec[0].sessions[:], []string{"s-a"}))
		testing.expect_value(t, sc_rows(), "abcdefgh")
		testing.expect(t, !g_folder_drop.on)

		// One of a project goes in too, at the place it is let go.
		x, y = sc_at("s-c")
		_, y1 = sc_at("s-a")
		fk_drag(x, y, y1 - y - 8)
		testing.expect_value(t, sc_rows(), "cabdefgh")
		testing.expect(t, slice.equal(g_psec[0].order[:], []string{"s-c", "s-a"}))
		sc_shot("folder_filled")

		// Out again, below the folders. Its project takes it back; the one without goes above them.
		x, y = sc_at("s-c")
		_, y1 = sc_at("s-e")
		fk_drag(x, y, y1 - y)
		testing.expect(t, slice.equal(g_psec[0].sessions[:], []string{"s-a"}))
		x, y = sc_at("s-a")
		_, y1 = sc_at("s-e")
		fk_drag(x, y, y1 - y)
		testing.expect(t, len(g_psec) == 2 && len(g_psec[0].sessions) == 0, "the empty folder stays")
		testing.expect(t, strings.has_prefix(sc_rows(), "a"), "back where the ones without a project are")

		// Folded, a folder takes it on its header.
		hr := sc_geom().sbg.psec_r[0]
		fk_press(hr.x + 60, hr.y + hr.h * 0.5)
		x, y = sc_at("s-b")
		fk_drag(x, y, hr.y + hr.h * 0.5 - y)
		testing.expect(t, slice.equal(g_psec[0].sessions[:], []string{"s-b"}))
		testing.expect_value(t, sc_geom().sbg.psec_n[0], 1)
		hr = sc_geom().sbg.psec_r[0]
		fk_press(hr.x + 60, hr.y + hr.h * 0.5)

		// Let go in the workspace, nothing moves.
		x, y = sc_at("s-d")
		_, y1 = sc_at("s-b")
		sc_frame(Event{kind = .Mouse_Move, x = x, y = y})
		sc_frame(Event{kind = .Mouse_Down, x = x, y = y, key = Key_Code(1)})
		for k in 1 ..= 8 do sc_frame(Event{kind = .Mouse_Move, x = x, y = y + (y1 - y) * f32(k) / 8})
		testing.expect(t, g_folder_drop.on)
		for k in 1 ..= 8 do sc_frame(Event{kind = .Mouse_Move, x = x + 60 * f32(k), y = y1})
		testing.expect(t, !g_folder_drop.on)
		for k in 1 ..= 8 do sc_frame(Event{kind = .Mouse_Move, x = x + 480, y = y1 - 200 * f32(k)}) // off the window
		sc_frame(Event{kind = .Mouse_Up, x = x + 480, y = y1 - 1600})
		sc_settle(40)
		testing.expect(t, slice.equal(g_psec[0].sessions[:], []string{"s-b"}))

		// Its place is kept where the list shows it, even when it was already the place it would have; and a
		// folded folder keeps the order of the rows it hides.
		psec_move_session(&g_app, find_agent_idx_by_id(&g_app, "s-b"), -1)
		psec_move(&g_app, 0, 0) // b to f, by their project
		sc_settle(12)
		x, y = sc_at("s-g")
		_, y1 = sc_at("s-f")
		fk_drag(x, y, y1 - y + 12)
		testing.expect(t, slice.equal(g_psec[0].sessions[:], []string{"s-g"}))
		testing.expect_value(t, sc_rows(), "abcdefgh")
		psec_move_session(&g_app, find_agent_idx_by_id(&g_app, "s-g"), -1)
		psec_move(&g_app, 0, -1)
		psec_move(&g_app, 1, 0) // g and h
		psec_move_session(&g_app, find_agent_idx_by_id(&g_app, "s-d"), 0)
		psec_set_order(&g_app, 0, []string{"s-h", "s-g", "s-d"})
		psec_toggle(&g_app, 0)
		sc_settle(12)
		x, y = sc_at("s-c")
		fk_drag(x, y, hr.y + hr.h * 0.5 - y)
		psec_toggle(&g_app, 0)
		sc_settle(12)
		in_order := 0
		for id in g_psec[0].order do if (id == "s-h" && in_order == 0) || (id == "s-g" && in_order == 1) || (id == "s-d" && in_order == 2) do in_order += 1
		testing.expect_value(t, in_order, 3)
		for id in ([]string{"s-c", "s-d"}) do psec_move_session(&g_app, find_agent_idx_by_id(&g_app, id), -1)
		psec_move(&g_app, 1, -1)
		sc_settle(12)

		// A drag that ended on Closed has cleared sb_drag, whose row is then the first session: it isn't held.
		g_folder_drop = {on = true, si = 0, home = -1}
		at0, held0 := folder_drop_of(&g_app, 0)
		testing.expect(t, at0 == -1 && !held0, "no drag, nothing held")
		g_folder_drop = {}

		// The Search and New rows have no menu.
		for row in sg.rows[:sg.row_count] do if row.kind == .Search || row.kind == .New_Chat {
			fk_press(row.r.x + 40, row.r.y + row.r.h * 0.5, right = true)
			testing.expect_value(t, g_app.beh.overlay_count, 0)
		}

		// Its menu: folders trade places, and a session without a project gets a folder of its own.
		hr = sc_geom().sbg.psec_r[0]
		fk_press(hr.x + 60, hr.y + hr.h * 0.5, right = true)
		sc_shot("folder_menu")
		fk_pick(t, .Move_Down)
		testing.expect(t, g_psec[0].name == "New folder" && g_psec[1].name == "Clients")
		x, y = sc_at("s-a")
		fk_press(x, y, right = true)
		sc_shot("session_menu_folders")
		fk_pick(t, .New_Section)
		fk_type_name("Tools")
		testing.expect(t, len(g_psec) == 3 && g_psec[2].name == "Tools" && slice.equal(g_psec[2].sessions[:], []string{"s-a"}))

		// A terminal opened from a folder's menu is in that folder.
		hr = sc_geom().sbg.psec_r[0]
		rows := g_app.agent_count
		fk_press(hr.x + 60, hr.y + hr.h * 0.5, right = true)
		fk_pick(t, .New_Terminal)
		if !testing.expect_value(t, g_app.agent_count, rows + 1) do return
		idx := g_app.active_agent
		defer close_session_at(&g_app, idx, false)
		testing.expect(t, row_kind(&g_app.agents[idx]) == .Terminal && slice.equal(g_psec[0].sessions[:], []string{agent_id(&g_app.agents[idx])}))
	})
}

// What upstream does with a project's rows, a folder's rows get too: closing lands on the next one, and a
// split is listed where its leading session is.
@(test)
test_fork_folder_close_and_split :: proc(t: ^testing.T) {
	fk_run(t, "fork-close-split", proc(t: ^testing.T) {
		add :: proc(ids: ..string) {
			context.allocator = runtime.heap_allocator()
			append(&g_psec, Proj_Section{name = strings.clone("Work"), profile = strings.clone("Perso")})
			for id in ids do append(&g_psec[0].sessions, strings.clone(id))
			sbg_mark_dirty(&g_app, false)
			sc_settle(6)
		}
		add("s-b", "s-e")
		testing.expect_value(t, sc_rows(), "beacdfgh")
		sc_click("s-b")
		g_app.sbc.hist_n = 0 // nothing else was looked at
		sc_key(.W, MOD_CMD)
		testing.expect_value(t, sc_open(), "e")
		sc_key(.Z, MOD_CMD)
		sc_settle(12)

		sc_click("s-b")
		_ = split_put(&g_app, find_agent_idx_by_id(&g_app, "s-c"), find_agent_idx_by_id(&g_app, "s-b"), .Right)
		g_app.agents[find_agent_idx_by_id(&g_app, "s-c")].pinned = true
		sbg_mark_dirty(&g_app, false)
		sc_settle(12)
		sg := sc_geom()
		b, ok := sidebar_find_agent_rect(&sg, find_agent_idx_by_id(&g_app, "s-b"))
		testing.expect(t, ok && b.y > sg.sbg.psec_r[0].y && b.y < sg.group_hdr_r[0].y, "the split stays in the folder, though its other pane is pinned")
	})
}

// Projects trade places by dragging their name, next to a folder that lists another project.
@(test)
test_fork_project_drag_beside_folders :: proc(t: ^testing.T) {
	fk_run(t, "fork-project-drag", proc(t: ^testing.T) {
		context.allocator = runtime.heap_allocator()
		append(&g_psec, Proj_Section{name = strings.clone("Empty"), profile = strings.clone("Perso")})
		append(&g_psec[0].sessions, strings.clone("s-d"))
		sbg_mark_dirty(&g_app, false)
		sc_settle(12)
		testing.expect_value(t, sc_rows(), "dabcefgh")
		sg := sc_geom()
		h := sg.group_hdr_r[1]
		fk_drag(h.x + 60, h.y + h.h * 0.5, sg.group_hdr_r[0].y - h.y - 10)
		testing.expect_value(t, sc_rows(), "dghabcef")
		sg = sc_geom()
		fk_drag(h.x + 60, sg.group_hdr_r[0].y + h.h * 0.5, 260)
		testing.expect_value(t, sc_rows(), "dabcefgh")

		// With a project in the folder, its hidden slot doesn't stop the others.
		append(&g_psec[0].paths, strings.clone(psec_group_key(&g_app, 0)))
		sbg_mark_dirty(&g_app, false)
		sc_settle(12)
		testing.expect_value(t, sc_rows(), "dabcefgh")
		items: [CTX_MENU_MAX]Ctx_Menu_Item
		g_app.ctx_menu = {target_kind = .Group, target_idx = 1}
		n := build_ctx_menu_items(&g_app, &items)
		for it in items[:n] do testing.expect(t, it.action != .Move_Up && it.action != .Move_Down, "no project to trade with")
		g_app.ctx_menu = {}
		sg = sc_geom()
		h = sg.group_hdr_r[1]
		fk_drag(h.x + 60, h.y + h.h * 0.5, -80)
		testing.expect_value(t, sc_rows(), "dabcefgh")
	})
}

// The Claude account in the footer: beside the usage and the gear, never over them, with its menu above.
@(test)
test_fork_claude_account :: proc(t: ^testing.T) {
	fk_run(t, "fork-account", proc(t: ^testing.T) {
		sg := sc_geom()
		testing.expect(t, sg.account_r.w == 0, "nothing without ccp")
		for n, i in ([]string{"front", "back"}) do g_ccp.name_len[i] = copy(g_ccp.names[i][:], n)
		g_ccp.count = 2
		g_ccp.active_len = copy(g_ccp.active[:], "front")
		sc_settle(6)
		sg = sc_geom()
		a, u, s := sg.account_r, sg.usage_r, sg.settings_r
		testing.expect(t, a.w > 20 && u.x + u.w <= a.x && a.x + a.w <= s.x, "left to right: usage, account, gear")
		saved := g_un
		g_un.vis, g_un.phase = spring_init(1), .Small // "Update ready" beside it
		sg = sc_geom()
		testing.expect(t, sg.update_r.w > 0 && abs(sg.account_r.w - a.w) < 0.5, "the name keeps its room")
		testing.expect(t, sg.account_r.x + sg.account_r.w <= sg.update_r.x && sg.usage_r.x + sg.usage_r.w <= sg.account_r.x)
		testing.expect(t, sg.usage_r.x + g_un.usage_w - g_un.entry_w <= sg.account_r.x, "the usage summary knows how little is left")
		g_un = saved
		fk_press(a.x + a.w * 0.5, a.y + a.h * 0.5)
		sc_shot("account-menu")
		items: [CTX_MENU_MAX]Ctx_Menu_Item
		n := build_ctx_menu_items(&g_app, &items)
		testing.expect(t, n == 2 && items[0].label == "back" && items[0].action == .Use_Account && items[1].action == .Manage_Accounts)
		top, open := behavior_top_overlay(&g_app.beh)
		testing.expect(t, open && top.bounds.y + top.bounds.h <= a.y, "above the footer")
		sc_key(.Escape)

		// ⌘K with a conversation id offers to resume it.
		out: [48]Cmd_Entry
		found := 0
		for e in out[:build_command_entries(&g_app, "0b2c4d6e-8f01-4a23-b456-789abcdef012", &out)] do if e.kind == .Resume_Conversation do found += 1
		testing.expect_value(t, found, 1)
	})
}

// A conversation id in the home's box resumes that conversation, in the folder it started in. The shell
// finds a `claude` that only writes down where and how it was started.
@(test)
test_fork_resume_by_id :: proc(t: ^testing.T) {
	ID :: "0b2c4d6e-8f01-4a23-b456-789abcdef012"
	for good in ([]string{ID, "  " + ID + "\n", "claude --resume " + ID, "claude --model opus -r " + ID, "claude --resume " + ID + " --model opus", "codex resume " + ID}) {
		id, _ := resume_parse(good)
		testing.expect_value(t, id, ID)
	}
	for bad in ([]string{"", "fix the login", "why does " + ID, "claude " + ID, ID + " please", "rm --resume " + ID, "claude \x1b --resume " + ID, ID[1:]}) {
		id, _ := resume_parse(bad)
		testing.expect_value(t, id, "")
	}
	_, alone := resume_parse(ID)
	testing.expect_value(t, alone, "")
	_, wrapped := resume_parse("claude --name \"a  b\"\n--resume " + ID + "\n")
	testing.expect_value(t, wrapped, "claude --name \"a  b\" --resume " + ID)
	fk_run(t, "fork-resume", proc(t: ^testing.T) {
		home := os.get_env("HOME", context.temp_allocator)
		shell := os.get_env("SHELL", context.allocator) // frames empty the temp allocator
		os.set_env("SHELL", "/bin/bash")
		defer {os.set_env("SHELL", shell); delete(shell)}
		g_dup_claude_home, g_dup_codex_home = fmt.aprintf("%s/.claude", home), fmt.aprintf("%s/.codex", home)
		defer {
			delete(g_dup_claude_home)
			delete(g_dup_codex_home)
			g_dup_claude_home, g_dup_codex_home = "", ""
		}
		folder := fmt.tprintf("%s/parser", home)
		filed := fmt.tprintf("%s/projects/%s", g_dup_claude_home, dup_claude_project_dir(folder))
		log := fmt.aprintf("%s/started", home)
		defer delete(log)
		_ = os.make_directory_all(folder)
		_ = os.make_directory_all(filed)
		_ = os.write_entire_file(fmt.tprintf("%s/%s.jsonl", filed, ID), transmute([]u8)fmt.tprintf("{{\"type\":\"user\",\"cwd\":\"%s/src\",\"sessionId\":\"%s\",\"message\":{{\"role\":\"user\",\"content\":\"why is it slow\"}}}}\n", folder, ID))
		_ = os.write_entire_file(fmt.tprintf("%s/.bash_profile", home), transmute([]u8)fmt.tprintf("claude() {{ echo \"$PWD $*\" > '%s'; }}\n", log))

		start_new_chat_home(&g_app)
		sc_settle(12)
		rows := g_app.agent_count
		chip :: proc() -> Launchpad_Chip {return compute_launchpad_geom(&g_app, 300, 600, 200, 300).row1[0]}
		testing.expect(t, chip().item.id != "fork:resume", "the agents, as long as there is no id")

		// One that is not here says so, and sends nothing.
		sc_text("1b2c4d6e-8f01-4a23-b456-789abcdef012")
		sc_shot("resume-none")
		testing.expect(t, strings.has_prefix(chip().item.label, "No conversation"))
		sc_key(.Enter)
		testing.expect(t, g_app.agent_count == rows && g_app.composer_field.len == 36, "it stays in the box")

		sc_key(.A, MOD_CMD)
		pasted, _ := composer_paste_text(&g_app, "claude --dangerously-skip-permissions --resume " + ID, false)
		testing.expect(t, !pasted, "text, not a chip")
		sc_settle(3)
		sc_shot("resume")
		testing.expect_value(t, chip().item.label, "Resume in parser")
		testing.expect_value(t, compute_launchpad_geom(&g_app, 300, 600, 200, 300).row1_count, 2)
		sc_key(.Enter)
		testing.expect_value(t, g_app.agent_count, rows + 1)
		if g_app.agent_count != rows + 1 do return
		idx := g_app.active_agent
		defer close_session_at(&g_app, idx, false)
		testing.expect(t, row_kind(&g_app.agents[idx]) == .Terminal && g_app.agents[idx].group == 0, "a terminal, in its project")
		started := ""
		for _ in 0 ..< 200 {
			sc_frame()
			if b, err := os.read_entire_file_from_path(log, context.temp_allocator); err == nil && len(b) > 0 {
				started = strings.trim_space(string(b))
				break
			}
			time.sleep(20 * time.Millisecond)
		}
		testing.expect(t, strings.has_suffix(started, "/parser --dangerously-skip-permissions --resume " + ID), started)

		start_new_chat_home(&g_app)
		sc_settle(12)
		testing.expect_value(t, g_app.composer_field.len, 0) // the id does not come back as a draft

		// Option-Enter: the daemon is asked for a chat with the conversation's messages. Without it, the id stays.
		sc_text(ID)
		sc_key(.Enter, MOD_ALT)
		testing.expect_value(t, field_str(&g_app.composer_field), ID)
		sv: [2]posix.FD
		if !testing.expect(t, posix.socketpair(.UNIX, .STREAM, .IP, &sv) == .OK) do return
		defer {posix.close(sv[0]); posix.close(sv[1])}
		_ = posix.fcntl(sv[0], .SETFL, posix.O_Flags{.NONBLOCK}) // read on each frame
		saved_client := g_app.client.fd
		g_app.client.fd = i32(sv[0])
		defer {g_app.client.fd = saved_client; g_search.pending_open_len = 0}
		sc_key(.Enter, MOD_ALT)
		testing.expect_value(t, g_app.composer_field.len, 0)
		for _ in 0 ..< 200 do if len(g_search.resume_gname) == 0 do time.sleep(10 * time.Millisecond)
		if !testing.expect(t, g_search.resume_in_flight && len(g_search.resume_gname) > 0, "its transcript is read") do return
		search_bg_resume_done(nil) // no main queue in the tests
		buf: [16 * 1024]u8
		n := posix.read(sv[1], &buf[0], len(buf))
		line := string(buf[:max(0, n)])
		asked := strings.contains(line, "resume_session") && strings.contains(line, ID) && strings.contains(line, "/parser\"") && strings.contains(line, "why is it slow")
		testing.expect(t, asked, line)
	})
}

// A conversation goes from its terminal to a chat and back, in its place, and never while it works.
@(test)
test_fork_session_swap :: proc(t: ^testing.T) {
	fk_run(t, "fork-swap", proc(t: ^testing.T) {
		ID :: "5a1c6d3e-0b7f-4c28-a94d-3e2f1a0b9c8d"
		// Perl, since a shell script would count as the shell.
		FAKE :: `#!/usr/bin/perl
open F, ">", "HOME/started"; print F "@ARGV"; close F;
sub say { open S, ">", "HOME/.claude-profiles/front/sessions/$$.json"; print S qq({"pid":$$,"sessionId":"ID","startedAt":@{[time*1000]},"status":"$_[0]"}); close S }
$SIG{TERM} = sub { exit 0 }; $SIG{USR1} = sub { say("idle") };
say("busy"); sleep 1 while 1;
`
		home := os.get_env("HOME", context.allocator)
		shell := os.get_env("SHELL", context.allocator)
		os.set_env("SHELL", "/bin/bash")
		defer {os.set_env("SHELL", shell); delete(shell); delete(home)}
		g_dup_claude_home, g_dup_codex_home = fmt.aprintf("%s/.claude", home), fmt.aprintf("%s/.codex", home)
		defer {
			delete(g_dup_claude_home)
			delete(g_dup_codex_home)
			g_dup_claude_home, g_dup_codex_home = "", ""
		}
		folder := fmt.tprintf("%s/parser", home)
		filed := fmt.tprintf("%s/projects/%s", g_dup_claude_home, dup_claude_project_dir(folder))
		sessions := fmt.tprintf("%s/.claude-profiles/front/sessions", home)
		for d in ([]string{folder, filed, sessions, fmt.tprintf("%s/bin", home)}) do _ = os.make_directory_all(d)
		_ = os.write_entire_file(fmt.tprintf("%s/%s.jsonl", filed, ID), transmute([]u8)fmt.tprintf("{{\"type\":\"user\",\"cwd\":\"%s\",\"sessionId\":\"%s\",\"message\":{{\"role\":\"user\",\"content\":\"why is it slow\"}}}}\n", folder, ID))
		// A stand-in for Claude: it keeps its session file, and quits when asked to.
		fake := fmt.tprintf("%s/bin/claude", home)
		script, _ := strings.replace_all(FAKE, "HOME", home, context.temp_allocator)
		script, _ = strings.replace_all(script, "ID", ID, context.temp_allocator)
		_ = os.write_entire_file(fake, transmute([]u8)script)
		_ = posix.chmod(strings.clone_to_cstring(fake, context.temp_allocator), {.IRUSR, .IWUSR, .IXUSR})
		_ = os.write_entire_file(fmt.tprintf("%s/.bash_profile", home), transmute([]u8)fmt.tprintf("PATH='%s/bin':$PATH\n", home))

		sv: [2]posix.FD
		if !testing.expect(t, posix.socketpair(.UNIX, .STREAM, .IP, &sv) == .OK) do return
		defer {posix.close(sv[0]); posix.close(sv[1])}
		for fd in sv do _ = posix.fcntl(fd, .SETFL, posix.O_Flags{.NONBLOCK})
		saved_client := g_app.client.fd
		defer g_app.client.fd = saved_client
		heard :: proc(fd: posix.FD) -> string {
			buf := make([]u8, 32 * 1024, context.temp_allocator)
			return string(buf[:max(0, posix.read(fd, &buf[0], len(buf)))])
		}

		// Started by hand in a shell, in a folder of the sidebar, beside another session.
		start_new_chat_home(&g_app)
		sc_settle(12)
		_, _ = composer_paste_text(&g_app, "claude --dangerously-skip-permissions --resume " + ID, false)
		sc_key(.Enter)
		term := strings.clone(agent_id(&g_app.agents[g_app.active_agent]))
		defer delete(term)
		c: Swap_Conv
		for _ in 0 ..< 250 {
			sc_frame()
			if c = swap_conversation(&g_app, g_app.active_agent); c.pid > 0 && c.id == ID && c.busy do break
			time.sleep(20 * time.Millisecond)
		}
		if !testing.expectf(t, c.id == ID && c.pid > 0 && c.busy && c.full, "%v", c) do return
		pid := c.pid
		defer _ = posix.kill(posix.pid_t(pid), .SIGKILL)
		append(&g_psec, Proj_Section{name = strings.clone("Client", runtime.heap_allocator()), profile = strings.clone("Perso", runtime.heap_allocator())})
		g_psec[0].sessions.allocator = runtime.heap_allocator()
		psec_move_session(&g_app, find_agent_idx_by_id(&g_app, term), 0)
		_ = split_put(&g_app, find_agent_idx_by_id(&g_app, term), find_agent_idx_by_id(&g_app, "s-b"), .Right)

		item :: proc(id: string) -> (label: string) {
			items: [CTX_MENU_MAX]Ctx_Menu_Item
			g_app.ctx_menu = {target_kind = .Agent, target_idx = find_agent_idx_by_id(&g_app, id)}
			n := build_ctx_menu_items(&g_app, &items)
			for it in items[:n] do if it.action == .Swap_Session do label = it.label
			return
		}
		testing.expect_value(t, item(term), "") // the service is away
		g_app.client.fd = i32(sv[0])
		testing.expect_value(t, item("s-c"), "") // a chat that has not reached Claude yet
		testing.expect_value(t, item(term), "Open as a chat")

		// It works: nothing is stopped.
		execute_ctx_action(&g_app, .Swap_Session)
		testing.expect(t, !g_swap.running && strings.has_prefix(g_keys.notice, "Still working"), g_keys.notice)
		testing.expect(t, posix.kill(posix.pid_t(pid), posix.Signal(0)) == .OK, "Claude still runs")

		// Nor is it started a second time: a chat's turn is refused, and its id shows the terminal.
		testing.expect(t, ccp_terminal_holds(ID))
		rows := g_app.agent_count
		start_new_chat_home(&g_app)
		sc_settle(12)
		sc_text(ID)
		sc_key(.Enter)
		testing.expect(t, g_app.agent_count == rows && g_app.active_agent == find_agent_idx_by_id(&g_app, term), "the terminal that runs it")

		_ = posix.kill(posix.pid_t(pid), .SIGUSR1)
		for _ in 0 ..< 200 {
			if c = swap_conversation(&g_app, find_agent_idx_by_id(&g_app, term)); !c.busy do break
			sc_frame()
			time.sleep(10 * time.Millisecond)
		}
		testing.expect(t, !c.busy, "idle")
		_ = item(term)
		sc_shot("swap-menu")
		_ = heard(sv[1])
		execute_ctx_action(&g_app, .Swap_Session)
		if !testing.expect(t, g_swap.running, g_keys.notice) do return
		for _ in 0 ..< 300 do if len(g_swap.msgs) == 0 do time.sleep(10 * time.Millisecond)
		if !testing.expect(t, g_swap.ended && len(g_swap.msgs) > 0, "Claude has quit and the transcript is read") do return
		swap_done(nil) // no main queue in the tests
		line := heard(sv[1])
		chat := strings.clone(g_swap.tid)
		defer delete(chat)
		testing.expect(t, strings.contains(line, "resume_session") && strings.contains(line, "why is it slow") && strings.contains(line, chat), line)
		testing.expect(t, strings.contains(line, `"mode":"full"`), "it keeps its access")
		testing.expect(t, !ccp_terminal_holds(ID), "a chat may go on with it")
		sc_frame()
		testing.expect(t, find_agent_idx_by_id(&g_app, term) >= 0, "the terminal stays until the chat is there")

		inject_at(&g_app.client.state.threads, 0, Store_Thread{id = strings.clone(chat), title = strings.clone("Slow parser"), claude_sid = strings.clone(ID), cwd = strings.clone(folder), model_id = strings.clone("claude-opus-5-5"), last_provider = .Claude, perm_mode = .Full})
		sync_app_from_daemon(&g_app)
		sc_settle(12)
		at := find_agent_idx_by_id(&g_app, chat)
		if !testing.expect(t, at >= 0, "the chat is listed") do return
		testing.expect(t, g_app.active_agent == at && find_agent_idx_by_id(&g_app, term) < 0 && !g_swap.running, "it took the terminal's place")
		si, _ := find_split_for_agent(&g_app, at)
		testing.expect(t, si >= 0 && si == split_active_index(&g_app), "in its pane")
		f, own := psec_of_agent(&g_app, at)
		testing.expect(t, f == 0 && own, "in its folder")
		sc_shot("swap-chat")

		// And back.
		_ = os.remove(fmt.tprintf("%s/started", home))
		sc_text("not sent yet")
		testing.expect_value(t, item(chat), "Open in a terminal")
		execute_ctx_action(&g_app, .Swap_Session)
		testing.expect(t, find_agent_idx_by_id(&g_app, chat) >= 0 && strings.has_prefix(g_keys.notice, "Send or clear"), g_keys.notice)
		testing.expect_value(t, field_str(&g_app.composer_field), "not sent yet")
		sc_key(.A, MOD_CMD)
		sc_key(.Backspace)
		_ = heard(sv[1])
		testing.expect_value(t, item(chat), "Open in a terminal")
		execute_ctx_action(&g_app, .Swap_Session)
		line = heard(sv[1])
		testing.expect(t, strings.contains(line, "delete_thread") && strings.contains(line, chat), line)
		at = g_app.active_agent
		if !testing.expect(t, at >= 0 && row_kind(&g_app.agents[at]) == .Terminal && find_agent_idx_by_id(&g_app, chat) < 0, "a terminal again") do return
		defer close_session_at(&g_app, g_app.active_agent, false)
		f, own = psec_of_agent(&g_app, at)
		si, _ = find_split_for_agent(&g_app, at)
		testing.expect(t, f == 0 && own && si >= 0, "folder and pane")
		started := ""
		for _ in 0 ..< 250 {
			sc_frame()
			if b, err := os.read_entire_file_from_path(fmt.tprintf("%s/started", home), context.temp_allocator); err == nil && len(b) > 0 {
				started = strings.trim_space(string(b))
				break
			}
			time.sleep(20 * time.Millisecond)
		}
		testing.expect_value(t, started, "--dangerously-skip-permissions --resume " + ID)
		sc_shot("swap-terminal")
	})
}

// A terminal's Claude quits and comes back on its conversation in the same shell, with its options.
@(test)
test_fork_session_restart :: proc(t: ^testing.T) {
	fk_run(t, "fork-restart", proc(t: ^testing.T) {
		ID :: "7c2e9a14-3d5b-4f60-8b1a-9e0d2c4f6a78"
		// Perl, since a shell script would count as the shell.
		FAKE :: `#!/usr/bin/perl
open F, ">>", "HOME/started"; print F "@ARGV\n"; close F;
sub say { open S, ">", "HOME/.claude-profiles/front/sessions/$$.json"; print S qq({"pid":$$,"sessionId":"ID","startedAt":@{[time*1000]},"status":"$_[0]"}); close S }
$SIG{TERM} = sub { exit 0 }; $SIG{USR1} = sub { say("busy") };
say("idle"); sleep 1 while 1;
`
		home := os.get_env("HOME", context.allocator)
		shell := os.get_env("SHELL", context.allocator)
		os.set_env("SHELL", "/bin/bash")
		defer {os.set_env("SHELL", shell); delete(shell); delete(home)}
		g_dup_claude_home = fmt.aprintf("%s/.claude", home)
		defer {delete(g_dup_claude_home); g_dup_claude_home = ""}
		folder := fmt.tprintf("%s/parser", home)
		filed := fmt.tprintf("%s/projects/%s", g_dup_claude_home, dup_claude_project_dir(folder))
		for d in ([]string{folder, filed, fmt.tprintf("%s/.claude-profiles/front/sessions", home), fmt.tprintf("%s/bin", home)}) do _ = os.make_directory_all(d)
		_ = os.write_entire_file(fmt.tprintf("%s/%s.jsonl", filed, ID), transmute([]u8)fmt.tprintf("{{\"type\":\"user\",\"cwd\":\"%s\",\"sessionId\":\"%s\",\"message\":{{\"role\":\"user\",\"content\":\"why is it slow\"}}}}\n", folder, ID))
		fake := fmt.tprintf("%s/bin/claude", home)
		script, _ := strings.replace_all(FAKE, "HOME", home, context.temp_allocator)
		script, _ = strings.replace_all(script, "ID", ID, context.temp_allocator)
		_ = os.write_entire_file(fake, transmute([]u8)script)
		_ = posix.chmod(strings.clone_to_cstring(fake, context.temp_allocator), {.IRUSR, .IWUSR, .IXUSR})
		_ = os.write_entire_file(fmt.tprintf("%s/.bash_profile", home), transmute([]u8)fmt.tprintf("PATH='%s/bin':$PATH\n", home))

		// Waits for a Claude other than `old`, at rest, in the active terminal.
		running :: proc(old: i32) -> (c: Swap_Conv) {
			for _ in 0 ..< 300 {
				sc_frame()
				if c = swap_conversation(&g_app, g_app.active_agent); c.pid > 0 && c.pid != old && c.id == ID && !c.busy do return
				time.sleep(20 * time.Millisecond)
			}
			return {}
		}
		item :: proc() -> (it: Ctx_Menu_Item) {
			items: [CTX_MENU_MAX]Ctx_Menu_Item
			g_app.ctx_menu = {target_kind = .Agent, target_idx = g_app.active_agent}
			n := build_ctx_menu_items(&g_app, &items)
			for i in items[:n] do if i.action == .Restart_Session do it = i
			return
		}

		start_new_chat_home(&g_app)
		sc_settle(12)
		_, _ = composer_paste_text(&g_app, "claude --dangerously-skip-permissions --model opus --resume " + ID, false)
		sc_key(.Enter)
		first := running(0)
		if !testing.expect(t, first.pid > 0, "started") do return
		defer close_session_at(&g_app, g_app.active_agent, false)
		row, rows := strings.clone(agent_id(&g_app.agents[g_app.active_agent])), g_app.agent_count
		defer delete(row)

		testing.expect_value(t, item().label, "Restart conversation")
		sc_shot("restart-menu")
		execute_ctx_action(&g_app, .Restart_Session)
		testing.expect_value(t, item().label, "") // under way
		second := running(first.pid)
		if !testing.expect(t, second.pid > 0, "back") do return
		testing.expect(t, posix.kill(posix.pid_t(first.pid), posix.Signal(0)) != .OK, "the first one has quit")
		testing.expect(t, g_app.agent_count == rows && agent_id(&g_app.agents[g_app.active_agent]) == row, "in the same session")

		// At work: only the item that says so stops it.
		_ = posix.kill(posix.pid_t(second.pid), .SIGUSR1)
		for _ in 0 ..< 200 {
			if swap_conversation(&g_app, g_app.active_agent).busy do break
			time.sleep(10 * time.Millisecond)
		}
		restart_session(&g_app, g_app.active_agent, false)
		testing.expect(t, strings.has_prefix(g_keys.notice, "Still working"), g_keys.notice)
		testing.expect(t, posix.kill(posix.pid_t(second.pid), posix.Signal(0)) == .OK, "still runs")
		it := item()
		testing.expect(t, it.label == "Stop and restart" && it.destructive, it.label)
		execute_ctx_action(&g_app, .Restart_Session, it.arg)
		testing.expect(t, running(second.pid).pid > 0, "back again")

		// Run by a script that goes on: it does not get the command.
		third := swap_conversation(&g_app, g_app.active_agent)
		_ = posix.kill(posix.pid_t(third.pid), .SIGTERM)
		ts := row_term(&g_app, &g_app.agents[g_app.active_agent])
		for _ in 0 ..< 200 {
			sc_frame()
			if ts.tn.prog.at_shell do break
			time.sleep(20 * time.Millisecond)
		}
		_ = os.write_entire_file(fmt.tprintf("%s/deploy.sh", home), transmute([]u8)string("claude --verbose\nread answer\necho \"$answer\" > answered\nsleep 60\n"))
		term_write_str(ts, fmt.tprintf("cd %s && bash deploy.sh\r", home))
		fourth := running(third.pid)
		if !testing.expect(t, fourth.pid > 0, "under a script") do return
		restart_session(&g_app, g_app.active_agent, false)
		for _ in 0 ..< 60 {
			sc_frame()
			time.sleep(20 * time.Millisecond)
		}
		testing.expect(t, posix.kill(posix.pid_t(fourth.pid), posix.Signal(0)) != .OK, "it has quit")
		testing.expect(t, !os.exists(fmt.tprintf("%s/answered", home)), "nothing typed into the script")
		held := make([]u8, 256 * 1024, context.temp_allocator)
		n := diri_os_clipboard_get(raw_data(held), i32(len(held)))
		g_app.elapsed_sec += 20
		restart_tick(&g_app)
		diri_os_clipboard_set(raw_data(held), n)
		testing.expect(t, strings.has_prefix(g_keys.notice, "The terminal is not at its prompt"), g_keys.notice)

		b, _ := os.read_entire_file_from_path(fmt.tprintf("%s/started", home), context.temp_allocator)
		LINE :: "--dangerously-skip-permissions --model opus --resume " + ID + "\n"
		testing.expect_value(t, string(b), LINE + LINE + LINE + "--verbose\n")
	})
}

// The service does not go on with a conversation that is open in a terminal, and ⌘Z skips a swapped chat.
@(test)
test_fork_chat_yields_to_terminal :: proc(t: ^testing.T) {
	fk_run(t, "fork-yield", proc(t: ^testing.T) {
		ID :: "7e2d9b14-3c5a-4f60-8b7e-1d0c9a8f6e5b"
		dir := fmt.tprintf("%s/.claude-profiles/front/sessions", os.get_env("HOME", context.temp_allocator))
		_ = os.make_directory_all(dir)
		me := i32(os.get_pid())
		file := fmt.tprintf("%s/%d.json", dir, me)
		say :: proc(file: string, pid: i32, at: i64, entry: string) {
			_ = os.write_entire_file(file, transmute([]u8)fmt.tprintf("{{\"pid\":%d,\"sessionId\":\"%s\",\"startedAt\":%d,\"entrypoint\":\"%s\"}}", pid, ID, at, entry))
		}
		start := diri_proc_start_us(me) / 1000
		say(file, me, start - 3_600_000, "cli")
		testing.expect(t, !ccp_terminal_holds(ID), "left by an earlier process with this number")
		say(file, me, start, "sdk-cli")
		testing.expect(t, !ccp_terminal_holds(ID), "a chat's own turn")
		say(file, me, start, "cli")

		d := Daemon{state_path = fmt.aprintf("%s/state.json", dir)}
		defer {
			for &u in d.closed_undo do store_thread_destroy(&u.thread)
			delete(d.closed_undo)
			delete(d.jobs)
			store_state_destroy(&d.state)
			delete(d.state_path)
		}
		append(&d.state.threads, Store_Thread{id = strings.clone("t-held"), title = strings.clone("Held"), named = true, model_id = strings.clone("claude-opus-5-5"), last_provider = .Claude, claude_sid = strings.clone(ID), cwd = strings.clone(dir), group_idx = -1})
		daemon_launch_thread_turn(&d, 0, model_spec_by_id("claude-opus-5-5"), "go on", dir, nil, false)
		th := &d.state.threads[0]
		testing.expect_value(t, len(d.jobs), 0)
		testing.expect_value(t, th.last_error, CCP_HELD)
		testing.expect(t, !th.running && len(th.messages) > 0 && th.messages[0].text == "go on", "what was typed stays")

		daemon_handle_client_line(&d, -1, `{"op":"delete_thread","undo":false,"thread_id":"t-held"}`)
		testing.expect(t, len(d.state.threads) == 0 && len(d.closed_undo) == 0, "nothing for undo")
	})
}

// A chat's next turn runs under ccp's active account, and under Diri's own when it has one.
@(test)
test_fork_chat_account :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Accounts_Store
	s.home = fmt.tprintf("%s/../build/test-homes/fork-chat-account-%d", #directory, os.get_pid())
	wl_remove_tree(s.home)
	defer wl_remove_tree(s.home)
	run :: proc(s: ^Accounts_Store, p := Agent_Provider.Claude) -> (acct, argv: string) {
		a := make([dynamic]cstring, 0, 8, context.temp_allocator)
		append(&a, cstring("claude"))
		acct = accounts_apply_argv(s, p, &a)
		words := make([dynamic]string, context.temp_allocator)
		for w in a do append(&words, string(w))
		return acct, strings.join(words[:], " ", context.temp_allocator)
	}
	use :: proc(s: ^Accounts_Store, name: string) {_ = os.write_entire_file(fmt.tprintf("%s/.claude-profiles/active", s.home), transmute([]u8)name)}
	_ = os.make_directory_all(fmt.tprintf("%s/.claude-profiles/front", s.home))
	_ = os.make_directory_all(fmt.tprintf("%s/.claude-profiles/back", s.home))
	_ = os.make_directory_all(fmt.tprintf("%s/.local/bin", s.home))
	use(&s, "front\n")
	acct, argv := run(&s)
	testing.expect(t, acct == "" && argv == "claude", "nothing without ccp")
	_ = os.write_entire_file(fmt.tprintf("%s/.local/bin/ccp", s.home), transmute([]u8)string("#!/bin/sh\n"))
	front: string
	front, argv = run(&s)
	testing.expect_value(t, argv, fmt.tprintf("/usr/bin/env CLAUDE_CONFIG_DIR=%s/.claude-profiles/front claude", s.home))
	testing.expect(t, !ccp_prewarm_stale(&s, front))
	use(&s, "back")
	testing.expect(t, ccp_prewarm_stale(&s, front), "a process started under the other account is not used")
	_, argv = run(&s)
	testing.expect(t, strings.contains(argv, "/back claude"), argv)
	use(&s, "default")
	_, argv = run(&s)
	testing.expect_value(t, argv, "/usr/bin/env -u CLAUDE_CONFIG_DIR claude")
	for bad in ([]string{"gone", "../front", ""}) {
		use(&s, bad)
		_, argv = run(&s)
		testing.expect_value(t, argv, "claude")
	}
	use(&s, "front")
	_, argv = run(&s, .Codex)
	testing.expect_value(t, argv, "claude") // only Claude's
}

// However many folders and profiles there are, the menus keep room for upstream's own items.
@(test)
test_fork_menus_keep_room :: proc(t: ^testing.T) {
	fk_run(t, "fork-menus", proc(t: ^testing.T) {
		context.allocator = runtime.heap_allocator()
		for k in 0 ..< PROF_MAX - 2 do append(&g_prof.names, fmt.aprintf("P%d", k))
		for k in 0 ..< PSEC_MAX - 1 do append(&g_psec, Proj_Section{name = fmt.aprintf("F%d", k), profile = strings.clone("Perso")})
		items: [CTX_MENU_MAX]Ctx_Menu_Item
		for kind in ([]Ctx_Target_Kind{.Agent, .Group, .Section, .Profile}) {
			g_app.ctx_menu = {target_kind = kind, target_idx = kind == .Profile ? g_prof.active : 0}
			n := build_ctx_menu_items(&g_app, &items)
			testing.expectf(t, n > 3 && n <= CTX_MENU_MAX, "%v: %d items", kind, n)
			if kind == .Agent do testing.expect_value(t, items[n - 1].action, Ctx_Action.Close_Session)
		}
		// More machines to move to than the menu has room for: Close is still there, last.
		saved := g_remote.hosts
		g_remote.hosts = make([dynamic]Remote_Host_Entry, CTX_MENU_MAX)
		defer {delete(g_remote.hosts); g_remote.hosts = saved}
		for &h in g_remote.hosts do h.name = "forge"
		g_app.ctx_menu = {target_kind = .Agent}
		n := build_ctx_menu_items(&g_app, &items)
		testing.expect_value(t, n, CTX_MENU_MAX)
		testing.expect_value(t, items[n - 2].action, Ctx_Action.Move_Session)
		testing.expect_value(t, items[n - 1].action, Ctx_Action.Close_Session)
		g_app.ctx_menu = {}
	})
}

// profiles.json reads back as written, and a damaged one does not crash.
@(test)
test_fork_profiles_file :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	fk_clear_profiles :: proc() {
		h := runtime.heap_allocator()
		for n in g_prof.names do delete(n, h)
		delete(g_prof.names)
		for l in g_prof.last do delete(l, h)
		for k in g_prof.sessions do delete(k, h)
		delete(g_prof.sessions)
		g_prof = {}
	}
	defer fk_clear_profiles()
	context.allocator = runtime.heap_allocator()
	prof_parse(transmute([]u8)string(`{"profiles":["Pro","Per\"so","Pro",3,""],"active":"Pro","last":{"Pro":"x1","Gone":"x2"},"sessions":{"x1":"Pro","x3":"Per\"so","x4":"Gone"}}`))
	for _ in 0 ..< 2 {
		testing.expect(t, len(g_prof.names) == 2 && g_prof.active == 0 && g_prof.names[1] == `Per"so`)
		testing.expect(t, g_prof.last[0] == "x1" && len(g_prof.sessions) == 2 && g_prof.sessions["x3"] == 1)
		back := prof_json()
		fk_clear_profiles()
		prof_parse(transmute([]u8)back)
	}
	fk_clear_profiles()
	for bad in ([]string{"", "{", "[]", `{"profiles":7}`, `{"profiles":[]}`}) {
		prof_parse(transmute([]u8)bad)
		testing.expect_value(t, len(g_prof.names), 0)
	}
}

// A draft row closes from its ✕ and from its menu, also as the only row of a project listed in a folder.
@(test)
test_fork_draft_close :: proc(t: ^testing.T) {
	fk_run(t, "fork-draft", proc(t: ^testing.T) {
		for id in ([]string{"s-g", "s-h"}) do g_app.agents[find_agent_idx_by_id(&g_app, id)].archived = true
		sbg_mark_dirty(&g_app, true)
		psec_new(&g_app, 1)
		rename_end(&g_app, true)
		sc_settle(12)
		for shown in ([]bool{true, false}) {
			start_new_chat_home(&g_app, 1)
			sc_settle(12)
			if !shown do sc_click("s-a")
			sg := sc_geom()
			at := -1
			for row, ri in sg.rows[:sg.row_count] do if row.kind == .Draft do at = ri
			if !testing.expect(t, at >= 0, "the draft is listed") do return
			c := sg.row_close_r[at]
			sc_frame(Event{kind = .Mouse_Move, x = c.x + 11, y = c.y + 11})
			sc_settle(3)
			sc_shot(shown ? "draft_hover" : "draft_hover_away")
			fk_press(c.x + 11, c.y + 11)
			sc_shot(shown ? "draft_closed" : "draft_closed_away")
			testing.expect_value(t, home_draft_count(&g_app), 0)
		}

		// From its menu.
		start_new_chat_home(&g_app, 1)
		sc_settle(12)
		draft :: proc() -> (r: Rect) {
			sg := sc_geom()
			for row in sg.rows[:sg.row_count] do if row.kind == .Draft do r = row.r
			return
		}
		r := draft()
		fk_press(r.x + 60, r.y + r.h * 0.5, right = true)
		sc_shot("draft_menu")
		fk_pick(t, .Discard_Draft)
		testing.expect_value(t, home_draft_count(&g_app), 0)

		// An empty profile opens on a home screen without a draft row; one made there closes without leaving
		// the profile.
		prof_switch(&g_app, 0)
		sc_settle(60)
		sc_shot("draft_empty_profile")
		testing.expect(t, g_prof.active == 0 && sc_open() == "" && draft().w == 0, "an empty home")
		start_new_chat_home(&g_app)
		sc_settle(12)
		r = draft()
		if !testing.expect(t, r.w > 0, "a draft asked for is listed") do return
		fk_press(r.x + r.w - 19, r.y + r.h * 0.5)
		sc_settle(30)
		testing.expect(t, g_prof.active == 0 && sc_open() == "" && home_draft_count(&g_app) == 0, "still in the profile")
	})
}

// The Mac restarts with Claude at work in a shell: its tab waits for the terminal service, then comes back
// in the conversation it was in, with the options it was given. Once quit, it is only offered.
@(test)
test_fork_restart_resumes :: proc(t: ^testing.T) {
	ID :: "5a1c6d3e-0b7f-4c28-a94d-3e2f1a0b9c8d" // the one it was started with
	NOW :: "c41f7a90-6d2b-4e35-8f1a-0a9b8c7d6e5f" // the one it is in, after /branch
	testing.expect_value(t, restore_claude_command({"claude"}, ID), "claude --resume " + ID)
	testing.expect_value(t, restore_claude_command({"claude", "--model", "opus", "-r", NOW, "--add-dir", "/a", "/b c", "--verbose", "--effort=high", "-c", "-p", "fix the login"}, ID), "claude --model opus --add-dir /a '/b c' --verbose --effort=high --resume " + ID)
	testing.expect_value(t, restore_claude_command({"claude", "--dangerously-skip-permissions", "--append-system-prompt", strings.repeat("x", 600, context.temp_allocator), "fix it"}, ID), "claude --resume " + ID)
	fk_run(t, "fork-restart", proc(t: ^testing.T) {
		// Perl, since a shell script would count as the shell.
		FAKE :: `#!/usr/bin/perl
open F, ">>", "HOME/started"; print F "@ARGV\n"; close F;
open S, ">", "HOME/.claude-profiles/front/sessions/$$.json"; print S qq({"pid":$$,"sessionId":"NOW","startedAt":@{[time*1000]},"status":"idle"}); close S;
$SIG{TERM} = sub { exit 0 };
print "ready\n"; sleep 1 while 1;
`
		home := os.get_env("HOME", context.allocator)
		shell := os.get_env("SHELL", context.allocator)
		os.set_env("SHELL", "/bin/bash")
		defer {os.set_env("SHELL", shell); delete(shell); delete(home)}
		g_dup_claude_home = fmt.aprintf("%s/.claude", home)
		defer {delete(g_dup_claude_home); g_dup_claude_home = ""}
		folder := fmt.aprintf("%s/parser", home)
		defer delete(folder)
		filed := fmt.tprintf("%s/projects/%s", g_dup_claude_home, dup_claude_project_dir(folder))
		for d in ([]string{folder, filed, fmt.tprintf("%s/.claude-profiles/front/sessions", home), fmt.tprintf("%s/bin", home)}) do _ = os.make_directory_all(d)
		_ = os.write_entire_file(fmt.tprintf("%s/%s.jsonl", filed, NOW), transmute([]u8)string("{}\n"))
		fake := fmt.tprintf("%s/bin/claude", home)
		script, _ := strings.replace_all(FAKE, "HOME", home, context.temp_allocator)
		script, _ = strings.replace_all(script, "NOW", NOW, context.temp_allocator)
		_ = os.write_entire_file(fake, transmute([]u8)script)
		_ = posix.chmod(strings.clone_to_cstring(fake, context.temp_allocator), {.IRUSR, .IWUSR, .IXUSR})
		_ = os.write_entire_file(fmt.tprintf("%s/.bash_profile", home), transmute([]u8)fmt.tprintf("PATH='%s/bin':$PATH\n", home))

		started :: proc(home: string) -> []string {
			b, _ := os.read_entire_file_from_path(fmt.tprintf("%s/started", home), context.temp_allocator)
			return strings.split_lines(strings.trim_space(string(b)), context.temp_allocator)
		}
		pid_of :: proc() -> i32 {
			for p in ccp_claude_procs(0, NOW) do return p.pid
			return 0
		}
		frames :: proc(ms: int) {
			for _ in 0 ..< ms / 10 {
				sc_frame()
				time.sleep(10 * time.Millisecond)
			}
		}
		text :: proc() -> string {return dterm_request(g_dterm_sock, `{"op":"term_text","id":"dt00000000000000a1"}`, context.temp_allocator)}
		index :: proc(home: string) -> string {
			b, _ := os.read_entire_file_from_path(fmt.tprintf("%s/.diri-odin/terms/index.json", home), context.temp_allocator)
			return string(b)
		}
		// The app opens on the saved tab, `late` ms before the terminal service is up.
		launch :: proc(t: ^testing.T, home, sock, state: string, late := 0) {
			layout := fmt.tprintf(`{{"version":2,"sidebar_open":true,"splits":[],"active":{{"pane":{{"k":"term","agent":"Shell","cwd":"%s/parser","project":"%s/parser","title":"ToolBox","dt":"dt00000000000000a1","ts":5,"named":true}}}}}}`, home, home)
			_ = os.write_entire_file(fmt.tprintf("%s/layout.json", home), transmute([]u8)layout)
			if late == 0 do testing.expect(t, dterm_service_start(sock, state), "service")
			_ = sc_reset(t, home)
			g_app.layout_store = {path = fmt.aprintf("%s/layout.json", home)}
			if late > 0 {
				frames(late)
				rows := g_app.agent_count
				sc_key(.T, MOD_CMD)
				sc_text("typed too early")
				testing.expect(t, g_app.agent_count == rows && g_app.composer_field.len == 0, "it takes no input")
				testing.expect(t, !g_app.layout_store.restored && dterm_agent_index(&g_app, "dt00000000000000a1") < 0, "it waits for the service")
				testing.expect(t, dterm_service_start(sock, state), "service")
			}
			frames(200)
			at := dterm_agent_index(&g_app, "dt00000000000000a1")
			if testing.expect(t, at >= 0 && at == g_app.active_agent, "the tab is back") {
				ts := row_term(&g_app, &g_app.agents[at])
				testing.expect(t, ts != nil && ts.dterm, "in the service, not in the app")
			}
		}
		quit_app :: proc() {
			g_dterm_quitting = true
			for &x in g_app.terms do if x != nil {
				term_session_destroy(x)
				x = nil
			}
			g_dterm_quitting = false
			delete(g_app.layout_store.path)
			g_app.layout_store = {}
		}

		sock, state := fmt.aprintf("/tmp/diri-fork-%d.sock", os.get_pid()), fmt.aprintf("%s/.diri-odin/state.json", home) // a socket's path has to be short
		defer {delete(sock); delete(state)}
		old_sock := g_dterm_sock
		g_dterm_sock = dterm_sock_path(sock)
		g_dterm_client_watch = false
		g_dterm_boot_override = 1000
		defer {
			quit_app()
			if p := pid_of(); p > 0 do _ = posix.kill(posix.pid_t(p), .SIGKILL)
			dterm_service_stop(true)
			delete(g_dterm_sock)
			g_dterm_sock = old_sock
			g_dterm_client_watch, g_dterm_boot_override = true, 0
		}

		launch(t, home, sock, state)
		at := g_app.active_agent
		if ts := row_term(&g_app, &g_app.agents[at]); ts != nil do term_write_str(ts, "claude --dangerously-skip-permissions --resume " + ID + "\r")
		for _ in 0 ..< 100 do if pid_of() == 0 || !strings.contains(text(), "ready") do frames(50)
		if !testing.expect(t, pid_of() > 0, text()) do return

		// Restart 1: Claude is at work.
		first := pid_of()
		quit_app()
		dterm_service_stop(true)
		testing.expect(t, strings.contains(index(home), `"again":"claude --dangerously-skip-permissions --resume ` + NOW + `","again_quit":false`), index(home))
		for _ in 0 ..< 200 do if posix.kill(posix.pid_t(first), posix.Signal(0)) == .OK do time.sleep(10 * time.Millisecond)
		g_dterm_boot_override = 2000
		launch(t, home, sock, state, late = 300)
		for _ in 0 ..< 100 do if len(started(home)) < 2 || pid_of() == 0 do frames(50)
		sc_shot("restart")
		if !testing.expect_value(t, len(started(home)), 2) do return
		testing.expect_value(t, started(home)[1], "--dangerously-skip-permissions --resume " + NOW)
		testing.expect(t, strings.contains(text(), "Restored after your Mac restarted"), "above it, what was there")

		// Restart 2: it was quit a while before.
		_ = posix.kill(posix.pid_t(pid_of()), .SIGTERM)
		for _ in 0 ..< 100 do if !strings.contains(index(home), `"again_quit":true`) do frames(50)
		testing.expect(t, strings.contains(index(home), `"again_quit":true`), index(home))
		// Another one starts in the same shell and has no message yet: the one that was quit does not pass for it.
		_ = os.remove(fmt.tprintf("%s/projects/%s/%s.jsonl", g_dup_claude_home, dup_claude_project_dir(folder), NOW))
		if ts := row_term(&g_app, &g_app.agents[g_app.active_agent]); ts != nil do term_write_str(ts, "claude\r")
		for _ in 0 ..< 100 do if pid_of() == 0 do frames(50)
		frames(700)
		testing.expect(t, strings.contains(index(home), `"again_quit":true`), index(home))
		_ = posix.kill(posix.pid_t(pid_of()), .SIGTERM)
		frames(700)
		runs := len(started(home))
		for x in g_dterm.terms do x.again.quit_ms -= 60_000
		quit_app()
		dterm_service_stop(true)
		g_dterm_boot_override = 3000
		launch(t, home, sock, state)
		frames(1200)
		sc_shot("restart-quit")
		testing.expect_value(t, len(started(home)), runs)
		after := text()
		if i := strings.last_index(after, "Restored after"); testing.expect(t, i >= 0, after) do testing.expect(t, strings.contains(after[i:], "claude --dangerously-skip-permissions --resume " + NOW), after[i:])
	})
}

// A project is listed only in the profiles that have its sessions, and the last one can be removed too.
@(test)
test_fork_last_project :: proc(t: ^testing.T) {
	fk_run(t, "fork-last-project", proc(t: ^testing.T) {
		listed :: proc(grp: int) -> bool {
			sg := sc_geom()
			return sg.sbg.folder_vis[grp] || sg.sbg.quiet_r[grp].w > 0
		}
		remove :: proc(t: ^testing.T, grp: int) {
			sg := sc_geom()
			r := sg.sbg.folder_vis[grp] ? sg.group_hdr_r[grp] : sg.sbg.quiet_r[grp]
			fk_press(r.x + 40, r.y + r.h * 0.5, right = true)
			sc_shot(fmt.tprintf("remove-project-%d", grp))
			fk_pick(t, .Remove_Project)
			sc_settle(12)
		}
		for id in ([]string{"s-g", "s-h"}) do prof_move_session(&g_app, find_agent_idx_by_id(&g_app, id), 0)
		sc_settle(12)
		testing.expect(t, listed(0) && !listed(1), "its sessions are all in Pro")
		prof_go(&g_app, 0)
		sc_settle(60)
		testing.expect(t, listed(1) && !listed(0), "and that is where it is listed")
		prof_go(&g_app, 1)
		sc_settle(60)

		for i := g_app.agent_count - 1; i >= 0; i -= 1 do if g_app.agents[i].group == 1 do close_session_at(&g_app, i, false)
		sc_settle(12)
		testing.expect(t, listed(1), "one with no session at all stays in reach")
		remove(t, 1)
		testing.expect_value(t, g_app.group_count, 1)
		remove(t, 0)
		sc_shot("no-project")
		testing.expect(t, g_app.group_count == 0 && g_app.agent_count == 0, "nothing left")
	})
}

// A project's rows: under its name, the Changes page last, all put away when it is folded.
@(test)
test_fork_project_rows :: proc(t: ^testing.T) {
	fk_run(t, "fork-project-rows", proc(t: ^testing.T) {
		g_proj_rows = true
		row_of :: proc(id: string) -> (Rect, bool) {
			sg := sc_geom()
			return sidebar_find_agent_rect(&sg, find_agent_idx_by_id(&g_app, id))
		}
		sg := sc_geom()
		h := sg.group_hdr_r[0]
		r, ok := row_of("s-a")
		testing.expect(t, ok && r.x == h.x + PROJ_ROW_INSET && r.x + r.w == h.x + h.w, "set in under the name, to the same right edge")

		di := diff_agent_alloc(&g_app, 1)
		if !testing.expect(t, di >= 0) do return
		sc_settle(12)
		d, d_ok := row_of(DIFF_AGENT_ID)
		last, _ := row_of("s-h")
		testing.expect(t, d_ok && d.y > last.y, "the page just opened is below the sessions")
		select_agent(&g_app, find_agent_idx_by_id(&g_app, "s-g"))
		sc_settle(12)
		sc_shot("project-rows")

		// A press on the name puts away the open session too; another brings everything back.
		h = sc_geom().group_hdr_r[1]
		fk_press(h.x + 60, h.y + h.h * 0.5)
		testing.expect(t, g_app.groups[1].collapsed)
		for id in ([]string{"s-g", "s-h", DIFF_AGENT_ID}) {
			_, shown := row_of(id)
			testing.expectf(t, !shown, "%s is put away", id)
		}
		testing.expect_value(t, sc_geom().sbg.folder_hidden[1], i32(3))
		sc_frame(Event{kind = .Mouse_Move, x = 700, y = 500})
		sc_settle(4)
		sc_shot("project-folded")

		// One that asks something while it is out of sight comes out.
		g_app.agents[find_agent_idx_by_id(&g_app, "s-h")].needs_attention = true
		sc_settle(12)
		_, asks := row_of("s-h")
		_, open := row_of("s-g")
		testing.expect(t, asks && !open)
		g_app.agents[find_agent_idx_by_id(&g_app, "s-h")].needs_attention = false
		sc_settle(12)
		h = sc_geom().group_hdr_r[1]
		fk_press(h.x + 60, h.y + h.h * 0.5)
		_, back := row_of("s-g")
		testing.expect(t, back)

		// Going to a session of a folded project unfolds it.
		fk_press(h.x + 60, h.y + h.h * 0.5)
		select_agent(&g_app, find_agent_idx_by_id(&g_app, "s-a"))
		select_agent(&g_app, find_agent_idx_by_id(&g_app, "s-h"))
		sc_settle(12)
		_, back = row_of("s-h")
		testing.expect(t, back && !g_app.groups[1].collapsed)

		// The repository's name alone, unless two projects share it. The stored name keeps its owner.
		call :: proc(g: int, name: string) {g_app.groups[g].name_len = copy(g_app.groups[g].name_buf[:], name)}
		call(0, "ada/parser")
		call(1, "ada/website")
		proj_names_mark(&g_app)
		testing.expect_value(t, group_label(&g_app.groups[0], .EN), "parser")
		testing.expect_value(t, group_full_name(&g_app.groups[0], .EN), "ada/parser")
		call(1, "bob/parser")
		proj_names_mark(&g_app)
		testing.expect_value(t, group_label(&g_app.groups[0], .EN), "ada/parser")
		testing.expect_value(t, group_label(&g_app.groups[1], .EN), "bob/parser")
	})
}

// A project with one session is that session's line, and each project has a Git page of its own.
@(test)
test_fork_project_line :: proc(t: ^testing.T) {
	fk_run(t, "fork-project-line", proc(t: ^testing.T) {
		g_proj_rows = true
		row_of :: proc(id: string) -> (r: Rect, m: Sbg_Row_Meta, ok: bool) {
			sg := sc_geom()
			idx := find_agent_idx_by_id(&g_app, id)
			for ri in 0 ..< sg.row_count do if sg.rows[ri].kind == .Agent && sg.rows[ri].agent_idx == idx && idx >= 0 do return sg.rows[ri].r, sg.sbg.meta[ri], true
			return
		}
		press :: proc(id: string) {
			r, _, _ := row_of(id)
			fk_press(r.x + 60, r.y + r.h * 0.5)
		}
		page :: proc(session: string) -> string { // the Git page of its project
			g := g_app.agents[find_agent_idx_by_id(&g_app, session)].group
			for i in 0 ..< g_app.agent_count do if row_kind(&g_app.agents[i]) == .Diff && g_app.agents[i].group == g do return strings.clone(agent_id(&g_app.agents[i]), context.temp_allocator)
			return ""
		}
		for id in ([]string{"s-b", "s-c", "s-d", "s-e", "s-f", "s-h"}) do close_session_at(&g_app, find_agent_idx_by_id(&g_app, id), false)
		sc_settle(12)
		a, am, _ := row_of("s-a")
		_, gm, _ := row_of("s-g")
		sg := sc_geom()
		testing.expect(t, am.solo && gm.solo && !am.git, "each session is its project's line")
		testing.expect(t, sg.group_hdr_r[0].w == 0 && sg.group_hdr_r[1].w == 0, "with no header over it")

		// Two folders under git, and a page on each: opening one leaves the other.
		home := os.get_env("HOME", context.temp_allocator)
		dirs := [2]string{fmt.aprintf("%s/parser", home), fmt.aprintf("%s/website", home)} // a frame empties the temp allocator
		defer for d in dirs do delete(d)
		for d in dirs do _ = os.make_directory_all(fmt.tprintf("%s/.git", d))
		open :: proc(id, dir: string) {
			select_agent(&g_app, find_agent_idx_by_id(&g_app, id))
			diff_view_open(&g_app, dir, false)
			di := diff_agent_idx(&g_app)
			if si, pi := find_split_for_agent(&g_app, di); si >= 0 do split_remove_pane(&g_app, si, pi)
			select_agent(&g_app, diff_agent_idx(&g_app))
			sc_settle(12)
		}
		open("s-a", dirs[0])
		diff_view_set_scope(.Commits)
		pa :: DIFF_AGENT_ID
		open("s-g", dirs[1])
		pg :: DIFF_AGENT_ID + "-2"
		testing.expect(t, page("s-a") == pa && page("s-g") == pg, "a page each")
		testing.expect(t, strings.has_suffix(diff_view_cwd(), "/website") && g_dv.scope == .Uncommitted)
		r, _, _ := row_of(pg)
		top, m, _ := row_of("s-g")
		testing.expect(t, m.git && r.y > top.y && r.x == top.x + PROJ_ROW_INSET, "under its project's line")
		sc_shot("line-pages")
		press(pa)
		testing.expect(t, strings.has_suffix(diff_view_cwd(), "/parser") && g_dv.scope == .Commits, "back as it was left")
		testing.expect(t, diff_page_parked(&g_app, find_agent_idx_by_id(&g_app, pg)))
		diff_git_open_input(.Commit)
		sc_text("Half a message")
		press(pg)
		testing.expect(t, strings.has_suffix(diff_view_cwd(), "/website") && g_dv.scope == .Uncommitted && g_dga.mode == .None)
		press(pa)
		testing.expect(t, g_dga.mode == .Commit && field_str(&g_dga.input) == "Half a message", "a commit message waits with its page")
		press(pg)
		diff_pages_action_done(diff_page_of(&g_app, find_agent_idx_by_id(&g_app, pa)).cwd)
		press(pa)
		testing.expect(t, g_dga.mode == .None, "a message committed while its page waited does not come back")

		// A page's own side and file: another page neither takes them nor loses them.
		_ = os.write_entire_file(fmt.tprintf("%s/notes.txt", dirs[0]), "one\n")
		diff_view_set_mode(&g_app, .Files)
		fv_open("notes.txt", sync = true)
		press(pg)
		testing.expect(t, g_dv.mode == .Changes && g_fv.doc == nil && g_dga.mode == .None)
		testing.expect_value(t, diff_page_name(&g_app, find_agent_idx_by_id(&g_app, pa)), "notes.txt")
		press(pa)
		testing.expect(t, g_dv.mode == .Files && g_fv.doc != nil && g_fv.doc.rel == "notes.txt")
		diff_view_set_mode(&g_app, .Changes)
		press(pg)
		press(pa)
		testing.expect(t, g_dv.mode == .Changes && g_fv.doc != nil, "the file is still behind the Files tab")
		diff_view_set_mode(&g_app, .Files)
		close_session_at(&g_app, find_agent_idx_by_id(&g_app, pg), false)
		g_prof.sessions[pg] = 1 - g_prof.active // where a page of that name once was
		open("s-g", dirs[1])
		testing.expect(t, page("s-g") == pg && g_dv.mode == .Changes, "a new page opens on Git")
		testing.expect_value(t, prof_of_agent(&g_app, find_agent_idx_by_id(&g_app, pg)), g_prof.active)
		press(pa)
		diff_view_set_mode(&g_app, .Changes)
		press(pg)

		// The session at work, then done, says so on the line; the chevron folds Git and the line opens the session.
		g_app.agents[find_agent_idx_by_id(&g_app, "s-a")].turn = .Working
		g_app.agents[find_agent_idx_by_id(&g_app, "s-g")].needs_attention = true
		sbg_mark_dirty(&g_app, false)
		sc_settle(6)
		sc_shot("line-marks")
		g_app.agents[find_agent_idx_by_id(&g_app, "s-a")].turn = {}
		g_app.agents[find_agent_idx_by_id(&g_app, "s-g")].needs_attention = false
		for x := top.x + 34; x < top.x + top.w - 60 && !g_app.groups[1].collapsed; x += 8 {
			sg = sc_geom()
			if proj_fold_click(&g_app, &sg, x, top.y + 10) do break
		}
		sc_settle(12)
		_, _, shown := row_of(pg)
		testing.expect(t, g_app.groups[1].collapsed && !shown, "folded")
		press("s-g")
		testing.expect(t, g_app.active_agent == find_agent_idx_by_id(&g_app, "s-g") && g_app.groups[1].collapsed, "opening the session leaves it folded")
		sc_frame(Event{kind = .Mouse_Move, x = 700, y = 500})
		sc_settle(4)
		sc_shot("line-folded")

		// The icon has the project's menu, the rest of the line the session's.
		fk_press(a.x + 14, a.y + a.h * 0.5, right = true)
		testing.expect_value(t, g_app.ctx_menu.target_kind, Ctx_Target_Kind.Group)
		sc_shot("line-project-menu")
		fk_pick(t, .Project_Icon)
		testing.expect(t, behavior_is_open(&g_app.beh, ID_PROJECT_STYLE), "Change icon opens the icons")
		sc_shot("line-icon")
		for g_app.beh.overlay_count > 0 do behavior_dismiss_top(&g_app.beh)
		fk_press(a.x + 60, a.y + a.h * 0.5, right = true)
		testing.expect_value(t, g_app.ctx_menu.target_kind, Ctx_Target_Kind.Agent)
		for g_app.beh.overlay_count > 0 do behavior_dismiss_top(&g_app.beh)

		// Closed then back with undo, a page is as it was left, whether it was on screen or not.
		for id in ([]string{pa, pg}) {
			select_agent(&g_app, find_agent_idx_by_id(&g_app, pg))
			sc_settle(3)
			close_session_at(&g_app, find_agent_idx_by_id(&g_app, id))
			sc_settle(3)
			testing.expect(t, find_agent_idx_by_id(&g_app, id) < 0 && undo_close_session(&g_app))
			sc_settle(3)
			testing.expect_value(t, agent_id(&g_app.agents[g_app.active_agent]), id)
			testing.expect_value(t, strings.has_suffix(diff_view_cwd(), "/parser"), id == pa)
			testing.expect_value(t, g_dv.scope, id == pa ? Diff_Scope.Commits : .Uncommitted)
		}
		// Unless its project opened another one since: there is one for each project.
		close_session_at(&g_app, find_agent_idx_by_id(&g_app, pg))
		open("s-g", dirs[1])
		_ = undo_close_session(&g_app)
		pages := 0
		for i in 0 ..< g_app.agent_count do if row_kind(&g_app.agents[i]) == .Diff do pages += 1
		testing.expect_value(t, pages, 2)
		close_session_at(&g_app, find_agent_idx_by_id(&g_app, page("s-g")), false)
		open("s-g", dirs[1])
		testing.expect(t, page("s-g") == pg, "its row's name is free again")

		// Both pages come back after a restart, each on its row.
		sb := strings.builder_make()
		defer strings.builder_destroy(&sb)
		layout_serialize(&g_app, &sb)
		for id in ([]string{pa, pg}) do close_session_at(&g_app, find_agent_idx_by_id(&g_app, id), false)
		testing.expect(t, page("s-a") == "" && len(g_diff_pages) == 0, "closed pages leave nothing behind")
		layout_restore_from_bytes(&g_app, sb.buf[:])
		sc_settle(12)
		testing.expect(t, page("s-a") == pa && page("s-g") == pg)
		press(pa)
		testing.expect(t, strings.has_suffix(diff_view_cwd(), "/parser") && g_dv.scope == .Commits)

		// Side by side, the one in use is shown and the other waits for a press.
		testing.expect(t, split_put(&g_app, find_agent_idx_by_id(&g_app, page("s-g")), find_agent_idx_by_id(&g_app, pa), .Right))
		sc_settle(40)
		sc_shot("line-side-by-side")
		vis := g_app.split_vis.pane_rects
		for k in 0 ..< 2 {
			fk_press(vis[k].x + vis[k].w * 0.5, vis[k].y + vis[k].h * 0.6)
			on := agent_id(&g_app.agents[g_app.active_agent])
			testing.expect_value(t, strings.has_suffix(diff_view_cwd(), "/website"), on == page("s-g"))
		}

		// A session beside its Git page is under a header, which opens for it.
		for id in ([]string{pa, page("s-g")}) do close_session_at(&g_app, find_agent_idx_by_id(&g_app, id), false)
		select_agent(&g_app, find_agent_idx_by_id(&g_app, "s-a"))
		diff_view_open(&g_app, dirs[0], false)
		select_agent(&g_app, find_agent_idx_by_id(&g_app, "s-g"))
		sc_settle(6)
		g_app.groups[0].collapsed = true
		select_agent(&g_app, find_agent_idx_by_id(&g_app, "s-a"))
		sc_settle(12)
		testing.expect(t, !g_app.groups[0].collapsed && sc_geom().group_hdr_r[0].w > 0)
		sc_shot("line-session-and-git")

		// A second session gives the project its header back.
		_ = create_terminal_session(&g_app, 0)
		sc_settle(12)
		testing.expect(t, sc_geom().group_hdr_r[0].w > 0)
		sc_shot("line-two-sessions")
	})
}

// A project's line is dragged with its Git page: into a folder, within it, out of it, and past another project.
@(test)
test_fork_project_line_folders :: proc(t: ^testing.T) {
	fk_run(t, "fork-project-line-folders", proc(t: ^testing.T) {
		g_proj_rows = true
		for id in ([]string{"s-a", "s-b", "s-d", "s-e", "s-f", "s-h"}) do close_session_at(&g_app, find_agent_idx_by_id(&g_app, id), false)
		row_of :: proc(id: string) -> (r: Rect, m: Sbg_Row_Meta) {
			sg := sc_geom()
			idx := find_agent_idx_by_id(&g_app, id)
			for ri in 0 ..< sg.row_count do if sg.rows[ri].kind == .Agent && sg.rows[ri].agent_idx == idx do return sg.rows[ri].r, sg.sbg.meta[ri]
			return
		}
		drag_to :: proc(id: string, y: f32) {
			r, _ := row_of(id)
			fk_drag(r.x + 60, r.y + r.h * 0.5, y - r.y - r.h * 0.5)
		}
		// A Git page on each project.
		for id in ([]string{"s-c", "s-g"}) {
			select_agent(&g_app, find_agent_idx_by_id(&g_app, id))
			diff_view_open(&g_app, "/tmp", false)
			di := diff_agent_idx(&g_app)
			if si, pi := find_split_for_agent(&g_app, di); si >= 0 do split_remove_pane(&g_app, si, pi)
		}
		select_agent(&g_app, find_agent_idx_by_id(&g_app, "s-c"))
		pc :: DIFF_AGENT_ID
		pg :: DIFF_AGENT_ID + "-2"
		psec_new(&g_app)
		fk_type_name("Projects")
		sc_settle(12)
		sc_shot("fold-before")
		c, cm := row_of("s-c")
		g, _ := row_of("s-g")
		testing.expect(t, cm.solo && c.h == PROJ_ROW_H && c.y < g.y)

		// Past the other project and back, by its line.
		drag_to("s-g", c.y + 4)
		c, _ = row_of("s-c")
		g, _ = row_of("s-g")
		testing.expect(t, g.y < c.y, "the projects trade places")
		drag_to("s-g", c.y + 40)
		c, _ = row_of("s-c")
		g, _ = row_of("s-g")
		testing.expect(t, c.y < g.y, "and back")

		// Carried out over the workspace, the project is back in its place.
		order := g_app.agents[find_agent_idx_by_id(&g_app, "s-g")].group
		sc_frame(Event{kind = .Mouse_Move, x = g.x + 60, y = g.y + 10})
		sc_frame(Event{kind = .Mouse_Down, x = g.x + 60, y = g.y + 10, key = Key_Code(1)})
		for k in 1 ..= 8 do sc_frame(Event{kind = .Mouse_Move, x = g.x + 60, y = g.y + 10 + (c.y - g.y - 4) * f32(k) / 8})
		testing.expect(t, g_app.agents[find_agent_idx_by_id(&g_app, "s-g")].group != order, "it moves while held")
		for k in 1 ..= 8 do sc_frame(Event{kind = .Mouse_Move, x = g.x + 60 + 60 * f32(k), y = c.y})
		sc_settle(2)
		testing.expect_value(t, g_app.agents[find_agent_idx_by_id(&g_app, "s-g")].group, order)
		for k in 1 ..= 8 do sc_frame(Event{kind = .Mouse_Move, x = g.x + 540, y = c.y - 200 * f32(k)}) // off the window
		sc_frame(Event{kind = .Mouse_Up, x = g.x + 540, y = c.y - 1600})
		sc_settle(40)

		// Into the folder, the Git page with it, even one placed by hand elsewhere before.
		psec_new(&g_app)
		fk_type_name("Other")
		psec_move_session(&g_app, find_agent_idx_by_id(&g_app, pc), 1)
		sc_settle(12)
		pr, _ := row_of(pc)
		cr, _ := row_of("s-c")
		testing.expect_value(t, pr.y, cr.y + PROJ_ROW_H + 2)
		in_folder :: proc(id: string) -> bool {
			r, m := row_of(id)
			b := sc_geom().sbg.psec_bg[0]
			return m.boxed && r.y >= b.y && r.y + r.h <= b.y + b.h
		}
		for id in ([]string{"s-c", "s-g"}) {
			b := sc_geom().sbg.psec_bg[0]
			drag_to(id, b.y + b.h - 8)
		}
		testing.expect_value(t, len(g_psec[0].paths), 2)
		testing.expect_value(t, len(g_psec[0].sessions), 0)
		for id in ([]string{"s-c", "s-g", pc, pg}) do testing.expect(t, in_folder(id), id)
		c, cm = row_of("s-c")
		p, _ := row_of(pc)
		testing.expect(t, cm.solo && cm.git && p.x == c.x + PROJ_ROW_INSET && p.y == c.y + PROJ_ROW_H + 2, "as it was outside")
		sc_shot("fold-in")

		// Their order in the folder is theirs to choose.
		g, _ = row_of("s-g")
		first, last := c.y < g.y ? "s-c" : "s-g", c.y < g.y ? "s-g" : "s-c"
		top, _ := row_of(first)
		drag_to(last, top.y + 2)
		a, _ := row_of(last)
		z, _ := row_of(first)
		testing.expect(t, a.y < z.y && in_folder(pc) && in_folder(pg))

		// Its menu takes the project out; so does a drag below the folder.
		c, _ = row_of("s-c")
		fk_press(c.x + 60, c.y + c.h * 0.5, right = true)
		sc_shot("fold-menu")
		fk_pick(t, .Move_To_Section, PSEC_PROJECT_OUT)
		sc_settle(12)
		testing.expect(t, len(g_psec[0].paths) == 1 && !in_folder("s-c") && !in_folder(pc))
		b := sc_geom().sbg.psec_bg[0]
		drag_to("s-g", b.y + b.h + 60)
		testing.expect(t, len(g_psec[0].paths) == 0 && !in_folder("s-g") && !in_folder(pg))
		for id in ([]string{"s-c", "s-g"}) {
			v, _ := ui_view_get(&g_app.ui_view, id)
			testing.expect_value(t, v.ord, 0)
		}
	})
}

// A ccp that keeps its files in the scratch HOME and writes down what it was asked. `refuse` holds what
// it says when a switch fails.
@(private = "file")
FK_CCP :: `#!/bin/sh
R="$HOME/.claude-profiles"
echo "$*" >> "$HOME/asked"
case "$1" in
  use) if [ -f "$HOME/refuse" ]; then cat "$HOME/refuse" >&2; exit 1; fi; printf %s "$2" > "$R/active" ;;
  ring) shift; printf '%s\n' "$@" > "$R/ring" ;;
  mode) printf %s "$2" > "$R/seat-mode" ;;
  admin) printf %s "$2" > "$R/admin-profile" ;;
  email) printf %s "$3" > "$R/.expected/$2" ;;
  add) mkdir "$R/$2"; echo '{}' > "$R/$2/.claude.json" ;;
  rename) mv "$R/$2" "$R/$3"; sed "s/^$2\$/$3/" "$R/ring" > "$R/r"; mv "$R/r" "$R/ring" ;;
  rm) mv "$R/$3" "$HOME/removed"; grep -vx "$3" "$R/ring" > "$R/r"; mv "$R/r" "$R/ring" ;;
  seats) printf 'seats:\n\n  unassigned   back@example.com\n  team_tier_1  front@example.com\n' ;;
esac
`

@(private = "file")
fk_ccp_home :: proc() {
	home := os.get_env("HOME", context.temp_allocator)
	put :: proc(home, path, text: string) {_ = os.write_entire_file(fmt.tprintf("%s/%s", home, path), transmute([]u8)text)}
	for d in ([]string{".local/bin", ".claude-profiles/.expected", ".claude-profiles/.usage"}) do _ = os.make_directory_all(fmt.tprintf("%s/%s", home, d))
	put(home, ".local/bin/ccp", FK_CCP)
	posix.chmod(strings.clone_to_cstring(fmt.tprintf("%s/.local/bin/ccp", home), context.temp_allocator), posix.S_IRWXU)
	for n in ([]string{"front", "back", "tech"}) {
		_ = os.make_directory_all(fmt.tprintf("%s/.claude-profiles/%s", home, n))
		put(home, fmt.tprintf(".claude-profiles/%s/.claude.json", n), fmt.tprintf(`{{"oauthAccount":{{"emailAddress":"%s@example.com"}}}}`, n))
	}
	put(home, ".claude.json", `{}`)
	put(home, ".claude-profiles/ring", "front\nback\ntech\n")
	put(home, ".claude-profiles/active", "front")
	put(home, ".claude-profiles/.usage/front.json", `{"five_hour":{"utilization":59.0,"resets_at":"2030-01-01T10:00:00Z"},"seven_day":{"utilization":10}}`)
	put(home, ".claude-profiles/.usage/back.json", fmt.tprintf(`{{"five_hour":{{"utilization":96.0,"resets_at":"%s"}},"seven_day":{{"utilization":41.5}}}}`, "2030-01-01T10:00:00Z"))
	g_ccp.files = true
	sc_settle(6)
}

@(private = "file")
fk_hit :: proc(r: Rect) {fk_press(r.x + r.w * 0.5, r.y + r.h * 0.5)}

// What ccp was asked last.
@(private = "file")
fk_asked :: proc() -> string {
	b, _ := os.read_entire_file_from_path(fmt.tprintf("%s/asked", os.get_env("HOME", context.temp_allocator)), context.temp_allocator)
	s := strings.trim_space(string(b))
	return s[strings.last_index_byte(s, '\n') + 1:]
}

@(private = "file")
fk_account_pick :: proc(t: ^testing.T, name: string, it: Ccp_Item, loc := #caller_location) {
	fk_hit(g_ccpp.more_r[ccp_info_find(&g_ccp.info, name)])
	for k in 0 ..< g_ccpp.item_count do if g_ccpp.items[k] == it {
		fk_hit(g_ccpp.item_r[k])
		return
	}
	testing.expectf(t, false, "no %v for %s", it, name, loc = loc)
	sc_key(.Escape)
}

// Settings › Accounts does what ccp does: order, rotation, switch, rename, address, seats, add, remove.
@(test)
test_fork_accounts_page :: proc(t: ^testing.T) {
	fk_run(t, "fork-accounts", proc(t: ^testing.T) {
		fk_ccp_home()
		info := &g_ccp.info
		name :: proc(i: int) -> string {return ccp_str(&g_ccp.info.accounts[i].name)}
		a := sc_geom().account_r
		fk_hit(a)
		fk_pick(t, .Manage_Accounts)
		sc_settle(20)
		testing.expect(t, behavior_is_open(&g_app.beh, ID_SETTINGS_DIALOG) && g_app.settings_tab == .Accounts)
		if !testing.expect_value(t, info.count, 4) do return
		testing.expect(t, name(0) == "front" && name(1) == "back" && name(2) == "tech" && name(3) == "default" && !info.accounts[3].rotates)
		testing.expect(t, int(info.accounts[0].used[0]) == 59 && int(info.accounts[0].used[1]) == 10 && info.accounts[2].used[0] < 0)
		testing.expect(t, g_ccpp.use_r[0].w == 0 && g_ccpp.use_r[1].w > 0 && g_ccpp.signin_r[3].w > 0, "Use on the others, Sign in where nobody is")
		sc_shot("accounts-dark")
		g_app.dark_mode = false
		sc_settle(30)
		sc_shot("accounts-light")
		g_app.dark_mode = true
		fk_hit(g_ccpp.more_r[1])
		sc_shot("accounts-menu")
		sc_key(.Escape)
		testing.expect(t, g_ccpp.menu == .None && behavior_is_open(&g_app.beh, ID_SETTINGS_DIALOG), "Esc closes the menu first")

		fk_account_pick(t, "back", .Move_Up)
		testing.expect_value(t, fk_asked(), "ring back front tech")
		testing.expect_value(t, name(0), "back")
		fk_hit(g_ccpp.more_r[2])
		ccp_move(&g_app, "tech", -1)
		testing.expect(t, g_ccpp.menu == .None, "a menu does not pass to the account that takes its row")
		ccp_move(&g_app, "tech", 1)
		sc_settle(2)
		fk_account_pick(t, "tech", .Rotation_Out)
		testing.expect_value(t, fk_asked(), "ring back front")
		testing.expect(t, ccp_rotation_count(info) == 2)
		fk_hit(g_ccpp.more_r[0])
		for k in 0 ..< g_ccpp.item_count do testing.expect(t, g_ccpp.items[k] != .Rotation_Out, "two is the least")
		sc_key(.Escape)
		fk_account_pick(t, "tech", .Rotation_In)
		testing.expect_value(t, fk_asked(), "ring back front tech")

		fk_hit(g_ccpp.mode_r)
		testing.expect(t, fk_asked() == "mode on" && info.seat_mode)
		fk_hit(g_ccpp.admin_r)
		fk_hit(g_ccpp.item_r[1])
		testing.expect(t, fk_asked() == "admin front" && ccp_str(&info.admin) == "front")
		fk_hit(g_ccpp.seats_r)
		testing.expect(t, info.accounts[0].seat == .No && info.accounts[1].seat == .Yes && info.accounts[2].seat == .Unknown)
		sc_shot("accounts-seats")
		fk_account_pick(t, "back", .Give_Seat)
		testing.expect_value(t, fk_asked(), "seat front back")
		testing.expect(t, info.accounts[0].seat == .Yes && info.accounts[1].seat == .No)

		fk_hit(g_ccpp.use_r[0])
		testing.expect(t, fk_asked() == "use back" && ccp_active() == "back")
		fk_hit(g_ccpp.more_r[0])
		for k in 0 ..< g_ccpp.item_count do testing.expect(t, g_ccpp.items[k] != .Remove, "not the one in use")
		sc_key(.Escape)

		fk_account_pick(t, "tech", .Rename)
		sc_shot("accounts-rename")
		sc_text("back")
		sc_key(.Enter)
		testing.expect(t, fk_asked() == "use back" && ccp_info_find(info, "tech") == 2, "a name already taken is not sent")
		fk_account_pick(t, "tech", .Rename)
		sc_text("studio")
		g_ccp.busy_at = g_app.elapsed_sec
		sc_key(.Enter)
		testing.expect(t, g_ccpp.edit == .Name, "the new name waits for the change under way")
		g_ccp.busy_at = 0
		sc_key(.Enter)
		testing.expect(t, fk_asked() == "rename tech studio" && ccp_info_find(info, "studio") == 2)
		fk_account_pick(t, "studio", .Address)
		sc_text("other@example.com")
		sc_key(.Enter)
		testing.expect_value(t, fk_asked(), "email studio other@example.com")
		words, wrong := ccp_row_words(.EN, &info.accounts[2], 0)
		testing.expect(t, wrong && words == "Signed in as tech@example.com, not other@example.com")

		fk_account_pick(t, "studio", .Remove)
		sc_shot("accounts-remove")
		fk_hit(g_ccpp.no_r)
		testing.expect(t, ccp_info_find(info, "studio") == 2, "kept")
		fk_account_pick(t, "studio", .Remove)
		fk_hit(g_ccpp.yes_r)
		testing.expect(t, fk_asked() == "rm --yes studio" && ccp_info_find(info, "studio") < 0)

		g_app.settings_scroll.offset = 0
		sc_settle(4)
		fk_hit(g_ccpp.add_r)
		sc_text("client")
		sc_key(.Tab)
		sc_text("nobody")
		testing.expect(t, g_ccpp.submit_r.w == 0, "that is no address")
		for _ in 0 ..< 6 do sc_key(.Backspace)
		sc_text("client@example.com")
		sc_shot("accounts-add")
		n := g_app.agent_count
		sc_key(.Enter)
		sc_settle(10)
		b, _ := os.read_entire_file_from_path(fmt.tprintf("%s/asked", os.get_env("HOME", context.temp_allocator)), context.temp_allocator)
		testing.expect(t, strings.contains(string(b), "add client client@example.com\nring back front client"), "made, then put in the rotation")
		testing.expect(t, !behavior_is_open(&g_app.beh, ID_SETTINGS_DIALOG) && g_app.agent_count == n + 1, "its sign-in runs in a terminal")
	})
}

// A switch shows the mark of a session at work; one that fails says why over the footer, until closed.
@(test)
test_fork_account_fault :: proc(t: ^testing.T) {
	fk_run(t, "fork-fault", proc(t: ^testing.T) {
		fk_ccp_home()
		plain := sc_geom().account_r.w
		g_ccp.busy_at, g_ccp.busy_op, g_ccp.busy_name = g_app.elapsed_sec, .Use, ccp_text("front")
		sc_settle(4)
		testing.expect(t, abs(sc_geom().account_r.w - plain - CCP_MARK_W) < 0.5, "room for the mark")
		sc_shot("account-switching")
		g_ccp.busy_at = 0

		refuse := fmt.aprintf("%s/refuse", os.get_env("HOME", context.temp_allocator))
		defer delete(refuse)
		_ = os.write_entire_file(refuse, transmute([]u8)string("ccp: aucun onglet claude.ai ouvert dans Safari.\nccp: liste des membres vide ou illisible\n"))
		fk_hit(sc_geom().account_r)
		fk_pick(t, .Use_Account, 1)
		sc_settle(30)
		testing.expect(t, g_ccp.fault.kind == .No_Tab && ccp_active() == "front")
		n, a := g_ccpn.r, sc_geom().account_r
		testing.expect(t, n.w > 0 && n.x >= 0 && n.y >= 0 && n.y + n.h <= a.y, "over the account's name")
		testing.expect(t, g_ccpn.hit.again_r.w > 0 && g_ccpn.hit.help_r.w > 0)
		testing.expect(t, g_ccpn.hit.help_r.x + g_ccpn.hit.help_r.w <= n.x + n.w - 8, "the buttons fit")
		sc_shot("account-fault")
		g_app.dark_mode = false
		sc_settle(30)
		sc_shot("account-fault-light")
		g_app.dark_mode = true
		_, body, _ := ccp_fault_words(.EN, &g_ccp.fault)
		testing.expect_value(t, body, "Safari has no claude.ai tab open. You're still on front.")

		settings_open_tab(&g_app, .Accounts, settings_dialog_rect(g_app.win_w, g_app.win_h), {})
		sc_settle(20)
		testing.expect(t, g_ccpn.r.w == 0 && g_ccpp.fault.again_r.w > 0, "said on the page while it is open")
		sc_shot("accounts-fault")
		fk_hit(g_ccpp.fault.close_r)
		testing.expect(t, g_ccp.fault.kind == .None)
		sc_key(.Escape)

		_ = os.write_entire_file(refuse, transmute([]u8)string("ccp: organizationUuid introuvable\n"))
		ccp_use(&g_app, "back")
		sc_settle(30)
		testing.expect(t, g_ccp.fault.kind == .Other && string(g_ccp.fault.said[:g_ccp.fault.len]) == "organizationUuid introuvable", "its own words when they are new")
		_ = os.remove(refuse)
		fk_hit(g_ccpn.hit.again_r)
		testing.expect(t, ccp_active() == "back" && g_ccp.fault.kind == .None && g_ccpn.r.w == 0, "tried again, and it went")

		f := ccp_fault_of(.Use, "back", "ccp: l’API a répondu 409\n  échec\nccp: attribution du siège échouée\n")
		testing.expect_value(t, f.kind, Ccp_Fault_Kind.No_Seat)
	})
}

// History (git_history_ui.odin): from a session's menu to the graph, the branches, their menus and the names.
@(test)
test_fork_git_history :: proc(t: ^testing.T) {
	fk_run(t, "git", proc(t: ^testing.T) {
		dir := fmt.aprintf("%s/parser", os.get_env("HOME", context.temp_allocator))
		defer delete(dir)
		_ = os.make_directory_all(dir)
		sh :: proc(t: ^testing.T, dir, script: string, loc := #caller_location) {
			st, _, err, _ := proc_exec({command = {"/bin/sh", "-ec", script}, working_dir = dir}, context.temp_allocator)
			testing.expectf(t, st.exit_code == 0, "%s", string(err), loc = loc)
		}
		sh(t, dir, `
			c() { n=$((${n:-0}+1)); export GIT_AUTHOR_DATE="@$((1798000000 + n * 1800)) +0000"; export GIT_COMMITTER_DATE="$GIT_AUTHOR_DATE"; echo "$1" >> "$2"; git add -A; git commit -q -m "$1"; }
			git init -q -b main; git config user.name "Ada Martin"; git config user.email a@a; git config commit.gpgsign false
			c "Start the parser" parser.txt; c "Read numbers" parser.txt; c "Read strings with escapes" parser.txt; git tag v0.1
			git switch -q -c login; c "Keep one refresh in flight" login.txt; git commit -q --amend -m "Keep one refresh in flight" -m "Two calls that found the token expired each asked for a new one, and the
second answer made the first one useless. The later call now waits for the
first.

- The wait ends after ten seconds.
- A refusal signs out once, not twice.

Co-Authored-By: Someone <a@a>"; c "Wait for its answer" login.txt
			git switch -q main; c "Report the line of an error" parser.txt
			git switch -q -c cache; c "Cache the font atlas" cache.txt
			git switch -q main; git merge -q --no-ff -m "Merge branch 'login'" login; c "Drop the old tokenizer, which nothing has called since the parser reads its own input" parser.txt
			git init -q --bare "$PWD/../remote"; git remote add origin "$PWD/../remote"; git push -q -u origin main; git push -q origin main~2:refs/heads/theirs; git fetch -q
			c "Name the token in errors" parser.txt; echo try >> cache2.txt; git stash -q -u; echo half >> parser.txt`)
		git_reread(dir) // nothing is shown yet: no harm
		a := find_agent_idx_by_id(&g_app, "s-a")
		ts := app_store_thread_for_agent(&g_app, a)
		delete(ts.cwd)
		ts.cwd = strings.clone(dir)

		// From the session's menu.
		x, y := sc_at("s-a")
		fk_press(x, y, right = true)
		sc_shot("git_session_menu")
		fk_pick(t, .Git_Act, int(Git_Act.Open))
		testing.expect(t, git_history_shown() && diff_view_cwd() == dir, "the History tab, on the session's folder")
		diff_commits_load_now(dir)
		diff_git_status_load_now(dir)
		sc_settle(10)
		h := git_history_of()
		testing.expect_value(t, len(h.nodes), 10)
		testing.expect_value(t, git_name_of_head(h), "main")
		sc_shot("git_graph")

		// By itself, the graph has the whole pane, and the branches a column. A press opens a commit's code beside it.
		select_agent(&g_app, find_agent_idx_by_id(&g_app, DIFF_AGENT_ID))
		testing.expect(t, split_active_index(&g_app) < 0 && git_side().w > 0 && !git_code_open())
		testing.expect(t, g_dv.body_r.w == 0, "no code until a commit is pressed")
		wide := g_dc.list_r.w
		row_of :: proc(subject: string) -> int {
			for c, i in g_dc.log.commits do if c.subject == subject do return i
			return -1
		}
		login := row_of("Keep one refresh in flight")
		testing.expect_value(t, git_history_of().bodies[login], "Two calls that found the token expired each asked for a new one, and the second answer made the first one useless. The later call now waits for the first.\n\n- The wait ends after ten seconds.\n- A refusal signs out once, not twice.\n\nCo-Authored-By: Someone <a@a>")
		sc_key(.Down)
		testing.expect(t, diff_commits_selected_hash() == git_history_of().head && !git_code_open(), "the keys start from the commit checked out")
		fk_press(g_dc.list_r.x + g_dc.list_r.w * 0.7, g_dc.list_r.y + 4 + (f32(login) + 1.5) * GIT_ROW_H)
		testing.expect(t, git_code_open() && diff_commits_selected_hash() == g_dc.log.commits[login].hash)
		diff_commits_select_now(login)
		sc_settle(20)
		testing.expect(t, g_dv.body_r.w > 0 && g_dc.list_r.w > 0 && g_dc.list_r.w < wide)
		sc_shot("git_open")
		sc_frame(Event{kind = .Mouse_Down, x = g_dv.body_r.x + 60, y = g_dv.body_r.y + 10, key = Key_Code(2)})
		sc_frame(Event{kind = .Mouse_Up, x = g_dv.body_r.x + 60, y = g_dv.body_r.y + 10})
		testing.expect(t, git_code_open() && !g_dv.sel.active, "the rest of a double-click is not for the code that opened")
		more := git_more_at()
		fk_press(more.x + 4, more.y + 4)
		sc_shot("git_message")
		sc_key(.Escape)
		sc_settle(20)
		testing.expect(t, !git_code_open() && g_dc.list_r.w == wide, "the graph takes the room back")
		testing.expect(t, !diff_view_has_active_text_field(), "nothing hidden keeps the keys")
		sc_key(.Enter)
		testing.expect(t, git_code_open(), "Return opens the commit picked")
		sc_settle(20)

		// A row shows its commit; the first one shows what is not committed.
		at :: proc(row: int) -> (x, y: f32) {
			r := g_dc.list_r
			return r.x + r.w * 0.7, r.y + 4 + (f32(row) + 0.5) * GIT_ROW_H - scroll_shown(&g_dc.scroll)
		}
		x, y = at(3)
		fk_press(x, y)
		testing.expect_value(t, diff_commits_selected_hash(), g_dc.log.commits[2].hash)
		diff_commits_select_now(2)
		sc_settle(8)
		sc_shot("git_commit")
		x, y = at(0)
		fk_press(x, y)
		testing.expect_value(t, g_dv.scope, Diff_Scope.Uncommitted)
		diff_view_set_scope(.Commits)
		sc_settle(4)

		// A branch from a commit, by its menu and a typed name; spaces become dashes.
		x, y = at(4)
		want := strings.clone(g_dc.log.commits[3].hash, context.temp_allocator)
		fk_press(x, y, right = true)
		sc_shot("git_commit_menu")
		fk_pick(t, .Git_Act, int(Git_Act.New_Branch))
		sc_text("try this")
		sc_shot("git_naming")
		sc_key(.Enter)
		sc_settle(6)
		// Refused: the uncommitted change is to a file that differs there. The words are in the footer.
		testing.expect(t, strings.has_prefix(dga_err_text(), "Commit or stash your changes first"), dga_err_text())
		sc_shot("git_refused")
		x, y = at(0)
		fk_press(x, y, right = true)
		fk_pick(t, .Git_Act, int(Git_Act.Stash))
		testing.expect_value(t, len(git_history_of().stashes), 2)
		testing.expect(t, dga_err_text() == "", "the next change clears the refusal")
		for c, i in g_dc.log.commits do if c.hash == want do x, y = at(i)
		fk_press(x, y, right = true)
		fk_pick(t, .Git_Act, int(Git_Act.New_Branch))
		sc_text("try this")
		sc_key(.Enter)
		sc_settle(6)
		testing.expect_value(t, git_name_of_head(git_history_of()), "try-this")

		// The branches: found by name, renamed, switched, merged, deleted.
		bar :: proc() -> (x, y: f32) {return g_dc.list_r.x + 40, g_dv.pane_r.y + DIFF_TOOLBAR_H + GIT_BAR_H * 0.5}
		x, y = bar()
		if g_dv.list_r.w == 0 && g_dv.pane_r.w < 720 do y = g_dv.pane_r.y + DIFF_TOOLBAR_H + GIT_BAR_H * 0.5
		fk_press(x, y)
		sc_shot("git_branches")
		row :: proc(name: string) -> (x, y: f32) {
			h := git_history_of()
			n := 0
			for i in 0 ..< 40 {
				if s, ok := git_row_name(h, i); ok && s == name do return at(i)
				n += 1
			}
			return -1, -1
		}
		x, y = row("cache")
		sc_frame(Event{kind = .Mouse_Move, x = x, y = y})
		sc_settle(3)
		sc_shot("git_branch_hover")
		fk_press(x, y, right = true)
		sc_shot("git_branch_menu")
		fk_pick(t, .Git_Act, int(Git_Act.Rename))
		testing.expect_value(t, field_str(git_history_field()), "cache")
		sc_text("font cache")
		sc_key(.Enter)
		sc_settle(6)
		_, renamed := cp_resolve_commit(dir, "refs/heads/font-cache")
		testing.expect(t, renamed, "renamed")

		// With commits of its own, a branch is deleted only once that is confirmed.
		x, y = bar()
		fk_press(x, y)
		sc_text("font")
		x, y = row("font-cache")
		fk_press(x, y, right = true)
		fk_pick(t, .Git_Act, int(Git_Act.Delete))
		sc_settle(4)
		_, still := cp_resolve_commit(dir, "refs/heads/font-cache")
		testing.expect(t, still, "asked first")
		sc_shot("git_ask")
		x, y = git_yes_at()
		fk_press(x, y)
		_, still = cp_resolve_commit(dir, "refs/heads/font-cache")
		testing.expect(t, !still, "deleted once confirmed")

		// While a session works in the folder, a change of files asks too.
		sc_key(.Escape) // back to the graph, then the branches again, all of them
		testing.expect(t, git_code_open(), "one thing closed at a time")
		x, y = bar()
		fk_press(x, y)
		a = find_agent_idx_by_id(&g_app, "s-a") // the pane's row moved it
		g_app.agents[a].turn = .Working
		x, y = row("main")
		fk_press(x, y, right = true)
		fk_pick(t, .Git_Act, int(Git_Act.Switch))
		testing.expect_value(t, git_name_of_head(git_history_of()), "try-this")
		sc_shot("git_busy")
		x, y = git_yes_at()
		fk_press(x, y)
		testing.expect_value(t, git_name_of_head(git_history_of()), "main")
		g_app.agents[a].turn = .Idle

		// A merge that stops: the strip says so, and gives a way back.
		sh(t, dir, "git switch -q -c clash main~1; echo other >> parser.txt; git commit -q -am 'Another ending'; git switch -q main")
		git_reread(dir)
		sc_settle(4)
		x, y = row("clash")
		fk_press(x, y, right = true)
		fk_pick(t, .Git_Act, int(Git_Act.Merge))
		testing.expect(t, git_history_of().pending == .Merge && git_history_of().conflicts == 1, "stopped on a conflict")
		testing.expect_value(t, dga_err_text(), "")
		sc_settle(4)
		sc_shot("git_conflict")
		if len(g_sc.png) > 0 {
			g_app.dark_mode = false
			sc_settle(20)
			sc_shot("git_conflict_light")
			x, y = bar()
			fk_press(x, y)
			sc_shot("git_graph_light")
			g_app.dark_mode = true
		}

		// Beside its session the pane is too narrow for both: the code covers the graph, and leads back to it.
		testing.expect(t, split_put(&g_app, diff_agent_idx(&g_app), find_agent_idx_by_id(&g_app, "s-a"), .Right))
		sc_settle(30)
		testing.expect(t, git_code_open() && g_dc.list_r.w == 0 && g_dv.body_r.w > 0)
		sc_shot("git_narrow_code")
		fk_press(g_dv.pane_r.x + 18, g_dv.pane_r.y + DIFF_TOOLBAR_H + 20)
		sc_settle(20)
		testing.expect(t, !git_code_open() && g_dc.list_r.w > 0 && git_side().w == 0)
		sc_shot("git_narrow")

		// Opened again from the session, the pane leaves the split.
		x, y = sc_at("s-a")
		fk_press(x, y, right = true)
		fk_pick(t, .Git_Act, int(Git_Act.Open))
		sc_settle(20)
		testing.expect(t, split_active_index(&g_app) < 0 && git_side().w > 0)
	})
}

// A terminal opened outside any project, then `cd` into a repository: the shell announces nothing, and the
// menu, the toolbar's button and a new terminal still go to the folder it is in.
@(test)
test_fork_git_from_terminal :: proc(t: ^testing.T) {
	fk_run(t, "git-term", proc(t: ^testing.T) {
		home := os.get_env("HOME", context.allocator)
		shell := os.get_env("SHELL", context.allocator)
		os.set_env("SHELL", "/bin/bash")
		defer {os.set_env("SHELL", shell); delete(shell); delete(home)}
		tmp, terr := os.make_directory_temp("", "diri-git-term-*", context.allocator)
		testing.expect(t, terr == nil)
		defer {
			_ = os.remove_all(tmp)
			delete(tmp)
		}
		dir := strings.clone(wtc_realpath(tmp))
		defer delete(dir)
		st, _, err, _ := proc_exec({command = {"/bin/sh", "-ec", "git init -q -b main; git -c user.name=Ada -c user.email=a@a -c commit.gpgsign=false commit -q --allow-empty -m Start"}, working_dir = dir}, context.temp_allocator)
		testing.expectf(t, st.exit_code == 0, "%s", string(err))

		idx := create_terminal_session(&g_app, -1, .Shell, "")
		if !testing.expect(t, idx >= 0, "a terminal") do return
		select_agent(&g_app, idx)
		row := strings.clone(agent_id(&g_app.agents[g_app.active_agent]))
		defer delete(row)
		defer close_session_at(&g_app, find_agent_idx_by_id(&g_app, row), false)
		ts := app_term_for_agent(&g_app, g_app.active_agent)
		if !testing.expect(t, ts != nil) do return
		at :: proc(dir: string) -> bool {
			for _ in 0 ..< 300 {
				sc_frame()
				if active_session_cwd(&g_app) == dir do return true
				time.sleep(20 * time.Millisecond)
			}
			return false
		}
		// Nothing delivers the end of a background read here: the test does, once `folder` was read.
		read :: proc(folder: string) -> bool {
			for _ in 0 ..< 300 {
				sc_frame()
				if g_bg_ws_in_flight && string(g_bg_ws_cwd_buf[:g_bg_ws_cwd_len]) == folder && string(g_bg_ws_result.cwd_buf[:g_bg_ws_result.cwd_len]) == folder {
					bg_ws_inspect_done(nil)
					return true
				}
				time.sleep(20 * time.Millisecond)
			}
			return false
		}
		g_bg_ws_in_flight = false
		g_bg_ws_result = {}
		defer {
			g_app.ws_inspect, g_ws_cache, g_bg_ws_in_flight = {}, {}, false
			g_ws_inspect_key_len, g_ws_pf_agent_len = 0, 0
		}
		if !testing.expect(t, read(strings.clone(active_session_cwd(&g_app), context.temp_allocator)), "where it started") do return
		term_write_str(ts, fmt.tprintf("cd '%s'\r", dir))
		term_fg_note_input(ts)
		testing.expectf(t, at(dir), "in %s, not %s", dir, active_session_cwd(&g_app))
		testing.expect_value(t, term_osc_cwd(ts), "")
		testing.expect(t, read(dir), "its branch is read again")
		testing.expect(t, toolbar_git(&g_app).bare && toolbar_git(&g_app).branch == "main", "one branch icon, then the name")
		sc_settle(12)
		sc_shot("git-term")

		items: [CTX_MENU_MAX]Ctx_Menu_Item
		g_app.ctx_menu = {target_kind = .Agent, target_idx = g_app.active_agent}
		found := false
		for it in items[:build_ctx_menu_items(&g_app, &items)] do found |= it.action == .Git_Act
		g_app.ctx_menu = {}
		testing.expect(t, found, "in the session's menu")

		r := fk_git_tool()
		if !testing.expect(t, r.w > 0, "the toolbar has its button") do return
		sc_frame(Event{kind = .Mouse_Move, x = r.x + r.w * 0.5, y = r.y + r.h * 0.5})
		sc_settle(60)
		sc_shot("git-term-hover")
		fk_press(r.x + r.w * 0.5, r.y + r.h * 0.5)
		testing.expect(t, git_history_shown() && diff_view_cwd() == dir, "the History tab, on that folder")
		testing.expect(t, !git_tool_on(&g_app), "not on the Git page itself")
		sc_shot("git-term-page")

		// ⌘J: the new terminal starts there too, and in a split the button follows the pane in use.
		select_agent(&g_app, find_agent_idx_by_id(&g_app, row))
		side := terminal_open_here(&g_app, true)
		if !testing.expect(t, side >= 0) do return
		testing.expect_value(t, row_cwd(&g_app.agents[side]), dir)
		sc_settle(60)
		sc_shot("git-term-split")
		close_session_at(&g_app, side, false)
	})
}

// Where the toolbar's git button is, in a window without a split.
@(private = "file")
fk_git_tool :: proc() -> Rect {
	lay := compute_shell_layout(1100, 760, g_app.sidebar_side, g_app.sidebar_width, 1.0, 0.0)
	cy := toolbar_row_center_y()
	ws, _ := toolbar_layout(&g_app, lay.sheet_r, 1100, Rect{lay.sheet_r.x + lay.sheet_hdr_x, cy - 14, 28, 28}, cy, -1)
	return git_tool_rect(&g_app, ws)
}

// Agent cards: made, started, shown again, changed, moved and removed, with their faces on the sessions.
@(test)
test_fork_git_repositories :: proc(t: ^testing.T) {
	fk_run(t, "git-repos", proc(t: ^testing.T) {
		home := os.get_env("HOME", context.temp_allocator)
		tmp, terr := os.make_directory_temp("", "diri-git-repos-*", context.allocator) // the scratch HOME is in Diri's own repository
		testing.expect(t, terr == nil)
		defer {
			_ = os.remove_all(tmp)
			delete(tmp)
		}
		dir := fmt.aprintf("%s/work", tmp)
		defer delete(dir)
		_ = os.make_directory_all(dir)
		st, _, err, _ := proc_exec({command = {"/bin/sh", "-ec", `
			r() { mkdir -p "$1"; git init -q -b "$2" "$1"; git -C "$1" -c user.name=Ada -c user.email=a@a -c commit.gpgsign=false commit -q --allow-empty -m "Start $1"; touch -t "$3" "$1/.git/logs/HEAD"; }
			r mac-utility main 202601010000; r public/dockline a-long-branch-name-that-does-not-fit-anywhere 202601030000; r omnivolt main 202601020000
			git -C omnivolt worktree add -q ../volt-fix -b fix; touch -t 202512310000 omnivolt/.git/worktrees/volt-fix/logs/HEAD
			mkdir -p notes .hidden; git init -q .hidden/x; git init -q "$HOME/Documents/private"`}, working_dir = dir}, context.temp_allocator)
		testing.expectf(t, st.exit_code == 0, "%s", string(err))
		for r in git_repos_in(home, context.temp_allocator) do testing.expect(t, !strings.contains(r.path, "Documents"), "macOS would ask about this folder")

		a := find_agent_idx_by_id(&g_app, "s-a")
		ts := app_store_thread_for_agent(&g_app, a)
		delete(ts.cwd)
		ts.cwd = strings.clone(dir)
		open :: proc(t: ^testing.T) {
			x, y := sc_at("s-a")
			fk_press(x, y, right = true)
			fk_pick(t, .Git_Act, int(Git_Act.Open))
			sc_settle(20)
		}
		open(t)
		testing.expect(t, git_repos_listing() && diff_view_cwd() == dir, "the folder's repositories")
		names: [dynamic]string
		defer delete(names)
		for r in git_repos_in(dir, context.temp_allocator) do append(&names, fmt.tprintf("%s@%s", r.path[len(dir) + 1:], r.branch))
		testing.expect_value(t, strings.join(names[:], " ", context.temp_allocator), "public/dockline@a-long-branch-name-that-does-not-fit-anywhere omnivolt@main mac-utility@main volt-fix@fix")
		sc_shot("git-repos")

		// The second one, then back.
		lr := g_dc.list_r
		fk_press(lr.x + 60, lr.y + 4 + GIT_ROW_H * 1.5)
		repo := fmt.tprintf("%s/omnivolt", dir)
		testing.expect_value(t, diff_view_cwd(), repo)
		diff_commits_load_now(diff_view_cwd())
		diff_git_status_load_now(diff_view_cwd())
		sc_settle(20)
		testing.expect(t, !git_repos_listing() && git_name_of_head(git_history_of()) == "main")
		sc_shot("git-repos-one")
		bx, by := git_bar_at()
		fk_press(bx + 20, by)
		testing.expect(t, diff_view_cwd() == dir, "back to the list")
		sc_settle(20)
		testing.expect(t, git_repos_listing())

		// A press under the last row picks nothing.
		fk_press(lr.x + 60, g_dc.list_r.y + 4 + GIT_ROW_H * 4.5)
		testing.expect(t, diff_view_cwd() == dir)

		// A folder without any.
		delete(ts.cwd)
		ts.cwd = fmt.aprintf("%s/notes", dir)
		open(t)
		testing.expect(t, git_repos_listing() && g_dc.list_r.w == 0)
		sc_shot("git-repos-none")
	})
}

@(test)
test_fork_agent_cards :: proc(t: ^testing.T) {
	testing.expect_value(t, card_line(" hermes -p steve\nrm x\x1b ", 64), "hermes -p steve rm x")
	fk_run(t, "fork-cards", proc(t: ^testing.T) {
		home := os.get_env("HOME", context.allocator)
		shell := os.get_env("SHELL", context.allocator)
		os.set_env("SHELL", "/bin/bash")
		defer {os.set_env("SHELL", shell); delete(shell); delete(home)}
		_ = os.make_directory_all(fmt.tprintf("%s/work", home))
		_ = os.write_entire_file(fmt.tprintf("%s/.bash_profile", home), transmute([]u8)fmt.tprintf("hermes() {{ echo \"$PWD $*\" >> '%s/started'; }}\n", home))
		started :: proc(home: string, lines: int) -> string { // once it has that many lines
			for _ in 0 ..< 500 {
				b, _ := os.read_entire_file_from_path(fmt.tprintf("%s/started", home), context.temp_allocator)
				if strings.count(string(b), "\n") >= lines do return string(b)
				sc_frame()
				time.sleep(10 * time.Millisecond)
			}
			return ""
		}
		face :: proc(i: int) -> Rect {return sc_geom().sbg.card_r[i]}
		row_of :: proc() -> int {return g_app.active_agent}

		testing.expect(t, sc_geom().sbg.card_new_r.w == 0, "no agent, no row")
		sg := sc_geom()
		fk_press(sg.list_vp_r.x + 60, sg.list_vp_r.y + sg.list_vp_r.h - 60, right = true)
		fk_pick(t, .Card_Act, int(Card_Act.New))
		if !testing.expect(t, card_form_on_top(&g_app), "the form is open") do return
		sc_key(.Enter)
		testing.expect(t, card_form_on_top(&g_app) && len(g_cards.list) == 0, "a card needs a name and a command")
		sc_text("Steve")
		sc_key(.Tab)
		sc_text("Mac specialist")
		sc_key(.Tab)
		sc_text("hermes -p steve")
		sc_key(.Tab)
		sc_text("~/nowhere")
		sc_settle(20)
		sc_shot("cards-form-wrong")
		sc_key(.Enter)
		testing.expect(t, card_form_on_top(&g_app) && g_card_form.no_folder, "a folder that is not there is not kept")
		sc_key(.A, MOD_CMD)
		sc_text("~/work")
		fk_hit(tint_swatch_rect(g_card_form.tint_r, 2))
		sc_shot("cards-form")
		sc_key(.Enter)
		sc_settle(20)
		if !testing.expect_value(t, len(g_cards.list), 1) do return
		c := &g_cards.list[0]
		testing.expect(t, c.name == "Steve" && c.role == "Mac specialist" && c.command == "hermes -p steve" && c.folder == "~/work" && c.tint == 2)

		rows := g_app.agent_count
		fk_hit(face(0))
		testing.expect(t, strings.has_suffix(started(home, 1), "/work -p steve\n"), "typed in the card's folder")
		testing.expect(t, g_app.agent_count == rows + 1 && card_of(&g_app, row_of()) == 0)
		sc_settle(40)
		testing.expect_value(t, agent_title(&g_app.agents[row_of()], .EN), "Steve")
		first := strings.clone(agent_id(&g_app.agents[row_of()]))
		defer delete(first)
		testing.expect_value(t, card_command_of(first), "hermes -p steve") // what the terminal service types after a restart
		testing.expect_value(t, card_command_of("s-a"), "")

		// Another session, then the face goes to the one it has, from any profile.
		select_agent(&g_app, find_agent_idx_by_id(&g_app, "s-a"))
		sc_settle(12)
		prof_go(&g_app, 0)
		sc_settle(60)
		testing.expect(t, face(0).w > 0, "the faces are the same in every profile")
		fk_hit(face(0))
		sc_settle(60)
		testing.expect(t, g_app.agent_count == rows + 1 && agent_id(&g_app.agents[row_of()]) == first && g_prof.active == 1, "shown, not opened again")
		fk_press(face(0).x + 13, face(0).y + 13, right = true)
		sc_shot("cards-menu")
		fk_pick(t, .Card_Act, int(Card_Act.Start))
		testing.expect(t, len(started(home, 2)) > 0 && g_app.agent_count == rows + 2, "New session opens another")

		// A second agent, with a picture.
		fk_hit(sc_geom().sbg.card_new_r)
		sc_text("Jarvis Home")
		g_card_form.focus = .Command
		sc_text("ssh zima")
		testing.expect_value(t, card_keep_picture(fmt.tprintf("%s/.bash_profile", home)), "")
		kept := strings.clone(card_keep_picture(#directory + "/../assets/icon.png"))
		defer delete(kept)
		testing.expect(t, strings.has_suffix(kept, ".png") && os.exists(fmt.tprintf("%s/%s", card_faces_dir(), kept)))
		g_card_form.pic_n, g_card_form.pic_new = copy(g_card_form.pic[:], kept), true
		sc_settle(20)
		sc_shot("cards-form-picture")
		fk_hit(g_card_form.save_r)
		sc_settle(20)
		if !testing.expect_value(t, len(g_cards.list), 2) do return
		sc_shot("cards-dark")
		g_app.dark_mode = false
		sc_settle(40)
		sc_shot("cards-light")
		g_app.dark_mode = true
		fk_press(face(1).x + 13, face(1).y + 13, right = true)
		fk_pick(t, .Card_Act, int(Card_Act.Left))
		testing.expect(t, g_cards.list[0].name == "Jarvis Home" && card_of(&g_app, row_of()) == 1, "sessions follow their card")

		// Read back as written, and a damaged file is left alone.
		saved := strings.clone(card_json(&g_cards))
		defer delete(saved)
		card_load()
		testing.expect(t, card_json(&g_cards) == saved || len(g_cards.sessions) > 1) // a map has no order
		testing.expect(t, len(g_cards.list) == 2 && g_cards.list[1].tint == 2 && len(g_cards.sessions) == 2 && !g_cards.unread)

		// A new name reaches the open sessions.
		fk_press(face(1).x + 13, face(1).y + 13, right = true)
		fk_pick(t, .Card_Act, int(Card_Act.Edit))
		sc_key(.A, MOD_CMD)
		sc_text("Stevie")
		sc_key(.Enter)
		sc_settle(40)
		testing.expect_value(t, agent_title(&g_app.agents[row_of()], .EN), "Stevie")

		// ⌘K finds them by name, and by role.
		out: [48]Cmd_Entry
		testing.expect(t, card_cmd_append(&g_app, "special", &out, 0) == 1 && out[0].search_idx == 1)

		card_replace_session(first, "s-b")
		testing.expect(t, card_of(&g_app, find_agent_idx_by_id(&g_app, "s-b")) == 1 && card_of(&g_app, find_agent_idx_by_id(&g_app, first)) < 0)

		// Removed: its sessions stay, its picture goes.
		fk_press(face(0).x + 13, face(0).y + 13, right = true)
		fk_pick(t, .Card_Act, int(Card_Act.Remove))
		testing.expect(t, len(g_cards.list) == 1 && !os.exists(fmt.tprintf("%s/%s", card_faces_dir(), kept)))
		card_remove(&g_app, 0)
		sc_settle(12)
		testing.expect(t, sc_geom().sbg.card_new_r.w == 0 && len(g_cards.sessions) == 0 && g_app.agent_count == rows + 2)

		// Its folder gone, the form asks for another instead of starting the command elsewhere.
		_ = card_put(&g_app, {id = "x", name = "Gone", command = "hermes -p gone", folder = "~/gone"})
		sc_settle(2)
		fk_hit(face(0))
		testing.expect(t, card_form_on_top(&g_app) && g_card_form.no_folder && g_card_form.focus == .Folder && g_app.agent_count == rows + 2)
		sc_key(.Escape)

		// A file from a later version is left alone, and the form says so; a damaged one is set aside.
		LATER :: `{"version":2,"agents":[]}`
		_ = os.write_entire_file(card_file(), transmute([]u8)string(LATER))
		card_load()
		card_form_open(&g_app, -1)
		sc_settle(12)
		sc_text("Steve")
		g_card_form.focus = .Command
		sc_text("hermes -p steve")
		sc_key(.Enter)
		sc_key(.Enter)
		b, _ := os.read_entire_file_from_path(card_file(), context.temp_allocator)
		testing.expect(t, card_form_on_top(&g_app) && g_card_form.not_saved && len(g_cards.list) == 1 && string(b) == LATER)
		sc_settle(12)
		sc_shot("cards-form-not-saved")
		sc_key(.Escape)
		_ = os.write_entire_file(card_file(), transmute([]u8)string("{oops"))
		card_load()
		testing.expect(t, !g_cards.unread && !os.exists(card_file()) && card_save())
		_ = os.write_entire_file(card_file(), transmute([]u8)string(`{"version":1,"agents":[{"name":"By hand"},{"name":"Another","picture":"../state.json"}]}`))
		card_load()
		testing.expect(t, len(g_cards.list) == 2 && g_cards.list[1].picture == "" && g_cards.list[0].id != g_cards.list[1].id)
	})
}
