package diri

import "core:strings"

// How a project reads in the sidebar (vkarcher fork): called by its repository's name alone, its rows set
// in under it, the Changes page last, and folded for good: what is on screen goes away with the rest.

PROJ_ROW_INSET :: f32(16)

// Upstream's folded project keeps the open session and what is at work; its tests expect that.
when ODIN_TEST {
	@(thread_local)
	g_proj_fold_all: bool
} else {
	g_proj_fold_all := true
}

// "owner/repo" without its owner.
proj_short_name :: proc(name: string) -> string {
	return name[strings.last_index_byte(name, '/') + 1:]
}

// Two projects whose repositories share a name keep their owners, to be told apart.
proj_names_mark :: proc(app: ^App_State) {
	groups := app.groups[:app.group_count]
	for &g, i in groups {
		g.with_owner = false
		for &o, j in groups do if i != j && proj_short_name(group_full_name(&o, app.locale)) == proj_short_name(group_full_name(&g, app.locale)) {
			g.with_owner = true
			break
		}
	}
}

// What a folded project still lists: a session off screen that asks something, failed or has finished.
// At work alone is not enough.
proj_has_news :: proc(status: Thread_Status) -> bool {
	#partial switch status {
	case .Pending_Approval, .Awaiting_Input, .Failed, .Plan_Ready, .Completed: return true
	}
	return false
}

// After the name: which way the project folds. Shown under the pointer, and while it is folded.
proj_draw_chevron :: proc(dl: ^Draw_List, folded, hov: bool, x, mid: f32, th: ^Theme) {
	if folded || hov do draw_ui_icon(dl, folded ? .Chevron_Right : .Chevron_Down, x, mid, 11.0, th.text_muted)
}
