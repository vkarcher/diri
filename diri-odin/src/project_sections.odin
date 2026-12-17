package diri

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

// Sections: named shelves of projects in the sidebar ("Work", "Personal"), each folded on its own.
// Kept in ~/.diri-odin/sections.json, by project folder:
//   {"version":1,"sections":[{"name":"Work","collapsed":false,"projects":["/path", …]}, …]}
// The file can be written by hand or by a script while Diri is closed; it is read once at startup
// and written off the main thread after a change. Projects in no section keep their place below
// the sections. A project belongs to one section at most; a path listed twice stays in the first.

PSEC_MAX :: 16
PSEC_NAME_MAX :: 64

Proj_Section :: struct {
	name:      string,
	collapsed: bool,
	paths:     [dynamic]string,
}

g_psec: [dynamic]Proj_Section // strings owned (heap)
g_psec_writing: bool
g_psec_write_again: bool

psec_file :: proc() -> string {
	return fmt.tprintf("%s/sections.json", diri_data_dir(context.temp_allocator))
}

psec_free :: proc(s: ^Proj_Section) {
	delete(s.name)
	for p in s.paths do delete(p)
	delete(s.paths)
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
		fmt.sbprintf(&sb, ",\"collapsed\":%v,\"projects\":[", s.collapsed)
		for p, k in s.paths {
			if k > 0 do strings.write_byte(&sb, ',')
			json_write_str(&sb, p)
		}
		strings.write_string(&sb, "]}")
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

psec_of_group :: proc(app: ^App_State, grp: int) -> int {
	key := hd_group_path(app, grp)
	if len(key) == 0 do return -1
	return psec_list_find(g_psec[:], key)
}

// Groups in sidebar order: section by section, then the projects in no section, each run in the
// projects' own order. `sec_of[k]` is the section of `order[k]` (-1 = none).
psec_group_order :: proc(app: ^App_State, order: []i16, sec_of: []i8) -> int {
	n := min(app.group_count, len(order), len(sec_of))
	of: [MAX_GROUPS]i8
	for grp in 0 ..< n do of[grp] = i8(psec_of_group(app, grp))
	k := 0
	for si in 0 ..< len(g_psec) {
		for grp in 0 ..< n do if int(of[grp]) == si {
			order[k], sec_of[k] = i16(grp), i8(si)
			k += 1
		}
	}
	for grp in 0 ..< n do if of[grp] < 0 {
		order[k], sec_of[k] = i16(grp), -1
		k += 1
	}
	return k
}

// Puts project `grp` in section `si` (-1 = in none), out of the one it was in.
psec_move :: proc(app: ^App_State, grp, si: int) {
	key := hd_group_path(app, grp)
	if len(key) == 0 || si >= len(g_psec) do return
	context.allocator = runtime.heap_allocator()
	for &s in g_psec {
		for p, k in s.paths do if p == key {
			delete(p)
			ordered_remove(&s.paths, k)
			break
		}
	}
	if si >= 0 do append(&g_psec[si].paths, strings.clone(key))
	for i := len(g_psec) - 1; i >= 0; i -= 1 do if len(g_psec[i].paths) == 0 { // an empty section has no header to remove it from
		psec_free(&g_psec[i])
		ordered_remove(&g_psec, i)
	}
	psec_changed(app)
}

// The project drawn just above (dir -1) or below (dir 1) `grp` within its section, or -1.
psec_neighbor :: proc(app: ^App_State, grp, dir: int) -> int {
	sec := psec_of_group(app, grp)
	for g := grp + dir; g >= 0 && g < app.group_count; g += dir do if psec_of_group(app, g) == sec do return g
	return -1
}

// A new section holding project `grp`, named after the folder the project sits in ("Work" for
// ~/Work/site). Rename it in sections.json.
psec_new :: proc(app: ^App_State, grp: int) {
	key := hd_group_path(app, grp)
	if len(key) == 0 || len(g_psec) >= PSEC_MAX do return
	name := filepath.base(filepath.dir(key))
	if len(name) == 0 || name == "/" || name == "." do name = filepath.base(key)
	context.allocator = runtime.heap_allocator()
	append(&g_psec, Proj_Section{name = strings.clone(clip_utf8(name, PSEC_NAME_MAX))})
	psec_move(app, grp, len(g_psec) - 1)
}

psec_toggle :: proc(app: ^App_State, si: int) {
	if si < 0 || si >= len(g_psec) do return
	g_psec[si].collapsed = !g_psec[si].collapsed
	psec_changed(app)
}

// Removes section `si`; its projects go back to the list below the sections.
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

@(private = "file")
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

// ── Words ────────────────────────────────────────────────────────────────────

Psec_Str :: enum {
	New_Section,
	Out_Of_Section,
	Remove_Section,
}

PSEC_STRINGS := [Locale][Psec_Str]string {
	.EN = {.New_Section = "New section", .Out_Of_Section = "Remove from section", .Remove_Section = "Remove section"},
	.ES = {.New_Section = "Nueva sección", .Out_Of_Section = "Quitar de la sección", .Remove_Section = "Quitar sección"},
	.ZH = {.New_Section = "新建分区", .Out_Of_Section = "移出分区", .Remove_Section = "移除分区"},
}
