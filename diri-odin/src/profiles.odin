package diri

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"

// Profiles (vkarcher fork): Pro and Perso, each a set of sidebar folders and sessions. The sidebar
// lists only the active profile's; the other's sessions keep running and signal when they need you.
// Kept in ~/.diri-odin/profiles.json:
//   {"version":1,"profiles":["Pro","Perso"],"active":"Perso","last":{"Pro":"<id>"},"sessions":{"<id>":"Pro"}}
// A folder names its profile in sections.json ("profile"; none = the last profile). A session in a
// folder is in the folder's profile; any other is in the profile it was first listed under, kept in
// "sessions". A child rides with its parent.

PROF_MAX :: 4

Prof_State :: struct {
	names:    [dynamic]string,
	active:   int,
	last:     [PROF_MAX]string, // each profile's last open session
	sessions: map[string]int,  // session id -> profile, for sessions outside folders
	dot:      [PROF_MAX]Sbg_Dot, // the strongest signal of each profile's sessions (sbg_rebuild)
	pending:  string, // the session last selected, resolved at the next rebuild (prof_filter)
}

g_prof: Prof_State

prof_file :: proc() -> string {
	return fmt.tprintf("%s/profiles.json", diri_data_dir(context.temp_allocator))
}

prof_load :: proc() {
	context.allocator = runtime.heap_allocator()
	defer if len(g_prof.names) == 0 {
		append(&g_prof.names, strings.clone("Pro"), strings.clone("Perso"))
		g_prof.active = 1 // what Diri held before profiles is in Perso
	}
	path := prof_file()
	fi, ferr := os.lstat(path, context.temp_allocator)
	if ferr != nil || fi.type != .Regular || fi.size > 1 << 20 do return
	data, err := os.read_entire_file_from_path(path, context.temp_allocator)
	if err != nil do return
	prof_parse(data)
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

// sbg_rebuild, once parents are known: files new sessions under the active profile, hides the other
// profiles' rows, and keeps each profile's strongest signal for the switch.
prof_filter :: proc(app: ^App_State) {
	if !prof_enabled() do return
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
		if d := sbg_dot_for(st, c.woke[i]); d > g_prof.dot[p] && c.section[i] != .Hidden && c.section[i] != .Settled && c.section[i] != .Snoozed do g_prof.dot[p] = d
		if p != g_prof.active do c.section[i] = .Hidden
	}
	if added do prof_save()
}

// Shows profile `p`: its last session, or the home screen when it has none.
prof_switch :: proc(app: ^App_State, p: int) {
	if p < 0 || p >= len(g_prof.names) || p == g_prof.active do return
	g_prof.active = p
	prof_save()
	sbg_mark_dirty(app, true)
	app.sidebar_scroll.offset = 0
	if i := find_agent_idx_by_id(app, g_prof.last[p]); i >= 0 && !app.agents[i].archived && prof_of_agent(app, i) == p {
		select_agent(app, i)
	} else {
		g := app.active_agent >= 0 && app.active_agent < app.agent_count ? app.agents[app.active_agent].group : app.new_chat_group
		if si := psec_of_group(app, g); si >= 0 && prof_of_folder(si) != p do g = -1 // else the new session lands in the other profile
		start_new_chat_home(app, g)
	}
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

// After a move: the open session stays in view, so the sidebar follows it to its new profile.
prof_follow_selection :: proc(app: ^App_State) {
	sbg_mark_dirty(app, true)
	if app.active_agent < 0 || app.active_agent >= app.agent_count do return
	prof_set_str(&g_prof.pending, agent_id(&app.agents[app.active_agent]))
}

// "Move to <profile>" for every profile but the one shown, at action `act`.
prof_ctx_items :: proc(app: ^App_State, act: Ctx_Action, out: ^[CTX_MENU_MAX]Ctx_Menu_Item, n: ^int) {
	for name, p in g_prof.names {
		if p == g_prof.active || n^ >= CTX_MENU_MAX - 1 do continue
		out[n^] = Ctx_Menu_Item{act, fmt.tprintf(MOVE_STRINGS[app.locale][.Move_To], name), false, p}
		n^ += 1
	}
}

// ── The switch at the top of the sidebar ────────────────────────────────────

// The profile under `x` in the switch drawn at `r`.
prof_switch_hit :: proc(r: Rect, x: f32) -> int {
	n := len(g_prof.names)
	if n == 0 || r.w <= 0 do return -1
	return clamp(int((x - r.x) / (r.w / f32(n))), 0, n - 1)
}

// "Pro | Perso": the active part filled, a dot on another part whose sessions need you.
prof_draw_switch :: proc(dl: ^Draw_List, app: ^App_State, r: Rect, th: ^Theme, sm: Size_Metrics, mx, my: f32, blocked: bool) {
	n := len(g_prof.names)
	if n < 2 do return
	draw_rect(dl, r, surface_color(th, 1), r.h * 0.5, th.border, 1.0)
	pw := r.w / f32(n)
	hov := !blocked && rect_contains(r, mx, my) ? prof_switch_hit(r, mx) : -1
	for name, p in g_prof.names {
		pr := Rect{r.x + pw * f32(p) + 2, r.y + 2, pw - 4, r.h - 4}
		if p == g_prof.active {
			draw_rect(dl, pr, th.active_fill, pr.h * 0.5)
		} else if p == hov {
			draw_rect(dl, pr, th.hover_fill, pr.h * 0.5)
		}
		tw := measure_text(name, sm.body_pt - 0.5, .Medium)
		tx := pr.x + (pr.w - tw) * 0.5
		draw_text_centered_y(dl, name, tx, pr, sm.body_pt - 0.5, p == g_prof.active ? th.text : th.text_secondary, .Medium)
		if d := g_prof.dot[p]; p != g_prof.active && d >= .Unread {
			draw_rect(dl, Rect{tx + tw + 5, pr.y + pr.h * 0.5 - 3, 6, 6}, sbg_dot_color(d, th), 3)
		}
	}
}

// ── Two-finger sideways swipe on the sidebar ────────────────────────────────
// The list follows the fingers; past a third of the sidebar, letting go shows the next profile, whose
// list slides in from the side the fingers came from. With no profile that way it resists. This takes
// the place of the row swipes (sidebar_swipe.odin), whose actions stay in the row menu.

PROF_SWIPE_COMMIT :: f32(0.30) // share of the sidebar width that switches on release

Prof_Swipe :: struct {
	mode:  Sb_Swipe_Mode,
	acc_x: f32,
	acc_y: f32,
	raw:   f32, // finger travel since the swipe locked; < 0 = towards the next profile
	armed: bool,
	ate:   bool, // this gesture was a swipe: swallow its momentum too
	off:   Spring, // drawn offset of the list
}

g_prof_swipe: Prof_Swipe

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
	case .None:
		return false
	case .Momentum:
		return s.ate
	case .Began:
		s.mode, s.acc_x, s.acc_y, s.raw, s.ate, s.armed = .Scrolling, 0, 0, 0, false, false
		s.off.target = 0 // a gesture whose end never came must not keep the list shifted
		if !list_ok || !rect_contains(sg.list_vp_r, ev.x, ev.y) || app.sb_drag.active do return false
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
		if s.armed && Scroll_Phase(ev.phase) == .Ended {
			prof_switch(app, prof_swipe_target(s.raw))
			s.off.value += s.raw < 0 ? w : -w // the new list comes in from the other side
		}
		s.armed = false
		if sb_swipe_reduce_motion() do s.off = spring_init(0)
		return true
	}
	return false
}

// Springs the list into place. True while it moves.
prof_swipe_tick :: proc(dt: f32) -> bool {
	s := &g_prof_swipe
	if s.mode == .Swiping do return false
	return spring_step(&s.off, dt, 0.22)
}

prof_swipe_offset :: proc() -> f32 {return g_prof_swipe.off.value}

// ── A passing notice when the other profile needs you ───────────────────────
// Bottom right of the window, styled like the feature tips: "<session>" over "Waiting in Pro". A click
// opens that session (its profile comes along); it leaves after a few seconds, or as soon as the session
// no longer waits or its profile is shown.

PROF_NOTICE_SEC :: f32(8)
PROF_NOTICE_W   :: f32(260)
PROF_NOTICE_H   :: f32(52)

Prof_Notice :: struct {
	id:      [64]u8,
	id_len:  int,
	profile: int,
	until:   f32, // app.elapsed_sec when it leaves
	vis:     Spring,
	r:       Rect,
}

g_prof_notice: Prof_Notice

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
	if i < 0 || sbg_dot_for(resolve_agent_status(&app.agents[i]), false) != .Attention do return -1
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
	ft_draw_surface_alpha(dl, n.r, 14, th, a, hov) // feature_tips.odin: the same floating card
	title := idx >= 0 ? agent_title(&app.agents[idx], app.locale) : ""
	dot := Rect{n.r.x + 16, n.r.y + n.r.h * 0.5 - 3.5, 7, 7}
	draw_rect(dl, dot, ff_alpha(th.status_waiting, a), 3.5)
	tx := n.r.x + 32
	tw := n.r.w - 32 - 14
	draw_text_ellipsized(dl, title, tx, Rect{tx, n.r.y + 9, tw, 18}, tw, 12.5, ff_alpha(th.text, a), .Medium)
	draw_text_ellipsized(dl, fmt.tprintf(PROF_WAITING_IN[app.locale], prof_name(n.profile)), tx, Rect{tx, n.r.y + 27, tw, 16}, tw, 11.5, ff_alpha(th.text_secondary, a), .Regular)
	if idx >= 0 && !moving do diri_os_request_render_after(f64(n.until - app.elapsed_sec) * 1000 + 50) // to leave on time
	return moving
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
