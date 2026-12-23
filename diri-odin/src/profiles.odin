package diri

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"

// Profiles (vkarcher fork): Pro, Perso and any the person adds, each a set of sidebar folders and
// sessions. The sidebar lists only the active profile's; the others' sessions keep running and signal
// when they need you. The row at the top of the sidebar opens a menu to show, add, rename, reorder and
// delete profiles; ⌃1 to ⌃9 show them in order.
// Kept in ~/.diri-odin/profiles.json:
//   {"version":1,"profiles":["Pro","Perso"],"active":"Perso","last":{"Pro":"<id>"},"sessions":{"<id>":"Pro"}}
// A folder names its profile in sections.json ("profile"; none = the last profile). A session in a
// folder is in the folder's profile; any other is in the profile it was first listed under, kept in
// "sessions". A child rides with its parent.

PROF_MAX :: 9 // one per ⌃ digit

Prof_State :: struct {
	names:    [dynamic]string,
	active:   int,
	last:     [PROF_MAX]string, // each profile's last open session
	sessions: map[string]int,  // session id -> profile, for sessions outside folders
	dot:      [PROF_MAX]Prof_Dot, // the strongest signal of each profile's sessions (sbg_rebuild)
	pending:  string, // the session last selected, resolved at the next rebuild (prof_filter)
	unread:   bool, // profiles.json exists but could not be read: it is left as it is
}

when ODIN_TEST {
	@(thread_local) g_prof: Prof_State // tests run side by side
} else {
	g_prof: Prof_State
}

prof_file :: proc() -> string {
	return fmt.tprintf("%s/profiles.json", diri_data_dir(context.temp_allocator))
}

// False when profiles.json exists but could not be read: the defaults then stand in without being
// written into the folders (prof_settle_folders).
prof_load :: proc() -> (trusted: bool) {
	context.allocator = runtime.heap_allocator()
	defer if len(g_prof.names) == 0 {
		append(&g_prof.names, strings.clone("Pro"), strings.clone("Perso"))
		g_prof.active = 1 // what Diri held before profiles is in Perso
	}
	path := prof_file()
	fi, ferr := os.lstat(path, context.temp_allocator)
	if ferr != nil {
		g_prof.unread = os.exists(path)
		return !g_prof.unread
	}
	if fi.type != .Regular || fi.size > 1 << 20 {
		g_prof.unread = true
		return false
	}
	data, err := os.read_entire_file_from_path(path, context.temp_allocator)
	if err != nil {
		g_prof.unread = true
		return false
	}
	prof_parse(data)
	return len(g_prof.names) > 0
}

// After prof_load: a folder without a profile (made before profiles) is written into the last one, so
// adding a profile at the end does not move it.
prof_settle_folders :: proc() {
	changed := false
	for &sec in g_psec do if prof_index(sec.profile) < 0 {
		prof_set_str(&sec.profile, g_prof.names[len(g_prof.names) - 1])
		changed = true
	}
	if changed do psec_write()
}

prof_parse :: proc(data: []u8) {
	v, perr := json.parse(data, allocator = context.temp_allocator)
	if perr != nil do return
	o, ok := v.(json.Object)
	if !ok do return
	if arr, aok := o["profiles"].(json.Array); aok {
		for nv in arr {
			n, sok := nv.(json.String)
			if !sok || len(n) == 0 || len(g_prof.names) >= PROF_MAX || prof_index(string(n)) >= 0 do continue
			append(&g_prof.names, strings.clone(clip_utf8(string(n), PSEC_NAME_MAX)))
		}
	}
	if len(g_prof.names) == 0 do return
	g_prof.active = len(g_prof.names) - 1
	if a, aok := o["active"].(json.String); aok do if p := prof_index(string(a)); p >= 0 do g_prof.active = p
	if lo, lok := o["last"].(json.Object); lok {
		for k, lv in lo {
			id, sok := lv.(json.String)
			if p := prof_index(k); sok && p >= 0 && len(id) <= 64 do g_prof.last[p] = strings.clone(string(id))
		}
	}
	if so, sok := o["sessions"].(json.Object); sok {
		for id, pv in so {
			n, nok := pv.(json.String)
			if p := prof_index(string(n)); nok && p >= 0 && len(id) > 0 && len(id) <= 64 do g_prof.sessions[strings.clone(id)] = p
		}
	}
}

prof_json :: proc(allocator := context.temp_allocator) -> string {
	sb := strings.builder_make(allocator)
	strings.write_string(&sb, "{\"version\":1,\"profiles\":[")
	for n, i in g_prof.names {
		if i > 0 do strings.write_byte(&sb, ',')
		json_write_str(&sb, n)
	}
	strings.write_string(&sb, "],\"active\":")
	json_write_str(&sb, g_prof.names[g_prof.active])
	strings.write_string(&sb, ",\"last\":{")
	first := true
	for n, p in g_prof.names do if len(g_prof.last[p]) > 0 {
		if !first do strings.write_byte(&sb, ',')
		first = false
		json_write_str(&sb, n)
		strings.write_byte(&sb, ':')
		json_write_str(&sb, g_prof.last[p])
	}
	strings.write_string(&sb, "},\"sessions\":{")
	first = true
	// shortcut: ids of closed sessions stay listed (a few bytes each); prune against the daemon's list if the file grows.
	for id, p in g_prof.sessions {
		if !first do strings.write_byte(&sb, ',')
		first = false
		json_write_str(&sb, id)
		strings.write_byte(&sb, ':')
		json_write_str(&sb, g_prof.names[p])
	}
	strings.write_string(&sb, "}}\n")
	return strings.to_string(sb)
}

prof_save :: proc() {
	when ODIN_TEST do return
	if g_prof.unread do return
	body := prof_json()
	_ = diri_atomic_write_file(strings.clone_to_cstring(prof_file(), context.temp_allocator), raw_data(body), i32(len(body)))
}

// Profiles are on once there are two to switch between.
prof_enabled :: proc() -> bool {return len(g_prof.names) > 1}

@(private = "file")
prof_set_str :: proc(dst: ^string, v: string) {
	delete(dst^, runtime.heap_allocator())
	dst^ = strings.clone(v, runtime.heap_allocator())
}

// Files session `id` (outside folders) under profile `p`.
@(private = "file")
prof_assign :: proc(id: string, p: int) {
	if _, ok := g_prof.sessions[id]; ok {
		g_prof.sessions[id] = p
	} else {
		g_prof.sessions[strings.clone(id, runtime.heap_allocator())] = p
	}
}

prof_index :: proc(name: string) -> int {
	for n, i in g_prof.names do if n == name do return i
	return -1
}

prof_name :: proc(p: int) -> string {return p >= 0 && p < len(g_prof.names) ? g_prof.names[p] : ""}

// The profile folder `si` belongs to.
prof_of_folder :: proc(si: int) -> int {
	if si < 0 || si >= len(g_psec) do return g_prof.active
	if p := prof_index(g_psec[si].profile); p >= 0 do return p
	return len(g_prof.names) - 1
}

// The session whose profile `idx` follows: a split's first pane, a child's top parent.
prof_root :: proc(app: ^App_State, idx: int) -> int {
	root := idx
	if si, _ := find_split_for_agent(app, idx); si >= 0 do if f := split_first_agent(app, si); f >= 0 do root = f
	for steps := 0; steps < 8 && int(app.sbg.parent[root]) >= 0; steps += 1 do root = int(app.sbg.parent[root]) // as the rows ride
	return root
}

// The profile session `idx` is listed in. A session not seen yet is in the active one.
prof_of_agent :: proc(app: ^App_State, idx: int) -> int {
	root := prof_root(app, idx)
	if f, _ := psec_shown_folder(app, root); f >= 0 do return prof_of_folder(f)
	if p, ok := g_prof.sessions[agent_id(&app.agents[root])]; ok do return p
	return g_prof.active
}

// Whether session `idx` belongs to a profile that is not shown: closing a row must not land there.
prof_elsewhere :: proc(app: ^App_State, idx: int) -> bool {return prof_enabled() && prof_of_agent(app, idx) != g_prof.active}

// Whether project `grp` has sessions, all of them in profiles that are not shown: its name is not listed here.
prof_project_elsewhere :: proc(app: ^App_State, grp: int) -> (yes: bool) {
	for i in 0 ..< app.agent_count do if app.agents[i].group == grp {
		if !prof_elsewhere(app, i) do return false
		yes = true
	}
	return
}

// sbg_rebuild, once parents are known: files new sessions under the active profile, hides the other
// profiles' rows, and keeps each profile's strongest signal for the switch.
prof_filter :: proc(app: ^App_State) {
	if len(g_prof.names) == 0 do return // recorded with one profile too, or the next one made would take them
	if g_prof_swipe.peer_pass { // prof_draw_peer: the neighbour's list, which only hides the others
		for i in 0 ..< min(app.agent_count, MAX_AGENTS) do if prof_of_agent(app, i) != g_prof.active do app.sbg.section[i] = .Hidden
		return
	}
	prof_resolve_pending(app)
	c := &app.sbg
	g_prof.dot = {}
	added := false
	for i in 0 ..< min(app.agent_count, MAX_AGENTS) {
		id := agent_id(&app.agents[i])
		if len(id) == 0 do continue
		p := prof_of_agent(app, i)
		st := resolve_agent_status(&app.agents[i])
		if f, _ := psec_shown_folder(app, i); f < 0 && !(id in g_prof.sessions) {
			prof_assign(id, p)
			added = true
		}
		if d := prof_dot_for(st, c.woke[i]); d > g_prof.dot[p] && c.section[i] != .Hidden && c.section[i] != .Settled do g_prof.dot[p] = d
		if p != g_prof.active do c.section[i] = .Hidden
	}
	if added do prof_save()
}

// Shows profile `p` at once: its last session, else its most recent one, else the home screen.
prof_switch :: proc(app: ^App_State, p: int) {
	if p < 0 || p >= len(g_prof.names) || p == g_prof.active do return
	prof_show(app, p)
}

@(private = "file")
prof_show :: proc(app: ^App_State, p: int) {
	if g_rename.on do rename_end(app, true) // session_rename.odin: the row being renamed is about to go
	prof_cancel_slide()
	g_prof.active = p
	prof_save()
	sbg_mark_dirty(app, true)
	app.sidebar_scroll.offset = 0
	// An empty profile's home screen leaves no "Untitled" row behind, unless something is in its box.
	draft := prof_home_blank(app) ? hd_current(app) : -1
	defer if draft >= 0 && !home_draft_selected(app, draft) && !app.home_drafts.d[draft].pending do home_draft_remove(app, draft)
	i := find_agent_idx_by_id(app, g_prof.last[p])
	if i < 0 || app.agents[i].archived || prof_of_agent(app, i) != p do i = prof_latest(app, p)
	if i >= 0 {
		select_agent(app, i)
	} else { // an empty profile: the home screen, whose draft row would otherwise land in the list mid-slide
		g := app.active_agent >= 0 && app.active_agent < app.agent_count ? app.agents[app.active_agent].group : app.new_chat_group
		if si := psec_of_group(app, g); si >= 0 && prof_of_folder(si) != p do g = -1 // else the new session lands in the other profile
		start_new_chat_home(app, g)
		if prof_home_blank(app) do home_draft_remove(app, hd_current(app)) // no "Untitled" row nobody asked for
	}
}

// The home screen is shown with nothing in its box: no words, file or paste.
@(private = "file")
prof_home_blank :: proc(app: ^App_State) -> bool {
	return hd_on_home(app) && len(strings.trim_space(field_str(&app.composer_field))) == 0 && len(app.composer_attachments) == 0 && g_paste_chips.n == 0 && g_secret_chips.n == 0
}

// Profile `p`'s most recent session still in its list, -1 = none.
@(private = "file")
prof_latest :: proc(app: ^App_State, p: int) -> int {
	best := -1
	now := diri_now_unix()
	for i in 0 ..< min(app.agent_count, MAX_AGENTS) {
		a := &app.agents[i]
		if a.archived || row_dup_hidden(a) || !remote_scope_admits(a) || len(agent_id(a)) == 0 || app.sbg.parent[i] >= 0 do continue // listed top rows only, as sbg_rebuild lists them
		if app.sbg.scope > 0 && a.group != app.sbg.scope - 1 do continue
		if sbg_settled_now(app, i) || app.sbg.snoozed_until[i] > now || prof_of_agent(app, i) != p do continue
		if best < 0 || a.sort_ts > app.agents[best].sort_ts do best = i
	}
	return best
}

// select_agent: a session opened from search or a notice brings its profile along; each profile
// remembers the session last open in it.
prof_note_select :: proc(app: ^App_State, idx: int) {
	if !prof_enabled() || idx < 0 || idx >= app.agent_count do return
	id := agent_id(&app.agents[idx])
	if len(id) == 0 || id == g_prof.pending || id == g_prof.last[g_prof.active] do return
	// Resolved by prof_filter: the sidebar's links lag a session just created at the front.
	prof_set_str(&g_prof.pending, id)
	sbg_mark_dirty(app, true)
}

// prof_filter: the session last selected brings its profile along and becomes its last session.
@(private = "file")
prof_resolve_pending :: proc(app: ^App_State) {
	id := g_prof.pending
	if len(id) == 0 do return
	defer {delete(g_prof.pending, runtime.heap_allocator()); g_prof.pending = ""}
	idx := find_agent_idx_by_id(app, id)
	if idx < 0 do return
	p := prof_of_agent(app, idx)
	if p == g_prof.active && g_prof.last[p] == id do return
	if p != g_prof.active do prof_cancel_slide() // the session picked wins over a slide under way
	g_prof.active = p
	prof_set_str(&g_prof.last[p], id)
	prof_save()
}

// Moves session `idx` (outside folders) to profile `p`, with its split and children.
prof_move_session :: proc(app: ^App_State, idx, p: int) {
	if idx < 0 || idx >= app.agent_count || p < 0 || p >= len(g_prof.names) do return
	id := agent_id(&app.agents[prof_root(app, idx)])
	if len(id) == 0 do return
	prof_assign(id, p)
	prof_save()
	prof_follow_selection(app)
}

// Session `new` is listed in the profile `old` was in (session_swap.odin).
prof_replace_session :: proc(old, new: string) {
	p, ok := g_prof.sessions[old]
	if !ok do return
	prof_assign(new, p)
	prof_save()
}

// After a move: the open session stays in view, so the sidebar follows it to its new profile.
prof_follow_selection :: proc(app: ^App_State) {
	sbg_mark_dirty(app, true)
	if app.active_agent < 0 || app.active_agent >= app.agent_count do return
	prof_set_str(&g_prof.pending, agent_id(&app.agents[app.active_agent]))
}

// "Move to <profile>" for every profile but the one shown, at action `act`.
prof_ctx_items :: proc(app: ^App_State, act: Ctx_Action, out: ^[CTX_MENU_MAX]Ctx_Menu_Item, n: ^int) {
	room := FORK_MENU_MAX - (act == .Section_To_Profile ? 1 : 4) // Remove folder, or Snooze, Unsplit and Close, still follow
	for name, p in g_prof.names {
		if p == g_prof.active || n^ >= room do continue
		out[n^] = Ctx_Menu_Item{act, fmt.tprintf(MOVE_STRINGS[app.locale][.Move_To], name), false, p}
		n^ += 1
	}
}

// ── Two-finger sideways swipe on the sidebar ────────────────────────────────
// The list follows the fingers with the next profile's list beside it, like two pages. Let go past half
// the sidebar and the next one settles in; short of it, the list springs back. With no profile that
// way it resists. This takes the place of the row swipes (sidebar_swipe.odin), whose actions stay in
// the row menu.

PROF_SWIPE_COMMIT :: f32(0.5) // share of the sidebar width that switches on release
PROF_SLIDE_S :: f32(0.26) // spring response of a slide, the swipe's release included

Prof_Swipe :: struct {
	goal:  int, // 1 + the profile the list is sliding to; it is shown once the old list is half out
	w:     f32, // the sidebar width when that slide began
	from:  int, // 1 + the profile left, whose list slides out beside the new one
	from_scroll: f32, // the list scroll it was left at
	shift: f32, // prof_draw_peer: extra offset while the neighbour's list is laid out
	peer_pass: bool, // prof_draw_peer: sbg_rebuild runs for the neighbour's list
	mode:  Sb_Swipe_Mode,
	acc_x: f32,
	acc_y: f32,
	raw:   f32, // finger travel since the swipe locked; < 0 = towards the next profile
	armed: bool,
	ate:   bool, // this gesture was a swipe: swallow its momentum too
	off:   Spring, // drawn offset of the list
}

when ODIN_TEST {
	@(thread_local) g_prof_swipe: Prof_Swipe // tests run side by side
} else {
	g_prof_swipe: Prof_Swipe
}

// The profile a list moved by `raw` reveals, -1 = none that way.
prof_swipe_target :: proc(raw: f32) -> int {
	p := raw < 0 ? g_prof.active + 1 : g_prof.active - 1
	return p >= 0 && p < len(g_prof.names) ? p : -1
}

// Feeds one scroll event. True when it belongs to a swipe and must not scroll anything.
prof_swipe_event :: proc(app: ^App_State, sg: ^Sidebar_Geom, ev: Event, list_ok: bool) -> bool {
	s := &g_prof_swipe
	if !prof_enabled() do return false
	w := max(app.sidebar_width, 120)
	switch Scroll_Phase(ev.phase) {
	case .None, .Notch: // a wheel notch is never a swipe
		return false
	case .Momentum:
		return s.ate
	case .Began:
		s.mode, s.acc_x, s.acc_y, s.raw, s.ate, s.armed = .Scrolling, 0, 0, 0, false, false
		s.off.target = 0 // a gesture whose end never came must not keep the list shifted
		if s.goal > 0 { // a slide still under way ends now
			p := s.goal - 1
			s.goal = 0
			prof_switch(app, p)
			s.off = spring_init(0)
		}
		if !list_ok || !rect_contains(sg.list_vp_r, ev.x, ev.y) || sb_drag_active(&app.sb_drag) do return false
		s.mode = .Deciding
		fallthrough
	case .Changed:
		switch s.mode {
		case .Idle, .Scrolling:
			return false
		case .Deciding:
			s.acc_x += ev.dx
			s.acc_y += ev.dy
			s.mode = sb_swipe_decide(s.acc_x, s.acc_y, true)
			if s.mode != .Swiping do return false
			s.ate = true
			s.raw = s.acc_x
		case .Swiping:
			s.raw += ev.dx
		}
		s.raw = clamp(s.raw, -w, w)
		v := prof_swipe_target(s.raw) >= 0 ? s.raw : s.raw * SB_SWIPE_RUBBER
		s.off.value, s.off.target, s.off.vel = v, v, 0
		if armed := prof_swipe_target(s.raw) >= 0 && abs(s.raw) >= w * PROF_SWIPE_COMMIT; armed != s.armed {
			s.armed = armed
			haptic(armed ? .Generic : .Alignment)
		}
		return true
	case .Ended, .Cancelled:
		was := s.mode
		s.mode = .Idle
		if was != .Swiping do return false
		s.off.target = 0
		if s.armed && Scroll_Phase(ev.phase) == .Ended do prof_go(app, prof_swipe_target(s.raw))
		s.armed = false
		if sb_swipe_reduce_motion() do s.off = spring_init(0)
		return true
	}
	return false
}

// Shows profile `p` like turning a page: the list slides out toward the side the profile is on, and
// the new one follows it in. Clicks, ⌃ digits, the menu and a released swipe all come here.
prof_go :: proc(app: ^App_State, p: int) {
	s := &g_prof_swipe
	if p < 0 || p >= len(g_prof.names) do return
	if p == g_prof.active {
		prof_cancel_slide()
		return
	}
	if sb_swipe_reduce_motion() || !app.sidebar_open {
		prof_switch(app, p)
		return
	}
	s.goal = p + 1
	s.w = max(app.sidebar_width, 120)
	s.off.target = p > g_prof.active ? -s.w : s.w
	diri_os_request_render()
}

// Springs the list into place, showing the profile a slide goes to once the old list is half out.
// True while it moves.
prof_swipe_tick :: proc(app: ^App_State, dt: f32) -> bool {
	s := &g_prof_swipe
	if s.mode == .Swiping do return false
	moving := spring_step(&s.off, dt, PROF_SLIDE_S)
	if s.goal > 0 && (abs(s.off.value) >= s.w * 0.5 || !moving) {
		p := s.goal - 1
		s.goal = 0
		if p != g_prof.active && p < len(g_prof.names) {
			shift := p > g_prof.active ? s.w : -s.w // the new list sits one width further, on the far side
			from, scroll := g_prof.active, app.sidebar_scroll.offset
			prof_switch(app, p)
			s.from, s.from_scroll = from + 1, scroll
			s.off.value += shift // target and value move together: the motion goes on unbroken
		}
		s.off.target = 0
		moving = true
	}
	if !moving do s.from = 0
	return moving
}

// A slide under way stops and the list springs back in place.
@(private = "file")
prof_cancel_slide :: proc() {g_prof_swipe.goal, g_prof_swipe.from, g_prof_swipe.off.target = 0, 0, 0}

prof_swipe_offset :: proc() -> f32 {return g_prof_swipe.off.value + g_prof_swipe.shift}

// The profile whose list shows beside the moving one, -1 = none.
@(private = "file")
prof_peer :: proc() -> int {
	s := &g_prof_swipe
	p := -1
	if s.goal > 0 {
		p = s.goal - 1
	} else if s.mode == .Swiping {
		p = prof_swipe_target(s.raw)
	} else if s.from > 0 {
		p = s.from - 1
	} else if abs(s.off.value) > 0.5 {
		p = prof_swipe_target(s.off.value) // a swipe let go short of half, springing back
	}
	return p >= 0 && p < len(g_prof.names) && p != g_prof.active && len(g_prof.pending) == 0 ? p : -1
}

// The neighbour's list, kept between frames: rebuilt when the profile or the active list changes.
@(private = "file")
g_prof_peer_sbg: Sidebar_G_State
@(private = "file")
g_prof_peer_keep: Sidebar_G_State // the active list's state while the neighbour's is in place
@(private = "file")
g_prof_peer_of: [2]int // 1 + the profile g_prof_peer_sbg holds, and the active list's rebuild it follows

// Draws the neighbour profile's list one sidebar width beside the active one while a swipe or a slide
// moves them, so the two pass like pages. Nothing in it reacts to the pointer.
prof_draw_peer :: proc(dl: ^Draw_List, app: ^App_State, th: ^Theme, sm: Size_Metrics, lay: Shell_Layout, height, dt: f32) -> (anim: bool) {
	s := &g_prof_swipe
	p := prof_peer()
	if p < 0 || !app.sidebar_open || sb_drag_active(&app.sb_drag) do return false
	act := g_prof.active
	g_prof_peer_keep = app.sbg
	g_prof.active, s.peer_pass = p, true // through the layout too, which may rebuild the list
	defer g_prof.active, s.peer_pass = act, false
	if g_prof_peer_of != {p + 1, app.sbg.rebuilds} {
		sbg_rebuild(app, diri_now_unix())
		g_prof_peer_of = {p + 1, g_prof_peer_keep.rebuilds}
		app.sbg.kick = false
	} else {
		app.sbg = g_prof_peer_sbg
	}
	scroll, content_h := app.sidebar_scroll.offset, app.sidebar_scroll.content_h
	app.sidebar_scroll.offset = p == s.from - 1 ? s.from_scroll : 0
	w := max(app.sidebar_width, 120) // as prof_swipe_event and prof_go measure it
	s.shift = p > act ? w : -w
	sg := compute_sidebar_geom_in_box(app, lay.sidebar_content_x, lay.sb_top_y, lay.sidebar_full_w, 0, height, lay.sidebar_clip_r)
	s.shift = 0
	sg.sbg.scope_r, sg.sbg.sched_r, sg.sbg.psec_new_r, sg.sbg.cards = {}, {}, {}, {} // on the New row or under it, which stay still and are drawn once
	app.sidebar_scroll.content_h = sg.content_h // its own edge fades
	old := clip_push(dl, lay.sidebar_clip_r)
	_, anim = draw_sidebar_contents(dl, &sg, app, th, sm, -1e6, -1e6, true, dt, list_only = true)
	dl.clip = old
	app.sidebar_scroll.offset, app.sidebar_scroll.content_h = scroll, content_h
	g_prof_peer_sbg = app.sbg
	app.sbg = g_prof_peer_keep
	return anim
}


// ── Adding, renaming, ordering and deleting profiles ───────────────────────

// "New profile": "Profile 3", shown at once with its name ready to type.
prof_create :: proc(app: ^App_State) {
	if len(g_prof.names) >= PROF_MAX do return
	name := ""
	for k := len(g_prof.names) + 1; ; k += 1 {
		name = fmt.tprintf(PROF_NEW_NAME[app.locale], k)
		if prof_index(name) < 0 do break
	}
	append(&g_prof.names, strings.clone(name, runtime.heap_allocator()))
	prof_switch(app, len(g_prof.names) - 1)
	rename_start_profile(app, len(g_prof.names) - 1)
}

// Names profile `p`; an empty name or one another profile has is refused. Its folders follow.
prof_rename :: proc(app: ^App_State, p: int, name: string) {
	if p < 0 || p >= len(g_prof.names) do return
	t := clip_utf8(strings.trim_space(name), PSEC_NAME_MAX)
	if len(t) == 0 || prof_index(t) >= 0 do return // its own name included
	old := g_prof.names[p]
	for &sec in g_psec do if sec.profile == old do prof_set_str(&sec.profile, t)
	g_prof.names[p] = strings.clone(t, runtime.heap_allocator())
	delete(old, runtime.heap_allocator())
	psec_write()
	prof_save()
	sbg_mark_dirty(app, true)
}

// Moves profile `p` one place up (d = -1) or down (d = 1), with its ⌃ digit.
prof_move :: proc(app: ^App_State, p, d: int) {
	q := p + d
	if p < 0 || q < 0 || p >= len(g_prof.names) || q >= len(g_prof.names) do return
	g_prof.names[p], g_prof.names[q] = g_prof.names[q], g_prof.names[p]
	g_prof.last[p], g_prof.last[q] = g_prof.last[q], g_prof.last[p]
	for _, &v in g_prof.sessions {
		if v == p do v = q
		else if v == q do v = p
	}
	if g_prof.active == p do g_prof.active = q
	else if g_prof.active == q do g_prof.active = p
	g_prof_notice.until = 0
	prof_cancel_slide()
	prof_save()
	sbg_mark_dirty(app, true)
}

// Deletes profile `p`. Nothing closes: its folders and sessions go to the profile before it (the next
// one for the first), which is shown when `p` was.
prof_delete :: proc(app: ^App_State, p: int) {
	n := len(g_prof.names)
	if n < 2 || p < 0 || p >= n do return
	h0 := p == 0 ? 1 : p - 1 // the heir, before `p` is gone
	for &sec in g_psec do if sec.profile == g_prof.names[p] do prof_set_str(&sec.profile, g_prof.names[h0])
	if len(g_prof.last[h0]) == 0 do g_prof.last[h0], g_prof.last[p] = g_prof.last[p], ""
	heir := h0 > p ? h0 - 1 : h0
	for _, &v in g_prof.sessions {
		if v == p do v = heir
		else if v > p do v -= 1
	}
	shown := g_prof.active == p
	delete(g_prof.names[p], runtime.heap_allocator())
	ordered_remove(&g_prof.names, p)
	delete(g_prof.last[p], runtime.heap_allocator())
	for i in p ..< PROF_MAX - 1 do g_prof.last[i] = g_prof.last[i + 1] // dots: prof_filter recounts them
	g_prof.last[PROF_MAX - 1] = ""
	if g_prof.active > p do g_prof.active -= 1
	g_prof_notice.until = 0
	prof_cancel_slide()
	psec_write()
	if shown {
		prof_show(app, heir)
	} else {
		prof_save()
		sbg_mark_dirty(app, true)
	}
}

// ── The profile row at the top of the sidebar ──────────────────────────────
// Like the rows under it: the profile's letter, its name, a dot when another profile needs you, and the
// up-down chevrons of a menu. A click (or right-click) opens prof_menu_items under it.

prof_draw_row :: proc(dl: ^Draw_List, app: ^App_State, r: Rect, th: ^Theme, sm: Size_Metrics) {
	name := prof_name(g_prof.active)
	cx, cy := r.x + 16, r.y + r.h * 0.5
	fill := th.text
	fill[3] = th.dark ? 0.10 : 0.08
	draw_rect(dl, Rect{cx - 7, cy - 7, 14, 14}, fill, 4.0)
	buf: [8]u8
	letter := project_style_letter(name, &buf)
	lw := measure_text(letter, 9.5, .Semibold)
	draw_text_centered_y(dl, letter, cx - lw * 0.5, Rect{cx - 7, cy - 7, 14, 14}, 9.5, th.text_secondary, .Semibold)
	tx := r.x + 32
	if g_rename.on && g_rename.profile == g_prof.active + 1 {
		rename_draw(dl, app, r, tx, th) // session_rename.odin
		return
	}
	right := r.x + r.w - 16
	draw_chevrons_up_down(dl, right, cy, th.text_muted)
	dot := Prof_Dot.None
	for d, p in g_prof.dot[:len(g_prof.names)] do if p != g_prof.active && d > dot do dot = d
	end := right - 12
	if dot >= .Unread {
		draw_rect(dl, Rect{end - 6, cy - 3, 6, 6}, prof_dot_color(dot, th), 3)
		end -= 14
	}
	draw_text_ellipsized(dl, name, tx, r, max(0, end - tx), sm.body_pt - 0.5, th.text, .Medium)
}

// compute_sidebar_geom_in_box: the row, above Search, even with one profile, whose menu adds the next.
prof_layout_row :: proc(sg: ^Sidebar_Geom, x, w, y, row_h: f32) -> f32 {
	if len(g_prof.names) == 0 do return y
	sg.rows[sg.row_count] = Sidebar_Hit_Row{.Profiles, -1, -1, Rect{x, y, w, row_h}}
	sg.row_count += 1
	return y + row_h + 6.0
}

// The row's menu: every profile (the shown one checked), then what can be done to the shown one.
prof_menu_items :: proc(app: ^App_State, out: ^[CTX_MENU_MAX]Ctx_Menu_Item, n: ^int) {
	add :: proc(out: ^[CTX_MENU_MAX]Ctx_Menu_Item, n: ^int, it: Ctx_Menu_Item) {
		if n^ >= FORK_MENU_MAX do return
		out[n^] = it
		n^ += 1
	}
	a := g_prof.active
	for name, p in g_prof.names do add(out, n, Ctx_Menu_Item{.Show_Profile, name, false, p})
	if len(g_prof.names) < PROF_MAX do add(out, n, Ctx_Menu_Item{.New_Profile, PROF_STRINGS[app.locale][.New], false, 0})
	add(out, n, Ctx_Menu_Item{.Rename_Profile, PROF_STRINGS[app.locale][.Rename], false, a})
	if a > 0 do add(out, n, Ctx_Menu_Item{.Move_Up, tr(app.locale, .Ctx_Move_Up), false, a})
	if a < len(g_prof.names) - 1 do add(out, n, Ctx_Menu_Item{.Move_Down, tr(app.locale, .Ctx_Move_Down), false, a})
	if len(g_prof.names) > 1 do add(out, n, Ctx_Menu_Item{.Delete_Profile, PROF_STRINGS[app.locale][.Delete], true, a})
}

// The menu's right side for profile item `it`: a check on the shown profile, the ⌃ digit on the others.
prof_menu_decor :: proc(dl: ^Draw_List, it: Ctx_Menu_Item, ir: Rect, th: ^Theme) {
	if it.action != .Show_Profile do return
	if it.arg == g_prof.active {
		draw_text_right(dl, "✓", ir, 10, 12.0, th.text_secondary, .Regular)
	} else {
		draw_text_right(dl, keys_label(Key_Cmd(int(Key_Cmd.Profile_1) + it.arg)), ir, 10, 11.5, th.text_muted, .Regular)
	}
}

Prof_String :: enum {
	New,
	Rename,
	Delete,
}

PROF_STRINGS := [Locale][Prof_String]string {
	.EN = {.New = "New profile", .Rename = "Rename", .Delete = "Delete"},
	.ES = {.New = "Nuevo perfil", .Rename = "Renombrar", .Delete = "Eliminar"},
	.ZH = {.New = "新建资料", .Rename = "重命名", .Delete = "删除"},
}

PROF_NEW_NAME := [Locale]string {
	.EN = "Profile %d",
	.ES = "Perfil %d",
	.ZH = "资料 %d",
}

// ── A passing notice when the other profile needs you ───────────────────────
// Bottom right of the window, styled like the feature tips: "<session>" over "Waiting in Pro". A click
// opens that session (its profile comes along); it leaves after a few seconds, or as soon as the session
// no longer waits or its profile is shown.

PROF_NOTICE_SEC :: f64(8)
PROF_NOTICE_W   :: f32(260)
PROF_NOTICE_H   :: f32(52)

Prof_Notice :: struct {
	id:      [64]u8,
	id_len:  int,
	profile: int,
	until:   f64, // app.elapsed_sec when it leaves
	vis:     Spring,
	r:       Rect,
}

when ODIN_TEST {
	@(thread_local) g_prof_notice: Prof_Notice // tests run side by side
} else {
	g_prof_notice: Prof_Notice
}

// alerts_tick: session `idx` just started to need you; a notice says so when it is in another profile.
prof_notice_show :: proc(app: ^App_State, idx: int) {
	if !prof_enabled() do return
	p := prof_of_agent(app, idx)
	if p == g_prof.active do return
	n := &g_prof_notice
	n.id_len = copy(n.id[:], agent_id(&app.agents[idx]))
	n.profile = p
	n.until = app.elapsed_sec + PROF_NOTICE_SEC
	diri_os_request_render()
}

// The session the notice is about, -1 once it has nothing to say.
@(private = "file")
prof_notice_idx :: proc(app: ^App_State) -> int {
	n := &g_prof_notice
	if n.id_len == 0 || app.elapsed_sec >= n.until || n.profile == g_prof.active do return -1
	i := find_agent_idx_by_id(app, string(n.id[:n.id_len]))
	if i < 0 || prof_dot_for(resolve_agent_status(&app.agents[i]), false) != .Attention do return -1
	return i
}

// Places and draws the notice in `sheet`. True while it moves or waits to leave.
prof_notice_frame :: proc(dl: ^Draw_List, app: ^App_State, th: ^Theme, sheet: Rect, mx, my: f32, blocked: bool, dt: f32) -> bool {
	n := &g_prof_notice
	idx := prof_notice_idx(app)
	n.vis.target = idx >= 0 ? 1 : 0
	if sb_swipe_reduce_motion() do n.vis = spring_init(n.vis.target)
	moving := spring_step(&n.vis, dt, 0.20)
	a := clamp(n.vis.value, 0, 1)
	if a <= 0.004 {
		n.r, n.id_len = {}, idx >= 0 ? n.id_len : 0
		return moving
	}
	n.r = Rect{sheet.x + sheet.w - PROF_NOTICE_W - 16, sheet.y + sheet.h - PROF_NOTICE_H - 16 + (1 - a) * 6, PROF_NOTICE_W, PROF_NOTICE_H}
	hov := !blocked && idx >= 0 && rect_contains(n.r, mx, my)
	prof_draw_card(dl, n.r, 14, th, a, hov)
	title := idx >= 0 ? agent_title(&app.agents[idx], app.locale) : ""
	dot := Rect{n.r.x + 16, n.r.y + n.r.h * 0.5 - 3.5, 7, 7}
	draw_rect(dl, dot, ff_alpha(th.status_waiting, a), 3.5)
	tx := n.r.x + 32
	tw := n.r.w - 32 - 14
	draw_text_ellipsized(dl, title, tx, Rect{tx, n.r.y + 9, tw, 18}, tw, 12.5, ff_alpha(th.text, a), .Medium)
	draw_text_ellipsized(dl, fmt.tprintf(PROF_WAITING_IN[app.locale], prof_name(n.profile)), tx, Rect{tx, n.r.y + 27, tw, 16}, tw, 11.5, ff_alpha(th.text_secondary, a), .Regular)
	if idx >= 0 && !moving do diri_os_request_render_after((n.until - app.elapsed_sec) * 1000 + 50) // to leave on time
	return moving
}

// The floating card the notice sits on, and the accounts' (ccp_settings.odin).
prof_draw_card :: proc(dl: ^Draw_List, r: Rect, radius: f32, th: ^Theme, a: f32, hovered: bool) {
	if th.dark {
		draw_shadow(dl, r, radius, 18.0, 6.0, Color{0, 0, 0, 0.36 * a})
		draw_shadow(dl, r, radius, 4.0, 1.0, Color{0, 0, 0, 0.20 * a})
	} else {
		draw_shadow(dl, r, radius, 18.0, 5.0, Color{0, 0, 0, 0.075 * a})
		draw_shadow(dl, r, radius, 3.5, 1.0, Color{0, 0, 0, 0.04 * a})
	}
	fill := surface_color(th, hovered ? 4 : 3)
	border := hovered ? th.border_strong : th.border
	draw_rect(dl, r, ff_alpha(fill, a), radius, ff_alpha(border, a), 1.0)
}

prof_notice_hover_pointer :: proc(x, y: f32) -> bool {
	return g_prof_notice.vis.value > 0.4 && rect_contains(g_prof_notice.r, x, y)
}

// A click on the notice opens its session.
prof_notice_mouse_down :: proc(app: ^App_State, x, y: f32) -> bool {
	if !prof_notice_hover_pointer(x, y) || app.beh.overlay_count > 0 do return false
	if i := prof_notice_idx(app); i >= 0 do select_agent(app, i)
	g_prof_notice.until = 0
	return true
}

PROF_WAITING_IN := [Locale]string {
	.EN = "Waiting in %s",
	.ES = "Esperando en %s",
	.ZH = "在%s中等待",
}

// The strongest signal among a profile's sessions: attention > failed > unread > working.
Prof_Dot :: enum u8 {
	None,
	Working,
	Unread,
	Failed,
	Attention,
}

prof_dot_for :: proc(status: Thread_Status, woke: bool) -> Prof_Dot {
	switch status {
	case .Pending_Approval, .Awaiting_Input, .Plan_Ready:
		return .Attention
	case .Failed:
		return .Failed
	case .Completed, .Left_On:
		return .Unread
	case .Working, .Connecting:
		return .Working
	case .Idle:
	}
	return woke ? .Attention : .None
}

prof_dot_color :: proc(d: Prof_Dot, th: ^Theme) -> Color {
	switch d {
	case .Attention:
		return th.status_waiting
	case .Failed:
		return sbg_failed_color(th)
	case .Unread:
		return th.status_active
	case .None, .Working:
	}
	return th.text_muted
}
