package diri

import "core:strings"

// Where this fork (vkarcher) meets the upstream code. Every upstream file it touches holds one-line
// calls to the procedures here or in the fork's own files, so that merging an upstream release seldom
// conflicts. The fork's own files: fork_hooks, profiles, project_sections, ccp_account, ccp_manage, ccp_settings,
// term_resume, resume_by_id, session_swap, session_restart, folder_tint, folder_drop, session_restore,
// git_history, git_history_ops, git_history_ui, git_repos, agent_cards, agent_cards_ui.
// Keep it so: a new feature goes in a file of its own, with one line where upstream calls it.
// docs/fork.md lists the features and how to merge upstream.

// The fork's items stop here, so upstream's own always fit in CTX_MENU_MAX.
FORK_MENU_MAX :: 16 // the profile menu: nine profiles and five actions

// main: reads the fork's files.
fork_init :: proc() {
	psec_load() // project_sections.odin
	card_load() // agent_cards.odin
	if prof_load() do prof_settle_folders() // profiles.odin
}

// ── Context menus ────────────────────────────────────────────────────────────

// build_ctx_menu_items: what the fork adds to a session's menu.
fork_session_ctx_items :: proc(app: ^App_State, idx: int, out: ^[CTX_MENU_MAX]Ctx_Menu_Item, n: ^int) {
	restart_ctx_item(app, idx, out, n) // session_restart.odin
	swap_ctx_item(app, idx, out, n) // session_swap.odin
	if len(term_resume_command(app, idx)) > 0 { // term_resume.odin
		out[n^] = Ctx_Menu_Item{.Copy_Resume_Command, TERM_RESUME_LABEL[app.locale], false, 0}
		n^ += 1
	}
	git_session_ctx_item(app, idx, out, n) // git_history_ui.odin
	psec_session_ctx_items(app, idx, out, n)
	if f, _ := psec_shown_folder(app, idx); f < 0 && len(agent_id(&app.agents[idx])) > 0 do prof_ctx_items(app, .Session_To_Profile, out, n)
}

// build_ctx_menu_items: the menus only the fork has. Returns how many items they hold.
fork_ctx_items :: proc(app: ^App_State, out: ^[CTX_MENU_MAX]Ctx_Menu_Item) -> (n: int) {
	#partial switch app.ctx_menu.target_kind {
	case .Section:
		if si := app.ctx_menu.target_idx; si >= 0 && si < len(g_psec) {
			psec_folder_ctx_items(app, si, out, &n)
		} else if si < 0 { // the sidebar's empty space
			if len(g_psec) < PSEC_MAX {
				out[n] = Ctx_Menu_Item{.New_Section, PSEC_STRINGS[app.locale][.New_Section], false, 0}
				n += 1
			}
			if len(g_cards.list) < CARD_MAX {
				out[n] = card_menu_item(app, .New) // agent_cards_ui.odin
				n += 1
			}
		}
	case .Card:
		card_menu_items(app, app.ctx_menu.target_idx, out, &n)
	case .Draft:
		out[0] = Ctx_Menu_Item{.Discard_Draft, tr(app.locale, .Tip_Discard_Draft), true, 0}
		n = 1
	case .Account:
		ccp_ctx_items(app, out, &n)
	case .Profile:
		prof_menu_items(app, out, &n)
	case .Git:
		git_ctx_items(app, out, &n)
	}
	return
}

// execute_ctx_action: runs the fork's actions. False leaves `act` to upstream.
fork_ctx_action :: proc(app: ^App_State, act: Ctx_Action, arg: int) -> bool {
	kind, t := app.ctx_menu.target_kind, app.ctx_menu.target_idx
	on_agent := kind == .Agent && t >= 0 && t < app.agent_count
	#partial switch act {
	case .Move_Up, .Move_Down:
		d := act == .Move_Up ? -1 : 1
		if kind == .Profile do prof_move(app, arg, d)
		else if kind == .Group do reorder_project_group(app, t, psec_neighbor(app, t, d)) // past the projects listed in folders
		else if kind == .Section do psec_shift(app, t, d)
		else do return false
	case .Move_To_Section:
		if kind == .Group do psec_move(app, t, arg)
		else if on_agent && arg == PSEC_PROJECT_OUT do psec_move(app, app.agents[t].group, -1)
		else if on_agent && !proj_move(app, t, arg) do psec_move_session(app, t, arg) // project_rows.odin
	case .New_Section:
		if kind == .Section do psec_new(app)
		else if kind == .Group do psec_new(app, t)
		else if on_agent do psec_new(app, app.agents[t].group, (proj_is_solo(app, t) || proj_page_host(app, t) >= 0) && len(psec_group_key(app, app.agents[t].group)) > 0 ? -1 : t)
	case .New_Terminal:
		if kind != .Section do return false
		psec_new_terminal(app, t)
	case .Set_Section_Tint:
		if kind == .Section do psec_set_tint(app, t, g_tint_at) // folder_tint.odin
	case .Remove_Section:
		if kind == .Section do psec_remove(app, t)
	case .Rename_Section:
		if kind == .Section do rename_start_folder(app, t)
	case .Section_To_Profile:
		if kind == .Section do psec_set_profile(app, t, arg)
	case .Session_To_Profile:
		if on_agent do prof_move_session(app, t, arg)
	case .Use_Account:
		if kind == .Account && arg >= 0 && arg < g_ccp.count do ccp_use(app, ccp_name(arg))
	case .Manage_Accounts:
		for app.beh.overlay_count > 0 do behavior_dismiss_top(&app.beh)
		settings_open_tab(app, .Accounts, settings_dialog_rect(app.win_w, app.win_h), g_ccpn.at) // update_row.odin
	case .Show_Profile:
		prof_go(app, arg)
	case .New_Profile:
		prof_create(app)
	case .Rename_Profile:
		rename_start_profile(app, arg)
	case .Delete_Profile:
		prof_delete(app, arg)
	case .Discard_Draft:
		if kind == .Draft do sbc_close_draft(app, t) // sidebar_close.odin
	case .Git_Act:
		git_ctx_act(app, Git_Act(arg)) // git_history_ui.odin
	case .Project_Icon:
		if kind == .Group do proj_change_icon(app, t) // project_rows.odin
	case .Card_Act:
		card_act(app, Card_Act(arg), t) // agent_cards_ui.odin
	case .Swap_Session:
		if on_agent do swap_session(app, t)
	case .Restart_Session:
		if on_agent do restart_session(app, t, arg == 1) // session_restart.odin
	case .Copy_Resume_Command:
		if on_agent do if cmd := term_resume_command(app, t); len(cmd) > 0 do diri_os_clipboard_set(raw_data(cmd), i32(len(cmd)))
	case:
		return false
	}
	app.ctx_menu.target_kind = .None
	return true
}

// Opens the menu just picked (app.ctx_menu) under a point, or over it. `items`, `count` and `popup` as below.
fork_ctx_open :: proc(app: ^App_State, x, y, width, height: f32, items: ^[CTX_MENU_MAX]Ctx_Menu_Item, count: ^int, popup: ^Rect, above := false) {
	count^ = build_ctx_menu_items(app, items)
	if count^ == 0 do return
	h := f32(count^) * 30.0 + 12.0
	popup^ = Rect{clamp(x, 8.0, max(8.0, width - popup.w - 8.0)), clamp(above ? y - h : y, 8.0, max(8.0, height - h - 8.0)), popup.w, h}
	app.ctx_menu.pos_x, app.ctx_menu.pos_y = popup.x, popup.y // each frame places it from here
	if behavior_open_overlay(&app.beh, Overlay_Layer{id = ID_CONTEXT_MENU, kind = .Dropdown, bounds = popup^, roving_count = i32(count^), roving_index = 0}) {
		trigger_overlay_entrance(app)
	}
}

// ── Sidebar presses ──────────────────────────────────────────────────────────

// A right-click on the fork's sidebar parts picks their menu. True when it did.
fork_sidebar_ctx_target :: proc(app: ^App_State, sg: ^Sidebar_Geom, x, y: f32) -> bool {
	kind, idx := Ctx_Target_Kind.None, 0
	for row in sg.rows[:sg.row_count] do if row.kind == .Profiles && rect_contains(row.r, x, y) do kind, idx = .Profile, g_prof.active
	for row in sg.rows[:sg.row_count] do if row.kind == .Draft && rect_contains(row.r, x, y) do kind, idx = .Draft, row.agent_idx
	for si in 0 ..< len(g_psec) do if rect_contains(sg.sbg.psec_r[si], x, y) do kind, idx = .Section, si
	for b, si in sg.sbg.psec_hint do if rect_contains(b, x, y) do kind, idx = .Section, si
	if ci := card_at(sg, x, y); ci >= 0 do kind, idx = .Card, ci // agent_cards_ui.odin
	if kind == .None { // upstream's own targets next, then the empty space's menu
		for row in sg.rows[:sg.row_count] do if rect_contains(row.r, x, y) do return false
		for grp in 0 ..< sg.group_count do if rect_contains(sg.group_hdr_r[grp], x, y) || rect_contains(sg.sbg.quiet_r[grp], x, y) do return false
		if sbg_closed_hit(sg, x, y) do return false
		kind, idx = .Section, -1
	}
	g_tint_at = -1 // folder_tint.odin
	app.ctx_menu = Ctx_Menu_State{target_kind = kind, target_idx = idx, pos_x = x, pos_y = y}
	return true
}

// A press on the profile row opens its menu under it, one on the Claude account above it. `items`,
// `count` and `popup` are the frame's own copy of the menu, drawn later in the same frame.
fork_sidebar_press :: proc(app: ^App_State, sg: ^Sidebar_Geom, x, y, width, height: f32, items: ^[CTX_MENU_MAX]Ctx_Menu_Item, count: ^int, popup: ^Rect) -> bool {
	at: Rect
	if rect_contains(sg.account_r, x, y) {
		at = sg.account_r
		app.ctx_menu = Ctx_Menu_State{target_kind = .Account}
	} else if sbg_list_hit(sg, x, y) {
		if card_press(app, sg, x, y) do return true // agent_cards_ui.odin
		for row in sg.rows[:sg.row_count] do if row.kind == .Profiles && rect_contains(row.r, x, y) do at = row.r
		if at.w <= 0 do return false
		app.ctx_menu = Ctx_Menu_State{target_kind = .Profile, target_idx = g_prof.active}
	} else {
		return false
	}
	above := app.ctx_menu.target_kind == .Account
	fork_ctx_open(app, at.x, above ? at.y - 4.0 : at.y + at.h + 4.0, width, height, items, count, popup, above)
	return true
}

// ── Renaming a folder or a profile (session_rename.odin) ─────────────────────

// Renaming profile `p` in the sidebar's top row.
rename_start_profile :: proc(app: ^App_State, p: int) {
	if p < 0 || p >= len(g_prof.names) || (g_rename.on && g_rename.profile == p + 1) do return
	rename_begin(app, g_prof.names[p])
	g_rename.profile = p + 1
}

// Renaming sidebar folder `si` in its header.
rename_start_folder :: proc(app: ^App_State, si: int) {
	if si < 0 || si >= len(g_psec) || (g_rename.on && g_rename.folder == si + 1) do return
	rename_begin(app, g_psec[si].name)
	g_rename.folder = si + 1
	app.sb_reveal, app.sb_reveal_idx = 2, -1 // scrolls its header into view (sidebar_reveal_step)
}

// Whether the name being edited is a folder's or a profile's.
fork_rename_on :: proc() -> bool {return g_rename.on && (g_rename.folder > 0 || g_rename.profile > 0)}

// rename_end: gives the folder or profile its new name. False when a session was being renamed.
fork_rename_end :: proc(app: ^App_State, save: bool, text: string) -> bool {
	s := &g_rename
	if !fork_rename_on() do return false
	if !save || text == string(s.old[:s.old_len]) do return true
	if s.profile > 0 do prof_rename(app, s.profile - 1, text)
	else do psec_rename(app, s.folder - 1, text)
	return true
}

// sidebar_reveal_step: the header of the folder being renamed, else nothing.
fork_reveal_rect :: proc(app: ^App_State, sg: ^Sidebar_Geom) -> Rect {
	f := g_rename.folder
	return app.sb_reveal_idx < 0 && g_rename.on && f > 0 && f <= PSEC_MAX ? sg.sbg.psec_r[f - 1] : Rect{}
}

// ── Text fields ──────────────────────────────────────────────────────────────

// A key for a one-line field of the fork's own pages, with cut, copy and paste.
fork_field_key :: proc(f: ^Text_Field, e: Event) {
	if e.mods & MOD_CMD != 0 do #partial switch e.key {
	case .V:
		buf: [1024]u8
		if n := diri_os_clipboard_get(raw_data(buf[:]), i32(len(buf))); n > 0 do field_append_text(f, strings.trim_space(string(buf[:n])))
		return
	case .C, .X:
		if sel := field_selected_text(f); len(sel) > 0 {
			diri_os_clipboard_set(raw_data(sel), i32(len(sel)))
			if e.key == .X do field_delete_selection(f)
		}
		return
	}
	field_handle_event(f, e)
}
