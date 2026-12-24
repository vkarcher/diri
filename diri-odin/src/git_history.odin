package diri

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"

// The project's Git in the Changes pane's History tab (vkarcher fork): every local branch in one graph,
// the list of branches and stashes, and what is left half done (a merge with conflicts). This file reads
// the repository, off the main thread; git_history_ui.odin draws it, git_history_ops.odin changes it.
// It fills upstream's Diff_Commits_Log (diff_commits.odin), so a commit's diff opens as it always did.

GIT_HISTORY_STEP :: 300 // commits read at first, and again each time the list's end is reached
GIT_HISTORY_MAX :: 6000

Git_Ref_Kind :: enum u8 {
	Local,
	Remote,
	Tag,
}

Git_Ref :: struct {
	kind:          Git_Ref_Kind,
	full:          string, // refs/heads/main
	name:          string, // main, origin/main, v1.0
	hash:          string,
	upstream:      string, // refs/remotes/origin/main; "" = none
	worktree:      string, // the other folder it is checked out in
	ts:            i64,
	ahead, behind: int, // of its upstream
	head:          bool, // checked out here
	followed:      bool, // a local branch follows it
}

Git_Stash :: struct {
	ref:     string, // stash@{0}
	hash:    string,
	subject: string,
	ts:      i64,
	row:     int, // in the log's commits, after the history, so that its diff can be shown
}

// What git is in the middle of.
Git_Pending :: enum u8 {
	None,
	Merge,
	Cherry_Pick,
	Revert,
	Rebase,
}

// A line of the graph from the middle of a row to the middle of the next one.
Git_Seg :: struct {
	from, to: i16, // lanes
	color:    u8,
}

Git_Node :: struct {
	lane:  i16,
	color: u8,
	merge: bool,
	seg0:  int, // its lines: segs[seg0:next node's seg0]
}

Git_History :: struct {
	top:       string,
	git_dir:   string,
	common:    string, // the same, except in a linked worktree
	raw:       [dynamic]string, // git's own output, which the strings below point into
	refs:      [dynamic]Git_Ref,
	stashes:   [dynamic]Git_Stash,
	nodes:     [dynamic]Git_Node, // one per commit of the history
	segs:      [dynamic]Git_Seg,
	ts:        [dynamic]i64,
	dates:     [dynamic]string, // when each was written, to read
	bodies:    [dynamic]string, // the message after its first line, unfolded
	lanes:     int,
	head:      string, // the commit checked out
	head_row:  int, // -1 = not in the list
	cur:       int, // the branch checked out, in refs; -1 = none (detached)
	pending:   Git_Pending,
	conflicts: int, // files still to resolve
	more:      bool, // older commits were left out
}

// What the next read is about; the main thread writes it, the background one reads it.
@(private = "file") g_want_mu: sync.Mutex
@(private = "file") g_want_limit := GIT_HISTORY_STEP
@(private = "file") g_want_ref: [512]u8 // a branch shown though it is not a local one
@(private = "file") g_want_ref_len: int

git_history_want :: proc(limit: int, ref: string) {
	sync.guard(&g_want_mu)
	g_want_limit = clamp(limit, GIT_HISTORY_STEP, GIT_HISTORY_MAX)
	g_want_ref_len = copy(g_want_ref[:], ref)
}

git_history_wanted :: proc() -> (limit: int, ref: string) {
	sync.guard(&g_want_mu)
	return g_want_limit, strings.clone(string(g_want_ref[:g_want_ref_len]), context.temp_allocator)
}

git_history_free :: proc(h: ^Git_History, a: runtime.Allocator) {
	if h == nil do return
	for s in h.raw do delete(s, a)
	delete(h.raw)
	delete(h.top, a)
	delete(h.common, a)
	delete(h.git_dir, a)
	delete(h.refs)
	delete(h.stashes)
	delete(h.nodes)
	delete(h.segs)
	delete(h.ts)
	delete(h.dates)
	delete(h.bodies)
	free(h, a)
}

// ── Reading (background) ─────────────────────────────────────────────────────

@(private = "file")
Git_Fields :: struct {
	f: [9]string,
	n: int,
}

@(private = "file")
git_fields :: proc(line: string) -> (out: Git_Fields) {
	rest := line
	for part in strings.split_iterator(&rest, "\x1f") {
		if out.n >= len(out.f) do break
		out.f[out.n] = part
		out.n += 1
	}
	return
}

git_history_load :: proc(cwd: string, a: runtime.Allocator) -> ^Diff_Commits_Log {
	l := new(Diff_Commits_Log, a)
	l.allocator = a
	l.cwd = strings.clone(cwd, a)
	l.commits = make([dynamic]Diff_Commit, a)
	top, tok := cp_git(cwd, {"rev-parse", "--show-toplevel"})
	if !tok || len(top) == 0 {
		l.err = strings.clone("Not a git repository", a)
		return l
	}
	h := new(Git_History, a)
	l.hist = h
	h.top = strings.clone(top, a)
	h.head_row, h.cur = -1, -1
	h.raw, h.refs, h.stashes = make([dynamic]string, a), make([dynamic]Git_Ref, a), make([dynamic]Git_Stash, a)
	h.nodes, h.segs, h.ts = make([dynamic]Git_Node, a), make([dynamic]Git_Seg, a), make([dynamic]i64, a)
	h.dates, h.bodies = make([dynamic]string, a), make([dynamic]string, a)
	keep :: proc(h: ^Git_History, s: string, a: runtime.Allocator) -> string {
		append(&h.raw, strings.clone(s, a))
		return h.raw[len(h.raw) - 1]
	}
	if d, ok := cp_git(top, {"rev-parse", "--absolute-git-dir"}); ok do h.git_dir = strings.clone(d, a)
	if d, ok := cp_git(top, {"rev-parse", "--path-format=absolute", "--git-common-dir"}); ok do h.common = strings.clone(d, a)
	h.pending = git_pending(h.git_dir)
	h.conflicts = len(git_unresolved(top))

	if out, ok := cp_git(top, {"for-each-ref", "--sort=-committerdate",
		"--format=%(refname)%1f%(objectname)%1f%(*objectname)%1f%(upstream)%1f%(upstream:track,nobracket)%1f%(HEAD)%1f%(worktreepath)%1f%(creatordate:unix)%1f%(symref)",
		"refs/heads", "refs/remotes", "refs/tags"}); ok {
		git_parse_refs(keep(h, out, a), &h.refs)
	}
	upstreams := make(map[string]bool, context.temp_allocator)
	for r, i in h.refs {
		if r.head do h.cur = i
		if r.kind == .Local && len(r.upstream) > 0 do upstreams[r.upstream] = true
	}
	for &r in h.refs do r.followed = r.kind == .Remote && upstreams[r.full]
	head, born := cp_resolve_commit(top, "HEAD")
	if !born do return l // no commits yet
	h.head = keep(h, head, a)

	limit, extra := git_history_wanted()
	extra_hash := ""
	args := make([dynamic]string, context.temp_allocator)
	append(&args, "log", "--date-order", "-n", fmt.tprint(limit), "--format=%x1e%H%x1f%h%x1f%s%x1f%an%x1f%ar%x1f%P%x1f%ct%x1f%ad%x1f%b", "--date=format-local:%Y-%m-%d %H:%M", "HEAD")
	for r in h.refs {
		if r.full == extra do extra_hash = r.hash
		if r.kind == .Local || r.followed || r.full == extra do append(&args, r.full)
	}
	append(&args, "--")
	out, ok := cp_git(top, args[:])
	// Too old to be among the last commits of all of them: the history of that branch alone.
	if ok && len(extra_hash) > 0 && !strings.contains(out, fmt.tprintf("\x1e%s", extra_hash)) {
		out, ok = cp_git(top, {"log", "--date-order", "-n", fmt.tprint(limit), args[4], args[5], extra, "--"})
	}
	if !ok {
		l.err = strings.clone("Could not read commits", a)
		return l
	}
	parents := make([dynamic]string, context.temp_allocator)
	rest := keep(h, out, a)
	for rec in strings.split_iterator(&rest, "\x1e") {
		p := git_fields(strings.trim_right(rec, "\r\n"))
		if p.n < 7 || len(p.f[0]) == 0 do continue
		append(&l.commits, Diff_Commit{hash = p.f[0], short_hash = p.f[1], subject = p.f[2], author = p.f[3], rel_date = p.f[4]})
		append(&parents, p.f[5])
		ts, _ := strconv.parse_i64(p.f[6])
		append(&h.ts, ts)
		append(&h.dates, p.f[7])
		append(&h.bodies, len(p.f[8]) > 0 ? keep(h, git_unfold(p.f[8]), a) : "")
		if p.f[0] == h.head do h.head_row = len(l.commits) - 1
	}
	h.more = len(l.commits) >= limit && limit < GIT_HISTORY_MAX
	h.lanes = git_graph(l.commits[:], parents[:], &h.nodes, &h.segs)

	if sout, sok := cp_git(top, {"stash", "list", "--format=%gd%x1f%H%x1f%h%x1f%gs%x1f%an%x1f%ar%x1f%ct"}); sok {
		srest := keep(h, sout, a)
		for line in strings.split_lines_iterator(&srest) {
			p := git_fields(line)
			if p.n < 7 do continue
			ts, _ := strconv.parse_i64(p.f[6])
			append(&h.stashes, Git_Stash{ref = p.f[0], hash = p.f[1], subject = p.f[3], ts = ts, row = len(l.commits)})
			append(&l.commits, Diff_Commit{hash = p.f[1], short_hash = p.f[2], subject = p.f[3], author = p.f[4], rel_date = p.f[5]})
		}
	}
	return l
}

// A message is folded at 72 columns or so: its paragraphs are put back on one line each, so that they wrap
// to the width there is. Lists, indented lines and trailers keep their own line.
git_unfold :: proc(body: string) -> string {
	sb := strings.builder_make(context.temp_allocator)
	rest := strings.trim_space(body)
	joins := false // the line before can go on
	for l in strings.split_lines_iterator(&rest) {
		line := strings.trim_right(l, " \t")
		own := len(line) == 0 || strings.index_byte(" \t-*#>|", line[0]) >= 0 || (line[0] >= '0' && line[0] <= '9') || git_trailer(line)
		if strings.builder_len(sb) > 0 do strings.write_byte(&sb, joins && !own ? ' ' : '\n')
		strings.write_string(&sb, line)
		joins = len(line) > 0 && !git_trailer(line)
	}
	return strings.to_string(sb)
}

// "Co-Authored-By: …"
git_trailer :: proc(line: string) -> bool {
	at := strings.index(line, ": ")
	if at <= 0 || strings.index_byte(line[:at], '-') < 0 do return false
	return strings.index_byte(line[:at], ' ') < 0
}

git_parse_refs :: proc(text: string, refs: ^[dynamic]Git_Ref) {
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		p := git_fields(line)
		if p.n < 8 || (p.n > 8 && len(p.f[8]) > 0) do continue // origin/HEAD only points at another one
		r := Git_Ref{full = p.f[0], hash = len(p.f[2]) > 0 ? p.f[2] : p.f[1], upstream = p.f[3], head = p.f[5] == "*"}
		switch {
		case strings.has_prefix(r.full, "refs/heads/"):   r.kind, r.name = .Local, r.full[len("refs/heads/"):]
		case strings.has_prefix(r.full, "refs/remotes/"): r.kind, r.name = .Remote, r.full[len("refs/remotes/"):]
		case strings.has_prefix(r.full, "refs/tags/"):    r.kind, r.name = .Tag, r.full[len("refs/tags/"):]
		case: continue
		}
		if p.f[4] == "gone" do r.upstream = ""
		track := p.f[4]
		for part in strings.split_iterator(&track, ", ") {
			if strings.has_prefix(part, "ahead ") do r.ahead, _ = strconv.parse_int(part[len("ahead "):])
			if strings.has_prefix(part, "behind ") do r.behind, _ = strconv.parse_int(part[len("behind "):])
		}
		if !r.head do r.worktree = p.f[6]
		r.ts, _ = strconv.parse_i64(p.f[7])
		append(refs, r)
	}
}

git_pending :: proc(git_dir: string) -> Git_Pending {
	if len(git_dir) == 0 do return .None
	has :: proc(d, f: string) -> bool {return os.exists(fmt.tprintf("%s/%s", d, f))}
	switch {
	case has(git_dir, "rebase-merge"), has(git_dir, "rebase-apply"): return .Rebase
	case has(git_dir, "MERGE_HEAD"):       return .Merge
	case has(git_dir, "CHERRY_PICK_HEAD"): return .Cherry_Pick
	case has(git_dir, "REVERT_HEAD"):      return .Revert
	}
	return .None
}

// Whether git writes a conflict in `file` as markers. Where it does not (a link, a file whose attributes say
// it is not to be merged as text), one side is left in place, and only staging it says that it was chosen.
@(private = "file")
git_leaves_markers :: proc(top, file: string) -> bool {
	if info, err := os.lstat(fmt.tprintf("%s/%s", top, file), context.temp_allocator); err != nil || info.type != .Regular do return false
	out, ok := cp_git(top, {"check-attr", "-z", "merge", "conflict-marker-size", "--", file})
	f := strings.split(out, "\x00", context.temp_allocator) // path, name, value, twice
	if !ok || len(f) < 6 do return false
	return (f[2] == "unspecified" || f[2] == "set" || f[2] == "text") && f[5] == "unspecified"
}

// The files in conflict that nobody has resolved: markers left in the text, or a choice git cannot
// guess from the file (deleted on one side, or not text). Relative to `top`. Temp allocator.
git_unresolved :: proc(top: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	st, ok := cp_git(top, {"status", "--porcelain=v1", "-z", "--untracked-files=no"})
	if !ok do return nil
	for e in strings.split_iterator(&st, "\x00") {
		if len(e) < 4 || e[2] != ' ' do continue
		switch e[:2] {
		case "UU", "AA":
			data, err := os.read_entire_file_from_path(fmt.tprintf("%s/%s", top, e[3:]), context.temp_allocator)
			text := string(data)
			marked := strings.has_prefix(text, "<<<<<<< ") || strings.contains(text, "\n<<<<<<< ")
			if err == nil && !marked && strings.index_byte(text, 0) < 0 && git_leaves_markers(top, e[3:]) do continue
		case "DD", "AU", "UD", "UA", "DU":
		case:
			continue
		}
		append(&out, e[3:])
	}
	return out[:]
}

// ── The graph ────────────────────────────────────────────────────────────────

// Gives each commit a lane and the lines to the row under it. A lane waits for one commit: the first
// parent goes on in its child's lane, the others open their own, and lanes waiting for the same commit
// meet on it. Returns how many lanes it took.
git_graph :: proc(commits: []Diff_Commit, parents: []string, nodes: ^[dynamic]Git_Node, segs: ^[dynamic]Git_Seg) -> (width: int) {
	Lane :: struct {
		want:  string, // "" = free
		color: u8,
	}
	lanes := make([dynamic]Lane, context.temp_allocator)
	out := make([dynamic]Git_Seg, context.temp_allocator) // from the row above; `to` = the lane, wherever that ends
	colors := 0
	open :: proc(lanes: ^[dynamic]Lane, colors: ^int, want: string) -> int {
		c := Lane{want, u8(colors^ % 250)}
		colors^ += 1
		for l, k in lanes do if len(l.want) == 0 {
			lanes[k] = c
			return k
		}
		append(lanes, c)
		return len(lanes) - 1
	}
	for c, i in commits {
		at := -1
		for l, k in lanes do if l.want == c.hash {
			at = k
			break
		}
		for s in out {
			to := lanes[s.to].want == c.hash ? i16(at) : s.to
			append(segs, Git_Seg{s.from, to, s.color})
		}
		clear(&out)
		if at < 0 {
			at = open(&lanes, &colors, c.hash)
		} else {
			for &l, k in lanes do if k != at && l.want == c.hash do l.want = ""
		}
		node := Git_Node{lane = i16(at), color = lanes[at].color, seg0 = len(segs)}
		width = max(width, len(lanes))
		rest := parents[i]
		first, _ := strings.split_iterator(&rest, " ")
		lanes[at].want = first
		for l, k in lanes do if len(l.want) > 0 do append(&out, Git_Seg{i16(k), i16(k), l.color})
		for p in strings.split_iterator(&rest, " ") {
			if len(p) == 0 do continue
			node.merge = true
			to := -1
			for l, k in lanes do if l.want == p do to = k
			if to < 0 do to = open(&lanes, &colors, p)
			append(&out, Git_Seg{i16(at), i16(to), lanes[to].color})
		}
		width = max(width, len(lanes))
		append(nodes, node)
		for len(lanes) > 0 && len(lanes[len(lanes) - 1].want) == 0 do pop(&lanes)
	}
	append(segs, ..out[:]) // on to commits that are not in the list
	return
}

git_node_segs :: proc(h: ^Git_History, row: int) -> []Git_Seg {
	if row < 0 || row >= len(h.nodes) do return nil
	end := row + 1 < len(h.nodes) ? h.nodes[row + 1].seg0 : len(h.segs)
	return h.segs[h.nodes[row].seg0:end]
}
