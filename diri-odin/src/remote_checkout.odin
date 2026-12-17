package diri

// ⌘T checkout menu with machines ("Run on"): a top section picks where the session
// runs (This Mac, each host, "Connect a host…"); the checkout section below applies to that
// machine. On this Mac: Local / New worktree / branches as before. On a host: its clone of the
// same repo (found by origin URL) and the branch it is on, or "Not on forge" when the host has no
// clone. Sessions then start in that clone. The trigger reads "forge · main".
//
// Layout: one list of selectable rows (keyboard roving uses the same indices) with a section
// label above the machines and dividers between groups. The branches scroll under the rest; with
// more of them than fit, a search field sits above them and takes whatever is typed.

import "core:fmt"
import "core:math"
import "core:strings"

CKM_ROW_H :: f32(30)
CKM_LABEL_H :: f32(24)
CKM_SEP_H :: f32(7)
CKM_PAD :: f32(6)
CKM_FIELD_H :: f32(36)
CKM_LIST_ROWS :: 8
CKM_W :: f32(300)

ID_CHECKOUT_FILTER :: Widget_Id(193)

// The menu's search text and how far its branches are scrolled. Reset each time it opens.
@(private = "file")
g_ckm: struct {
	field:  Text_Field,
	scroll: f32,
}

Ckm_Kind :: enum u8 {
	Machine, // idx 0 = this Mac, i+1 = hosts[i]
	Connect_Host,
	Checkout, // idx = execute_checkout_menu_choice index
	Remote_Clone,
}

Ckm_Row :: struct {
	kind: Ckm_Kind,
	idx:  int,
	y:    f32, // offset from the popup top
}

CKM_MAX :: 64

// Rows 0 ..< fixed are machines and modes; the branches after them scroll in `list_y`, `list_h`.
Ckm_Layout :: struct {
	rows:    [CKM_MAX]Ckm_Row,
	fixed:   int,
	count:   int, // fixed + branches listed
	matches: []int, // branches listed, when searching (temp)
	query:   string,
	search:  bool,
	field_y: f32,
	list_y:  f32,
	list_h:  f32,
	height:  f32,
	label_y: f32,
	seps:    [4]f32,
	nseps:   int,
}

@(private = "file")
ckm_push :: proc(L: ^Ckm_Layout, kind: Ckm_Kind, idx: int, y: ^f32) {
	if L.fixed >= CKM_MAX do return
	L.rows[L.fixed] = Ckm_Row{kind, idx, y^}
	L.fixed += 1
	L.count = L.fixed
	y^ += CKM_ROW_H
}

@(private = "file")
ckm_sep :: proc(L: ^Ckm_Layout, y: ^f32) {
	if L.nseps < len(L.seps) {
		L.seps[L.nseps] = y^ + CKM_SEP_H * 0.5 - 2
		L.nseps += 1
	}
	y^ += CKM_SEP_H
}

ckm_host :: proc() -> int {
	m := g_remote.machine
	return m > 0 && m <= len(g_remote.hosts) ? m - 1 : -1
}

// Every word typed has to be in the name: "prd sdk" finds cretu/prd-11145-public-sdk.
@(private = "file")
ckm_matches :: proc(branch, query: string) -> bool {
	q := query
	for word in strings.fields_iterator(&q) do if !contains_ci(branch, word) do return false
	return true
}

ckm_row :: proc(L: ^Ckm_Layout, i: int) -> Ckm_Row {
	if i < L.fixed do return L.rows[i]
	k := i - L.fixed
	b := len(L.query) > 0 ? L.matches[k] : k
	return Ckm_Row{.Checkout, 2 + b, L.list_y + f32(k) * CKM_ROW_H - g_ckm.scroll}
}

// The branch list gives up height first when the window is short.
ckm_layout :: proc(app: ^App_State, max_h := f32(1e9)) -> (L: Ckm_Layout) {
	y := CKM_PAD
	L.label_y = y
	y += CKM_LABEL_H
	ckm_push(&L, .Machine, 0, &y)
	for _, i in g_remote.hosts do ckm_push(&L, .Machine, i + 1, &y)
	ckm_push(&L, .Connect_Host, 0, &y)
	ckm_sep(&L, &y)
	if ckm_host() < 0 {
		ckm_push(&L, .Checkout, 0, &y)
		ckm_push(&L, .Checkout, 1, &y)
		total := len(app.checkout.branches)
		if total > 0 {
			ckm_sep(&L, &y)
			L.search = total > CKM_LIST_ROWS
			if L.search {
				L.field_y = y
				y += CKM_FIELD_H
				if behavior_is_open(&app.beh, ID_CHECKOUT_MENU) do L.query = strings.trim_space(field_str(&g_ckm.field))
			}
			n := total
			if len(L.query) > 0 {
				m := make([dynamic]int, context.temp_allocator)
				for b, i in app.checkout.branches do if ckm_matches(b, L.query) do append(&m, i)
				L.matches = m[:]
				n = len(m)
			}
			L.count = L.fixed + n
			L.list_y = y
			room := max(CKM_ROW_H * 2, max_h - y - CKM_PAD)
			L.list_h = min(f32(clamp(n, 1, CKM_LIST_ROWS)) * CKM_ROW_H, room)
			y += L.list_h
		}
	} else {
		ckm_push(&L, .Remote_Clone, 0, &y)
	}
	L.height = y + CKM_PAD
	return
}

ckm_item_rect :: proc(popup: Rect, L: ^Ckm_Layout, i: int) -> Rect {
	if i < 0 || i >= L.count do return {}
	return Rect{popup.x + 6, popup.y + ckm_row(L, i).y, popup.w - 12, CKM_ROW_H - 2}
}

ckm_field_rect :: proc(popup: Rect, L: ^Ckm_Layout) -> Rect {
	return Rect{popup.x + 34, popup.y + L.field_y, popup.w - 46, CKM_FIELD_H - 4}
}

@(private = "file")
ckm_list_rect :: proc(popup: Rect, L: ^Ckm_Layout) -> Rect {
	return Rect{popup.x, popup.y + L.list_y, popup.w, L.list_h}
}

ckm_row_at :: proc(popup: Rect, L: ^Ckm_Layout, x, y: f32) -> int {
	in_list := rect_contains(ckm_list_rect(popup, L), x, y)
	for i in (in_list ? L.fixed : 0) ..< (in_list ? L.count : L.fixed) {
		if rect_contains(ckm_item_rect(popup, L, i), x, y) do return i
	}
	return -1
}

@(private = "file")
ckm_content_h :: proc(L: ^Ckm_Layout) -> f32 {
	return f32(L.count - L.fixed) * CKM_ROW_H
}

ckm_wheel :: proc(app: ^App_State, popup: Rect, L: ^Ckm_Layout, x, y, dy: f32) {
	g_ckm.scroll = clamp(g_ckm.scroll - dy, 0, max(0, ckm_content_h(L) - L.list_h))
	if i := ckm_row_at(popup, L, x, y); i >= 0 do behavior_set_roving_index(&app.beh, ID_CHECKOUT_MENU, i32(i))
}

// Scrolls the branch the arrow keys moved to into view, clear of the faded edge.
ckm_follow :: proc(L: ^Ckm_Layout, i: int) {
	if i < L.fixed || i >= L.count do return
	y := f32(i - L.fixed) * CKM_ROW_H
	g_ckm.scroll = clamp(g_ckm.scroll, y + CKM_ROW_H * 2 - L.list_h, y - CKM_ROW_H)
	g_ckm.scroll = clamp(g_ckm.scroll, 0, max(0, ckm_content_h(L) - L.list_h))
}

// Typing with the menu open searches the branches. `L` is the layout before the event.
ckm_field_event :: proc(app: ^App_State, L: ^Ckm_Layout, ev: Event) -> bool {
	top, ok := behavior_top_overlay(&app.beh)
	if !ok || top.id != ID_CHECKOUT_MENU || !L.search do return false
	before := strings.clone(L.query, context.temp_allocator)
	_ = field_handle_event(&g_ckm.field, ev)
	now := ckm_layout(app)
	if now.query == before do return true
	g_ckm.scroll = 0
	top.roving_count = i32(now.count)
	// Enter takes the first match; with none, or nothing typed, the row the menu opened on or nothing.
	switch {
	case len(now.query) == 0: top.roving_index = i32(ckm_initial_index(app, &now))
	case now.count > now.fixed: top.roving_index = i32(now.fixed)
	case: top.roving_index = -1
	}
	return true
}

// Roving index that opens on the current choice (the checkout row, as before).
ckm_initial_index :: proc(app: ^App_State, L: ^Ckm_Layout) -> int {
	for r, i in L.rows[:L.fixed] {
		#partial switch r.kind {
		case .Checkout:
			if r.idx == (app.checkout.mode == .New_Worktree ? 1 : 0) do return i
		case .Remote_Clone:
			return i
		}
	}
	return 0
}

@(private = "file")
ckm_project_origin :: proc(app: ^App_State) -> string {
	return remote_project_origin(string(app.checkout.loaded_path_buf[:app.checkout.loaded_path_len]))
}

// The selected host's clone of this project. Asks the host once (cached per link).
ckm_remote_clone :: proc(app: ^App_State) -> (state: Remote_Repo_State, path, branch: string) {
	hi := ckm_host()
	if hi < 0 do return .Missing, "", ""
	return remote_repo_lookup(g_remote.conns[hi], ckm_project_origin(app))
}

// Executes row i. Returns true when the menu should stay open (a machine was picked: the
// checkout section below now applies to it).
ckm_execute :: proc(app: ^App_State, L: ^Ckm_Layout, i: int) -> (keep_open: bool) {
	if i < 0 || i >= L.count do return false
	r := ckm_row(L, i)
	switch r.kind {
	case .Machine:
		g_remote.machine = r.idx
		if r.idx > 0 do _, _, _ = ckm_remote_clone(app) // start the lookup now
		return true
	case .Connect_Host:
		remote_palette_enter(app)
	case .Checkout:
		execute_checkout_menu_choice(app, r.idx)
	case .Remote_Clone:
	}
	return false
}

@(private = "file")
ckm_short_path :: proc(p: string) -> string {
	// /home/<user>/src/diri and /Users/<user>/src/diri read as ~/src/diri.
	for pre in ([]string{"/home/", "/Users/"}) {
		if strings.has_prefix(p, pre) {
			rest := p[len(pre):]
			if k := strings.index_byte(rest, '/'); k >= 0 do return strings.concatenate({"~", rest[k:]}, context.temp_allocator)
			return "~"
		}
	}
	if p == "/root" do return "~"
	if strings.has_prefix(p, "/root/") do return strings.concatenate({"~", p[5:]}, context.temp_allocator)
	return p
}

ckm_draw :: proc(dl: ^Draw_List, app: ^App_State, popup: Rect, L: ^Ckm_Layout, roving: int, th: ^Theme, mx, my: f32, out_ime_rect: ^[4]f32) {
	loc := app.locale
	lr := Rect{popup.x + 14, popup.y + L.label_y, popup.w - 28, CKM_LABEL_H}
	draw_text_ellipsized(dl, rtr(loc, .Run_On), lr.x, lr, lr.w, 11.0, th.text_muted, .Medium)
	for k in 0 ..< L.nseps {
		draw_rect(dl, Rect{popup.x + 10, popup.y + L.seps[k], popup.w - 20, 1}, th.border)
	}
	cur_br := checkout_selected_branch(&app.checkout)
	hi := ckm_host()
	if L.search {
		fr := ckm_field_rect(popup, L)
		draw_ui_icon(dl, .Search_Md, popup.x + 21, fr.y + fr.h * 0.5, 12.5, th.text_muted)
		draw_ff_text_input(dl, fr, &g_ckm.field, tr(loc, .Search_Branches), app.beh.focused_id == ID_CHECKOUT_FILTER, th, out_ime_rect, 0, true)
		if L.count == L.fixed {
			er := ckm_list_rect(popup, L)
			er.h = CKM_ROW_H - 2
			draw_text_ellipsized(dl, tr(loc, .No_Matches), er.x + 34, er, er.w - 46, 12.5, th.text_muted, .Regular)
		}
	}
	list_r := ckm_list_rect(popup, L)
	old_clip, old_fade := dl.clip, dl.fade
	defer dl.clip, dl.fade = old_clip, old_fade
	last := min(L.count, L.fixed + int(math.ceil((g_ckm.scroll + L.list_h) / CKM_ROW_H)))
	for i := 0; i < last; i += 1 {
		if i == L.fixed {
			_ = clip_push(dl, list_r)
			_ = scroll_fade_push(dl, list_r, g_ckm.scroll, ckm_content_h(L))
			i += int(g_ckm.scroll / CKM_ROW_H)
		}
		row := ckm_row(L, i)
		ir := ckm_item_rect(popup, L, i)
		rov := roving == i
		if rov do draw_rect(dl, ir, th.hover_fill, 8.0)
		cy := ir.y + ir.h * 0.5
		lbl := ""
		detail := ""
		detail_right := false
		dcol := th.text_muted
		sel := false
		dim := false
		switch row.kind {
		case .Machine:
			if row.idx == 0 {
				lbl = rtr(loc, .This_Mac)
				sel = g_remote.machine == 0
				draw_ui_icon(dl, .Laptop, ir.x + 15, cy, 12.5, (sel || rov) ? th.text : th.text_muted)
			} else {
				name := g_remote.hosts[row.idx - 1].name
				lbl = name
				sel = g_remote.machine == row.idx
				st := remote_host_state(name)
				icol := (sel || rov) ? th.text : th.text_muted
				draw_ui_icon(dl, .Server, ir.x + 15, cy, 12.5, icol)
				if !remote_state_quiet(st) {
					// The link state as a dot, like session status; the words are in the tooltip.
					dx := ir.x + ir.w - (sel ? 32 : 14)
					draw_rect(dl, Rect{dx - 3, cy - 3, 6, 6}, remote_state_color(st, th), 3)
					tip_hov(rect_contains(ir, mx, my), ir, remote_host_tip(app, name), "", 700 + row.idx)
				}
			}
		case .Connect_Host:
			lbl = rtr(loc, .Connect_Host)
			draw_plus_icon(dl, ir.x + 15, cy, rov ? th.text : th.text_muted, 3.8)
		case .Checkout:
			if row.idx == 0 {
				lbl = tr(loc, .Checkout_Local)
				sel = app.checkout.mode == .Local
				draw_files_icon(dl, ir.x + 15, cy, (sel || rov) ? th.text : th.text_muted, 12.5)
			} else if row.idx == 1 {
				lbl = tr(loc, .Checkout_New_Worktree)
				sel = app.checkout.mode == .New_Worktree
				draw_ui_icon(dl, .Git_Branch_02, ir.x + 15, cy, 12.5, sel ? th.status_active : ((sel || rov) ? th.text : th.text_muted))
			} else {
				lbl = checkout_branch_at(&app.checkout, row.idx - 2)
				sel = lbl == cur_br
				if lbl == checkout_current_branch(&app.checkout) {
					detail = tr(loc, .Checkout_Branch_Current)
					detail_right = true
				} else if lbl == checkout_default_branch(&app.checkout) {
					detail = tr(loc, .Checkout_Branch_Default)
					detail_right = true
				}
				draw_ui_icon(dl, .Git_Branch_02, ir.x + 15, cy, 12.5, (sel || rov) ? th.text : th.text_muted)
			}
		case .Remote_Clone:
			host := hi >= 0 ? g_remote.hosts[hi].name : ""
			st, path, branch := ckm_remote_clone(app)
			switch st {
			case .Found:
				lbl = ckm_short_path(path)
				detail = branch
				sel = true
			case .Pending:
				lbl = fmt.tprintf(rtr(loc, .Looking_On), host)
				dim = true
			case .Missing:
				lbl = fmt.tprintf(rtr(loc, .Not_On), host)
				dim = true
			}
			draw_files_icon(dl, ir.x + 15, cy, dim ? th.text_muted : th.text, 12.5)
		}
		tcol := dim ? th.text_muted : ((sel || rov) ? th.text : th.text_secondary)
		right := ir.x + ir.w - ((sel || detail_right) ? 30 : 10)
		lw := measure_text(lbl, 12.5, .Regular)
		dtw := len(detail) > 0 ? measure_text(detail, 11.0, .Regular) : 0
		dw := dtw > 0 ? dtw + 10 : 0
		maxw := max(16.0, right - (ir.x + 28) - dw)
		draw_text_ellipsized(dl, lbl, ir.x + 28, ir, maxw, 12.5, tcol, .Regular)
		if dtw > 0 {
			dx := detail_right ? max(ir.x + 28 + maxw + 8, right - dtw) : (ir.x + 28 + min(lw, maxw) + 10)
			draw_text_ellipsized(dl, detail, dx, ir, max(0, right - dx), 11.0, dcol, .Regular)
		}
		if sel do draw_check_icon(dl, ir.x + ir.w - 14, cy, th.text_secondary)
	}
}

// Trigger label: "Local · main" on this Mac, "forge · main" on a host.
ckm_pill_label :: proc(app: ^App_State, buf: []u8) -> string {
	hi := ckm_host()
	if hi < 0 do return checkout_pill_label(&app.checkout, app.locale, buf)
	name := g_remote.hosts[hi].name
	st, _, branch := ckm_remote_clone(app)
	if st == .Found && len(branch) > 0 do return fmt.bprintf(buf, "%s · %s", name, branch)
	return fmt.bprintf(buf, "%s", name)
}

ckm_pill_icon :: proc() -> UI_Icon {
	return ckm_host() >= 0 ? .Server : .Git_Branch_02
}

ckm_popup_rect :: proc(app: ^App_State, pill: Rect, width, height: f32) -> (Rect, Ckm_Layout) {
	L := ckm_layout(app, height - 64.0)
	w := max(CKM_W, pill.w + 32.0)
	if len(L.query) == 0 do return anchor_popup(pill, w, min(height - 64.0, L.height), width, height), L
	// Searching shortens the list but leaves the menu, and the field being typed in, where they are.
	rows := clamp(len(app.checkout.branches), 1, CKM_LIST_ROWS)
	full := min(height - 64.0, L.list_y + f32(rows) * CKM_ROW_H + CKM_PAD)
	r := anchor_popup(pill, w, full, width, height)
	r.h = min(r.h, L.height)
	return r, L
}

// Opens (or reopens, after a machine pick) the checkout menu under its pill.
ckm_open :: proc(app: ^App_State, pill: Rect, width, height: f32, animate := true) {
	if ckm_host() < 0 && app.checkout.loaded_path_len > 0 {
		path := strings.clone(string(app.checkout.loaded_path_buf[:app.checkout.loaded_path_len]), context.temp_allocator)
		checkout_sync_for_path(&app.checkout, path, true)
	}
	field_clear(&g_ckm.field)
	g_ckm.scroll = 0
	pr, L := ckm_popup_rect(app, pill, width, height)
	if behavior_open_overlay(&app.beh, Overlay_Layer{
		id = ID_CHECKOUT_MENU, kind = .Dropdown,
		bounds = pr, trigger_bounds = pill,
		initial_focus_id = L.search ? ID_CHECKOUT_FILTER : ID_NONE,
		roving_count = i32(L.count), roving_index = i32(ckm_initial_index(app, &L)),
	}) && animate {
		trigger_overlay_entrance(app)
	}
}

// The new chat's host and its checkout there, when "Run on" names a host.
remote_chat_target_new :: proc(app: ^App_State) -> Remote_Chat_Target {
	hi := ckm_host()
	if hi < 0 do return {}
	st, path, _ := ckm_remote_clone(app)
	return Remote_Chat_Target{
		host       = g_remote.hosts[hi].name,
		remote_cwd = st == .Found ? path : "",
		origin     = ckm_project_origin(app),
	}
}
