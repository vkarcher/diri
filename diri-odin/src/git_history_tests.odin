#+build darwin, linux
package diri

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

// git_history.odin and git_history_ops.odin on real scratch repositories.

@(private = "file")
gh_sh :: proc(t: ^testing.T, dir, script: string, loc := #caller_location) {
	st, out, err, _ := proc_exec(os.Process_Desc{command = {"/bin/sh", "-ec", script}, working_dir = dir}, context.temp_allocator)
	testing.expectf(t, st.exit_code == 0, "%s%s", string(out), string(err), loc = loc)
}

@(private = "file")
gh_repo :: proc(t: ^testing.T, name: string) -> string {
	dir := cp_test_make_repo(name)
	testing.expect(t, len(dir) > 0, "a repository")
	gh_sh(t, dir, "git config user.name T; git config user.email t@t; git config commit.gpgsign false")
	return dir
}

@(private = "file")
gh_op :: proc(t: ^testing.T, dir: string, op: Git_Op, a := "", b := "", want := "", loc := #caller_location) {
	err, _ := git_op_run(dir, op, a, b)
	testing.expect_value(t, err, want, loc = loc)
}

// Rows as "lane: from>to from>to", one per commit.
@(private = "file")
gh_graph :: proc(rows: []string) -> string {
	commits := make([dynamic]Diff_Commit, context.temp_allocator)
	parents := make([dynamic]string, context.temp_allocator)
	for r in rows { // "hash parent parent"
		sp := strings.index_byte(r, ' ')
		append(&commits, Diff_Commit{hash = sp < 0 ? r : r[:sp]})
		append(&parents, sp < 0 ? "" : r[sp + 1:])
	}
	h: Git_History
	h.nodes, h.segs = make([dynamic]Git_Node, context.temp_allocator), make([dynamic]Git_Seg, context.temp_allocator)
	h.lanes = git_graph(commits[:], parents[:], &h.nodes, &h.segs)
	b := strings.builder_make(context.temp_allocator)
	for n, i in h.nodes {
		fmt.sbprintf(&b, "%s%d:", i > 0 ? " | " : "", n.lane)
		for s in git_node_segs(&h, i) do fmt.sbprintf(&b, " %d>%d", s.from, s.to)
	}
	return strings.to_string(b)
}

@(test)
test_git_graph_lanes :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	testing.expect_value(t, gh_graph({}), "")
	testing.expect_value(t, gh_graph({"c b", "b a", "a"}), "0: 0>0 | 0: 0>0 | 0:")
	// Two branches from the same commit: the second tip opens a lane, both meet on "a".
	testing.expect_value(t, gh_graph({"c a", "b a", "a"}), "0: 0>0 | 1: 0>0 1>0 | 0:")
	// A merge: its second parent leaves from the merge, and joins again at the fork.
	testing.expect_value(t, gh_graph({"m b c", "b a", "c a", "a"}), "0: 0>0 0>1 | 0: 0>0 1>1 | 1: 0>0 1>0 | 0:")
	// The lane a finished branch leaves is taken by the next tip.
	testing.expect_value(t, gh_graph({"b", "a"}), "0: | 0:")
	// Older commits are missing: the line goes on past the end.
	testing.expect_value(t, gh_graph({"b a"}), "0: 0>0")
}

@(test)
test_git_history_reads_a_repository :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	dir := gh_repo(t, "gh-read")
	defer os.remove_all(dir)
	gh_sh(t, dir, `
		git init -q --bare "$PWD-remote"; git remote add origin "$PWD-remote"; git push -q -u origin main; git tag v1
		git switch -q -c side; echo s > s.txt; git add -A; git commit -q -m "side | work"
		git switch -q main; echo m > m.txt; git add -A; git commit -q -m "main work"
		git branch theirs; git push -q origin theirs; git branch -q -D theirs
		echo wip >> m.txt; git stash -q; git worktree add -q "$PWD-wt" side`)
	defer os.remove_all(fmt.tprintf("%s-remote", dir))
	defer os.remove_all(fmt.tprintf("%s-wt", dir))
	l := git_history_load(dir, context.allocator)
	defer diff_commits_log_free(l)
	h := l.hist
	if !testing.expect(t, h != nil && l.err == "") do return
	testing.expect_value(t, len(h.nodes), 3)
	testing.expect_value(t, len(l.commits), 4) // and the stash
	testing.expect_value(t, l.commits[h.head_row].subject, "main work")
	testing.expect_value(t, h.refs[h.cur].name, "main")
	testing.expect_value(t, h.refs[h.cur].ahead, 1)
	testing.expect_value(t, h.pending, Git_Pending.None)
	names := map[string]Git_Ref{}
	defer delete(names)
	for r in h.refs do names[r.name] = r
	testing.expect(t, names["v1"].kind == .Tag && names["origin/theirs"].kind == .Remote)
	testing.expect(t, strings.has_suffix(names["side"].worktree, "-wt"), "checked out in another folder")
	if testing.expect_value(t, len(h.stashes), 1) {
		testing.expect_value(t, h.stashes[0].ref, "stash@{0}")
		testing.expect_value(t, l.commits[h.stashes[0].row].hash, h.stashes[0].hash)
	}

	// No commits yet, and no repository at all.
	empty := fmt.tprintf("%s-empty", dir)
	_ = os.make_directory(empty)
	defer os.remove_all(empty)
	none := git_history_load(empty, context.allocator)
	testing.expect_value(t, none.err, "Not a git repository")
	diff_commits_log_free(none)
	gh_sh(t, empty, "git init -q")
	fresh := git_history_load(empty, context.allocator)
	testing.expect(t, fresh.err == "" && len(fresh.commits) == 0 && fresh.hist.cur < 0)
	diff_commits_log_free(fresh)
}

@(test)
test_git_history_branch_changes :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	dir := gh_repo(t, "gh-branch")
	defer os.remove_all(dir)
	at :: proc(dir, rev: string) -> string {h, _ := cp_resolve_commit(dir, rev); return h}
	on :: proc(dir: string) -> string {b, _ := cp_git(dir, {"branch", "--show-current"}); return b}

	gh_op(t, dir, .Create, "-f", "", "A branch name cannot start with a dash")
	gh_op(t, dir, .Create, "a..b", "", "“a..b” cannot be a branch name")
	gh_op(t, dir, .Create, "work")
	testing.expect_value(t, on(dir), "work")
	gh_sh(t, dir, "echo w > w.txt; git add -A; git commit -q -m work")
	gh_op(t, dir, .Rename, "work", "feature/x")
	testing.expect_value(t, on(dir), "feature/x")
	gh_op(t, dir, .Switch, "refs/heads/main")

	// Deleting a branch with commits of its own is refused until it is asked for.
	err, ask := git_op_run(dir, .Delete, "feature/x", "")
	testing.expect(t, ask == "feature/x" && err == "" && len(at(dir, "feature/x")) > 0)
	gh_op(t, dir, .Merge, "refs/heads/feature/x")
	gh_op(t, dir, .Delete, "feature/x")
	testing.expect_value(t, at(dir, "feature/x"), "")

	// Undo keeps the changes, staged, and only acts on the commit it was asked for.
	head, before := at(dir, "HEAD"), at(dir, "HEAD~1")
	gh_op(t, dir, .Undo_Commit, before, "", "The branch has moved on: look at its last commit again")
	gh_op(t, dir, .Undo_Commit, head)
	testing.expect_value(t, at(dir, "HEAD"), before)
	st, _ := cp_git(dir, {"status", "--porcelain"})
	testing.expect_value(t, st, "A  w.txt")

	// Stashes: new files too; one that is no longer at its number is left alone.
	gh_op(t, dir, .Stash)
	testing.expect(t, !os.exists(fmt.tprintf("%s/w.txt", dir)))
	gh_op(t, dir, .Stash_Drop, "stash@{0}", head, "The stashes have changed: look at the list again")
	gh_op(t, dir, .Stash_Pop, "stash@{0}", at(dir, "stash@{0}"))
	testing.expect(t, os.exists(fmt.tprintf("%s/w.txt", dir)) && at(dir, "stash@{0}") == "")

	// A switch that would lose changes is refused, in words.
	gh_sh(t, dir, "git add -A; git commit -q -m w; git switch -q -c other HEAD~1; echo mine > w.txt")
	gh_op(t, dir, .Switch, "refs/heads/main", "", "Commit or stash your changes first")
	testing.expect_value(t, cp_test_read(fmt.tprintf("%s/w.txt", dir)), "mine\n")
}

@(test)
test_git_history_conflicts :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	dir := gh_repo(t, "gh-conflict")
	defer os.remove_all(dir)
	gh_sh(t, dir, `
		git switch -q -c side; echo side > a.txt; git commit -q -am side
		git switch -q main; echo main > a.txt; git commit -q -am main`)
	head, _ := cp_resolve_commit(dir, "HEAD")
	gd := fmt.tprintf("%s/.git", dir)
	top, _ := cp_git(dir, {"rev-parse", "--show-toplevel"})

	gh_op(t, dir, .Merge, "refs/heads/side") // stopped, which is not a failure
	testing.expect_value(t, git_pending(gd), Git_Pending.Merge)
	testing.expect_value(t, len(git_unresolved(top)), 1)
	gh_op(t, dir, .Finish, "", "", "1 file is still in conflict")
	ok, why := diff_git_commit_sync(dir, "markers", false)
	testing.expect(t, !ok && why == "Resolve the conflicts first", "the markers are never committed")
	gh_op(t, dir, .Abort)
	now, _ := cp_resolve_commit(dir, "HEAD")
	testing.expect(t, now == head && git_pending(gd) == .None)

	gh_op(t, dir, .Merge, "refs/heads/side")
	_ = os.write_entire_file(fmt.tprintf("%s/a.txt", dir), transmute([]u8)string("both\n"))
	testing.expect_value(t, len(git_unresolved(top)), 0)
	gh_op(t, dir, .Finish)
	testing.expect_value(t, git_pending(gd), Git_Pending.None)
	_, merged := cp_resolve_commit(dir, "HEAD^2")
	testing.expect(t, merged, "a merge commit")

	// Deleted on one side: nothing in the file says so, and nothing is chosen for the person.
	gh_sh(t, dir, "git switch -q -c gone HEAD; git rm -q a.txt; git commit -q -m gone; git switch -q main; echo more >> a.txt; git commit -q -am more")
	gone, _ := cp_resolve_commit(dir, "gone")
	gh_op(t, dir, .Cherry_Pick, gone)
	testing.expect_value(t, git_pending(gd), Git_Pending.Cherry_Pick)
	testing.expect_value(t, len(git_unresolved(top)), 1)
	gh_op(t, dir, .Abort, "", "Merge", "Something else is under way now: look again")
	gh_op(t, dir, .Abort, "", "Cherry_Pick")

	// A commit that is already there is passed over, not left half done.
	head, _ = cp_resolve_commit(dir, "HEAD")
	gh_op(t, dir, .Cherry_Pick, head, "", GIT_NOTHING_NEW)
	testing.expect_value(t, git_pending(gd), Git_Pending.None)
}

// What could lose someone's work.
@(test)
test_git_history_keeps_work :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	dir := gh_repo(t, "gh-keep")
	defer os.remove_all(dir)
	gd := fmt.tprintf("%s/.git", dir)
	gh_sh(t, dir, `
		echo "*.lock -merge" > .gitattributes; echo 1 > x.lock; ln -s a l; git add -A; git commit -q -m base
		git switch -q -c side; echo side > x.lock; ln -sfn side l; git commit -q -am side
		git switch -q main; echo main > x.lock; ln -sfn main l; git commit -q -am main`)
	top, _ := cp_git(dir, {"rev-parse", "--show-toplevel"})

	// Git writes no markers in these: they are resolved once staged, not before.
	gh_op(t, dir, .Merge, "refs/heads/side")
	testing.expect_value(t, len(git_unresolved(top)), 2)
	gh_op(t, dir, .Finish, "", "", "2 files are still in conflict")

	// A file staged besides the merge is not thrown away with it unasked.
	gh_sh(t, dir, "echo mine >> keep.txt; git add keep.txt")
	err, ask := git_op_run(dir, .Abort, "", "Merge")
	testing.expect(t, err == "" && ask == "keep.txt" && git_pending(gd) == .Merge, ask)
	gh_sh(t, dir, "git restore --staged keep.txt")
	gh_op(t, dir, .Abort)
	testing.expect_value(t, cp_test_read(fmt.tprintf("%s/keep.txt", dir)), "keep\nmine\n")

	// Asked on main, answered on another branch.
	gh_sh(t, dir, "git stash -q; git switch -q -c other")
	err, _ = git_op_run(dir, .Merge, "refs/heads/side", "", "refs/heads/main")
	testing.expect_value(t, err, "Another branch was checked out meanwhile: look again")

	// Commits on no branch are not left behind.
	gh_sh(t, dir, "git switch -q --detach; echo d > d.txt; git add -A; git commit -q -m d")
	gh_op(t, dir, .Switch, "refs/heads/main", "", "These commits are on no branch: make one here first")
	gh_op(t, dir, .Create, "kept")
	gh_op(t, dir, .Switch, "refs/heads/main")

	// The editor and the language of the person's shell do not reach git.
	_ = os.set_env("GIT_EDITOR", "false")
	_ = os.set_env("LC_ALL", "fr_FR.UTF-8")
	defer {os.unset_env("GIT_EDITOR"); os.unset_env("LC_ALL")}
	gh_op(t, dir, .Merge, "refs/heads/kept")
	_, ask = git_op_run(dir, .Delete, "side", "")
	testing.expect_value(t, ask, "side")
}

@(test)
test_git_history_remote :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	dir := gh_repo(t, "gh-remote")
	defer os.remove_all(dir)
	defer os.remove_all(fmt.tprintf("%s-remote", dir))
	defer os.remove_all(fmt.tprintf("%s-other", dir))
	gh_sh(t, dir, `
		git init -q --bare -b main "$PWD-remote"; git remote add origin "$PWD-remote"; git push -q -u origin main
		git clone -q "$PWD-remote" "$PWD-other"; cd "$PWD-other"; git config user.name O; git config user.email o@o
		git switch -q -c theirs; echo t > t.txt; git add -A; git commit -q -m theirs; git push -q -u origin theirs
		git switch -q main; echo o > o.txt; git add -A; git commit -q -m other; git push -q`)
	gh_op(t, dir, .Fetch)
	l := git_history_load(dir, context.allocator)
	testing.expect_value(t, l.hist.refs[l.hist.cur].behind, 1)
	testing.expect_value(t, len(l.hist.nodes), 2) // what main follows is in the graph, theirs is not
	diff_commits_log_free(l)

	// Both sides moved: a pull merges them.
	gh_sh(t, dir, "echo n > n.txt; git add -A; git commit -q -m mine")
	gh_op(t, dir, .Pull)
	testing.expect(t, os.exists(fmt.tprintf("%s/o.txt", dir)) && os.exists(fmt.tprintf("%s/n.txt", dir)))

	gh_op(t, dir, .Switch, "refs/remotes/origin/theirs")
	up, _ := cp_git(dir, {"rev-parse", "--abbrev-ref", "theirs@{upstream}"})
	testing.expect_value(t, up, "origin/theirs")
	gh_op(t, dir, .Switch, "refs/heads/main")
	gh_op(t, dir, .Switch, "refs/remotes/origin/theirs") // the local one is there now
	gh_op(t, dir, .Switch, "refs/heads/main")
	gh_sh(t, dir, `git push -q; git init -q --bare "$PWD-remote/second"; git remote add second "$PWD-remote/second"; git push -q second theirs:main; git fetch -q --all`)
	gh_op(t, dir, .Switch, "refs/remotes/second/main", "", "Another branch is already called main here")
	head, _ := cp_resolve_commit(dir, "HEAD")
	gh_op(t, dir, .Undo_Commit, head, "", "This commit is already on the remote: revert it instead")
	gh_op(t, dir, .Create, "alone")
	gh_op(t, dir, .Pull, "", "", "This branch does not follow one on the remote: push it first")
}
