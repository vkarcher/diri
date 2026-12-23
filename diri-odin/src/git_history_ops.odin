package diri

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

// What the History tab changes in the repository (vkarcher fork, see git_history.odin). Each change is one
// or two git commands off the main thread, one at a time with those of diff_git_actions.odin, whose footer
// shows the failures. Nothing here rewrites a commit that was pushed, or drops one without asking.

Git_Op :: enum u8 {
	None,
	Fetch,
	Pull,
	Switch,       // a = a branch's full name
	Create,       // a = the new name, b = the commit or branch it starts from ("" = here)
	Rename,       // a = the old name, b = the new one
	Delete,       // a = a local branch
	Delete_Force, // the same, with commits no other branch has
	Merge,        // a = a branch's full name
	Cherry_Pick,  // a = a commit
	Revert,       // a = a commit
	Undo_Commit,  // a = the last commit: its changes stay, staged
	Stash,
	Stash_Apply, // a = stash@{n}, b = the commit it should be
	Stash_Pop,
	Stash_Drop,
	Abort,  // what git is in the middle of; b = its Git_Pending when that was asked
	Abort_Force, // the same, with staged changes that were not part of it
	Finish, // the same, once nothing is in conflict
}

GIT_OP_BUSY := [Git_Op]string {
	.None = "", .Fetch = "Fetching…", .Pull = "Pulling…", .Switch = "Switching…", .Create = "Creating the branch…",
	.Rename = "Renaming…", .Delete = "Deleting…", .Delete_Force = "Deleting…", .Merge = "Merging…",
	.Cherry_Pick = "Cherry-picking…", .Revert = "Reverting…", .Undo_Commit = "Undoing the commit…", .Stash = "Stashing…",
	.Stash_Apply = "Applying the stash…", .Stash_Pop = "Applying the stash…", .Stash_Drop = "Deleting the stash…",
	.Abort = "Aborting…", .Abort_Force = "Aborting…", .Finish = "Finishing…",
}

// Those that change the files a session may be working on.
GIT_OP_TOUCHES_FILES :: bit_set[Git_Op]{.Pull, .Switch, .Create, .Merge, .Cherry_Pick, .Revert, .Undo_Commit, .Stash, .Stash_Apply, .Stash_Pop, .Abort, .Abort_Force, .Finish}

@(private = "file")
Git_Job :: struct {
	op:       Git_Op,
	cwd:      string,
	tid:      string,
	a, b, at: string,
	err:      string,
	ask:      string, // refused until it is confirmed: the branch, or the file, that would be lost
}

@(private = "file") g_git_job: Git_Job

git_op_running :: proc() -> Git_Op {return g_dga.busy_op == .Fork ? g_git_job.op : .None}
git_op_label :: proc() -> string {return GIT_OP_BUSY[git_op_running()]}

// `at` is the branch checked out when the person asked (git_here).
git_op_start :: proc(op: Git_Op, a := "", b := "", at := "") {
	cwd := diff_view_cwd()
	if op == .None || g_dga.busy_op != .None || len(cwd) == 0 do return
	h := runtime.heap_allocator()
	g_dga.busy_op = .Fork
	ws_set(g_dga.busy_cwd[:], &g_dga.busy_cwd_len, cwd)
	dga_err_clear(cwd)
	g_git_job = Git_Job{op = op, cwd = strings.clone(cwd, h), tid = strings.clone(diff_view_tid(), h), a = strings.clone(a, h), b = strings.clone(b, h), at = strings.clone(at, h)}
	when ODIN_TEST { // nothing runs the main queue there
		git_op_work(nil)
		git_op_done(nil)
	} else {
		diri_os_dispatch_async_bg(git_op_work, git_op_done, nil)
	}
}

// Reads the history again, and the state of the files.
git_reread :: proc(cwd: string) {
	when ODIN_TEST {
		if g_dc.cwd_len == 0 do return
		diff_commits_load_now(cwd)
		diff_git_status_load_now(cwd)
	} else {
		if dga_shown_cwd() == cwd do diff_git_status_request(cwd)
		if string(g_dc.cwd[:g_dc.cwd_len]) == cwd do diff_commits_request(cwd)
	}
}

@(private = "file")
git_op_work :: proc "c" (_: rawptr) {
	context = runtime.default_context()
	when !ODIN_TEST {defer free_all(context.temp_allocator)}
	j := &g_git_job
	err, ask := git_op_run(j.cwd, j.op, j.a, j.b, j.at)
	j.err, j.ask = strings.clone(err, runtime.heap_allocator()), strings.clone(ask, runtime.heap_allocator())
}

@(private = "file")
git_op_done :: proc "c" (_: rawptr) {
	context = runtime.default_context()
	when !ODIN_TEST {defer free_all(context.temp_allocator)}
	h := runtime.heap_allocator()
	j := g_git_job
	g_git_job = {}
	defer {delete(j.cwd, h); delete(j.tid, h); delete(j.a, h); delete(j.b, h); delete(j.at, h); delete(j.err, h); delete(j.ask, h)}
	g_dga.busy_op, g_dga.busy_cwd_len = .None, 0
	if len(j.ask) > 0 {
		if diff_view_cwd() == j.cwd do git_ask(j.op == .Delete ? .Delete_Force : .Abort_Force, j.ask, j.b, j.at)
	} else if len(j.err) > 0 {
		ws_set(g_dga.err_buf[:], &g_dga.err_len, j.err)
		ws_set(g_dga.err_cwd[:], &g_dga.err_cwd_len, j.cwd)
	} else if j.op == .Create || j.op == .Switch {
		git_show_ref("") // the graph starts over from the branch checked out
	}
	git_history_reload(j.cwd, j.tid, j.op)
	diri_os_request_render()
}

// Everything on screen that `op` may have changed in `cwd`.
@(private = "file")
git_history_reload :: proc(cwd, tid: string, op: Git_Op) {
	git_reread(cwd)
	if op not_in GIT_OP_TOUCHES_FILES do return
	diff_request(cwd, tid, .Uncommitted, urgent = true)
	diff_request(cwd, tid, .Branch, urgent = true)
	if g_fv.idx_cwd_len > 0 && string(g_fv.idx_cwd[:g_fv.idx_cwd_len]) == cwd do fv_index_request(cwd)
	g_ws_pf_agent_len = 0 // the header's branch
}

// dga_action_done: a push moved the remote's branch.
git_history_pushed :: proc(op: Diff_Git_Op, cwd: string) {
	if op == .Push && string(g_dc.cwd[:g_dc.cwd_len]) == cwd do diff_commits_request(cwd)
}

// ── Running git (background) ─────────────────────────────────────────────────

@(private = "file")
git_run :: proc(cwd: string, args: ..string) -> (ok: bool, out, err: string) {
	git := workspace_find_bin("git")
	if len(git) == 0 do return false, "", "git not found"
	cmd := make([dynamic]string, context.temp_allocator)
	append(&cmd, git)
	append(&cmd, ..args)
	base, _ := os.environ(context.temp_allocator)
	env := make([dynamic]string, context.temp_allocator)
	// Of a name set twice git reads the first one. LC_ALL would win over LC_MESSAGES: only its encoding is kept.
	inherited: for kv in base {
		for name in ([?]string{"GIT_DIR=", "GIT_WORK_TREE=", "GIT_INDEX_FILE=", "GIT_TERMINAL_PROMPT=", "GIT_EDITOR=", "GIT_MERGE_AUTOEDIT=", "LC_MESSAGES="}) do if strings.has_prefix(kv, name) do continue inherited
		if strings.has_prefix(kv, "LC_ALL=") {
			if len(kv) > len("LC_ALL=") do inject_at(&env, 0, fmt.tprintf("LC_CTYPE=%s", kv[len("LC_ALL="):]))
			continue
		}
		append(&env, kv)
	}
	// Nobody can answer a question here: git fails instead of waiting for a password or an editor.
	append(&env, "GIT_TERMINAL_PROMPT=0", "GIT_EDITOR=true", "GIT_MERGE_AUTOEDIT=no", "LC_MESSAGES=C")
	st, o, e, perr := proc_exec(os.Process_Desc{working_dir = cwd, command = cmd[:], env = env[:]}, context.temp_allocator)
	return perr == nil && st.exited && st.exit_code == 0, string(o), string(e)
}

// What git said, for the person: its first line, without "error:", or a sentence for the usual refusals.
git_error_words :: proc(err, out: string) -> string {
	switch {
	case strings.contains(err, "would be overwritten by"):
		return "Commit or stash your changes first"
	case strings.contains(err, "unmerged files") || strings.contains(err, "resolve your current index"):
		return "Resolve the conflicts first"
	case strings.contains(err, "could not read Username"), strings.contains(err, "Permission denied (publickey)"):
		return "The remote asked for a sign-in: run git fetch once in a terminal"
	case strings.contains(err, "no tracking information"):
		return "This branch does not follow one on the remote: push it first"
	}
	line := diff_git_first_error_line(err, out)
	for p in ([?]string{"error: ", "fatal: "}) do line = strings.trim_prefix(line, p)
	return len(line) > 0 ? line : "Git refused, without saying why"
}

// The branch's short name, from refs/heads/x or refs/remotes/origin/x.
git_ref_short :: proc(full: string) -> string {
	for p in ([?]string{"refs/heads/", "refs/remotes/", "refs/tags/"}) do if strings.has_prefix(full, p) do return full[len(p):]
	return full
}

// Why `name` cannot be a branch's; "" when it can.
git_name_problem :: proc(cwd, name: string) -> string {
	if len(name) == 0 || name[0] == '-' do return "A branch name cannot start with a dash"
	if ok, _, _ := git_run(cwd, "check-ref-format", "--branch", name); !ok do return fmt.tprintf("“%s” cannot be a branch name", name)
	return ""
}

// The branch checked out in `cwd`, by its full name; the commit when there is none.
@(private = "file")
git_head_now :: proc(cwd: string) -> (at: string, on_branch: bool) {
	if ref, ok := cp_git(cwd, {"symbolic-ref", "-q", "HEAD"}); ok && len(ref) > 0 do return ref, true
	at, _ = cp_resolve_commit(cwd, "HEAD")
	return
}

// Whether git is stopped on a commit that changes nothing here; it is passed over.
@(private = "file")
git_skip_empty :: proc(cwd: string) -> bool {
	dir, _ := cp_git(cwd, {"rev-parse", "--absolute-git-dir"})
	what := git_pending(dir)
	if what != .Cherry_Pick && what != .Revert do return false
	if same, _, _ := git_run(cwd, "diff", "--cached", "--quiet", "HEAD"); !same do return false
	ok, _, _ := git_run(cwd, what == .Revert ? "revert" : "cherry-pick", "--skip")
	return ok
}

GIT_NOTHING_NEW :: "This branch already has that change"

// Runs `op` in `cwd`. `err` is empty when it worked, or stopped on conflicts (which the tab shows itself).
// `ask`: nothing was done, because this would be lost.
git_op_run :: proc(cwd: string, op: Git_Op, a, b: string, at := "") -> (err: string, ask: string) {
	ok, out, e := true, "", ""
	now, on_branch := git_head_now(cwd)
	if op in GIT_OP_TOUCHES_FILES && len(at) > 0 && now != at do return "Another branch was checked out meanwhile: look again", ""
	// Commits made without a branch are on none: leaving them would lose them.
	if (op == .Switch || (op == .Create && len(b) > 0)) && !on_branch && len(now) > 0 && b != now {
		if held, hok := cp_git(cwd, {"for-each-ref", "--count=1", "--contains", "HEAD"}); hok && len(held) == 0 do return "These commits are on no branch: make one here first", ""
	}
	switch op {
	case .None:
		return
	case .Fetch:
		ok, out, e = git_run(cwd, "fetch", "--all", "--prune")
	case .Pull:
		// Both sides moved: git asks for a choice unless one is configured. A merge rewrites nothing.
		ok, out, e = git_run(cwd, "pull", "--no-edit")
		if !ok && strings.contains(e, "specify how to reconcile") do ok, out, e = git_run(cwd, "pull", "--no-rebase", "--no-edit")
	case .Switch:
		if !strings.has_prefix(a, "refs/remotes/") {
			ok, out, e = git_run(cwd, "switch", git_ref_short(a))
			break
		}
		// The local branch of that name when there is one, else a new one that follows it.
		short := git_ref_short(a)
		name := short[strings.index_byte(short, '/') + 1:]
		if has, _, _ := git_run(cwd, "show-ref", "--verify", "--quiet", fmt.tprintf("refs/heads/%s", name)); has {
			if up, _ := cp_git(cwd, {"for-each-ref", "--format=%(upstream)", fmt.tprintf("refs/heads/%s", name)}); up != a do return fmt.tprintf("Another branch is already called %s here", name), ""
			ok, out, e = git_run(cwd, "switch", name)
		} else {
			ok, out, e = git_run(cwd, "switch", "-c", name, "--track", short)
		}
	case .Create:
		if p := git_name_problem(cwd, a); len(p) > 0 do return p, ""
		if len(b) == 0 do ok, out, e = git_run(cwd, "switch", "-c", a)
		else do ok, out, e = git_run(cwd, "switch", "-c", a, "--no-track", b)
	case .Rename:
		if p := git_name_problem(cwd, b); len(p) > 0 do return p, ""
		ok, out, e = git_run(cwd, "branch", "-m", a, b)
	case .Delete:
		ok, out, e = git_run(cwd, "branch", "-d", a)
		if !ok && strings.contains(e, "not fully merged") do return "", a
	case .Delete_Force:
		ok, out, e = git_run(cwd, "branch", "-D", a)
	case .Merge:
		// The short name reads better in the merge's message, unless a tag has it too.
		name := git_ref_short(a)
		if tag, _, _ := git_run(cwd, "show-ref", "--verify", "--quiet", fmt.tprintf("refs/tags/%s", name)); tag do name = a
		ok, out, e = git_run(cwd, "merge", "--no-edit", name)
	case .Cherry_Pick:
		ok, out, e = git_run(cwd, "cherry-pick", a)
	case .Revert:
		ok, out, e = git_run(cwd, "revert", "--no-edit", a)
	case .Undo_Commit:
		if head, hok := cp_resolve_commit(cwd, "HEAD"); !hok || head != a do return "The branch has moved on: look at its last commit again", ""
		if pushed, pok := cp_git(cwd, {"branch", "-r", "--contains", "HEAD"}); !pok || len(pushed) > 0 do return "This commit is already on the remote: revert it instead", ""
		ok, out, e = git_run(cwd, "reset", "--soft", "HEAD~1")
	case .Stash:
		ok, out, e = git_run(cwd, "stash", "push", "--include-untracked")
	case .Stash_Apply, .Stash_Pop, .Stash_Drop:
		// stash@{0} is another one as soon as something else is stashed.
		if at, sok := cp_resolve_commit(cwd, a); !sok || at != b do return "The stashes have changed: look at the list again", ""
		verb := op == .Stash_Apply ? "apply" : op == .Stash_Pop ? "pop" : "drop"
		ok, out, e = git_run(cwd, "stash", verb, a)
	case .Abort, .Abort_Force, .Finish:
		return git_end_pending(cwd, op, b)
	}
	if ok do return
	// Stopped on conflicts: the strip over the list says so, with what to do.
	if op in (bit_set[Git_Op]{.Pull, .Merge, .Cherry_Pick, .Revert, .Stash_Apply, .Stash_Pop}) {
		if top, tok := cp_git(cwd, {"rev-parse", "--show-toplevel"}); tok && len(git_unresolved(top)) > 0 do return
	}
	if (op == .Cherry_Pick || op == .Revert) && git_skip_empty(cwd) do return GIT_NOTHING_NEW, ""
	return git_error_words(e, out), ""
}

// A staged file that what git is in the middle of never touched: aborting would take it back too. "" = none.
@(private = "file")
git_staged_besides :: proc(top: string, what: Git_Pending) -> string {
	range: []string
	#partial switch what {
	case .Merge:       range = {"diff", "--name-only", "--no-renames", "-z", "HEAD...MERGE_HEAD"}
	case .Cherry_Pick: range = {"diff", "--name-only", "--no-renames", "-z", "CHERRY_PICK_HEAD^", "CHERRY_PICK_HEAD"}
	case .Revert:      range = {"diff", "--name-only", "--no-renames", "-z", "REVERT_HEAD^", "REVERT_HEAD"}
	case:              return ""
	}
	theirs, _ := cp_git(top, range)
	staged, _ := cp_git(top, {"diff", "--cached", "--name-only", "--no-renames", "-z", "HEAD"})
	files := strings.split(theirs, "\x00", context.temp_allocator)
	for f in strings.split_iterator(&staged, "\x00") do if len(f) > 0 && !slice.contains(files, f) do return f
	return ""
}

@(private = "file")
git_end_pending :: proc(cwd: string, op: Git_Op, asked: string) -> (err: string, ask: string) {
	dir, ok := cp_git(cwd, {"rev-parse", "--absolute-git-dir"})
	top, tok := cp_git(cwd, {"rev-parse", "--show-toplevel"})
	if !ok || !tok do return "Not a git repository", ""
	what := git_pending(dir)
	if len(asked) > 0 && asked != fmt.tprint(what) do return "Something else is under way now: look again", ""
	verb: string
	switch what {
	case .None:        return "Nothing is left to finish", ""
	case .Merge:       verb = "merge"
	case .Cherry_Pick: verb = "cherry-pick"
	case .Revert:      verb = "revert"
	case .Rebase:      verb = "rebase"
	}
	if op != .Finish {
		if op == .Abort do if f := git_staged_besides(top, what); len(f) > 0 do return "", f
		done, out, e := git_run(cwd, verb, "--abort")
		return done ? "" : git_error_words(e, out), ""
	}
	if problem := git_settle_conflicts(top); len(problem) > 0 do return problem, ""
	done, out, e := git_run(cwd, verb, "--continue")
	if done || len(git_unresolved(top)) > 0 do return "", ""
	return git_skip_empty(cwd) ? GIT_NOTHING_NEW : git_error_words(e, out), ""
}

// Marks the files whose conflicts were resolved by hand. Refuses while one still has its markers, so that
// they are never committed.
git_settle_conflicts :: proc(top: string) -> string {
	if n := len(git_unresolved(top)); n > 0 do return fmt.tprintf("%d %s still in conflict", n, n == 1 ? "file is" : "files are")
	out, ok := cp_git(top, {"diff", "--name-only", "--diff-filter=U", "-z"})
	if !ok || len(out) == 0 do return ""
	for f in strings.split_iterator(&out, "\x00") {
		if len(f) == 0 do continue
		if done, o, e := git_run(top, "--literal-pathspecs", "add", "--", f); !done do return git_error_words(e, o)
	}
	return ""
}

// diff_git_commit_sync: a commit while files are in conflict would take the markers with it.
git_commit_problem :: proc(cwd: string) -> string {
	top, ok := cp_git(cwd, {"rev-parse", "--show-toplevel"})
	return ok && len(git_unresolved(top)) > 0 ? "Resolve the conflicts first" : ""
}
