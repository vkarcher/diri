package diri

import "core:testing"

@(test)
test_psec_file_round_trip :: proc(t: ^testing.T) {
	list: [dynamic]Proj_Section
	defer {psec_clear(&list); delete(list)}
	psec_parse(transmute([]u8)string(`{"version":1,"sections":[
		{"name":" Work ","collapsed":true,"projects":["/w/a/","/w/b","/w/a",1,""]},
		{"name":"","projects":["/x"]},
		{"name":"Home","tint":"sage","projects":["/w/b","/h/c"],"sessions":["dt1","dt1",2],"order":["dt9","dt1","dt9"]},
		"junk"]}`), &list)
	testing.expect_value(t, len(list), 2) // the unnamed section and the non-object are dropped
	testing.expect_value(t, list[0].name, "Work")
	testing.expect(t, list[0].collapsed)
	testing.expect_value(t, len(list[0].paths), 2) // trailing slash trimmed, duplicate and non-strings dropped
	testing.expect_value(t, len(list[1].paths), 1) // /w/b already belongs to Work
	testing.expect_value(t, psec_list_find(list[:], "/h/c"), 1)
	testing.expect_value(t, psec_list_find(list[:], "/nowhere"), -1)

	back: [dynamic]Proj_Section
	defer {psec_clear(&back); delete(back)}
	psec_parse(transmute([]u8)psec_json(list[:]), &back)
	testing.expect_value(t, len(back), 2)
	testing.expect(t, back[0].name == "Work" && back[0].collapsed && len(back[0].paths) == 2)
	testing.expect(t, back[1].name == "Home" && !back[1].collapsed && back[1].paths[0] == "/h/c")
	testing.expect(t, back[1].tint == 2 && len(back[1].sessions) == 1 && back[1].sessions[0] == "dt1") // duplicate id and non-string dropped
	testing.expect_value(t, back[0].tint, 0)
	testing.expect(t, len(back[1].order) == 2 && back[1].order[0] == "dt9" && len(back[0].order) == 0) // duplicate dropped
}
