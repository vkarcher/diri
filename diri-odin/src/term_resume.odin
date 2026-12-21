package diri

import "core:fmt"
import "core:strings"

// A Claude conversation gets a new id each time it is resumed, and Claude prints the command that
// resumes it when it exits ("claude … --resume <id>"). A terminal session's menu offers to copy the
// latest such line the terminal shows, so the conversation can be picked up by hand after choosing the
// account. Diri never runs it.

@(private = "file") TERM_RESUME_SCAN :: 2000 // rows read upward from the bottom

// The last "claude … --resume <id>" line shown in terminal session `idx`, or "".
term_resume_command :: proc(app: ^App_State, idx: int) -> string {
	if idx < 0 || idx >= app.agent_count || app.agents[idx].kind != .Terminal do return ""
	return term_resume_scan(app_term_for_agent(app, idx))
}

term_resume_scan :: proc(ts: ^Term_Session) -> string {
	if ts == nil do return ""
	total := i64(term_active_screen(ts).rows) + (ts.use_alt ? 0 : i64(len(ts.sb_lines)))
	for r := total - 1; r >= max(0, total - TERM_RESUME_SCAN); r -= 1 {
		if cmd := term_resume_row(ts, r, total); len(cmd) > 0 do return cmd
	}
	return ""
}

// The line starting at row `r`, joined with the rows it wrapped onto, parsed.
@(private = "file")
term_resume_row :: proc(ts: ^Term_Session, r, total: i64) -> string {
	row := term_row_cells_at_abs(ts, r)
	first := -1
	for c, i in row do if c.ch != 0 && c.ch != ' ' {
		first = i
		break
	}
	if first < 0 || row[first].ch != 'c' do return "" // most rows stop here, without building a string
	sb := strings.builder_make(context.temp_allocator)
	for c in row[first:] do if !c.wide_cont do strings.write_rune(&sb, c.ch == 0 ? ' ' : c.ch)
	cmd := term_resume_parse(strings.trim_right_space(strings.to_string(sb)))
	// The model keeps no wrap flag: a row filled to its last column may have wrapped onto the next.
	// Three more rows fit the command in a pane 13 columns wide.
	for k := r + 1; len(cmd) == 0 && k < min(total, r + 4) && len(row) > 0 && row[len(row) - 1].ch > ' '; k += 1 {
		row = term_row_cells_at_abs(ts, k)
		for c in row do if !c.wide_cont do strings.write_rune(&sb, c.ch == 0 ? ' ' : c.ch)
		cmd = term_resume_parse(strings.trim_right_space(strings.to_string(sb)))
	}
	return cmd
}

// "claude --resume <uuid>" when `line` reads "claude … --resume <uuid>", else "". The command is
// rebuilt from the id alone: any program can print such a line, and its other options (`--settings`
// hooks, say) would run when pasted.
term_resume_parse :: proc(line: string) -> string {
	if !strings.has_prefix(line, "claude ") do return ""
	at := strings.last_index(line, "--resume ")
	if at < 0 do return ""
	id := line[at + len("--resume "):]
	return claude_id_ok(id) ? fmt.tprintf("claude --resume %s", id) : ""
}

// A Claude conversation id: a UUID.
claude_id_ok :: proc(id: string) -> bool {
	if len(id) != 36 do return false
	for ch, i in id {
		if i == 8 || i == 13 || i == 18 || i == 23 {
			if ch != '-' do return false
		} else if !((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f') || (ch >= 'A' && ch <= 'F')) {
			return false
		}
	}
	return true
}

TERM_RESUME_LABEL := [Locale]string {
	.EN = "Copy resume command",
	.ES = "Copiar comando para reanudar",
	.ZH = "复制恢复命令",
}
