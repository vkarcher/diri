package diri

// The colour of a sidebar folder, chosen in its menu: one row of round swatches, the first for none.
// The folder shows the swatch under the pointer (or reached with ← →) until the menu closes.

PSEC_SWATCH :: f32(14)
PSEC_SWATCH_PAD :: f32(10) // where the menu's words start

g_tint_at := -1 // the swatch pointed at, an index in PSEC_TINTS

@(private = "file")
tint_pitch :: proc(ir: Rect) -> f32 {return (ir.w - 2 * PSEC_SWATCH_PAD - PSEC_SWATCH) / f32(len(PSEC_TINTS) - 1)}

// Swatch `t` in the menu row `ir`.
tint_swatch_rect :: proc(ir: Rect, t: int) -> Rect {
	return {ir.x + PSEC_SWATCH_PAD + f32(t) * tint_pitch(ir), ir.y + (ir.h - PSEC_SWATCH) * 0.5, PSEC_SWATCH, PSEC_SWATCH}
}

// The pointer is on the menu item `it`, drawn at `ir`.
tint_hover :: proc(it: Ctx_Menu_Item, ir: Rect, x: f32) {
	g_tint_at = -1
	if it.action != .Set_Section_Tint do return
	p := tint_pitch(ir)
	g_tint_at = clamp(int((x - ir.x - PSEC_SWATCH_PAD - PSEC_SWATCH * 0.5 + p * 0.5) / p), 0, len(PSEC_TINTS) - 1)
}

// The arrows brought the menu to `it`: the row starts on the folder's own colour.
tint_follow :: proc(app: ^App_State, it: Ctx_Menu_Item) {
	si := app.ctx_menu.target_idx
	g_tint_at = it.action == .Set_Section_Tint && si >= 0 && si < len(g_psec) ? g_psec[si].tint : -1
}

// ← and → along the swatches. True when the key was for them.
tint_key :: proc(app: ^App_State, items: []Ctx_Menu_Item, key: Key_Code) -> bool {
	top, open := behavior_top_overlay(&app.beh)
	if !open || top.id != ID_CONTEXT_MENU || (key != .Left && key != .Right) do return false
	at := int(top.roving_index)
	if at < 0 || at >= len(items) || items[at].action != .Set_Section_Tint do return false
	g_tint_at = (g_tint_at + (key == .Left ? -1 : 1) + len(PSEC_TINTS)) % len(PSEC_TINTS)
	return true
}

// The colour folder `si` is drawn with: the one pointed at in its open menu, else its own.
tint_shown :: proc(app: ^App_State, si: int) -> int {
	m := &app.ctx_menu
	if g_tint_at >= 0 && m.target_kind == .Section && m.target_idx == si && behavior_is_open(&app.beh, ID_CONTEXT_MENU) do return g_tint_at
	return g_psec[si].tint
}

// Draws the menu item `it` when it is the swatches. A ring marks the folder's colour, a fainter one the
// swatch pointed at, whose name shows as a tooltip.
tint_draw :: proc(dl: ^Draw_List, app: ^App_State, it: Ctx_Menu_Item, ir: Rect, th: ^Theme) -> bool {
	if it.action != .Set_Section_Tint do return false
	si := app.ctx_menu.target_idx
	if si < 0 || si >= len(g_psec) do return true
	for t in 0 ..< len(PSEC_TINTS) {
		tint_swatch_draw(dl, app, tint_swatch_rect(ir, t), t, t == g_psec[si].tint, t == g_tint_at, th)
	}
	return true
}

// Swatch `t` at `r`: `on` is the colour in use, `at` the one pointed at.
tint_swatch_draw :: proc(dl: ^Draw_List, app: ^App_State, r: Rect, t: int, on, at: bool, th: ^Theme) {
	if t == 0 {
		draw_rect(dl, r, {}, r.h * 0.5, th.text_muted, 1.0)
		draw_ui_icon(dl, .X_Close, r.x + r.w * 0.5, r.y + r.h * 0.5, 8.0, th.text_muted)
	} else {
		draw_rect(dl, r, psec_tint_color(t, 1.0), r.h * 0.5)
	}
	if on || at do draw_rect(dl, {r.x - 3, r.y - 3, r.w + 6, r.h + 6}, {}, r.h * 0.5 + 3, on ? th.text : th.text_muted, 1.5)
	tip_hov(at, r, t == 0 ? PSEC_STRINGS[app.locale][.No_Tint] : PSEC_TINT_NAMES[app.locale][t], "", t)
}
