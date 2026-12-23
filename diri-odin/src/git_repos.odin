package diri

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

// The History tab on a folder that holds repositories without being one (vkarcher fork): it lists them, the
// last one used first. Pressing one shows its history, whose bar then has a way back to the list.

GIT_REPOS_MAX :: 300

Git_Repo :: struct {
	path:   string,
	branch: string,
	ts:     i64, // when its checkout last changed: a commit, a switch, a pull
}

@(private = "file")
Git_Repos :: struct {
	cwd, tid: string, // what the rest was found for
	from:     string, // the folder that lists the one on screen; "" when it is the session's own
	listing:  bool, // the folder on screen is the one that holds them
	list:     [dynamic]Git_Repo,
	back_r:   Rect,
}

@(private = "file") g_gr: Git_Repos // heap

git_under :: proc(dir: string) -> bool {
	for d := dir; len(d) > 0; d = d[:max(0, strings.last_index_byte(d, '/'))] do if os.exists(fmt.tprintf("%s/.git", d)) do return true
	return false
}

git_repos_reset :: proc() {
	h := context.allocator
	context.allocator = runtime.heap_allocator()
	defer context.allocator = h
	delete(g_gr.cwd)
	delete(g_gr.tid)
	delete(g_gr.from)
	for r in g_gr.list {
		delete(r.path)
		delete(r.branch)
	}
	delete(g_gr.list)
	g_gr = {}
}

// Follows the pane from one folder to another.
@(private = "file")
git_repos_sync :: proc(app: ^App_State) {
	cwd, tid := diff_view_cwd(), diff_view_tid()
	if len(g_gr.cwd) > 0 && g_gr.cwd == cwd && g_gr.tid == tid do return
	git_repos_reset()
	h := runtime.heap_allocator()
	g_gr.cwd, g_gr.tid = strings.clone(cwd, h), strings.clone(tid, h)
	g_gr.listing = !git_under(cwd)
	if g_gr.listing {
		g_gr.list = git_repos_in(cwd, h)
		return
	}
	dir := git_session_dir(app, find_agent_idx_by_id(app, tid))
	if len(dir) > 0 && dir != cwd && wtc_inside(cwd, dir) && !git_under(dir) do g_gr.from = strings.clone(dir, h)
}

// The repositories in `dir`, and in the folders in it.
git_repos_in :: proc(dir: string, a := context.allocator) -> [dynamic]Git_Repo {
	out := make([dynamic]Git_Repo, a)
	git_repos_walk(dir, 0, &out)
	slice.sort_by(out[:], proc(x, y: Git_Repo) -> bool {return x.ts != y.ts ? x.ts > y.ts : x.path < y.path})
	return out
}

// shortcut: two folders deep, read while the tab opens; go further in the background if one is missed.
@(private = "file")
git_repos_walk :: proc(dir: string, depth: int, out: ^[dynamic]Git_Repo) {
	home := strings.trim_right(os.get_env("HOME", context.temp_allocator), "/")
	ents, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil do return
	for e in ents {
		if len(out) >= GIT_REPOS_MAX do return
		if e.type != .Directory || strings.has_prefix(e.name, ".") || e.name == "node_modules" do continue
		if dir == home do switch e.name { // macOS asks the person before an app reads most of these
		case "Library", "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public", "Applications": continue
		}
		p := fmt.tprintf("%s/%s", dir, e.name)
		if os.exists(fmt.tprintf("%s/.git", p)) do append(out, git_repo_read(p, out.allocator))
		else if depth == 0 do git_repos_walk(p, 1, out)
	}
}

// From git's own files: a git process for each would be slow.
@(private = "file")
git_repo_read :: proc(path: string, a := context.allocator) -> (r: Git_Repo) {
	r.path = strings.clone(path, a)
	git := fmt.tprintf("%s/.git", path)
	if !os.is_dir(git) { // a work tree or a submodule: the file says where
		b, err := os.read_entire_file_from_path(git, context.temp_allocator)
		if err != nil do return
		to := strings.trim_space(strings.trim_prefix(string(b), "gitdir:"))
		git = path_abs(to) ? to : fmt.tprintf("%s/%s", path, to)
	}
	if b, err := os.read_entire_file_from_path(fmt.tprintf("%s/HEAD", git), context.temp_allocator); err == nil {
		head := strings.trim_space(string(b))
		on := strings.trim_prefix(head, "ref: refs/heads/")
		r.branch = strings.clone(on != head ? on : head[:min(7, len(head))], a)
	}
	for f in ([?]string{"logs/HEAD", "HEAD"}) do if t, err := os.modification_time_by_path(fmt.tprintf("%s/%s", git, f)); err == nil {
		r.ts = t._nsec / 1_000_000_000
		break
	}
	return
}

git_repos_listing :: proc() -> bool {return git_history_shown() && g_gr.listing && g_gr.cwd == diff_view_cwd()}

// What the rest of the pane says beside the list, when it has any height left.
git_repos_words :: proc(h: f32) -> string {
	return len(g_gr.list) > 0 && h > 40 ? "Select a repository" : ""
}

git_repos_hide :: proc() {g_gr.back_r = {}}

// The tab's content when the folder holds repositories. False = the folder is one, draw its history.
git_repos_draw :: proc(dl: ^Draw_List, th: ^Theme, app: ^App_State, area: Rect, mx, my: f32, blocked: bool, dt: f32) -> (shown, anim: bool) {
	git_repos_sync(app)
	if !g_gr.listing do return false, false
	old := clip_push(dl, area)
	defer dl.clip = old
	n := len(g_gr.list)
	name := g_gr.cwd[strings.last_index_byte(g_gr.cwd, '/') + 1:]
	if n == 0 {
		draw_text_center(dl, fmt.tprintf("No git repository in %s", name), area, 12.0, th.text_muted)
		return true, false
	}
	hr := Rect{area.x, area.y, area.w, GIT_BAR_H}
	draw_text_ellipsized(dl, fmt.tprintf("%d %s in %s", n, n == 1 ? "repository" : "repositories", name), hr.x + 14, hr, hr.w - 28, 12.5, th.text, .Medium)
	draw_rect(dl, Rect{hr.x, hr.y + hr.h - 1, hr.w, 1}, th.border)
	lr := Rect{area.x, area.y + GIT_BAR_H, area.w, max(0, area.h - GIT_BAR_H)}
	g_dc.list_r = lr
	sa := &g_dc.scroll
	sa.content_h = f32(n) * GIT_ROW_H + 8
	scroll_area_clamp(sa, lr.h)
	anim = scroll_area_step(sa, lr.h, dt)
	lold := clip_push(dl, lr)
	first := clamp(int(scroll_shown(sa) / GIT_ROW_H) - 1, 0, n)
	for i in first ..< min(n, first + int(lr.h / GIT_ROW_H) + 3) {
		repo := &g_gr.list[i]
		r := Rect{lr.x, lr.y + 4 + f32(i) * GIT_ROW_H - scroll_shown(sa), lr.w, GIT_ROW_H}
		hov := !blocked && rect_contains(lr, mx, my) && rect_contains(r, mx, my)
		if hov do draw_rect(dl, Rect{r.x + 4, r.y + 1, r.w - 8, r.h - 2}, th.hover_fill, 6)
		right := r.x + r.w - 12
		ab: [16]u8
		if repo.ts > 0 do draw_text_right(dl, sbg_age_label(ab[:], diri_now_unix(), repo.ts, app.locale), Rect{r.x, r.y, right - r.x, r.h}, 0, 11.0, th.text_muted, .Regular)
		right -= 34
		w := min(measure_text(repo.branch, 11.0, .Regular) + 1, r.w * 0.35)
		draw_text_ellipsized(dl, repo.branch, right - w, r, w, 11.0, th.text_muted, .Regular)
		right -= w + 8
		draw_ui_icon(dl, .Folder, r.x + 20, r.y + r.h * 0.5, 12, th.text_muted)
		draw_text_ellipsized(dl, repo.path[len(g_gr.cwd) + 1:], r.x + 32, r, right - r.x - 32, 12.5, hov ? th.text : th.text_secondary, .Regular)
	}
	dl.clip = lold
	anim |= draw_overlay_scrollbar(dl, lr, sa, mx, my, th, dt)
	return true, anim
}

// In the bar of a repository opened from the list: its name, which leads back there. Returns its width.
git_repos_draw_back :: proc(dl: ^Draw_List, th: ^Theme, r: Rect, mx, my: f32, blocked: bool) -> f32 {
	if len(g_gr.from) == 0 do return 0
	cy := r.y + r.h * 0.5
	name := g_gr.cwd[strings.last_index_byte(g_gr.cwd, '/') + 1:]
	w := min(measure_text(name, 12.5, .Regular) + 32, r.w * 0.36)
	b := Rect{r.x + 6, cy - 13, w, 26}
	hov := !blocked && rect_contains(b, mx, my)
	if hov do draw_rect(dl, b, th.hover_fill, 7)
	draw_ui_icon(dl, .Chevron_Left, b.x + 11, cy, 11, th.text_muted)
	draw_text_ellipsized(dl, name, b.x + 21, b, w - 27, 12.5, th.text_secondary, .Regular)
	tip_hov(hov, b, "All repositories")
	g_gr.back_r = b
	return w + 2
}

// A press in the tab. True when it was for the list, or for the way back to it.
git_repos_press :: proc(x, y: f32) -> bool {
	to := ""
	if git_repos_listing() {
		i := int((y - g_dc.list_r.y - 4 + scroll_shown(&g_dc.scroll)) / GIT_ROW_H)
		if !rect_contains(g_dc.list_r, x, y) || y < g_dc.list_r.y + 4 - scroll_shown(&g_dc.scroll) || i >= len(g_gr.list) do return true
		to = g_gr.list[i].path
	} else if g_gr.back_r.w > 0 && rect_contains(g_gr.back_r, x, y) {
		to = g_gr.from
	} else {
		return false
	}
	diff_view_retarget(strings.clone(to, context.temp_allocator), strings.clone(diff_view_tid(), context.temp_allocator), .Commits)
	return true
}
