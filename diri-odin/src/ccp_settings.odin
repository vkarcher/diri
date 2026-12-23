package diri

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

// Settings › Accounts for ccp's accounts (ccp_manage.odin), above the other agents' own
// (accounts_view.odin), and the notice over the sidebar's footer when a change failed. A row per
// account in rotation order: the one in use has a check, "Use" switches, the ⋯ menu holds the rest.

Ccp_Menu :: enum u8 {
	None,
	Row,
	Admin,
}

Ccp_Item :: enum u8 {
	Move_Up,
	Move_Down,
	Rotation_In,
	Rotation_Out,
	Give_Seat,
	Refresh,
	Sign_In,
	Address,
	Rename,
	Remove,
}

Ccp_Edit :: enum u8 {
	None,
	Name,
	Address,
}

Ccp_Page :: struct {
	drawn_at:   time.Tick,
	read_at:    time.Tick,
	signed_in:  int, // how many were at the last look: one more has usage to ask for
	// Where things are, each frame.
	use_r:      [CCP_MAX]Rect,
	more_r:     [CCP_MAX]Rect,
	signin_r:   [CCP_MAX]Rect,
	edit_r:     Rect,
	yes_r:      Rect,
	no_r:       Rect,
	add_r:      Rect,
	seats_r:    Rect,
	field_r:    [2]Rect,
	submit_r:   Rect,
	cancel_r:   Rect,
	mode_r:     Rect,
	admin_r:    Rect,
	fault:      Ccp_Fault_Rects,
	menu_r:     Rect,
	item_r:     [len(Ccp_Item)]Rect,
	items:      [len(Ccp_Item)]Ccp_Item,
	item_count: int,
	// What is open.
	menu:       Ccp_Menu,
	menu_row:   int,
	menu_at:    Rect,
	edit:       Ccp_Edit,
	row:        Ccp_Text, // the account being edited, or asked about
	asking:     bool, // whether to remove it
	form:       bool,
	focus:      int,
}

g_ccpp: Ccp_Page
@(private = "file") g_ccp_fields: [3]Text_Field // the form's name and address, then the row's

@(private = "file") CCP_RED :: 0xEF4444

// ── Drawing ──────────────────────────────────────────────────────────────────

@(private = "file")
ccp_page_refresh :: proc(app: ^App_State) {
	p := &g_ccpp
	now := time.tick_now()
	if p.drawn_at == {} || time.duration_seconds(time.tick_diff(p.drawn_at, now)) > 1.5 {
		p.menu, p.edit, p.asking = .None, .None, false
		p.form = p.form && ccp_busy(app)
		g_ccp.want_quota = true
		_ = ccp_run(app, .Read, "")
		p.read_at = now
	}
	p.drawn_at = now
	info := &g_ccp.info
	signed := 0
	for i in 0 ..< info.count do if info.accounts[i].email.len > 0 do signed += 1
	if signed > p.signed_in && p.signed_in > 0 do ccp_read_quota(app)
	p.signed_in = signed
	if info.read && signed < info.count { // a sign-in may end in its terminal at any time
		since := time.duration_seconds(time.tick_diff(p.read_at, now))
		if since >= 3 {
			_ = ccp_run(app, .Read, "")
			p.read_at, since = now, 0
		}
		diri_os_request_render_after((3 - since) * 1000 + 50)
	}
}

@(private = "file")
ccp_button :: proc(dl: ^Draw_List, right, y: f32, label: string, v: Button_Variant, th: ^Theme, live: bool, mx, my: f32) -> Rect {
	w := measure_text(label, 12.5, .Regular) + 24
	r := Rect{right - w, y, w, 26}
	draw_ff_button(dl, r, label, v, th, .Compact, live && rect_contains(r, mx, my), false, false)
	return r
}

// "back@example.com · 5 h 59% · 7 d 10% · Has the seat"
ccp_row_words :: proc(loc: Locale, a: ^Ccp_Account, now: i64) -> (words: string, wrong: bool) {
	parts := make([dynamic]string, 0, 5, context.temp_allocator)
	if a.email.len == 0 {
		append(&parts, ctr(loc, .Not_Signed_In))
		if a.expected.len > 0 do append(&parts, ccp_str(&a.expected))
		return strings.join(parts[:], " · ", context.temp_allocator), true
	}
	if a.expected.len > 0 && ccp_str(&a.email) != ccp_str(&a.expected) {
		return fmt.tprintf(ctr(loc, .Wrong_Address), ccp_str(&a.email), ccp_str(&a.expected)), true
	}
	append(&parts, ccp_str(&a.email))
	for u, w in a.used {
		if u < 0 do continue
		s := fmt.tprintf("%s %d%%", ctr(loc, w == 0 ? .Five_Hours : .Seven_Days), int(u))
		if u >= 90 && a.resets[w] > now {
			buf := make([]u8, 32, context.temp_allocator)
			s = fmt.tprintf(ctr(loc, .Until), s, limit_format_time(buf, a.resets[w], now))
		}
		append(&parts, s)
	}
	#partial switch a.seat {
	case .Yes: append(&parts, ctr(loc, .Has_Seat))
	case .No:  append(&parts, ctr(loc, .No_Seat))
	}
	return strings.join(parts[:], " · ", context.temp_allocator), false
}

CCP_ROW_H :: f32(50)

@(private = "file")
ccp_draw_row :: proc(dl: ^Draw_List, app: ^App_State, i: int, rr: Rect, th: ^Theme, live: bool, mx, my: f32) {
	p := &g_ccpp
	loc := app.locale
	a := &g_ccp.info.accounts[i]
	name := ccp_str(&a.name)
	active := name == ccp_active()
	mine := p.row.len > 0 && ccp_str(&p.row) == name
	menu_here := p.menu == .Row && p.menu_row == i
	hov := live && rect_contains(rr, mx, my)
	if hov || menu_here do draw_rect(dl, rr, th.hover_fill, 10.0)
	if ccp_busy(app) && ccp_str(&g_ccp.busy_name) == name {
		g_ca_mark_key = ca_mark_key_for(fmt.tprintf("ccp-row-%s", name))
		draw_working_mark(dl, rr.x + 16, rr.y + 18, app.elapsed_sec, th.text_secondary)
		g_ca_mark_key = 0
	} else if active {
		draw_ui_icon(dl, .Check, rr.x + 16, rr.y + 18, 12.5, th.text)
	}
	tx := rr.x + 34
	bx := rr.x + rr.w - 8
	by := rr.y + 12
	if p.asking && mine {
		p.no_r = ccp_button(dl, bx, by, ctr(loc, .Cancel), .Ghost, th, live, mx, my)
		p.yes_r = ccp_button(dl, p.no_r.x - 4, by, ctr(loc, .Remove), .Outline, th, live, mx, my)
		tw := p.yes_r.x - 8 - tx
		draw_text_ellipsized(dl, fmt.tprintf(ctr(loc, .Ask_Remove), name), tx, Rect{tx, rr.y + 7, tw, 20}, tw, 13.0, th.text, .Regular)
		draw_text_ellipsized(dl, ctr(loc, .Remove_Note), tx, Rect{tx, rr.y + 27, tw, 18}, tw, 12.0, th.text_secondary, .Regular)
		return
	}
	more := Rect{bx - 26, rr.y + 13, 26, 24}
	p.more_r[i] = more
	if hov || menu_here {
		mh := live && rect_contains(more, mx, my)
		if mh || menu_here do draw_rect(dl, more, menu_here ? th.active_fill : th.hover_fill, 6.0)
		draw_ui_icon(dl, .Dots_Horizontal, more.x + 13, more.y + 12, 13.0, mh || menu_here ? th.text : th.text_muted)
		tip_hov(mh, more, tr(loc, .Ev_More), "", 7400 + i)
	}
	bx = more.x - 6
	if a.email.len == 0 {
		p.signin_r[i] = ccp_button(dl, bx, by, ctr(loc, .Sign_In), .Outline, th, live, mx, my)
		bx = p.signin_r[i].x - 6
	} else if !active {
		p.use_r[i] = ccp_button(dl, bx, by, ctr(loc, .Use), .Ghost, th, live, mx, my)
		bx = p.use_r[i].x - 6
	}
	tw := bx - tx - 8
	words, wrong := ccp_row_words(loc, a, diri_now_unix())
	ime: [4]f32
	if mine && p.edit == .Name {
		p.edit_r = Rect{tx - 12, rr.y + 4, min(tw, 260), 24}
		draw_ff_text_input(dl, p.edit_r, &g_ccp_fields[2], "", true, th, &ime, 7.0)
	} else {
		draw_text_ellipsized(dl, name, tx, Rect{tx, rr.y + 7, tw, 20}, tw, 13.0, th.text, .Regular)
	}
	if mine && p.edit == .Address {
		p.edit_r = Rect{tx - 12, rr.y + 25, min(tw, 300), 24}
		draw_ff_text_input(dl, p.edit_r, &g_ccp_fields[2], ctr(loc, .Address_Ph), true, th, &ime, 7.0)
	} else {
		draw_text_ellipsized(dl, words, tx, Rect{tx, rr.y + 27, tw, 18}, tw, 12.0, wrong ? th.text_secondary : th.text_muted, .Regular)
	}
}

@(private = "file")
ccp_form_ok :: proc() -> bool {
	addr := strings.trim_space(field_str(&g_ccp_fields[1]))
	return ccp_new_name_ok(strings.trim_space(field_str(&g_ccp_fields[0]))) && (len(addr) == 0 || ccp_email_ok(addr))
}

@(private = "file")
ccp_draw_form :: proc(dl: ^Draw_List, app: ^App_State, x, y, w: f32, th: ^Theme, live: bool, mx, my: f32) -> f32 {
	p := &g_ccpp
	loc := app.locale
	cy := y
	for id, k in ([2]Ccp_Word{.Name, .Address}) {
		draw_text_ellipsized(dl, ctr(loc, id), x, Rect{x, cy, w, 18}, w, 12.0, th.text_muted, .Regular)
		p.field_r[k] = Rect{x, cy + 20, w, 32}
		ime: [4]f32
		draw_ff_text_input(dl, p.field_r[k], &g_ccp_fields[k], k == 0 ? "" : ctr(loc, .Address_Ph), p.focus == k, th, &ime, 9.0)
		cy += 64
	}
	ok := ccp_form_ok() && !ccp_busy(app)
	al := ctr(loc, .Add_Sign_In)
	ar := Rect{x, cy + 2, measure_text(al, 13.5, .Regular) + 32, 30}
	draw_ff_button(dl, ar, al, ok ? .Primary : .Outline, th, .Compact, live && ok && rect_contains(ar, mx, my), false, false)
	p.submit_r = ok ? ar : {}
	cl := ctr(loc, .Cancel)
	p.cancel_r = Rect{ar.x + ar.w + 8, ar.y, measure_text(cl, 13.5, .Regular) + 32, 30}
	draw_ff_button(dl, p.cancel_r, cl, .Ghost, th, .Compact, live && rect_contains(p.cancel_r, mx, my), false, false)
	return cy + 32 + 18
}

// The accounts from `y` down. Returns where they end.
@(private = "file")
ccp_draw_accounts :: proc(dl: ^Draw_List, app: ^App_State, px, y0, pw: f32, th: ^Theme, live: bool, mx, my: f32) -> f32 {
	p := &g_ccpp
	info := &g_ccp.info
	loc := app.locale
	y := y0
	if g_ccp.fault.kind != .None {
		h := ccp_fault_height(app, pw - 28)
		draw_rect(dl, Rect{px, y, pw, h + 24}, Color{0, 0, 0, 0}, 12.0, th.border, 1.0)
		p.fault = ccp_fault_draw(dl, app, px + 14, y + 12, pw - 28, th, live, mx, my, 1)
		y += h + 24 + 16
	}
	draw_text_ellipsized(dl, atr(loc, .Claude), px, Rect{px, y, pw, 20}, pw, 12.0, th.text_muted, .Regular)
	y += 24
	out := false
	for i in 0 ..< info.count {
		if !info.accounts[i].rotates && !out {
			out = true
			y += 8
			draw_text_ellipsized(dl, ctr(loc, .Out_Of_Rotation), px, Rect{px, y, pw, 20}, pw, 12.0, th.text_muted, .Regular)
			y += 24
		}
		ccp_draw_row(dl, app, i, Rect{px, y, pw, CCP_ROW_H}, th, live, mx, my)
		y += CCP_ROW_H + 2
	}
	y += 8
	if p.form {
		y = ccp_draw_form(dl, app, px, y, min(pw, 440), th, live, mx, my)
	} else {
		l := ctr(loc, .Add)
		p.add_r = Rect{px, y, measure_text(l, 12.5, .Regular) + 28, 30}
		draw_ff_button(dl, p.add_r, l, .Outline, th, .Compact, live && rect_contains(p.add_r, mx, my), false, false)
		if info.seat_mode {
			s := ctr(loc, .Check_Seats)
			p.seats_r = Rect{p.add_r.x + p.add_r.w + 8, y, measure_text(s, 12.5, .Regular) + 28, 30}
			draw_ff_button(dl, p.seats_r, s, .Ghost, th, .Compact, live && rect_contains(p.seats_r, mx, my), false, false)
			tip(p.seats_r, ctr(loc, .Tip_Check_Seats), "", 7420, !live)
			if ccp_busy(app) && g_ccp.busy_op == .Seats {
				g_ca_mark_key = ca_mark_key_for("ccp-seats")
				draw_working_mark(dl, p.seats_r.x + p.seats_r.w + 12, y + 15, app.elapsed_sec, th.text_secondary)
				g_ca_mark_key = 0
			}
		}
		y += 30 + 18
	}
	ml := ctr(loc, .Move_Seat)
	t_r := Rect{px, y + 5, min(pw - 60, measure_text(ml, 13.5, .Regular) + 4), 20}
	draw_text_ellipsized(dl, ml, px, t_r, pw - 60, 13.5, th.text, .Regular)
	tip(t_r, ctr(loc, .Tip_Move_Seat), "", 7421, !live)
	p.mode_r = Rect{px + pw - 34, y + 5, 34, 20}
	draw_settings_switch(dl, p.mode_r, info.seat_mode, live && rect_contains(p.mode_r, mx, my), th)
	y += 38
	if info.seat_mode {
		l := ctr(loc, .Admin)
		draw_text_ellipsized(dl, l, px, Rect{px, y + 7, pw - 190, 20}, pw - 190, 13.5, th.text, .Regular)
		tip(Rect{px, y + 7, min(pw - 190, measure_text(l, 13.5, .Regular) + 4), 20}, ctr(loc, .Tip_Admin), "", 7422, !live)
		p.admin_r = Rect{px + pw - 172, y, 172, 34}
		draw_ff_select_trigger(dl, p.admin_r, info.admin.len > 0 ? ccp_str(&info.admin) : ctr(loc, .Choose), p.menu == .Admin, live && rect_contains(p.admin_r, mx, my), false, th)
		y += 44
	}
	return y
}

@(private = "file")
ccp_fill_menu :: proc() {
	p := &g_ccpp
	info := &g_ccp.info
	p.item_count = 0
	add :: proc(it: Ccp_Item) {
		g_ccpp.items[g_ccpp.item_count] = it
		g_ccpp.item_count += 1
	}
	a := &info.accounts[p.menu_row]
	fixed := ccp_str(&a.name) == "default" // ~/.claude itself
	n := ccp_rotation_count(info)
	if a.rotates && p.menu_row > 0 do add(.Move_Up)
	if a.rotates && p.menu_row < n - 1 do add(.Move_Down)
	if !a.rotates do add(.Rotation_In)
	else if n > 2 do add(.Rotation_Out)
	if a.seat == .No && ccp_seat_holder() >= 0 do add(.Give_Seat)
	if a.email.len > 0 && a.used[0] < 0 && a.used[1] < 0 do add(.Refresh)
	if a.email.len > 0 do add(.Sign_In)
	add(.Address)
	if !fixed do add(.Rename)
	if !fixed && ccp_str(&a.name) != ccp_active() do add(.Remove)
}

@(private = "file")
ccp_draw_menu :: proc(dl: ^Draw_List, app: ^App_State, pane: Rect, th: ^Theme, is_top: bool, mx, my: f32) {
	p := &g_ccpp
	info := &g_ccp.info
	if p.menu == .Row && p.menu_row >= info.count do p.menu = .None
	if p.menu == .None do return
	if p.menu == .Row do ccp_fill_menu()
	n := p.menu == .Row ? p.item_count : info.count
	w := p.menu == .Row ? f32(210) : p.menu_at.w
	h := f32(n) * 28 + 12
	y := p.menu_at.y + p.menu_at.h + 4
	if y + h > pane.y + pane.h - 8 do y = max(pane.y + 8, p.menu_at.y - h - 4)
	p.menu_r = Rect{p.menu_at.x + p.menu_at.w - w, y, w, h}
	draw_surface(dl, p.menu_r, 4, 12.0, th, 2)
	for k in 0 ..< n {
		ir := Rect{p.menu_r.x + 6, y + 6 + f32(k) * 28, w - 12, 28}
		p.item_r[k] = ir
		if is_top && rect_contains(ir, mx, my) do draw_rect(dl, ir, th.hover_fill, 8.0)
		if p.menu == .Admin {
			name := ccp_str(&info.accounts[k].name)
			draw_text_ellipsized(dl, name, ir.x + 10, ir, w - 48, 13.0, th.text, .Regular)
			if name == ccp_str(&info.admin) do draw_ui_icon(dl, .Check, ir.x + ir.w - 14, ir.y + 14, 11.5, th.text_secondary)
		} else {
			it := p.items[k]
			draw_text_ellipsized(dl, CCP_ITEMS[app.locale][it], ir.x + 10, ir, w - 24, 13.0, it == .Remove ? rgba_hex(CCP_RED) : th.text, .Regular)
		}
	}
}

// main.odin's Accounts page: ccp's accounts, then what upstream draws for the other agents.
ccp_settings_draw :: proc(dl: ^Draw_List, app: ^App_State, pane: Rect, th: ^Theme, mx, my: f32, is_top: bool, dt: f32) -> (anim: bool) {
	if !ccp_on() do return accounts_settings_draw(dl, app, pane, th, mx, my, is_top)
	ccp_page_refresh(app)
	p := &g_ccpp
	p.use_r, p.more_r, p.signin_r, p.field_r = {}, {}, {}, {}
	p.edit_r, p.yes_r, p.no_r, p.add_r, p.seats_r, p.submit_r, p.cancel_r, p.admin_r, p.fault = {}, {}, {}, {}, {}, {}, {}, {}, {}
	sa := &app.settings_scroll
	vp := settings_general_vp(pane)
	live := is_top && p.menu == .None && rect_contains(vp, mx, my)
	old_clip := dl.clip
	_ = clip_push(dl, vp)
	old_fade := scroll_fade_push(dl, vp, sa.offset, sa.content_h)
	y := pane.y + 62 - scroll_shown(sa)
	y = ccp_draw_accounts(dl, app, pane.x + 28, y, max(260.0, pane.w - 56), th, live, mx, my)
	draw_rect(dl, Rect{pane.x + 28, y + 4, max(260.0, pane.w - 56), 1}, th.border)
	y += 18
	anim = accounts_settings_draw(dl, app, Rect{pane.x, y - 62, pane.w, pane.h}, th, mx, my, live) // it starts 62 under its pane's top
	y = g_accp.add_r[3].y + g_accp.add_r[3].h
	dl.fade = old_fade
	dl.clip = old_clip
	sa.content_h = y + 20 - vp.y + scroll_shown(sa)
	if over := max(0, sa.content_h - vp.h); sa.offset > over {
		sa.offset = over
		anim = true
	}
	anim |= draw_overlay_scrollbar(dl, vp, sa, mx, my, th, dt)
	ccp_draw_menu(dl, app, pane, th, is_top, mx, my)
	return
}

// ── Input ────────────────────────────────────────────────────────────────────

@(private = "file")
ccp_edit_start :: proc(what: Ccp_Edit, i: int) {
	p := &g_ccpp
	a := &g_ccp.info.accounts[i]
	p.edit, p.row, p.asking = what, a.name, false
	f := &g_ccp_fields[2]
	field_clear(f)
	field_append_text(f, what == .Name ? ccp_str(&a.name) : a.expected.len > 0 ? ccp_str(&a.expected) : ccp_str(&a.email))
	field_select_all(f)
}

@(private = "file")
ccp_edit_commit :: proc(app: ^App_State) {
	if ccp_busy(app) do return // the field stays until it can be sent
	p := &g_ccpp
	what, row := p.edit, p.row
	p.edit = .None
	i := ccp_info_find(&g_ccp.info, ccp_str(&row))
	text := strings.trim_space(field_str(&g_ccp_fields[2]))
	if i < 0 do return
	name := ccp_str(&row)
	#partial switch what {
	case .Name:
		if ccp_new_name_ok(text) do _ = ccp_run(app, .Rename, name, "rename", name, text)
	case .Address:
		if ccp_email_ok(text) && text != ccp_str(&g_ccp.info.accounts[i].expected) do _ = ccp_run(app, .Address, name, "email", name, text)
	}
}

@(private = "file")
ccp_form_submit :: proc(app: ^App_State) {
	if !ccp_form_ok() do return
	name := strings.trim_space(field_str(&g_ccp_fields[0]))
	addr := strings.trim_space(field_str(&g_ccp_fields[1]))
	if len(addr) > 0 do _ = ccp_run(app, .Add, name, "add", name, addr)
	else do _ = ccp_run(app, .Add, name, "add", name)
}

@(private = "file")
ccp_form_open :: proc() {
	field_clear(&g_ccp_fields[0])
	field_clear(&g_ccp_fields[1])
	g_ccpp.form, g_ccpp.focus = true, 0
}

// The rows are not where they were drawn: nothing can be pressed there until they are drawn again.
ccp_settings_moved :: proc() {
	p := &g_ccpp
	p.menu = .None
	p.use_r, p.more_r, p.signin_r = {}, {}, {}
}

// An account was just made: its sign-in comes next.
ccp_settings_added :: proc(app: ^App_State, name: string) {
	g_ccpp.form = false
	ccp_sign_in(app, name)
}

@(private = "file")
ccp_menu_pick :: proc(app: ^App_State, it: Ccp_Item, i: int) {
	a := &g_ccp.info.accounts[i]
	name := ccp_str(&a.name)
	switch it {
	case .Move_Up:      ccp_move(app, name, -1)
	case .Move_Down:    ccp_move(app, name, 1)
	case .Rotation_In:  _ = ccp_set_rotation(app, name, true)
	case .Rotation_Out: _ = ccp_set_rotation(app, name, false)
	case .Give_Seat:
		if h := ccp_seat_holder(); h >= 0 do _ = ccp_run(app, .Give_Seat, name, "seat", ccp_str(&g_ccp.info.accounts[h].name), name)
	case .Refresh:      _ = ccp_run(app, .Refresh, name, "refresh", name)
	case .Sign_In:      ccp_sign_in(app, name)
	case .Address:      ccp_edit_start(.Address, i)
	case .Rename:       ccp_edit_start(.Name, i)
	case .Remove:       g_ccpp.asking, g_ccpp.row, g_ccpp.edit = true, a.name, .None
	}
}

// A press on the page. False: upstream's part looks at it.
ccp_settings_click :: proc(app: ^App_State, x, y: f32) -> bool {
	if !ccp_on() do return false
	p := &g_ccpp
	info := &g_ccp.info
	hit :: proc(r: Rect, x, y: f32) -> bool {return r.w > 0 && rect_contains(r, x, y)}
	if p.menu != .None { // an open menu takes every press
		kind := p.menu
		p.menu = .None
		for k in 0 ..< (kind == .Row ? p.item_count : info.count) do if hit(p.item_r[k], x, y) {
			if kind == .Admin do _ = ccp_run(app, .Admin, "", "admin", ccp_str(&info.accounts[k].name))
			else if p.menu_row < info.count do ccp_menu_pick(app, p.items[k], p.menu_row)
			return true
		}
		return true
	}
	if ccp_fault_press(app, &p.fault, x, y) do return true
	if p.edit != .None {
		if hit(p.edit_r, x, y) do return true
		ccp_edit_commit(app)
	}
	if p.asking {
		yes := hit(p.yes_r, x, y)
		if yes && ccp_busy(app) do return true
		p.asking = false
		if yes do _ = ccp_run(app, .Remove, ccp_str(&p.row), "rm", "--yes", ccp_str(&p.row))
		if yes || hit(p.no_r, x, y) do return true
	}
	if p.form {
		for r, k in p.field_r do if hit(r, x, y) {
			p.focus = k
			return true
		}
		if hit(p.submit_r, x, y) {
			ccp_form_submit(app)
			return true
		}
		if hit(p.cancel_r, x, y) {
			p.form = false
			return true
		}
	}
	for i in 0 ..< info.count {
		name := ccp_str(&info.accounts[i].name)
		switch {
		case hit(p.use_r[i], x, y):    ccp_use(app, name)
		case hit(p.signin_r[i], x, y): ccp_sign_in(app, name)
		case hit(p.more_r[i], x, y):   p.menu, p.menu_row, p.menu_at = .Row, i, p.more_r[i]
		case:                          continue
		}
		return true
	}
	switch {
	case hit(p.add_r, x, y):   ccp_form_open()
	case hit(p.seats_r, x, y): _ = ccp_run(app, .Seats, "", "seats")
	case hit(p.admin_r, x, y): p.menu, p.menu_at = .Admin, p.admin_r
	case hit(p.mode_r, x, y):
		on := !info.seat_mode
		if ccp_run(app, .Mode, "", "mode", on ? "on" : "off") do info.seat_mode = on // shown at once
	case:                      return false
	}
	return true
}

// Esc closes what is open on the page before it closes Settings.
ccp_settings_escape :: proc() -> bool {
	p := &g_ccpp
	switch {
	case !ccp_on():       return false
	case p.menu != .None: p.menu = .None
	case p.edit != .None: p.edit = .None
	case p.asking:        p.asking = false
	case p.form:          p.form = false
	case:                 return false
	}
	return true
}

@(private = "file")
ccp_focused_field :: proc() -> ^Text_Field {
	p := &g_ccpp
	if !ccp_on() || p.menu != .None do return nil
	if p.edit != .None do return &g_ccp_fields[2]
	return p.form ? &g_ccp_fields[p.focus] : nil
}

ccp_settings_key :: proc(app: ^App_State, e: Event) -> bool {
	if e.key == .Escape do return ccp_settings_escape()
	f := ccp_focused_field()
	if f == nil do return false
	cmd := e.mods & MOD_CMD != 0
	#partial switch e.key {
	case .Enter:
		if g_ccpp.edit != .None do ccp_edit_commit(app)
		else do ccp_form_submit(app)
		return true
	case .Tab:
		if g_ccpp.edit == .None do g_ccpp.focus = 1 - g_ccpp.focus
		return true
	case .V:
		if cmd {
			buf: [512]u8
			if n := diri_os_clipboard_get(raw_data(buf[:]), i32(len(buf))); n > 0 do field_append_text(f, strings.trim_space(string(buf[:n])))
			return true
		}
	case .C, .X:
		if cmd {
			if sel := field_selected_text(f); len(sel) > 0 {
				diri_os_clipboard_set(raw_data(sel), i32(len(sel)))
				if e.key == .X do field_delete_selection(f)
			}
			return true
		}
	}
	field_handle_event(f, e)
	return true
}

ccp_settings_text :: proc(e: Event) -> bool {
	f := ccp_focused_field()
	if f == nil do return false
	field_handle_event(f, e)
	return true
}

// ── What went wrong ──────────────────────────────────────────────────────────
// Said once: on the Accounts page while it is open, else in a card over the footer's account name. It
// stays until it is closed or the next change starts.

Ccp_Fault_Rects :: struct {
	again_r: Rect,
	help_r:  Rect,
	close_r: Rect,
}

Ccp_Notice :: struct {
	at:     Rect, // the account name in the footer
	at_sec: f64, // when it was last drawn
	r:      Rect,
	hit:    Ccp_Fault_Rects,
	vis:    Spring,
}

g_ccpn: Ccp_Notice

ccp_fault_words :: proc(loc: Locale, f: ^Ccp_Fault) -> (title, body, help: string) {
	name := ccp_str(&f.name)
	#partial switch f.op {
	case .Use:       title = fmt.tprintf(ctr(loc, .F_Use), name)
	case .Add:       title = fmt.tprintf(ctr(loc, .F_Add), name)
	case .Rename:    title = fmt.tprintf(ctr(loc, .F_Rename), name)
	case .Remove:    title = fmt.tprintf(ctr(loc, .F_Remove), name)
	case .Seats:     title = ctr(loc, .F_Seats)
	case .Give_Seat: title = fmt.tprintf(ctr(loc, .F_Give_Seat), name)
	case .Refresh:   title = fmt.tprintf(ctr(loc, .F_Refresh), name)
	case:            title = ctr(loc, .F_Other)
	}
	switch f.kind {
	case .None:
	case .No_Tab:     body, help = ctr(loc, .B_No_Tab), ctr(loc, .Open_Claude)
	case .Not_Loaded: body, help = ctr(loc, .B_Not_Loaded), ctr(loc, .Open_Claude)
	case .Refused:    body, help = ctr(loc, .B_Refused), ctr(loc, .Open_Claude)
	case .Automation: body, help = ctr(loc, .B_Automation), ctr(loc, .Open_System)
	case .Scripts:    body = ctr(loc, .B_Scripts)
	case .In_Use:     body = fmt.tprintf(ctr(loc, .B_In_Use), name)
	case .No_Seat:    body = fmt.tprintf(ctr(loc, .B_No_Seat), name)
	case .Not_Member: body = fmt.tprintf(ctr(loc, .B_Not_Member), name)
	case .Signed_Out: body, help = fmt.tprintf(ctr(loc, .B_Signed_Out), name), ctr(loc, .Sign_In)
	case .Other:      body = f.len > 0 ? string(f.said[:f.len]) : ctr(loc, .B_Silent)
	}
	if f.op == .Use do body = strings.concatenate({body, " ", fmt.tprintf(ctr(loc, .Still_On), ccp_active())}, context.temp_allocator)
	return
}

@(private = "file")
ccp_fault_height :: proc(app: ^App_State, w: f32) -> f32 {
	_, body, help := ccp_fault_words(app.locale, &g_ccp.fault)
	_, h := measure_text_wrapped(body, w, 12.5, 18)
	return 20 + 4 + h + (len(help) > 0 || g_ccp.fault.op == .Use ? 10 + 26 : 0)
}

@(private = "file")
ccp_fault_draw :: proc(dl: ^Draw_List, app: ^App_State, x, y, w: f32, th: ^Theme, live: bool, mx, my, alpha: f32) -> (r: Ccp_Fault_Rects) {
	title, body, help := ccp_fault_words(app.locale, &g_ccp.fault)
	draw_text_ellipsized(dl, title, x, Rect{x, y, w - 28, 20}, w - 28, 13.0, ff_alpha(th.text, alpha), .Medium)
	r.close_r = Rect{x + w - 22, y - 2, 24, 24}
	hov := live && rect_contains(r.close_r, mx, my)
	if hov do draw_rect(dl, r.close_r, th.hover_fill, 12.0)
	draw_close_icon(dl, r.close_r.x + 12, r.close_r.y + 12, ff_alpha(hov ? th.text : th.text_muted, alpha))
	h := draw_text_wrapped(dl, body, x, y + 24, w, 12.5, 18, ff_alpha(th.text_secondary, alpha))
	if alpha < 0.6 do return // the buttons come once the card is there
	bx, by := x, y + 24 + h + 10
	button :: proc(dl: ^Draw_List, bx: ^f32, by: f32, label: string, v: Button_Variant, th: ^Theme, live: bool, mx, my: f32) -> Rect {
		b := Rect{bx^, by, measure_text(label, 12.5, .Regular) + 24, 26}
		draw_ff_button(dl, b, label, v, th, .Compact, live && rect_contains(b, mx, my), false, false)
		bx^ += b.w + 6
		return b
	}
	if g_ccp.fault.op == .Use do r.again_r = button(dl, &bx, by, ctr(app.locale, .Try_Again), .Outline, th, live, mx, my)
	if len(help) > 0 do r.help_r = button(dl, &bx, by, help, g_ccp.fault.op == .Use ? .Ghost : .Outline, th, live, mx, my)
	return
}

@(private = "file")
ccp_fault_press :: proc(app: ^App_State, r: ^Ccp_Fault_Rects, x, y: f32) -> bool {
	f := g_ccp.fault
	if f.kind == .None do return false
	switch {
	case r.close_r.w > 0 && rect_contains(r.close_r, x, y):
		g_ccp.fault = {}
	case r.again_r.w > 0 && rect_contains(r.again_r, x, y):
		ccp_use(app, ccp_str(&f.name))
	case r.help_r.w > 0 && rect_contains(r.help_r, x, y):
		#partial switch f.kind {
		case .Automation:
			diri_os_open_url("x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
		case .Signed_Out:
			g_ccp.fault = {}
			ccp_sign_in(app, ccp_str(&f.name))
		case: // Safari, whichever browser is the default: ccp works through it
			when !ODIN_TEST do _, _ = proc_start(os.Process_Desc{command = {"/usr/bin/open", "-a", "Safari", "https://claude.ai/admin-settings/members"}})
		}
	case:
		return false
	}
	return true
}

CCP_NOTICE_W :: f32(300)

// Places and draws the card. True while it moves.
ccp_notice_frame :: proc(dl: ^Draw_List, app: ^App_State, th: ^Theme, mx, my: f32, blocked: bool, dt: f32) -> bool {
	n := &g_ccpn
	on_page := behavior_is_open(&app.beh, ID_SETTINGS_DIALOG) && app.settings_tab == .Accounts
	on := g_ccp.fault.kind != .None && !on_page
	n.vis.target = on ? 1 : 0
	if sb_swipe_reduce_motion() || !on do n.vis = spring_init(n.vis.target)
	moving := spring_step(&n.vis, dt, 0.20)
	if !on {
		n.r, n.hit = {}, {}
		return moving
	}
	a := clamp(n.vis.value, 0, 1)
	h := ccp_fault_height(app, CCP_NOTICE_W - 28) + 24
	at := app.elapsed_sec - n.at_sec < 0.5 ? n.at : Rect{16, app.win_h - 12, 0, 0} // the sidebar is hidden
	x := clamp(at.x + at.w - CCP_NOTICE_W, 12, max(12, app.win_w - CCP_NOTICE_W - 12))
	n.r = Rect{x, max(8, at.y - h - 8 + (1 - a) * 6), CCP_NOTICE_W, h}
	prof_draw_card(dl, n.r, 14, th, a, false) // profiles.odin
	n.hit = ccp_fault_draw(dl, app, x + 14, n.r.y + 12, CCP_NOTICE_W - 28, th, !blocked, mx, my, a)
	return moving
}

ccp_notice_press :: proc(app: ^App_State, x, y: f32) -> bool {
	if g_ccpn.r.w <= 0 || !rect_contains(g_ccpn.r, x, y) || app.beh.overlay_count > 0 do return false
	_ = ccp_fault_press(app, &g_ccpn.hit, x, y)
	return true
}

ccp_notice_pointer :: proc(x, y: f32) -> bool {
	for r in ([3]Rect{g_ccpn.hit.again_r, g_ccpn.hit.help_r, g_ccpn.hit.close_r}) do if r.w > 0 && rect_contains(r, x, y) do return true
	return false
}

// ── Words ────────────────────────────────────────────────────────────────────

Ccp_Word :: enum u8 {
	Not_Signed_In, Wrong_Address, Five_Hours, Seven_Days, Until, Has_Seat, No_Seat,
	Use, Sign_In, Cancel, Remove, Ask_Remove, Remove_Note,
	Add, Add_Sign_In, Name, Address, Address_Ph, Out_Of_Rotation,
	Check_Seats, Tip_Check_Seats, Move_Seat, Tip_Move_Seat, Admin, Tip_Admin, Choose,
	F_Use, F_Add, F_Rename, F_Remove, F_Seats, F_Give_Seat, F_Refresh, F_Other,
	B_No_Tab, B_Not_Loaded, B_Refused, B_Automation, B_Scripts, B_In_Use, B_No_Seat, B_Not_Member, B_Signed_Out, B_Silent,
	Still_On, Try_Again, Open_Claude, Open_System,
}

ctr :: proc(loc: Locale, id: Ccp_Word) -> string {return CCP_WORDS[loc][id]}

CCP_WORDS := [Locale][Ccp_Word]string {
	.EN = {
		.Not_Signed_In = "Not signed in", .Wrong_Address = "Signed in as %s, not %s",
		.Five_Hours = "5 h", .Seven_Days = "7 d", .Until = "%s until %s", .Has_Seat = "Has the seat", .No_Seat = "No seat",
		.Use = "Use", .Sign_In = "Sign in", .Cancel = "Cancel", .Remove = "Remove",
		.Ask_Remove = "Remove %s?", .Remove_Note = "Its folder goes to the Trash. Conversations stay.",
		.Add = "Add account", .Add_Sign_In = "Add and sign in", .Name = "Name", .Address = "Email address", .Address_Ph = "Optional",
		.Out_Of_Rotation = "Out of rotation",
		.Check_Seats = "Check seats", .Tip_Check_Seats = "Asks claude.ai, through Safari, which accounts have a seat",
		.Move_Seat = "Move the team seat when switching", .Tip_Move_Seat = "Takes the seat from the account you leave and gives it to the one you pick",
		.Admin = "Organization administrator", .Tip_Admin = "The account whose Safari window moves the seats", .Choose = "Choose",
		.F_Use = "Couldn't switch to %s", .F_Add = "Couldn't add %s", .F_Rename = "Couldn't rename %s", .F_Remove = "Couldn't remove %s",
		.F_Seats = "Couldn't check the seats", .F_Give_Seat = "Couldn't give the seat to %s", .F_Refresh = "Couldn't read the usage of %s", .F_Other = "Couldn't save the change",
		.B_No_Tab = "Safari has no claude.ai tab open.",
		.B_Not_Loaded = "claude.ai didn't load in Safari. Check that you're signed in there.",
		.B_Refused = "claude.ai refused. Check that the administrator is signed in there.",
		.B_Automation = "Diri isn't allowed to control Safari. Turn it on under Automation.",
		.B_Scripts = "Turn on Allow JavaScript from Apple Events in Safari's Developer settings.",
		.B_In_Use = "Claude is running on %s. Quit it first.",
		.B_No_Seat = "claude.ai didn't give %s the seat.", .B_Not_Member = "%s isn't in the organization.",
		.B_Signed_Out = "%s needs to sign in again.", .B_Silent = "ccp stopped without saying why.",
		.Still_On = "You're still on %s.", .Try_Again = "Try again", .Open_Claude = "Open claude.ai", .Open_System = "Open System Settings",
	},
	.ES = {
		.Not_Signed_In = "Sin iniciar sesión", .Wrong_Address = "Sesión de %s, no de %s",
		.Five_Hours = "5 h", .Seven_Days = "7 d", .Until = "%s hasta %s", .Has_Seat = "Tiene la plaza", .No_Seat = "Sin plaza",
		.Use = "Usar", .Sign_In = "Iniciar sesión", .Cancel = "Cancelar", .Remove = "Quitar",
		.Ask_Remove = "¿Quitar %s?", .Remove_Note = "Su carpeta va a la papelera. Las conversaciones se quedan.",
		.Add = "Añadir cuenta", .Add_Sign_In = "Añadir e iniciar sesión", .Name = "Nombre", .Address = "Correo electrónico", .Address_Ph = "Opcional",
		.Out_Of_Rotation = "Fuera de la rotación",
		.Check_Seats = "Ver plazas", .Tip_Check_Seats = "Pregunta a claude.ai, con Safari, qué cuentas tienen plaza",
		.Move_Seat = "Mover la plaza del equipo al cambiar", .Tip_Move_Seat = "Quita la plaza a la cuenta que dejas y se la da a la que eliges",
		.Admin = "Administrador de la organización", .Tip_Admin = "La cuenta cuya ventana de Safari mueve las plazas", .Choose = "Elegir",
		.F_Use = "No se pudo cambiar a %s", .F_Add = "No se pudo añadir %s", .F_Rename = "No se pudo renombrar %s", .F_Remove = "No se pudo quitar %s",
		.F_Seats = "No se pudieron ver las plazas", .F_Give_Seat = "No se pudo dar la plaza a %s", .F_Refresh = "No se pudo leer el uso de %s", .F_Other = "No se pudo guardar el cambio",
		.B_No_Tab = "Safari no tiene ninguna pestaña de claude.ai abierta.",
		.B_Not_Loaded = "claude.ai no se cargó en Safari. Comprueba que tienes la sesión iniciada.",
		.B_Refused = "claude.ai lo rechazó. Comprueba que el administrador tiene la sesión iniciada.",
		.B_Automation = "Diri no tiene permiso para controlar Safari. Actívalo en Automatización.",
		.B_Scripts = "Activa Permitir JavaScript desde Eventos Apple en los ajustes de desarrollador de Safari.",
		.B_In_Use = "Claude está en marcha con %s. Ciérralo antes.",
		.B_No_Seat = "claude.ai no le dio la plaza a %s.", .B_Not_Member = "%s no está en la organización.",
		.B_Signed_Out = "%s tiene que volver a iniciar sesión.", .B_Silent = "ccp se detuvo sin decir por qué.",
		.Still_On = "Sigues en %s.", .Try_Again = "Reintentar", .Open_Claude = "Abrir claude.ai", .Open_System = "Abrir Ajustes del Sistema",
	},
	.ZH = {
		.Not_Signed_In = "未登录", .Wrong_Address = "当前登录 %s，应为 %s",
		.Five_Hours = "5 小时", .Seven_Days = "7 天", .Until = "%s，至 %s", .Has_Seat = "有席位", .No_Seat = "无席位",
		.Use = "使用", .Sign_In = "登录", .Cancel = "取消", .Remove = "移除",
		.Ask_Remove = "移除 %s？", .Remove_Note = "其文件夹会移到废纸篓，对话保留。",
		.Add = "添加账户", .Add_Sign_In = "添加并登录", .Name = "名称", .Address = "电子邮件", .Address_Ph = "可选",
		.Out_Of_Rotation = "不参与轮换",
		.Check_Seats = "查看席位", .Tip_Check_Seats = "通过 Safari 向 claude.ai 查询哪些账户有席位",
		.Move_Seat = "切换时移动团队席位", .Tip_Move_Seat = "从离开的账户收回席位，并分配给所选账户",
		.Admin = "组织管理员", .Tip_Admin = "由此账户的 Safari 窗口移动席位", .Choose = "选择",
		.F_Use = "无法切换到 %s", .F_Add = "无法添加 %s", .F_Rename = "无法重命名 %s", .F_Remove = "无法移除 %s",
		.F_Seats = "无法查看席位", .F_Give_Seat = "无法将席位分配给 %s", .F_Refresh = "无法读取 %s 的用量", .F_Other = "无法保存更改",
		.B_No_Tab = "Safari 没有打开 claude.ai 标签页。",
		.B_Not_Loaded = "claude.ai 未在 Safari 中加载。请确认已在那里登录。",
		.B_Refused = "claude.ai 已拒绝。请确认管理员已在那里登录。",
		.B_Automation = "Diri 无权控制 Safari。请在“自动化”中开启。",
		.B_Scripts = "请在 Safari 的开发者设置中开启“允许来自 Apple 事件的 JavaScript”。",
		.B_In_Use = "Claude 正在 %s 上运行。请先退出。",
		.B_No_Seat = "claude.ai 未将席位分配给 %s。", .B_Not_Member = "%s 不在该组织中。",
		.B_Signed_Out = "%s 需要重新登录。", .B_Silent = "ccp 已停止，未说明原因。",
		.Still_On = "仍在使用 %s。", .Try_Again = "重试", .Open_Claude = "打开 claude.ai", .Open_System = "打开系统设置",
	},
}

CCP_ITEMS := [Locale][Ccp_Item]string {
	.EN = {
		.Move_Up = "Move up", .Move_Down = "Move down", .Rotation_In = "Put in rotation", .Rotation_Out = "Take out of rotation",
		.Give_Seat = "Give it the seat", .Refresh = "Read its usage", .Sign_In = "Sign in again", .Address = "Change address", .Rename = "Rename", .Remove = "Remove",
	},
	.ES = {
		.Move_Up = "Subir", .Move_Down = "Bajar", .Rotation_In = "Poner en la rotación", .Rotation_Out = "Sacar de la rotación",
		.Give_Seat = "Darle la plaza", .Refresh = "Leer su uso", .Sign_In = "Volver a iniciar sesión", .Address = "Cambiar correo", .Rename = "Renombrar", .Remove = "Quitar",
	},
	.ZH = {
		.Move_Up = "上移", .Move_Down = "下移", .Rotation_In = "加入轮换", .Rotation_Out = "移出轮换",
		.Give_Seat = "分配席位", .Refresh = "读取用量", .Sign_In = "重新登录", .Address = "更改电子邮件", .Rename = "重命名", .Remove = "移除",
	},
}

@(test)
test_fork_ccp_words :: proc(t: ^testing.T) {
	for l in Locale {
		for w in Ccp_Word do testing.expectf(t, len(CCP_WORDS[l][w]) > 0, "%v %v", l, w)
		for w in Ccp_Item do testing.expectf(t, len(CCP_ITEMS[l][w]) > 0, "%v %v", l, w)
	}
}
