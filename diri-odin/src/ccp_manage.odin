package diri

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"

// Everything ccp knows and does, for the footer (ccp_account.odin) and Settings › Accounts
// (ccp_settings.odin). Facts are read from ccp's own files; a change always goes through a ccp
// command, off the main thread, so the terminal and Diri can never disagree about what it means.
// ccp reads each account's usage itself: no token passes through here.

Ccp_Text :: struct {
	buf: [96]u8,
	len: int,
}

ccp_str :: proc(t: ^Ccp_Text) -> string {return string(t.buf[:t.len])}
ccp_text :: proc(s: string) -> (t: Ccp_Text) {
	t.len = copy(t.buf[:], clip_utf8(s, len(t.buf)))
	return
}

Ccp_Seat :: enum u8 {
	Unknown, // not asked: it takes Safari
	No,
	Yes,
}

Ccp_Account :: struct {
	name:     Ccp_Text,
	email:    Ccp_Text, // signed in as; empty = not signed in
	expected: Ccp_Text, // the address this account is for; may be empty
	rotates:  bool,
	used:     [2]f64, // percent of the 5 hour and 7 day windows; -1 = not known
	resets:   [2]i64,
	seat:     Ccp_Seat,
}

Ccp_Info :: struct {
	accounts:  [CCP_MAX]Ccp_Account, // the rotation in its order, then the others
	count:     int,
	seat_mode: bool, // switching also moves the team seat
	admin:     Ccp_Text, // the account that may move it
	read:      bool,
}

ccp_info_find :: proc(info: ^Ccp_Info, name: string) -> int {
	for i in 0 ..< info.count do if ccp_str(&info.accounts[i].name) == name do return i
	return -1
}

ccp_rotation_count :: proc(info: ^Ccp_Info) -> (n: int) {
	for i in 0 ..< info.count do if info.accounts[i].rotates do n += 1
	return
}

// ── Reading ccp's files ──────────────────────────────────────────────────────

CCP_USAGE_FRESH_SEC :: 600

ccp_root :: proc() -> string {
	return fmt.tprintf("%s/.claude-profiles", os.get_env("HOME", context.temp_allocator))
}

// Every account there is, "default" first. Temp allocator.
ccp_account_names :: proc(root: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	if ents, err := os.read_all_directory_by_path(root, context.temp_allocator); err == nil {
		for e in ents do if ccp_name_ok(e.name) && os.exists(fmt.tprintf("%s/%s/.claude.json", root, e.name)) do append(&out, e.name)
	}
	slice.sort(out[:])
	inject_at(&out, 0, "default")
	return out[:]
}

// The rotation: `ring` without the accounts that are gone, or every account when it was never set.
// Temp allocator.
ccp_rotation :: proc(root: string) -> []string {
	b, err := os.read_entire_file_from_path(fmt.tprintf("%s/ring", root), context.temp_allocator)
	if err != nil do return ccp_account_names(root)
	out := make([dynamic]string, context.temp_allocator)
	it := string(b)
	for line in strings.split_lines_iterator(&it) {
		n := strings.trim_space(line)
		if ccp_name_ok(n) && (n == "default" || os.exists(fmt.tprintf("%s/%s/.claude.json", root, n))) do append(&out, n)
	}
	return out[:]
}

@(private = "file")
ccp_file :: proc(root, name: string) -> string {
	b, err := os.read_entire_file_from_path(fmt.tprintf("%s/%s", root, name), context.temp_allocator)
	return err == nil ? strings.trim_space(string(b)) : ""
}

// Off the main thread: the accounts' .claude.json weigh a few hundred kilobytes each.
ccp_read_info :: proc(info: ^Ccp_Info) {
	home := os.get_env("HOME", context.temp_allocator)
	root := ccp_root()
	all := ccp_account_names(root)
	order := make([dynamic]string, context.temp_allocator)
	for n in ccp_rotation(root) do if slice.contains(all, n) && !slice.contains(order[:], n) do append(&order, n)
	rotating := len(order)
	for n in all do if !slice.contains(order[:], n) do append(&order, n)
	for n, i in order {
		if info.count >= CCP_MAX do break
		a := &info.accounts[info.count]
		info.count += 1
		a.name = ccp_text(n)
		a.rotates = i < rotating
		a.expected = ccp_text(ccp_file(root, fmt.tprintf(".expected/%s", n)))
		a.email = ccp_text(ccp_signed_in_as(n == "default" ? fmt.tprintf("%s/.claude.json", home) : fmt.tprintf("%s/%s/.claude.json", root, n)))
		ccp_read_usage(a, fmt.tprintf("%s/.usage/%s.json", root, n))
	}
	info.seat_mode = ccp_file(root, "seat-mode") == "on"
	info.admin = ccp_text(ccp_file(root, "admin-profile"))
	info.read = true
}

@(private = "file")
ccp_signed_in_as :: proc(path: string) -> string {
	b, err := os.read_entire_file_from_path(path, context.temp_allocator)
	if err != nil do return ""
	v, perr := json.parse(b, allocator = context.temp_allocator)
	if perr != .None do return ""
	o, _ := v.(json.Object)
	who, _ := o["oauthAccount"].(json.Object)
	return json_obj_str(who, "emailAddress", "")
}

@(private = "file")
ccp_read_usage :: proc(a: ^Ccp_Account, path: string) {
	a.used = {-1, -1}
	fi, serr := os.stat(path, context.temp_allocator)
	if serr != nil || time.duration_seconds(time.since(fi.modification_time)) > CCP_USAGE_FRESH_SEC do return
	b, err := os.read_entire_file_from_path(path, context.temp_allocator)
	if err != nil do return
	v, perr := json.parse(b, allocator = context.temp_allocator)
	if perr != .None do return
	o, _ := v.(json.Object)
	for key, w in ([2]string{"five_hour", "seven_day"}) {
		win, ok := o[key].(json.Object)
		if !ok do continue
		#partial switch n in win["utilization"] {
		case json.Float:   a.used[w] = n
		case json.Integer: a.used[w] = f64(n)
		}
		a.resets[w] = parse_iso8601_unix(json_obj_str(win, "resets_at", ""))
	}
}

// ── Running ccp ──────────────────────────────────────────────────────────────

Ccp_Op :: enum u8 {
	Read,  // only the files
	Quota, // asks for each account's usage, then reads
	Use,
	Add,
	Address,
	Rename,
	Remove,
	Rotation,
	Mode,
	Admin,
	Seats,
	Give_Seat,
	Refresh,
}

@(private = "file")
Ccp_Job :: struct {
	op:       Ccp_Op,
	name:     string,
	from:     Ccp_Text, // the account in use when it started
	at:       f64, // the busy_at or reading_at it set
	args:     []string, // ccp's own; empty = only read
	seq:      int,
	code:     int,
	out, err: string,
	info:     Ccp_Info,
}

ccp_bin :: proc() -> string {
	return fmt.tprintf("%s/.local/bin/ccp", os.get_env("HOME", context.temp_allocator))
}

// Runs `ccp <args>` about account `name`, then reads everything again. One change at a time; reading
// goes on beside it. False when it could not start now.
ccp_run :: proc(app: ^App_State, op: Ccp_Op, name: string, args: ..string) -> bool {
	quiet := op == .Read || op == .Quota
	if quiet ? ccp_reading(app) : ccp_busy(app) do return false
	heap := runtime.heap_allocator()
	job := new(Ccp_Job, heap)
	job.op, job.seq = op, g_ccp.seq
	job.from, job.at = ccp_text(ccp_active()), max(app.elapsed_sec, 0.001)
	job.name = strings.clone(name, heap)
	job.args = make([]string, len(args), heap)
	for a, i in args do job.args[i] = strings.clone(a, heap)
	if quiet {
		g_ccp.reading_at = job.at
	} else {
		g_ccp.busy_at = job.at
		g_ccp.busy_op, g_ccp.busy_name = op, ccp_text(name)
		g_ccp.fault = {}
	}
	when ODIN_TEST { // nothing runs the main queue there
		ccp_job_work(job)
		ccp_job_done(job)
	} else {
		diri_os_dispatch_async_bg(ccp_job_work, ccp_job_done, job)
	}
	return true
}

// Asks for the accounts' usage, once the read under way is done if there is one.
ccp_read_quota :: proc(app: ^App_State) {
	g_ccp.want_quota = false
	if !ccp_run(app, .Quota, "", "quota") do g_ccp.want_quota = true
}

@(private = "file")
ccp_job_work :: proc "c" (ud: rawptr) {
	context = runtime.default_context()
	when !ODIN_TEST do defer free_all(context.temp_allocator)
	job := (^Ccp_Job)(ud)
	if len(job.args) > 0 {
		// A login shell: ccp needs jq and curl from the PATH the person's terminals have.
		shell := os.get_env("SHELL", context.temp_allocator)
		if !strings.has_suffix(shell, "/zsh") && !strings.has_suffix(shell, "/bash") do shell = "/bin/zsh"
		cmd := make([dynamic]string, context.temp_allocator)
		append(&cmd, shell, "-lc", `exec "$0" "$@"`, ccp_bin())
		append(&cmd, ..job.args)
		st, stdout, stderr, err := proc_exec(os.Process_Desc{command = cmd[:]}, context.temp_allocator)
		job.code = err != nil ? -1 : st.exit_code
		job.out = strings.clone(string(stdout), runtime.heap_allocator())
		job.err = strings.clone(string(stderr), runtime.heap_allocator())
	}
	ccp_read_info(&job.info)
}

@(private = "file")
ccp_job_done :: proc "c" (ud: rawptr) {
	context = runtime.default_context()
	heap := runtime.heap_allocator()
	job := (^Ccp_Job)(ud)
	defer {
		for a in job.args do delete(a, heap)
		delete(job.args, heap)
		delete(job.name, heap)
		delete(job.out, heap)
		delete(job.err, heap)
		free(job, heap)
	}
	app := &g_app
	quiet := job.op == .Read || job.op == .Quota
	if quiet {
		if g_ccp.reading_at == job.at do g_ccp.reading_at = 0
	} else {
		if g_ccp.busy_at == job.at do g_ccp.busy_at = 0
		g_ccp.seq += 1
	}
	if !quiet || job.seq == g_ccp.seq { // else a change came in between: what was read is old
		for i in 0 ..< job.info.count { // the seats are only asked for by hand
			a := &job.info.accounts[i]
			for j in 0 ..< g_ccp.info.count do if o := &g_ccp.info.accounts[j]; o.email.len > 0 && ccp_str(&o.email) == ccp_str(&a.email) do a.seat = o.seat
		}
		moved := g_ccp.info.count != job.info.count
		for i in 0 ..< job.info.count do moved |= ccp_str(&g_ccp.info.accounts[i].name) != ccp_str(&job.info.accounts[i].name)
		g_ccp.info = job.info
		if moved do ccp_settings_moved() // ccp_settings.odin
	}
	g_ccp.read_at = 0
	diri_os_request_render_after(0)
	if quiet {
		if g_ccp.want_quota do ccp_read_quota(app)
		return
	}
	if job.code != 0 {
		g_ccp.fault = ccp_fault_of(job.op, job.name, job.err)
		return
	}
	#partial switch job.op {
	case .Use:
		if g_ccp.info.seat_mode do ccp_seat_moved(ccp_str(&job.from), job.name)
	case .Give_Seat:
		if len(job.args) == 3 do ccp_seat_moved(job.args[1], job.name)
	case .Seats:
		ccp_read_seats(job.out)
	case .Refresh:
		ccp_read_quota(app)
	case .Add:
		// ccp leaves a new account out of a rotation that was set by hand.
		if i := ccp_info_find(&g_ccp.info, job.name); i >= 0 && !g_ccp.info.accounts[i].rotates do _ = ccp_set_rotation(app, job.name, true)
		ccp_settings_added(app, job.name) // ccp_settings.odin
	}
}

// What is known of the seats after one went from `from` to `to`.
@(private = "file")
ccp_seat_moved :: proc(from, to: string) {
	for i in 0 ..< g_ccp.info.count {
		a := &g_ccp.info.accounts[i]
		if a.seat == .Unknown do continue
		if ccp_str(&a.name) == from do a.seat = .No
		if ccp_str(&a.name) == to do a.seat = .Yes
	}
}

// `ccp seats`: a seat, spaces, an address; one member of the organization per line.
ccp_read_seats :: proc(out: string) {
	it := out
	for line in strings.split_lines_iterator(&it) {
		f := strings.fields(line, context.temp_allocator)
		if len(f) != 2 do continue
		seat, email := f[0], f[1]
		for i in 0 ..< g_ccp.info.count do if a := &g_ccp.info.accounts[i]; ccp_str(&a.email) == email {
			a.seat = seat == "unassigned" || seat == "?" ? .No : .Yes
		}
	}
}

// ── Changes ──────────────────────────────────────────────────────────────────

// Switches to account `name`. ccp may also move the team seat, as it does when typed.
ccp_use :: proc(app: ^App_State, name: string) {
	if !ccp_name_ok(name) || name == ccp_active() do return
	_ = ccp_run(app, .Use, name, "use", name)
}

// Puts an account in the rotation, last, or takes it out. The order comes from ccp's file: there may be
// more accounts than the page holds.
ccp_set_rotation :: proc(app: ^App_State, name: string, on: bool) -> bool {
	args := make([dynamic]string, context.temp_allocator)
	append(&args, "ring")
	for n in ccp_rotation(ccp_root()) do if n != name do append(&args, n)
	if on do append(&args, name)
	if len(args) < 3 do return false // a rotation is two accounts or more
	return ccp_run(app, .Rotation, name, ..args[:])
}

// Trades places with the account above (-1) or below (1) in the rotation.
ccp_move :: proc(app: ^App_State, name: string, by: int) {
	order := ccp_rotation(ccp_root())
	i, found := slice.linear_search(order, name)
	j := i + by
	if !found || j < 0 || j >= len(order) do return
	slice.swap(order, i, j)
	args := make([dynamic]string, context.temp_allocator)
	append(&args, "ring")
	append(&args, ..order)
	_ = ccp_run(app, .Rotation, name, ..args[:])
}

// The account whose seat would go to another one: the one known to have it.
ccp_seat_holder :: proc() -> int {
	for i in 0 ..< g_ccp.info.count do if g_ccp.info.accounts[i].seat == .Yes do return i
	return -1
}

// Signs account `name` in, in a terminal tab: Claude's own sign-in opens the browser.
ccp_sign_in :: proc(app: ^App_State, name: string) {
	if !ccp_name_ok(name) do return
	replace_str(&g_accounts_view.pending_signin, fmt.tprintf("'%s' login %s", ccp_bin(), name))
	accounts_open_signin(app) // accounts_view.odin
}

// An address that can go to ccp as an argument.
ccp_email_ok :: proc(s: string) -> bool {
	at := strings.index_byte(s, '@')
	if at <= 0 || at != strings.last_index_byte(s, '@') || at == len(s) - 1 || s[0] == '-' || len(s) > 95 do return false
	for ch in transmute([]u8)s do if ch <= ' ' || ch == '"' || ch == '\'' || ch == '\\' || ch == '/' || ch > '~' do return false
	return true
}

// A name a new or renamed account may take: ccp has files of its own beside the accounts.
ccp_new_name_ok :: proc(name: string) -> bool {
	if !ccp_name_ok(name) || name[0] == '.' || name[0] == '-' do return false
	for r in ([]string{"default", "active", "shared", "ring", "seat-mode", "last-session", "admin-profile", "last-session-by-terminal"}) do if name == r do return false
	return ccp_info_find(&g_ccp.info, name) < 0
}

// ── When it fails ────────────────────────────────────────────────────────────

Ccp_Fault_Kind :: enum u8 {
	None,
	No_Tab,
	Not_Loaded,
	Automation,
	Scripts,
	Refused,
	In_Use,
	No_Seat,
	Not_Member,
	Signed_Out,
	Other, // ccp's own words
}

Ccp_Fault :: struct {
	kind: Ccp_Fault_Kind,
	op:   Ccp_Op,
	name: Ccp_Text,
	said: [240]u8,
	len:  int,
}

// What went wrong, from what ccp printed. Its first complaint is the cause; the ones after follow from it.
ccp_fault_of :: proc(op: Ccp_Op, name, err: string) -> (f: Ccp_Fault) {
	SAYS := [?]struct {
		s: string,
		k: Ccp_Fault_Kind,
	} {
		{"aucun onglet claude.ai", .No_Tab},
		{"Apple Events depuis le Terminal", .Automation},
		{"JavaScript depuis AppleScript", .Scripts},
		{"inattendue de Safari", .Not_Loaded},
		{"a répondu 0", .Not_Loaded},
		{"attribution du siège", .No_Seat}, // ccp also prints the refusal before it
		{"a répondu", .Refused},
		{"session Claude Code en cours", .In_Use},
		{"membre introuvable", .Not_Member},
		{"a refusé le rafraîchissement", .Signed_Out},
		{"entrée trousseau", .Signed_Out},
		{"pas de refresh token", .Signed_Out},
	}
	f.kind, f.op, f.name = .Other, op, ccp_text(name)
	for s in SAYS do if strings.contains(err, s.s) {
		f.kind = s.k
		return
	}
	line := strings.trim_space(err)
	if k := strings.index(line, "ccp: "); k >= 0 do line = line[k + 5:]
	if k := strings.index_byte(line, '\n'); k >= 0 do line = line[:k]
	f.len = copy(f.said[:], clip_utf8(line, len(f.said)))
	return
}
