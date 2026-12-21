package diri

import "core:testing"

@(test)
test_term_resume_scan :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	id :: "0b2c4d6e-8f01-4a23-b456-789abcdef012"
	want :: "claude --resume " + id

	// Wrapped over three rows of a 20-column pane, with a prompt below.
	ts := term_session_create(20, 8)
	defer term_session_destroy(ts)
	term_feed(ts, transmute([]u8)string("claude --resume " + id + "\r\n$ "))
	testing.expect_value(t, term_resume_scan(ts), want)

	// Exactly as wide as the pane: the prompt on the next row is not joined.
	ts2 := term_session_create(len(want), 4)
	defer term_session_destroy(ts2)
	term_feed(ts2, transmute([]u8)string("claude --dangerously-skip --resume " + id + "\r\n" + want + "\r\n$ ls"))
	testing.expect_value(t, term_resume_scan(ts2), want)

	// Options before the id are dropped; anything after it is not a resume line.
	testing.expect_value(t, term_resume_parse("claude --settings x --resume " + id), want)
	testing.expect_value(t, term_resume_parse("claude --resume " + id + " && rm"), "")
}
