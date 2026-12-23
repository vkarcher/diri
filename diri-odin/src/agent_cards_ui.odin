package diri

import "core:fmt"
import "core:os"
import "core:strings"

// The faces of the agents (agent_cards.odin): a row of them under New in the sidebar, one on each session
// opened from a card, and the form that makes or changes a card. The row's menu and ⌘K hold the rest.

ID_AGENT_CARD :: Widget_Id(196)

@(private = "file") CARD_FACE :: f32(26) // in the sidebar's row
@(private = "file") CARD_STEP :: f32(34)

Card_Act :: enum {
	New,
	Start,
	Edit,
	Left,
	Right,
	Remove,
}

// In Psec_Geom, each frame.
Card_Geom :: struct {
	card_r:     [CARD_MAX]Rect,
	card_new_r: Rect,
}

// ── Faces ────────────────────────────────────────────────────────────────────

// The first letters of the name's first two words.
card_initials :: proc(name: string, buf: ^[16]u8) -> string {
	n, words := 0, 0
	for w in strings.fields(name, context.temp_allocator) {
		if words == 2 do break
		words += 1
		l: [8]u8
		n += copy(buf[n:], project_style_letter(w, &l))
	}
	return string(buf[:n])
}

card_face_draw :: proc(dl: ^Draw_List, name, picture: string, tint: int, cx, cy, size: f32, th: ^Theme, alpha: f32 = 1.0) {
	r := Rect{cx - size * 0.5, cy - size * 0.5, size, size}
	if len(picture) > 0 {
		path := strings.clone_to_cstring(fmt.tprintf("%s/%s", card_faces_dir(), picture), context.temp_allocator)
		w, h, u0, v0, u1, v1: f32
		if diri_os_image_slot(path, &w, &h, &u0, &v0, &u1, &v1) == 1 && w > 0 && h > 0 { // its middle square
			du, dv := (u1 - u0) * max(0, 1 - h / w) * 0.5, (v1 - v0) * max(0, 1 - w / h) * 0.5
			edge := th.text
			edge[3] = 0.10 * alpha
			draw_image_rect(dl, r, u0 + du, v0 + dv, u1 - du, v1 - dv, size * 0.5, edge, 0.5, alpha)
			return
		}
	}
	fill := tint > 0 ? psec_tint_color(tint, th.dark ? 0.45 : 0.40) : Color{th.text[0], th.text[1], th.text[2], th.dark ? 0.14 : 0.10}
	fill[3] *= alpha
	draw_rect(dl, r, fill, size * 0.5)
	buf: [16]u8
	l := card_initials(name, &buf)
	pt := size * (len(l) > 1 ? 0.40 : 0.50)
	draw_text_centered_y(dl, l, cx - measure_text(l, pt, .Semibold) * 0.5, r, pt, ff_alpha(th.text, alpha), .Semibold)
}

// The face of the agent session `idx` was opened for, in place of its icon. False when it has none.
card_draw_session :: proc(dl: ^Draw_List, app: ^App_State, idx: int, cx, cy, size: f32, th: ^Theme, alpha: f32 = 1.0) -> bool {
	ci := card_of(app, idx)
	if ci < 0 do return false
	c := &g_cards.list[ci]
	card_face_draw(dl, c.name, c.picture, c.tint, cx, cy, size, th, alpha)
	return true
}

// ── The sidebar's row ────────────────────────────────────────────────────────

// compute_sidebar_geom_in_box: the faces, under New. No agent, no row.
card_layout_row :: proc(sg: ^Sidebar_Geom, x, w, y: f32) -> f32 {
	n := len(g_cards.list)
	if n == 0 do return y
	per := max(1, int((w - 3) / CARD_STEP))
	at :: proc(k, per: int, x, y: f32) -> Rect {return {x + 3 + f32(k % per) * CARD_STEP, y + f32(k / per) * CARD_STEP, CARD_FACE, CARD_FACE}}
	for i in 0 ..< n do sg.sbg.card_r[i] = at(i, per, x, y)
	if n < CARD_MAX {
		sg.sbg.card_new_r = at(n, per, x, y)
		n += 1
	}
	return y + f32((n - 1) / per + 1) * CARD_STEP + 10
}

// psec_draw_headers: the faces, each with a dot when one of its sessions needs the person.
card_draw_row :: proc(dl: ^Draw_List, sg: ^Sidebar_Geom, app: ^App_State, th: ^Theme, mx, my: f32, hov_ok: bool, vp_top, vp_bot: f32) {
	dots: [CARD_MAX]Prof_Dot
	for i in 0 ..< app.agent_count {
		ci := card_of(app, i)
		if ci < 0 || !card_session_open(app, i) do continue
		dots[ci] = max(dots[ci], prof_dot_for(resolve_agent_status(&app.agents[i]), i < MAX_AGENTS && app.sbg.woke[i]))
	}
	here := card_of(app, app.active_agent)
	for &c, i in g_cards.list {
		r := sg.sbg.card_r[i]
		if r.w <= 0 || r.y + r.h < vp_top || r.y > vp_bot do continue
		h := hov_ok && rect_contains(r, mx, my)
		if h || i == here do draw_rect(dl, {r.x - 2.5, r.y - 2.5, r.w + 5, r.h + 5}, {}, r.h * 0.5 + 2.5, i == here ? th.text_secondary : th.border_strong, 1.5)
		card_face_draw(dl, c.name, c.picture, c.tint, r.x + r.w * 0.5, r.y + r.h * 0.5, r.w, th)
		if dots[i] >= .Unread {
			draw_rect(dl, {r.x + r.w - 8, r.y + r.h - 8, 9, 9}, surface_color(th, 1), 4.5)
			draw_rect(dl, {r.x + r.w - 6.5, r.y + r.h - 6.5, 6, 6}, prof_dot_color(dots[i], th), 3)
		}
		tip_hov(h, r, len(c.role) > 0 ? fmt.tprintf("%s · %s", c.name, c.role) : c.name, "", 7500 + i)
	}
	if r := sg.sbg.card_new_r; r.w > 0 && r.y + r.h >= vp_top && r.y <= vp_bot {
		h := hov_ok && rect_contains(r, mx, my)
		if h do draw_rect(dl, r, th.hover_fill, r.h * 0.5)
		draw_plus_icon(dl, r.x + r.w * 0.5, r.y + r.h * 0.5, h ? th.text_secondary : th.text_muted)
		tip_hov(h, r, crd(app.locale, .New), "", 7499)
	}
}

// The card whose face is at x, y, or -1.
card_at :: proc(sg: ^Sidebar_Geom, x, y: f32) -> int {
	for i in 0 ..< len(g_cards.list) do if r := sg.sbg.card_r[i]; r.w > 0 && rect_contains(r, x, y) do return i
	return -1
}

card_press :: proc(app: ^App_State, sg: ^Sidebar_Geom, x, y: f32) -> bool {
	if ci := card_at(sg, x, y); ci >= 0 do card_show(app, ci)
	else if sg.sbg.card_new_r.w > 0 && rect_contains(sg.sbg.card_new_r, x, y) do card_form_open(app, -1)
	else do return false
	return true
}

card_menu_items :: proc(app: ^App_State, ci: int, out: ^[CTX_MENU_MAX]Ctx_Menu_Item, n: ^int) {
	if ci < 0 || ci >= len(g_cards.list) do return
	for act in Card_Act {
		if act == .New || (act == .Left && ci == 0) || (act == .Right && ci == len(g_cards.list) - 1) do continue
		out[n^] = card_menu_item(app, act)
		n^ += 1
	}
}

card_menu_item :: proc(app: ^App_State, act: Card_Act) -> Ctx_Menu_Item {
	words := [Card_Act]Card_Word{.New = .New, .Start = .Start, .Edit = .Edit, .Left = .Left, .Right = .Right, .Remove = .Remove}
	return {.Card_Act, crd(app.locale, words[act]), act == .Remove, int(act)}
}

card_act :: proc(app: ^App_State, act: Card_Act, ci: int) {
	switch act {
	case .New:    card_form_open(app, -1)
	case .Start:  _ = card_start(app, ci)
	case .Edit:   card_form_open(app, ci)
	case .Left:   card_move(ci, -1)
	case .Right:  card_move(ci, 1)
	case .Remove: card_remove(app, ci)
	}
}

// ⌘K: each agent by its name or role, once something is typed, then New agent.
card_cmd_append :: proc(app: ^App_State, query: string, out: ^[48]Cmd_Entry, n_in: int) -> int {
	n := n_in
	for c, i in g_cards.list do if len(query) > 0 && n < len(out) && (contains_ci(c.name, query) || contains_ci(c.role, query)) {
		out[n] = Cmd_Entry{kind = .Agent_Card, agent_idx = -1, search_idx = i, label = c.name}
		n += 1
	}
	if lbl := crd(app.locale, .New); n < len(out) && len(g_cards.list) < CARD_MAX && contains_ci(lbl, query) {
		out[n] = Cmd_Entry{kind = .Agent_Card, agent_idx = -1, search_idx = -1, label = lbl}
		n += 1
	}
	return n
}

card_cmd_run :: proc(app: ^App_State, ci: int) {
	if ci < 0 do card_form_open(app, -1)
	else if ci < len(g_cards.list) do card_show(app, ci)
}

card_cmd_icon :: proc(dl: ^Draw_List, ci: int, cx, cy: f32, col: Color, th: ^Theme) {
	if ci < 0 || ci >= len(g_cards.list) do draw_plus_icon(dl, cx, cy, col)
	else do card_face_draw(dl, g_cards.list[ci].name, g_cards.list[ci].picture, g_cards.list[ci].tint, cx, cy, 18, th)
}

// ── The form ─────────────────────────────────────────────────────────────────

Card_Field :: enum {
	Name,
	Role,
	Command,
	Folder,
}

Card_Form :: struct {
	id:        [64]u8,
	id_n:      int,
	fresh:     bool, // a new card
	tint:      int,
	pic:       [64]u8, // its picture, a file in faces/
	pic_n:     int,
	pic_new:   bool, // chosen in this form: gone with it unless it is saved
	pic_wrong: bool, // the last file chosen was not a picture
	no_folder: bool, // the folder typed is not there
	not_saved: bool, // the last Save did not reach the disk
	focus:     Card_Field,
	field_r:   [Card_Field]Rect,
	tint_r:    Rect,
	pick_r:    Rect,
	clear_r:   Rect,
	browse_r:  Rect,
	save_r:    Rect,
	cancel_r:  Rect,
}

g_card_form: Card_Form
@(private = "file") g_card_fields: [Card_Field]Text_Field

@(private = "file") CARD_FORM_W :: f32(440)
@(private = "file") CARD_FORM_H :: f32(400)

@(private = "file")
card_form_text :: proc(f: Card_Field) -> string {return strings.trim_space(field_str(&g_card_fields[f]))}

@(private = "file")
card_form_ok :: proc() -> bool {return len(card_form_text(.Name)) > 0 && len(card_form_text(.Command)) > 0 && !g_card_form.no_folder}

card_form_open :: proc(app: ^App_State, ci: int) {
	if ci >= len(g_cards.list) || (ci < 0 && len(g_cards.list) >= CARD_MAX) do return
	f := &g_card_form
	f^ = {}
	f.fresh = ci < 0
	c := f.fresh ? Agent_Card{id = card_new_id(), tint = len(g_cards.list) % (len(PSEC_TINTS) - 1) + 1} : g_cards.list[ci]
	f.id_n = copy(f.id[:], c.id)
	f.pic_n = copy(f.pic[:], c.picture)
	f.tint = c.tint
	texts := [Card_Field]string{.Name = c.name, .Role = c.role, .Command = c.command, .Folder = c.folder}
	for t, k in texts {
		field_clear(&g_card_fields[k])
		field_append_text(&g_card_fields[k], t)
	}
	card_form_checked()
	if f.no_folder do f.focus = .Folder
	app.sidebar_peeking, app.peek_sp.target = false, 0
	for app.beh.overlay_count > 0 do behavior_dismiss_top(&app.beh)
	if behavior_open_overlay(&app.beh, Overlay_Layer{id = ID_AGENT_CARD, kind = .Modal, initial_focus_id = ID_AGENT_CARD}) do trigger_overlay_entrance(app)
}

// The picture on the form changes to `file`. One chosen here and not kept is deleted.
@(private = "file")
card_form_picture :: proc(file: string, mine: bool) {
	f := &g_card_form
	if f.pic_new do card_drop_picture(string(f.pic[:f.pic_n]))
	f.pic_n, f.pic_new, f.pic_wrong = copy(f.pic[:], file), mine, false
}

@(private = "file")
card_form_pick :: proc() {
	buf: [1024]u8
	n := diri_os_pick_file(cstring(""), &buf[0], i32(len(buf)))
	if n <= 0 do return
	if name := card_keep_picture(string(buf[:n])); len(name) > 0 do card_form_picture(name, true)
	else do g_card_form.pic_wrong = true
}

@(private = "file")
card_form_checked :: proc() {g_card_form.no_folder = len(card_dir(card_form_text(.Folder))) == 0}

card_form_save :: proc(app: ^App_State) {
	card_form_checked()
	if !card_form_ok() do return
	f := &g_card_form
	f.not_saved = !card_put(app, Agent_Card {
		id      = string(f.id[:f.id_n]),
		name    = card_line(card_form_text(.Name), PSEC_NAME_MAX),
		role    = card_line(card_form_text(.Role), 128),
		command = card_line(card_form_text(.Command), CARD_COMMAND_MAX),
		folder  = card_form_text(.Folder),
		picture = string(f.pic[:f.pic_n]),
		tint    = f.tint,
	})
	f.pic_new = false // the card has it
	if !f.not_saved do _, _ = behavior_dismiss_top(&app.beh)
}

card_form_on_top :: proc(app: ^App_State) -> bool {
	top, ok := behavior_top_overlay(&app.beh)
	return ok && top.id == ID_AGENT_CARD
}

// Once per frame, so the form follows the window. Closed, however it was, it lets go of what was not saved.
card_form_layout :: proc(app: ^App_State, width, height: f32) {
	if !behavior_is_open(&app.beh, ID_AGENT_CARD) {
		if g_card_form.pic_new do card_form_picture("", false)
		return
	}
	w := min(width - 48, CARD_FORM_W)
	behavior_set_overlay_bounds(&app.beh, ID_AGENT_CARD, Rect{(width - w) * 0.5, max(8, (height - CARD_FORM_H) * 0.42), w, CARD_FORM_H})
}

card_form_draw :: proc(dl: ^Draw_List, app: ^App_State, th: ^Theme, r: Rect, width, height, sc, mx, my: f32, top: bool, out_ime: ^[4]f32) {
	f := &g_card_form
	loc := app.locale
	button :: proc(dl: ^Draw_List, x, y: f32, label: string, v: Button_Variant, th: ^Theme, top: bool, mx, my: f32, right := false) -> Rect {
		w := measure_text(label, 12.5, .Regular) + 28
		b := Rect{right ? x - w : x, y, w, 30}
		draw_ff_button(dl, b, label, v, th, .Compact, top && rect_contains(b, mx, my), false, false)
		return b
	}
	draw_rect(dl, Rect{0, 0, width, height}, th.backdrop)
	dr := rect_scale_center(r, sc)
	draw_surface(dl, dr, 5, 16.0, th, 3)
	old := clip_push(dl, dr)
	defer dl.clip = old
	x, w := r.x + 20, r.w - 40
	y := r.y + 18
	draw_text_ellipsized(dl, crd(loc, f.fresh ? .New : .Edit_Title), x, Rect{x, y, w, 22}, w, 15.0, th.text, .Medium)
	y += 36

	card_face_draw(dl, card_form_text(.Name), string(f.pic[:f.pic_n]), f.tint, x + 32, y + 32, 64, th)
	rx := x + 80
	f.pick_r = button(dl, rx, y, crd(loc, .Choose_Picture), .Outline, th, top, mx, my)
	f.clear_r = {}
	if f.pic_n > 0 do f.clear_r = button(dl, f.pick_r.x + f.pick_r.w + 6, y, crd(loc, .Remove_Picture), .Ghost, th, top, mx, my)
	f.tint_r = {}
	if f.pic_wrong {
		draw_text_ellipsized(dl, crd(loc, .Not_Picture), rx, Rect{rx, y + 38, w - 80, 22}, w - 80, 12.0, th.text_secondary, .Regular)
	} else if f.pic_n == 0 { // the colour is behind the initials
		f.tint_r = Rect{rx - PSEC_SWATCH_PAD, y + 38, 230, 24}
		for t in 0 ..< len(PSEC_TINTS) {
			s := tint_swatch_rect(f.tint_r, t)
			tint_swatch_draw(dl, app, s, t, t == f.tint, top && rect_contains({s.x - 5, s.y - 5, s.w + 10, s.h + 10}, mx, my), th)
		}
	}
	y += 80

	half := (w - 12) * 0.5
	box := [Card_Field]Rect {
		.Name    = {x, y, half, 32},
		.Role    = {x + half + 12, y, half, 32},
		.Command = {x, y + 64, w, 32},
		.Folder  = {x, y + 128, w, 32},
	}
	labels := [Card_Field]Card_Word{.Name = .Name, .Role = .Role, .Command = .Command, .Folder = .Folder}
	hints := [Card_Field]string{.Name = "", .Role = "", .Command = "hermes -p steve", .Folder = crd(loc, .Home)}
	bl := crd(loc, .Browse)
	bw := measure_text(bl, 12.5, .Regular) + 28
	for b, k in box {
		b := b
		draw_text_ellipsized(dl, crd(loc, labels[k]), b.x, Rect{b.x, b.y, b.w, 18}, b.w, 12.0, th.text_muted, .Regular)
		b.y += 20
		if k == .Folder {
			f.browse_r = button(dl, b.x + b.w, b.y + 1, bl, .Outline, th, top, mx, my, right = true)
			b.w -= bw + 8
		}
		f.field_r[k] = b
		draw_ff_text_input(dl, b, &g_card_fields[k], hints[k], top && f.focus == k, th, out_ime, 9.0)
	}
	by := r.y + r.h - 18 - 30
	if f.no_folder || f.not_saved do draw_text_ellipsized(dl, f.no_folder ? crd(loc, .No_Folder) : fmt.tprintf(crd(loc, .Not_Saved), card_file()), x, Rect{x, y + 183, w, 18}, w, 12.0, th.text_secondary, .Regular)
	ok := card_form_ok()
	f.save_r = button(dl, r.x + r.w - 20, by, crd(loc, .Save), ok ? .Primary : .Outline, th, top && ok, mx, my, right = true)
	f.cancel_r = button(dl, f.save_r.x - 8, by, crd(loc, .Cancel), .Ghost, th, top, mx, my, right = true)
}

card_form_click :: proc(app: ^App_State, x, y: f32) {
	f := &g_card_form
	for r, k in f.field_r do if rect_contains(r, x, y) do f.focus = k
	for t in 0 ..< len(PSEC_TINTS) do if f.tint_r.w > 0 {
		if s := tint_swatch_rect(f.tint_r, t); rect_contains({s.x - 5, s.y - 5, s.w + 10, s.h + 10}, x, y) do f.tint = t
	}
	switch {
	case rect_contains(f.pick_r, x, y):  card_form_pick()
	case f.clear_r.w > 0 && rect_contains(f.clear_r, x, y): card_form_picture("", false)
	case rect_contains(f.browse_r, x, y):
		buf: [1024]u8
		if n := diri_os_pick_folder(raw_data(buf[:]), i32(len(buf))); n > 0 {
			field_clear(&g_card_fields[.Folder])
			field_append_text(&g_card_fields[.Folder], home_short(string(buf[:n])))
			f.focus = .Folder
			card_form_checked()
		}
	case rect_contains(f.save_r, x, y):   card_form_save(app)
	case rect_contains(f.cancel_r, x, y): _, _ = behavior_dismiss_top(&app.beh)
	}
}

// "~/…" for a path in the home folder: the card then works on another Mac.
@(private = "file")
home_short :: proc(path: string) -> string {
	home := os.get_env("HOME", context.temp_allocator)
	if len(home) > 0 && (path == home || strings.has_prefix(path, fmt.tprintf("%s/", home))) do return fmt.tprintf("~%s", path[len(home):])
	return path
}

// While the form is up it takes every key.
card_form_key :: proc(app: ^App_State, ev: Event) -> bool {
	if !card_form_on_top(app) do return false
	f := &g_card_form
	#partial switch ev.key {
	case .Escape: _, _ = behavior_dismiss_top(&app.beh)
	case .Enter:  card_form_save(app)
	case .Tab:
		n := len(Card_Field)
		f.focus = Card_Field((int(f.focus) + (ev.mods & MOD_SHIFT != 0 ? n - 1 : 1)) % n)
	case:
		fork_field_key(&g_card_fields[f.focus], ev)
		card_form_checked()
	}
	return true
}

card_form_typed :: proc(app: ^App_State, ev: Event) -> bool {
	if !card_form_on_top(app) do return false
	field_handle_event(&g_card_fields[g_card_form.focus], ev)
	card_form_checked()
	return true
}

// ── Words ────────────────────────────────────────────────────────────────────

Card_Word :: enum {
	New,
	Start,
	Edit,
	Left,
	Right,
	Remove,
	Edit_Title,
	Name,
	Role,
	Command,
	Folder,
	Home,
	Browse,
	No_Folder,
	Not_Saved,
	Choose_Picture,
	Remove_Picture,
	Not_Picture,
	Save,
	Cancel,
}

crd :: proc(loc: Locale, w: Card_Word) -> string {return CARD_STRINGS[loc][w]}

@(private = "file")
CARD_STRINGS := [Locale][Card_Word]string {
	.EN = {
		.New = "New agent", .Start = "New session", .Edit = "Edit…", .Left = "Move left", .Right = "Move right", .Remove = "Remove",
		.Edit_Title = "Edit agent", .Name = "Name", .Role = "Role", .Command = "Command", .Folder = "Folder", .Home = "Home folder",
		.Browse = "Browse…", .No_Folder = "This folder does not exist.", .Not_Saved = "Could not write %s", .Choose_Picture = "Choose picture…", .Remove_Picture = "Remove picture",
		.Not_Picture = "This file is not a picture.", .Save = "Save", .Cancel = "Cancel",
	},
	.ES = {
		.New = "Nuevo agente", .Start = "Nueva sesión", .Edit = "Editar…", .Left = "Mover a la izquierda", .Right = "Mover a la derecha", .Remove = "Quitar",
		.Edit_Title = "Editar agente", .Name = "Nombre", .Role = "Función", .Command = "Comando", .Folder = "Carpeta", .Home = "Carpeta personal",
		.Browse = "Elegir…", .No_Folder = "Esta carpeta no existe.", .Not_Saved = "No se pudo escribir %s", .Choose_Picture = "Elegir imagen…", .Remove_Picture = "Quitar imagen",
		.Not_Picture = "Este archivo no es una imagen.", .Save = "Guardar", .Cancel = "Cancelar",
	},
	.ZH = {
		.New = "新建智能体", .Start = "新建会话", .Edit = "编辑…", .Left = "左移", .Right = "右移", .Remove = "移除",
		.Edit_Title = "编辑智能体", .Name = "名称", .Role = "角色", .Command = "命令", .Folder = "文件夹", .Home = "个人文件夹",
		.Browse = "浏览…", .No_Folder = "此文件夹不存在。", .Not_Saved = "无法写入 %s", .Choose_Picture = "选择图片…", .Remove_Picture = "移除图片",
		.Not_Picture = "此文件不是图片。", .Save = "保存", .Cancel = "取消",
	},
}
