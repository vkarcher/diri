package diri

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

// Folders: named groups of sessions in the sidebar ("Work", "Personal"), like a terminal's tab
// groups, each folded on its own and optionally tinted. Kept in ~/.diri-odin/sections.json:
//   {"version":1,"sections":[{"name":"Work","collapsed":false,"tint":"sage",
//     "projects":["/path", …],"sessions":["<session id>", …],"order":["<session id>", …]}, …]}
// A session sits in the folder that lists its id, else in the folder that lists its project folder;
// a folder lists its sessions flat, with no project rows. The file can be written by hand or by a
// script while Diri is closed; it is read once at startup and written off the main thread after a
// change. Projects in no folder keep their place below the folders. A path or id listed twice
// stays in the first folder.

PSEC_MAX :: 16
PSEC_PROJECT_OUT :: -2 // Move_To_Section arg: the session's whole project leaves its folder
PSEC_NAME_MAX :: 64

Proj_Section :: struct {
	name:      string,
	collapsed: bool,
	tint:      int, // index in PSEC_TINTS, 0 = none
	paths:     [dynamic]string,
	sessions:  [dynamic]string, // session ids placed here by hand, whatever their project
	order:     [dynamic]string, // session ids in the order dragged (sidebar_order.odin); the rest follow
	profile:   string,          // profiles.odin: the profile it belongs to, "" = the last one
}

// Muted tints only: they sit behind a whole folder at a low opacity.
Psec_Tint :: struct {
	key: string, // in sections.json
	rgb: [3]f32,
}

PSEC_TINTS := [?]Psec_Tint {
	{"", {0, 0, 0}},
	{"slate", {0.48, 0.53, 0.58}},
	{"sage", {0.54, 0.60, 0.48}},
	{"sand", {0.66, 0.59, 0.48}},
	{"brick", {0.60, 0.44, 0.38}},
	{"plum", {0.55, 0.46, 0.56}},
	{"mist", {0.48, 0.56, 0.61}},
	{"moss", {0.44, 0.54, 0.49}},
	{"ink", {0.42, 0.44, 0.53}},
}

psec_tint_color :: proc(t: int, alpha: f32) -> Color {
	if t <= 0 || t >= len(PSEC_TINTS) do return {}
	c := PSEC_TINTS[t].rgb
	return Color{c[0], c[1], c[2], alpha}
}

// Strings owned (heap).
when ODIN_TEST {
	@(thread_local) g_psec: [dynamic]Proj_Section // tests run side by side
} else {
	g_psec: [dynamic]Proj_Section
}
g_psec_writing: bool
g_psec_write_again: bool

psec_file :: proc() -> string {
	return fmt.tprintf("%s/sections.json", diri_data_dir(context.temp_allocator))
}

psec_free :: proc(s: ^Proj_Section) {
	delete(s.name)
	for p in s.paths do delete(p)
	delete(s.paths)
	for p in s.sessions do delete(p)
	delete(s.sessions)
	for p in s.order do delete(p)
	delete(s.order)
	delete(s.profile)
}

psec_clear :: proc(list: ^[dynamic]Proj_Section) {
	for &s in list^ do psec_free(&s)
	clear(list)
}

psec_parse :: proc(data: []u8, out: ^[dynamic]Proj_Section) {
	v, err := json.parse(data, allocator = context.temp_allocator)
	if err != nil do return
	o, ok := v.(json.Object)
	if !ok do return
	arr, aok := o["sections"].(json.Array)
	if !aok do return
	for item in arr {
		if len(out^) >= PSEC_MAX do break
		so, sok := item.(json.Object)
		if !sok do continue
		name, nok := so["name"].(json.String)
		if !nok || len(strings.trim_space(string(name))) == 0 do continue
		s := Proj_Section{name = strings.clone(clip_utf8(strings.trim_space(string(name)), PSEC_NAME_MAX))}
		if c, cok := so["collapsed"].(json.Boolean); cok do s.collapsed = bool(c)
		if t, tok := so["tint"].(json.String); tok do for pt, k in PSEC_TINTS do if k > 0 && pt.key == string(t) do s.tint = k
		if pr, pok := so["profile"].(json.String); pok do s.profile = strings.clone(clip_utf8(string(pr), PSEC_NAME_MAX))
		if ss, sok2 := so["sessions"].(json.Array); sok2 {
			for sv in ss {
				id, is_s := sv.(json.String)
				if !is_s || len(id) == 0 || len(id) > 64 || psec_list_find_session(out^[:], string(id)) >= 0 || slice.contains(s.sessions[:], string(id)) do continue
				append(&s.sessions, strings.clone(string(id)))
			}
		}
		if ss, sok2 := so["order"].(json.Array); sok2 {
			for sv in ss {
				id, is_s := sv.(json.String)
				if !is_s || len(id) == 0 || len(id) > 64 || slice.contains(s.order[:], string(id)) do continue
				append(&s.order, strings.clone(string(id)))
			}
		}
		if ps, pok := so["projects"].(json.Array); pok {
			for pv in ps {
				p, is_s := pv.(json.String)
				key := strings.trim_right(string(p), "/")
				if !is_s || len(key) == 0 || len(key) > 1024 || psec_list_find(out^[:], key) >= 0 || slice.contains(s.paths[:], key) do continue
				append(&s.paths, strings.clone(key))
			}
		}
		append(out, s)
	}
}

psec_json :: proc(list: []Proj_Section, allocator := context.temp_allocator) -> string {
	sb := strings.builder_make(allocator)
	strings.write_string(&sb, "{\"version\":1,\"sections\":[")
	for s, i in list {
		if i > 0 do strings.write_byte(&sb, ',')
		strings.write_string(&sb, "{\"name\":")
		json_write_str(&sb, s.name)
		fmt.sbprintf(&sb, ",\"collapsed\":%v", s.collapsed)
		if s.tint > 0 && s.tint < len(PSEC_TINTS) do fmt.sbprintf(&sb, ",\"tint\":\"%s\"", PSEC_TINTS[s.tint].key)
		if len(s.profile) > 0 {
			strings.write_string(&sb, ",\"profile\":")
			json_write_str(&sb, s.profile)
		}
		strings.write_string(&sb, ",\"projects\":[")
		for p, k in s.paths {
			if k > 0 do strings.write_byte(&sb, ',')
			json_write_str(&sb, p)
		}
		strings.write_string(&sb, "],\"sessions\":[")
		for p, k in s.sessions {
			if k > 0 do strings.write_byte(&sb, ',')
			json_write_str(&sb, p)
		}
		strings.write_string(&sb, "]")
		if len(s.order) > 0 {
			strings.write_string(&sb, ",\"order\":[")
			for p, k in s.order {
				if k > 0 do strings.write_byte(&sb, ',')
				json_write_str(&sb, p)
			}
			strings.write_byte(&sb, ']')
		}
		strings.write_byte(&sb, '}')
	}
	strings.write_string(&sb, "]}\n")
	return strings.to_string(sb)
}

psec_load :: proc() {
	path := psec_file()
	fi, err := os.lstat(path, context.temp_allocator)
	if err != nil || fi.type != .Regular || fi.size > 1 << 20 do return
	data, rerr := os.read_entire_file_from_path(path, context.temp_allocator)
	if rerr != nil do return
	context.allocator = runtime.heap_allocator()
	psec_parse(data, &g_psec)
}

// Section holding project folder `key`, or -1.
psec_list_find :: proc(list: []Proj_Section, key: string) -> int {
	for s, i in list do if slice.contains(s.paths[:], key) do return i
	return -1
}

psec_list_find_session :: proc(list: []Proj_Section, id: string) -> int {
	for s, i in list do if slice.contains(s.sessions[:], id) do return i
	return -1
}

// The folder session `idx` is listed in, -1 = none; `own` when its id is placed there by hand.
psec_of_agent :: proc(app: ^App_State, idx: int) -> (si: int, own: bool) {
	if id := agent_id(&app.agents[idx]); len(id) > 0 {
		if si = psec_list_find_session(g_psec[:], id); si >= 0 do return si, true
	}
	return psec_of_group(app, app.agents[idx].group), false
}

// The folder session `idx` is drawn in: a child not placed by hand rides with its top parent.
psec_shown_folder :: proc(app: ^App_State, idx: int) -> (si: int, own: bool) {
	si, own = psec_of_agent(app, idx)
	if own do return
	root := idx
	for steps := 0; steps < 8 && int(app.sbg.parent[root]) >= 0; steps += 1 do root = int(app.sbg.parent[root])
	if root != idx do si, _ = psec_of_agent(app, root)
	return
}

// The folder a row is listed in, -1 = none: it leaves project drags alone and reorders within it.
psec_row_folder :: proc(app: ^App_State, idx: int) -> int {
	if idx < 0 || idx >= app.agent_count || app.sbg.section[idx] != .Active do return -1
	si, _ := psec_shown_folder(app, idx)
	return si
}

// A project's folder without its trailing slash, "" when it has none: what sections.json lists.
psec_group_key :: proc(app: ^App_State, grp: int) -> string {
	if grp < 0 || grp >= app.group_count || app.groups[grp].path_len <= 0 do return ""
	return strings.trim_right(string(app.groups[grp].path_buf[:app.groups[grp].path_len]), "/")
}

psec_of_group :: proc(app: ^App_State, grp: int) -> int {
	key := psec_group_key(app, grp)
	if len(key) == 0 do return -1
	return psec_list_find(g_psec[:], key)
}

// Puts project `grp` in section `si` (-1 = in none), out of the one it was in.
psec_move :: proc(app: ^App_State, grp, si: int) {
	key := psec_group_key(app, grp)
	if len(key) == 0 || si >= len(g_psec) do return
	context.allocator = runtime.heap_allocator()
	for &s in g_psec do psec_drop(&s.paths, key)
	if si >= 0 do append(&g_psec[si].paths, strings.clone(key))
	psec_prune(app)
}

// Puts session `idx` in folder `si` by hand (-1 = back to its project's folder).
psec_move_session :: proc(app: ^App_State, idx, si: int) {
	if idx < 0 || idx >= app.agent_count || si >= len(g_psec) do return
	id := agent_id(&app.agents[idx])
	context.allocator = runtime.heap_allocator()
	for &s in g_psec do psec_drop(&s.sessions, id)
	if shown, _ := psec_shown_folder(app, idx); si >= 0 && si != shown && len(id) > 0 do append(&g_psec[si].sessions, strings.clone(id))
	psec_prune(app)
}

// Session `new` takes `old`'s place in the folders (session_swap.odin).
psec_replace_session :: proc(app: ^App_State, old, new: string) {
	context.allocator = runtime.heap_allocator()
	hit := false
	for &s in g_psec do for list in ([2][]string{s.sessions[:], s.order[:]}) do for &id in list do if id == old {
		delete(id)
		id = strings.clone(new)
		hit = true
	}
	if hit do psec_changed(app)
}

// Folder `si` shows sessions `ids` first, in that order (a drag in the sidebar, sidebar_order.odin).
// Which folder a session is in does not change.
psec_set_order :: proc(app: ^App_State, si: int, ids: []string) {
	if si < 0 || si >= len(g_psec) do return
	context.allocator = runtime.heap_allocator()
	s := &g_psec[si]
	for p in s.order do delete(p)
	clear(&s.order)
	for id in ids do append(&s.order, strings.clone(id))
	psec_changed(app)
}

@(private = "file")
psec_drop :: proc(list: ^[dynamic]string, key: string) {
	if k, ok := slice.linear_search(list[:], key); ok {
		delete(list[k])
		ordered_remove(list, k)
	}
}

// Drops folders left with nothing (no header would list them), then saves.
@(private = "file")
psec_prune :: proc(app: ^App_State) {
	for i := len(g_psec) - 1; i >= 0; i -= 1 do if len(g_psec[i].paths) == 0 && len(g_psec[i].sessions) == 0 {
		psec_free(&g_psec[i])
		ordered_remove(&g_psec, i)
	}
	psec_changed(app)
}

// Renames folder `si`; an empty name keeps the old one.
psec_rename :: proc(app: ^App_State, si: int, name: string) {
	t := strings.trim_space(name)
	if si < 0 || si >= len(g_psec) || len(t) == 0 do return
	context.allocator = runtime.heap_allocator()
	delete(g_psec[si].name)
	g_psec[si].name = strings.clone(clip_utf8(t, PSEC_NAME_MAX))
	psec_changed(app)
}

psec_set_tint :: proc(app: ^App_State, si, t: int) {
	if si < 0 || si >= len(g_psec) || t < 0 || t >= len(PSEC_TINTS) do return
	g_psec[si].tint = t
	psec_changed(app)
}

// The project drawn just above (dir -1) or below (dir 1) `grp` within its section, or -1.
psec_neighbor :: proc(app: ^App_State, grp, dir: int) -> int {
	sec := psec_of_group(app, grp)
	for g := grp + dir; g >= 0 && g < app.group_count; g += dir do if psec_of_group(app, g) == sec do return g
	return -1
}

// A new folder holding project `grp` (or only session `idx` when given), named after the disk
// folder the project sits in ("Work" for ~/Work/site), with its name open for editing.
psec_new :: proc(app: ^App_State, grp: int, idx := -1) {
	key := psec_group_key(app, grp)
	if len(key) == 0 || len(g_psec) >= PSEC_MAX do return
	n0 := len(g_psec)
	name := filepath.base(filepath.dir(key))
	if len(name) == 0 || name == "/" || name == "." do name = filepath.base(key)
	context.allocator = runtime.heap_allocator()
	append(&g_psec, Proj_Section{name = strings.clone(clip_utf8(name, PSEC_NAME_MAX)), profile = strings.clone(prof_name(g_prof.active))})
	if idx >= 0 {
		psec_move_session(app, idx, len(g_psec) - 1) // prunes the new folder if the session couldn't move
	} else {
		psec_move(app, grp, len(g_psec) - 1)
	}
	if len(g_psec) == n0 + 1 do rename_start_folder(app, n0) // still there: the session or project moved in
}

// Session row menu: the other folders to move it to, or a new one.
psec_session_ctx_items :: proc(app: ^App_State, idx: int, out: ^[CTX_MENU_MAX]Ctx_Menu_Item, n: ^int) {
	// Room kept for what follows: Snooze, Settle, a move to another Mac, Unsplit, Close.
	ROOM :: FORK_MENU_MAX - 5
	if app.sbg.section[idx] != .Active || len(agent_id(&app.agents[idx])) == 0 do return
	cur, own := psec_shown_folder(app, idx)
	psec_move_to_items(app, cur, ROOM - 1, out, n)
	grp := app.agents[idx].group
	if n^ >= ROOM do return
	if own {
		out[n^] = Ctx_Menu_Item{.Move_To_Section, PSEC_STRINGS[app.locale][.Out_Of_Section], false, -1}
		n^ += 1
	} else if cur >= 0 && psec_of_group(app, grp) == cur {
		// The project put it here: take the whole project out, the only way back for its sessions.
		out[n^] = Ctx_Menu_Item{.Move_To_Section, fmt.tprintf(PSEC_STRINGS[app.locale][.Project_Out], group_label(&app.groups[grp], app.locale)), false, PSEC_PROJECT_OUT}
		n^ += 1
	} else if cur < 0 && len(g_psec) < PSEC_MAX && len(psec_group_key(app, grp)) > 0 {
		out[n^] = Ctx_Menu_Item{.New_Section, PSEC_STRINGS[app.locale][.New_Section], false, 0}
		n^ += 1
	}
}

// Project header menu: the folders to move it into, or a new one. A project in a folder has no
// header (its sessions are listed in the folder), so it is never in one here.
psec_group_ctx_items :: proc(app: ^App_State, out: ^[CTX_MENU_MAX]Ctx_Menu_Item, n: ^int) {
	psec_move_to_items(app, -1, FORK_MENU_MAX - 2, out, n)
	if len(g_psec) < PSEC_MAX && n^ < FORK_MENU_MAX - 1 {
		out[n^] = Ctx_Menu_Item{.New_Section, PSEC_STRINGS[app.locale][.New_Section], false, 0}
		n^ += 1
	}
}

// "Move to <folder>" for each folder but `skip`, while the menu has fewer than `limit` items.
@(private = "file")
psec_move_to_items :: proc(app: ^App_State, skip, limit: int, out: ^[CTX_MENU_MAX]Ctx_Menu_Item, n: ^int) {
	for si in 0 ..< len(g_psec) {
		if si == skip || prof_of_folder(si) != g_prof.active do continue // profiles.odin: the other profile's folders are out of sight
		if n^ >= limit do break // shortcut: folders past the menu's room are left out; upgrade to a submenu when people keep more than four
		out[n^] = Ctx_Menu_Item{.Move_To_Section, fmt.tprintf(MOVE_STRINGS[app.locale][.Move_To], g_psec[si].name), false, si}
		n^ += 1
	}
}

// Folder header menu: rename, the other profiles, tints, then remove.
psec_folder_ctx_items :: proc(app: ^App_State, si: int, out: ^[CTX_MENU_MAX]Ctx_Menu_Item, n: ^int) {
	out[n^] = Ctx_Menu_Item{.Rename_Section, tr(app.locale, .Ctx_Rename), false, 0}
	n^ += 1
	prof_ctx_items(app, .Section_To_Profile, out, n) // profiles.odin
	for t in 0 ..< len(PSEC_TINTS) {
		if t == g_psec[si].tint || n^ >= FORK_MENU_MAX - 1 do continue
		out[n^] = Ctx_Menu_Item{.Set_Section_Tint, t == 0 ? PSEC_STRINGS[app.locale][.No_Tint] : fmt.tprintf(PSEC_STRINGS[app.locale][.Tint], PSEC_TINT_NAMES[app.locale][t]), false, t}
		n^ += 1
	}
	out[n^] = Ctx_Menu_Item{.Remove_Section, PSEC_STRINGS[app.locale][.Remove_Section], false, 0}
	n^ += 1
}

// Puts folder `si` in profile `p` (profiles.odin).
psec_set_profile :: proc(app: ^App_State, si, p: int) {
	if si < 0 || si >= len(g_psec) || p < 0 || p >= len(g_prof.names) do return
	context.allocator = runtime.heap_allocator()
	delete(g_psec[si].profile)
	g_psec[si].profile = strings.clone(g_prof.names[p])
	psec_changed(app)
	prof_follow_selection(app) // profiles.odin
}

psec_toggle :: proc(app: ^App_State, si: int) {
	if si < 0 || si >= len(g_psec) do return
	g_psec[si].collapsed = !g_psec[si].collapsed
	psec_changed(app)
}

// Removes folder `si`; its projects and sessions go back below the folders.
psec_remove :: proc(app: ^App_State, si: int) {
	if si < 0 || si >= len(g_psec) do return
	psec_free(&g_psec[si])
	ordered_remove(&g_psec, si)
	psec_changed(app)
}

@(private = "file")
psec_changed :: proc(app: ^App_State) {
	sbg_mark_dirty(app, true)
	psec_write()
}

psec_write :: proc() {
	when ODIN_TEST do return
	if g_psec_writing {
		g_psec_write_again = true
		return
	}
	g_psec_writing = true
	body := new(string)
	body^ = strings.clone(psec_json(g_psec[:]))
	diri_os_dispatch_async_bg(psec_write_work, psec_write_done, body)
}

@(private = "file")
psec_write_work :: proc "c" (ud: rawptr) {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	body := (^string)(ud)
	diri_posix_mkdir_0700(strings.clone_to_cstring(diri_data_dir(context.temp_allocator), context.temp_allocator))
	_ = diri_atomic_write_file(strings.clone_to_cstring(psec_file(), context.temp_allocator), raw_data(body^), i32(len(body^)))
}

@(private = "file")
psec_write_done :: proc "c" (ud: rawptr) {
	context = runtime.default_context()
	body := (^string)(ud)
	delete(body^)
	free(body)
	g_psec_writing = false
	if g_psec_write_again {
		g_psec_write_again = false
		psec_write()
	}
}

// ── In the sidebar (sidebar_g.odin, sidebar_order.odin) ─────────────────────
// Folders come before the projects. A folder lists its sessions flat, like a terminal's tab group: no
// project rows, and a child row (a session an agent opened) as one more tab. Folded, it keeps what a
// folded project keeps and counts the rest.

Psec_Geom :: struct {
	psec_r:  [PSEC_MAX]Rect, // headers
	psec_n:  [PSEC_MAX]i32,  // sessions a folded folder puts away
	psec_bg: [PSEC_MAX]Rect, // the folder's whole block, behind its tint
}

// Position of session `id` in the order being dragged.
@(private = "file")
psec_live_pos :: proc(app: ^App_State, id: string) -> (int, bool) {
	o := &app.sbg.order
	for k in 0 ..< o.n do if sbsel_id_str(&o.ids[k]) == id do return k, true
	return 0, false
}

// sbg_rebuild, before the projects are counted: moves the rows of folders before the other active ones,
// as they are drawn, and starts the section after them, so the projects list only what is left to them.
psec_partition :: proc(app: ^App_State) {
	c := &app.sbg
	c.psec = {}
	if len(g_psec) == 0 do return
	Key :: struct {
		folder: int,
		a, b:   i64,
		it:     Sbg_Item,
	}
	s0, sl := int(c.sec_start[.Active]), int(c.sec_len[.Active])
	dragged := c.order.n == 0 ? -1 : psec_row_folder(app, app.sb_drag.src_idx) // its rows follow the pointer
	keys: [MAX_AGENTS]Key = ---
	rest: [MAX_AGENTS]Sbg_Item = ---
	kn, left := 0, 0
	for k in s0 ..< s0 + sl {
		it := c.items[k]
		idx := int(it.idx)
		si, _ := psec_shown_folder(app, idx)
		if si < 0 {
			rest[left] = it
			left += 1
			continue
		}
		// In the order dragged, then placed by hand in the order placed, then newest first, as in a project.
		id := agent_id(&app.agents[idx])
		ord, placed := g_psec[si].order[:], g_psec[si].sessions[:]
		p, found := slice.linear_search(ord, id)
		if si == dragged do p, found = psec_live_pos(app, id)
		q, hand := slice.linear_search(placed, id)
		it.depth, it.last = 0, false
		keys[kn] = {si, i64(len(ord) + len(placed)), -c.top_key[idx], it}
		if found do keys[kn].a, keys[kn].b = i64(p), 0
		else if hand do keys[kn].a, keys[kn].b = i64(len(ord) + q), 0
		kn += 1
	}
	slice.stable_sort_by(keys[:kn], proc(x, y: Key) -> bool {
		if x.folder != y.folder do return x.folder < y.folder
		return x.a != y.a ? x.a < y.a : x.b < y.b
	})
	copy(c.items[s0 + kn:], rest[:left])
	c.sec_start[.Active], c.sec_len[.Active] = i32(s0 + kn), i32(left)
	for key, k in keys[:kn] {
		at := s0 + k
		c.items[at] = key.it
		if c.psec[key.folder][1] == 0 do c.psec[key.folder][0] = i32(at)
		c.psec[key.folder][1] += 1
	}
}

// sbg_layout's own `emit`: one row, or the whole split it stands for.
Psec_Emit :: proc(app: ^App_State, sg: ^Sidebar_Geom, emitted: ^[MAX_SPLITS]bool, it: Sbg_Item, in_folder: bool, x, w: f32, y: ^f32, row_h, row_step, top_y, scroll: f32)

// sbg_layout: the active profile's folders, from `y_in`. Returns the y after them.
psec_layout :: proc(app: ^App_State, sg: ^Sidebar_Geom, emit: Psec_Emit, keeps: proc(app: ^App_State, idx, prev: int) -> bool, emitted: ^[MAX_SPLITS]bool, prev: int, prev_folder: ^bool, inner_x, inner_w, y_in, row_h, row_step, top_y, scroll: f32) -> f32 {
	c := &app.sbg
	g := &sg.sbg
	y := y_in
	for si in 0 ..< len(g_psec) {
		if prof_of_folder(si) != g_prof.active do continue // profiles.odin
		at, rn := int(c.psec[si][0]), int(c.psec[si][1])
		y0 := y
		y += prev_folder^ ? SBG_PROJECT_GAP - SBG_FOLDER_GAP_IN : 6
		top := y
		if c.scope != 0 && rn == 0 && !(psec_of_group(app, c.scope - 1) == si && home_draft_shows_folder(app, c.scope - 1)) {
			y = y0 // the filter shows another project: no empty header
			continue
		}
		prev_folder^ = true
		g.psec_r[si] = Rect{inner_x, y, inner_w, SBG_SHELF_H}
		y += SBG_SHELF_H + 2
		folded := g_psec[si].collapsed
		for grp in 0 ..< sg.group_count do if psec_of_group(app, grp) == si {
			if !folded || home_draft_shows_folder(app, grp) do y = home_draft_emit_row(app, sg, grp, false, inner_x, inner_w, y, row_h, row_step)
		}
		for it in c.items[at:at + rn] {
			if folded && c.scope == 0 && !keeps(app, int(it.idx), prev) {
				g.psec_n[si] += 1
				continue
			}
			rc := sg.row_count
			emit(app, sg, emitted, it, false, inner_x, inner_w, &y, row_h, row_step, top_y, scroll)
			if sg.row_count > rc do g.meta[rc].boxed = true
		}
		y += 4
		g.psec_bg[si] = Rect{inner_x, top - 2, inner_w, y - top + 2}
	}
	return y
}

// A click on a folder's header folds or unfolds it.
psec_handle_click :: proc(app: ^App_State, sg: ^Sidebar_Geom, x, y: f32) -> bool {
	for si in 0 ..< len(g_psec) do if rect_contains(sg.sbg.psec_r[si], x, y) {
		psec_toggle(app, si)
		return true
	}
	return false
}

// Folder headers: the tint behind the block, name, count when folded, chevron.
psec_draw_headers :: proc(dl: ^Draw_List, sg: ^Sidebar_Geom, app: ^App_State, th: ^Theme, mx, my: f32, hov_ok: bool, lbl_pt, vp_top, vp_bot: f32) {
	g := &sg.sbg
	for si in 0 ..< len(g_psec) {
		if b := g.psec_bg[si]; g_psec[si].tint > 0 && b.y < vp_bot && b.y + b.h > vp_top do draw_rect(dl, b, psec_tint_color(g_psec[si].tint, th.dark ? 0.10 : 0.14), 10.0)
		r := g.psec_r[si]
		if r.w <= 0 || r.y + r.h < vp_top || r.y > vp_bot do continue
		if g_rename.on && g_rename.folder == si + 1 { // session_rename.odin: the name being edited
			rename_draw(dl, app, r, r.x + 12, th)
			continue
		}
		h := hov_ok && rect_contains(r, mx, my)
		if h do draw_rect(dl, r, th.hover_fill, 8.0)
		col := h ? th.text_secondary : th.text_muted
		folded := g_psec[si].collapsed
		draw_text_ellipsized(dl, g_psec[si].name, r.x + 12, r, max(0, r.w - 70), lbl_pt, col, .Medium)
		if folded && g.psec_n[si] > 0 {
			cbuf: [12]u8
			draw_text_right(dl, fmt.bprintf(cbuf[:], "%d", g.psec_n[si]), r, 32, lbl_pt - 0.5, col, .Regular)
		}
		draw_ui_icon(dl, folded ? .Chevron_Right : .Chevron_Down, r.x + r.w - 15, r.y + r.h * 0.5, 11.0, col)
		tip_hov(h, r, tr(app.locale, folded ? .Tip_Expand : .Tip_Collapse), "", 1000 + si)
	}
}

// sbo_drag: a row in a folder trades places with every row of that folder. True when `src` or `i` is in
// one, `i` then being added to the neighbours if they share it and it is drawn: a folded folder's hidden
// rows have no place to trade.
psec_drag_sibling :: proc(app: ^App_State, sg: ^Sidebar_Geom, src, i: int, sib: []i16, sn: ^int) -> bool {
	box, of := psec_row_folder(app, src), psec_row_folder(app, i)
	if box < 0 && of < 0 do return false
	if _, drawn := sidebar_find_agent_rect(sg, i); box == of && (drawn || i == src) {
		sib[sn^] = i16(i)
		sn^ += 1
	}
	return true
}

// sbo_drop: a folder keeps the order dragged in sections.json. False outside folders.
psec_drop_order :: proc(app: ^App_State) -> bool {
	o := &app.sbg.order
	si := psec_row_folder(app, app.sb_drag.src_idx)
	if si < 0 do return false
	ids: [MAX_AGENTS]string
	for k in 0 ..< o.n do ids[k] = sbsel_id_str(&o.ids[k])
	psec_set_order(app, si, ids[:o.n])
	o.n = 0
	return true
}

// ── Words ────────────────────────────────────────────────────────────────────

Psec_Str :: enum {
	New_Section,
	Out_Of_Section,
	Remove_Section,
	Tint,
	No_Tint,
	Project_Out,
}

PSEC_STRINGS := [Locale][Psec_Str]string {
	.EN = {.New_Section = "New folder", .Out_Of_Section = "Remove from folder", .Remove_Section = "Remove folder", .Tint = "Tint: %s", .No_Tint = "No tint", .Project_Out = "Remove %s from folder"},
	.ES = {.New_Section = "Nueva carpeta", .Out_Of_Section = "Quitar de la carpeta", .Remove_Section = "Quitar carpeta", .Tint = "Tono: %s", .No_Tint = "Sin tono", .Project_Out = "Quitar %s de la carpeta"},
	.ZH = {.New_Section = "新建文件夹", .Out_Of_Section = "移出文件夹", .Remove_Section = "移除文件夹", .Tint = "色调：%s", .No_Tint = "无色调", .Project_Out = "将%s移出文件夹"},
}

PSEC_TINT_NAMES := [Locale][9]string {
	.EN = {"", "Slate", "Sage", "Sand", "Brick", "Plum", "Mist", "Moss", "Ink"},
	.ES = {"", "Pizarra", "Salvia", "Arena", "Ladrillo", "Ciruela", "Niebla", "Musgo", "Tinta"},
	.ZH = {"", "石板", "鼠尾草", "沙", "砖红", "梅", "雾", "苔", "墨"},
}
