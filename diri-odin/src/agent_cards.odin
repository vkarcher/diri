package diri

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

// Agent cards (vkarcher fork): the agents the person works with, each with a name, a face, a role, the
// command that starts it and the folder it starts in. Pressing a face shows the agent's session, or opens
// a terminal and types the command. agent_cards_ui.odin has the faces and the form.
// Kept in ~/.diri-odin/agent_cards.json, the pictures beside it in faces/:
//   {"version":1,"agents":[{"id":"18a…","name":"Steve","role":"Mac","command":"hermes -p steve",
//    "folder":"~/Developer","picture":"18a….jpg","tint":"sage"}],"sessions":{"<session id>":"18a…"}}

CARD_MAX :: 24
CARD_COMMAND_MAX :: 1000 // what a shell that is still starting takes on one line

Agent_Card :: struct {
	id, name, role, command, folder: string,
	picture: string, // a file in faces/, "" = initials
	tint:    int, // index in PSEC_TINTS, 0 = none
}

// Strings owned (heap).
Card_State :: struct {
	list:     [dynamic]Agent_Card,
	sessions: map[string]string, // session id -> card id; shortcut: closed sessions stay listed, prune them if the file grows
	unread:   bool, // agent_cards.json holds what this version cannot read or keep: it is not written over
}

when ODIN_TEST {
	@(thread_local) g_cards: Card_State // tests run side by side
} else {
	g_cards: Card_State
}

card_file :: proc() -> string {return fmt.tprintf("%s/agent_cards.json", diri_data_dir(context.temp_allocator))}

card_faces_dir :: proc() -> string {return fmt.tprintf("%s/faces", diri_data_dir(context.temp_allocator))}

card_free :: proc(c: ^Agent_Card) {
	h := runtime.heap_allocator()
	for s in ([]string{c.id, c.name, c.role, c.command, c.folder, c.picture}) do delete(s, h)
	c^ = {}
}

card_clear :: proc(s: ^Card_State) {
	h := runtime.heap_allocator()
	for &c in s.list do card_free(&c)
	delete(s.list)
	for k, v in s.sessions {
		delete(k, h)
		delete(v, h)
	}
	delete(s.sessions)
	s^ = {}
}

// One line of plain text: a command goes to a shell, where a line break would run it early.
card_line :: proc(s: string, max: int) -> string {
	b := transmute([]u8)strings.clone(s, context.temp_allocator)
	for &c in b do if c < ' ' || c == 0x7f do c = ' '
	return clip_utf8(strings.trim_space(string(b)), max)
}

card_parse :: proc(data: []u8, s: ^Card_State) -> bool {
	context.allocator = runtime.heap_allocator()
	v, err := json.parse(data, allocator = context.temp_allocator)
	if err != nil do return false
	o, ok := v.(json.Object)
	if !ok do return false
	arr, _ := o["agents"].(json.Array)
	s.unread = json_obj_int(o, "version", 1) > 1 || len(arr) > CARD_MAX
	for av, i in arr {
		a, aok := av.(json.Object)
		if !aok || len(s.list) >= CARD_MAX do continue
		id, name := json_obj_str(a, "id"), card_line(json_obj_str(a, "name"), PSEC_NAME_MAX)
		if len(id) == 0 do id = fmt.tprintf("%s-%d", card_new_id(), i) // written by hand
		if len(name) == 0 || card_find(s, id) >= 0 do continue
		pic := json_obj_str(a, "picture")
		if strings.contains_any(pic, "/\\") do pic = "" // only what faces/ holds is shown, or deleted
		c := Agent_Card {
			id      = strings.clone(id),
			name    = strings.clone(name),
			role    = strings.clone(card_line(json_obj_str(a, "role"), 128)),
			command = strings.clone(card_line(json_obj_str(a, "command"), CARD_COMMAND_MAX)),
			folder  = strings.clone(json_obj_str(a, "folder")),
			picture = strings.clone(pic),
		}
		for t, k in PSEC_TINTS do if k > 0 && t.key == json_obj_str(a, "tint") do c.tint = k
		append(&s.list, c)
	}
	so, _ := o["sessions"].(json.Object)
	for sid, cv in so {
		if cid, cok := cv.(json.String); cok && card_find(s, string(cid)) >= 0 do s.sessions[strings.clone(sid)] = strings.clone(string(cid))
	}
	return true
}

card_json :: proc(s: ^Card_State) -> string {
	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(&sb, `{"version":1,"agents":[`)
	for c, i in s.list {
		for f, k in ([][2]string{{"id", c.id}, {"name", c.name}, {"role", c.role}, {"command", c.command}, {"folder", c.folder}, {"picture", c.picture}, {"tint", PSEC_TINTS[c.tint].key}}) {
			strings.write_string(&sb, k > 0 ? "," : i > 0 ? ",{" : "{")
			json_write_str(&sb, f[0])
			strings.write_byte(&sb, ':')
			json_write_str(&sb, f[1])
		}
		strings.write_byte(&sb, '}')
	}
	strings.write_string(&sb, `],"sessions":{`)
	first := true
	for sid, cid in s.sessions {
		if !first do strings.write_byte(&sb, ',')
		first = false
		json_write_str(&sb, sid)
		strings.write_byte(&sb, ':')
		json_write_str(&sb, cid)
	}
	strings.write_string(&sb, "}}")
	return strings.to_string(sb)
}

card_load :: proc() {
	card_clear(&g_cards)
	data, err := os.read_entire_file_from_path(card_file(), context.temp_allocator)
	if err != nil do g_cards.unread = os.exists(card_file())
	else if !card_parse(data, &g_cards) do g_cards.unread = os.rename(card_file(), fmt.tprintf("%s.damaged-%s", card_file(), card_new_id())) != nil // set aside: new cards can be kept
}

// False when the cards are not on disk as they are here.
card_save :: proc() -> bool {
	if g_cards.unread do return false
	diri_posix_mkdir_0700(strings.clone_to_cstring(diri_data_dir(context.temp_allocator), context.temp_allocator))
	body := card_json(&g_cards)
	return diri_atomic_write_file(strings.clone_to_cstring(card_file(), context.temp_allocator), raw_data(body), i32(len(body))) == 0
}

card_find :: proc(s: ^Card_State, id: string) -> int {
	for c, i in s.list do if c.id == id do return i
	return -1
}

// The card session `idx` was opened from, or -1.
card_of :: proc(app: ^App_State, idx: int) -> int {
	if len(g_cards.sessions) == 0 || idx < 0 || idx >= app.agent_count do return -1
	cid, ok := g_cards.sessions[agent_id(&app.agents[idx])]
	return ok ? card_find(&g_cards, cid) : -1
}

@(private = "file")
card_forget :: proc(sid: string) {
	h := runtime.heap_allocator()
	k, v := delete_key(&g_cards.sessions, sid)
	delete(k, h)
	delete(v, h)
}

card_assign :: proc(sid, cid: string) {
	card_forget(sid)
	context.allocator = runtime.heap_allocator()
	g_cards.sessions[strings.clone(sid)] = strings.clone(cid)
}

// Session `new` takes `old`'s face (session_swap.odin).
card_replace_session :: proc(old, new: string) {
	cid, ok := g_cards.sessions[old]
	if !ok do return
	card_assign(new, strings.clone(cid, context.temp_allocator))
	card_forget(old)
	_ = card_save()
}

// Adds `c`, or puts it in place of the card with its id. Its strings are copied. False when it could not
// be written to disk.
card_put :: proc(app: ^App_State, c: Agent_Card) -> bool {
	h := runtime.heap_allocator()
	n := c
	for s in ([]^string{&n.id, &n.name, &n.role, &n.command, &n.folder, &n.picture}) do s^ = strings.clone(s^, h)
	old := ""
	if at := card_find(&g_cards, c.id); at >= 0 {
		if g_cards.list[at].picture != c.picture do old = strings.clone(g_cards.list[at].picture, context.temp_allocator)
		card_free(&g_cards.list[at])
		g_cards.list[at] = n
	} else {
		if g_cards.list.allocator.procedure == nil do g_cards.list.allocator = h
		append(&g_cards.list, n)
	}
	card_names_stale(app)
	if !card_save() do return false
	card_drop_picture(old) // not before: the file named it
	return true
}

// Its sessions stay open, without its face.
card_remove :: proc(app: ^App_State, ci: int) {
	if ci < 0 || ci >= len(g_cards.list) do return
	id := g_cards.list[ci].id
	gone := make([dynamic]string, context.temp_allocator)
	for sid, cid in g_cards.sessions do if cid == id do append(&gone, sid)
	card_names_stale(app)
	for sid in gone do card_forget(sid)
	pic := strings.clone(g_cards.list[ci].picture, context.temp_allocator)
	card_free(&g_cards.list[ci])
	ordered_remove(&g_cards.list, ci)
	if card_save() do card_drop_picture(pic)
}

card_move :: proc(ci, dir: int) {
	to := ci + dir
	if ci < 0 || ci >= len(g_cards.list) || to < 0 || to >= len(g_cards.list) do return
	g_cards.list[ci], g_cards.list[to] = g_cards.list[to], g_cards.list[ci]
	_ = card_save()
}

// ── Pictures ─────────────────────────────────────────────────────────────────

// A new name for a card or a picture.
card_new_id :: proc() -> string {return fmt.tprintf("%x", time.to_unix_nanoseconds(time.now()))}

card_drop_picture :: proc(file: string) {
	if len(file) > 0 do _ = os.remove(fmt.tprintf("%s/%s", card_faces_dir(), file))
}

// Copies picture `src`, made small, into faces/. Returns its name there, "" when it is not a picture.
card_keep_picture :: proc(src: string) -> string {
	ext := strings.to_lower(os.ext(src), context.temp_allocator)
	name := fmt.tprintf("%s%s", card_new_id(), ext)
	dst := fmt.tprintf("%s/%s", card_faces_dir(), name)
	_ = os.make_directory_all(card_faces_dir())
	when ODIN_OS == .Darwin {
		// The format stays, and with it the way up a photo says it is.
		st, _, _, err := proc_exec({command = {"/usr/bin/sips", "-Z", "192", src, "--out", dst}}, context.temp_allocator)
		if err == nil && st.exit_code == 0 && os.exists(dst) do return name
		if ext != ".svg" do return "" // sips does not read it, and Diri does
	}
	if ext != ".svg" && !attachment_is_image(src) do return ""
	return os.copy_file(dst, src) == nil ? name : ""
}

// ── Sessions ─────────────────────────────────────────────────────────────────

// Where the card's agent starts; "" when its folder is not there. No folder is the home folder.
card_dir :: proc(folder: string) -> string {
	f := strings.trim_space(folder)
	f = path_expand_home(len(f) > 0 ? f : "~") // session_project.odin
	return path_abs(f) && os.is_dir(f) ? f : ""
}

// Opens a terminal in the card's folder and types its command. Returns its row, or -1. When the folder has
// gone, the form asks for another: the command could do harm elsewhere.
card_start :: proc(app: ^App_State, ci: int) -> int {
	if ci < 0 || ci >= len(g_cards.list) do return -1
	c := g_cards.list[ci]
	dir := card_dir(c.folder)
	if len(dir) == 0 {
		card_form_open(app, ci)
		return -1
	}
	grp := len(c.folder) > 0 ? history_group_for_path(app, dir) : -1
	idx := create_terminal_session(app, grp, .Shell, dir)
	if idx < 0 do return -1
	card_assign(agent_id(&app.agents[idx]), c.id)
	_ = card_save()
	if ts := ensure_terminal_spawned(app, idx); ts != nil && len(c.command) > 0 do term_write_str(ts, fmt.tprintf("%s\r", c.command))
	if app.sbg.scope_len > 0 && app.sbg.scope != grp + 1 do sbg_set_scope(app, -1) // the filter would hide it
	select_agent(app, idx)
	return idx
}

card_session_open :: proc(app: ^App_State, idx: int) -> bool {
	a := &app.agents[idx]
	return !a.archived && !row_dup_hidden(a) && !sbg_closed_now(app, idx)
}

// The agent's session used last, whatever the profile, or a new one.
card_show :: proc(app: ^App_State, ci: int) {
	best := -1
	for i in 0 ..< app.agent_count {
		if card_of(app, i) != ci || !card_session_open(app, i) do continue
		if best < 0 || app.agents[i].sort_ts > app.agents[best].sort_ts do best = i
	}
	if best >= 0 do select_agent(app, best)
	else do _ = card_start(app, ci)
}

// term_row_label: a card's session is called by what its agent says it is doing, else by the agent's name
// rather than its program's or its folder's.
card_row_label :: proc(a: ^Agent_Thread, ts: ^Term_Session, lbl: string) -> string {
	cid, ok := g_cards.sessions[agent_id(a)]
	if !ok do return lbl
	ci := card_find(&g_cards, cid)
	if ci < 0 || (len(lbl) > 0 && !ts.tn.prog.at_shell && lbl == term_title_clean(term_fg_title(ts))) do return lbl
	return g_cards.list[ci].name
}

// The names of the cards' sessions are worked out again.
@(private = "file")
card_names_stale :: proc(app: ^App_State) {
	for i in 0 ..< app.agent_count do if card_of(app, i) >= 0 do if ts := app_term_for_agent(app, i); ts != nil do ts.tn.synced = false
}

// restore_type, in the terminal service: the command of the card terminal `sid` was opened from, "" = none.
card_command_of :: proc(sid: string) -> string {
	data, err := os.read_entire_file_from_path(card_file(), context.temp_allocator)
	if err != nil do return ""
	s: Card_State
	defer card_clear(&s)
	if !card_parse(data, &s) do return ""
	ci := card_find(&s, s.sessions[sid])
	return ci >= 0 ? strings.clone(s.list[ci].command, context.temp_allocator) : ""
}
