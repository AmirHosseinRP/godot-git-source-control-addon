extends SceneTree

const InlineDiff = preload("res://addons/git_source_control/core/inline_diff.gd")

var _assertions: int = 0
var _failures: int = 0
var _rng_state: int = 0x2468ACE1


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	_test_empty_and_identical()
	_test_exact_word_spans()
	_test_insertions_and_deletions()
	_test_repeated_tokens_and_punctuation()
	_test_eol_and_original_offsets()
	_test_eol_matrix()
	_test_unicode()
	_test_segments()
	_test_bounded_fallback()
	_test_small_token_matrix()
	_test_randomized_sequences()
	_finish()


func _finish() -> void:
	var exit_code: int = 0 if _failures == 0 else 1
	print("inline_diff_test: %d passed, %d failed, %d assertions" % [
		_assertions - _failures, _failures, _assertions
	])
	quit(exit_code)


func _expect(condition: bool, label: String) -> bool:
	_assertions += 1
	if condition:
		return true
	_failures += 1
	printerr("FAIL: " + label)
	return false


func _expect_equal(actual: Variant, expected: Variant, label: String) -> bool:
	_assertions += 1
	if actual == expected:
		return true
	_failures += 1
	printerr("FAIL: %s\n  expected: %s\n  actual: %s" % [label, str(expected), str(actual)])
	return false


func _span(start: int, end: int) -> Dictionary:
	return {"start": start, "end": end}


func _no_spans() -> Array[Dictionary]:
	var spans: Array[Dictionary] = []
	return spans


func _expect_diff(
	original: String,
	modified: String,
	expected_original: Array[Dictionary],
	expected_modified: Array[Dictionary],
	label: String
) -> Dictionary:
	var result: Dictionary = InlineDiff.changed_spans(original,modified)
	_verify_result(original,modified,result,label)
	_expect_equal(result.get("original"),expected_original,label + ": original spans")
	_expect_equal(result.get("modified"),expected_modified,label + ": modified spans")
	return result


func _verify_result(original: String, modified: String, result: Dictionary, label: String) -> void:
	_expect_equal(result.size(),2,label + ": exactly two result keys")
	var original_value: Variant = result.get("original")
	var modified_value: Variant = result.get("modified")
	if not _expect(typeof(original_value) == TYPE_ARRAY \
			and typeof(modified_value) == TYPE_ARRAY,label + ": both span values are arrays"):
		return
	var original_spans: Array[Dictionary] = result["original"]
	var modified_spans: Array[Dictionary] = result["modified"]
	_validate_spans(original,original_spans,label + " original")
	_validate_spans(modified,modified_spans,label + " modified")
	_verify_segments(original,original_spans,label + " original")
	_verify_segments(modified,modified_spans,label + " modified")
	_verify_edit_reconstruction(original,modified,result,label)


func _validate_spans(text: String, spans: Array[Dictionary], label: String) -> void:
	var previous_end: int = -1
	for index in range(spans.size()):
		var span: Dictionary = spans[index]
		_expect_equal(span.size(),2,label + " span %d: exactly two fields" % index)
		var start_value: Variant = span.get("start")
		var end_value: Variant = span.get("end")
		if not _expect(typeof(start_value) == TYPE_INT and typeof(end_value) == TYPE_INT,
				label + " span %d: integer endpoints" % index):
			continue
		var start: int = span["start"]
		var end: int = span["end"]
		_expect(start >= 0 and start < end and end <= text.length(),
			label + " span %d: nonempty in-bounds range" % index)
		if previous_end >= 0:
			_expect(start > previous_end,label + " span %d: ordered and disjoint" % index)
		previous_end = end


func _verify_segments(text: String, spans: Array[Dictionary], label: String) -> void:
	var runs: Array[Dictionary] = InlineDiff.segments(text,spans)
	var rebuilt: String = ""
	var has_previous: bool = false
	var previous_changed: bool = false
	for index in range(runs.size()):
		var run: Dictionary = runs[index]
		_expect_equal(run.size(),2,label + " run %d: exactly two fields" % index)
		var text_value: Variant = run.get("text")
		var changed_value: Variant = run.get("changed")
		if not _expect(typeof(text_value) == TYPE_STRING and typeof(changed_value) == TYPE_BOOL,
				label + " run %d: text and bool types" % index):
			return
		var piece: String = run["text"]
		var changed: bool = run["changed"]
		_expect(not piece.is_empty(),label + " run %d: no empty run" % index)
		_expect_equal(text.substr(rebuilt.length(),piece.length()),piece,
			label + " run %d: contiguous exact slice" % index)
		if has_previous:
			_expect(changed != previous_changed,label + " run %d: same kinds merged" % index)
		rebuilt += piece
		previous_changed = changed
		has_previous = true
	_expect_equal(rebuilt,text,label + ": exact text reconstruction")
	if text.is_empty():
		_expect(runs.is_empty(),label + ": empty text has no runs")


func _test_empty_and_identical() -> void:
	_expect_diff("","",_no_spans(),_no_spans(),"empty to empty")
	_expect_equal(InlineDiff.segments("",[_span(0,1)]),[],
		"empty text ignores every span and returns no runs")

	var inserted: String = "hello 世界"
	_expect_diff("",inserted,_no_spans(),[_span(0,inserted.length())],"empty original")
	var deleted: String = "old\r\nvalue"
	_expect_diff(deleted,"",[_span(0,deleted.length())],_no_spans(),"empty modified")
	_expect_diff("same\r\n 世界","same\r\n 世界",_no_spans(),_no_spans(),"identical raw Unicode and CRLF")

	var large: String = "x".repeat(InlineDiff.MAX_TOTAL_CHARACTERS + 17)
	_expect_diff(large,large,_no_spans(),_no_spans(),"identical input beyond character cap")
	var eol_count: int = int(InlineDiff.MAX_TOTAL_CHARACTERS / 3) + 1
	_expect_diff("a\r\n".repeat(eol_count),"a\n".repeat(eol_count),_no_spans(),_no_spans(),
		"large EOL-equivalent input has no spans")


func _test_exact_word_spans() -> void:
	var result: Dictionary = _expect_diff(
		"the quick brown fox","the slow brown fox",[_span(4,9)],[_span(4,8)],
		"unchanged prefix and suffix around a changed word"
	)
	_expect_equal(InlineDiff.segments("the quick brown fox",result["original"]),[
		{"text": "the ", "changed": false},
		{"text": "quick", "changed": true},
		{"text": " brown fox", "changed": false},
	],"original unchanged runs and strong changed word")
	_expect_equal(InlineDiff.segments("the slow brown fox",result["modified"]),[
		{"text": "the ", "changed": false},
		{"text": "slow", "changed": true},
		{"text": " brown fox", "changed": false},
	],"modified unchanged runs and strong changed word")

	_expect_diff("let old_value = 1;","let new_value = 1;",[_span(4,13)],[_span(4,13)],
		"identifier replacement keeps declaration and punctuation")
	_expect_diff("const old_name: int","const new_name: int",[_span(6,14)],[_span(6,14)],
		"identifier with underscore keeps typed suffix")
	_expect_diff("item_2x + count","item_3x + total",[_span(0,7),_span(10,15)],
		[_span(0,7),_span(10,15)],"digit in identifier and separate changed word")
	_expect_diff("keep foo middle foo tail","keep bar middle baz tail",
		[_span(5,8),_span(16,19)],[_span(5,8),_span(16,19)],
		"separated changes retain all intervening code")
	_expect_diff("foobar","foobaz",[_span(0,6)],[_span(0,6)],
		"matching word boundaries still replace the whole identifier")
	_expect_diff("abc","abxc",[_span(0,3)],[_span(0,4)],
		"insertion within matching word boundaries retains whole-word semantics")
	_expect_diff("foobar","foo bar",_no_spans(),[_span(3,4)],
		"inserting a separator does not highlight either unchanged word")
	_expect_diff("foo bar","foobar",[_span(3,4)],_no_spans(),
		"deleting a separator does not highlight either unchanged word")
	_expect_diff("a  b","a   b",_no_spans(),[_span(3,4)],
		"inserting whitespace highlights only the inserted character")
	_expect_diff("a   b","a  b",[_span(3,4)],_no_spans(),
		"deleting whitespace does not mark the unchanged side")
	_expect_diff("a  b","a \tb",[_span(2,3)],[_span(2,3)],
		"common whitespace prefix remains unchanged before a tab replacement")
	_expect_diff("hello_world","hello world",[_span(5,6)],[_span(5,6)],
		"token-boundary change highlights only underscore or space")
	_expect_diff("old_value","new_value",[_span(0,9)],[_span(0,9)],
		"word-level identifier replacement includes its entire suffix")


func _test_insertions_and_deletions() -> void:
	_expect_diff("world","hello world",_no_spans(),[_span(0,6)],"insert word at start")
	_expect_diff("a c","a b c",_no_spans(),[_span(2,4)],"insert word in middle")
	_expect_diff("a b","a b c",_no_spans(),[_span(3,5)],"insert word at end")
	_expect_diff("foo foo","foo bar foo",_no_spans(),[_span(4,8)],
		"insert word between repeated words")

	_expect_diff("hello world","world",[_span(0,6)],_no_spans(),"delete word at start")
	_expect_diff("a b c","a c",[_span(2,4)],_no_spans(),"delete word in middle")
	_expect_diff("a b c","a b",[_span(3,5)],_no_spans(),"delete word at end")
	_expect_diff("prefix old suffix","prefix older suffix",_no_spans(),[_span(10,12)],
		"extending a word retains unchanged characters and following word")


func _test_repeated_tokens_and_punctuation() -> void:
	_expect_diff("foo bar foo","foo foo",[_span(4,8)],_no_spans(),
		"delete one occurrence among repeated words")
	_expect_diff("foo foo foo","foo bar foo",[_span(4,7)],[_span(4,7)],
		"replace only the middle repeated word")
	_expect_diff("one two one two","one two one three",[_span(12,15)],[_span(12,17)],
		"repeated phrase has unchanged prefix")

	_expect_diff("call(a,b);","call(a;b);",[_span(6,7)],[_span(6,7)],
		"changed comma becomes semicolon")
	_expect_diff("a,,b","a,,;b",_no_spans(),[_span(3,4)],"insert individual punctuation")
	_expect_diff("a_b","a-b",[_span(1,2)],[_span(1,2)],
		"boundary-aware punctuation change keeps the following word unchanged")
	_expect_diff("x + 1 - y","x - 2 + y",[_span(2,3),_span(4,5),_span(6,7)],
		[_span(2,3),_span(4,5),_span(6,7)],"independent punctuation and digit changes")

	var result: Dictionary = _expect_diff(
		"a b a b","a b x a b",_no_spans(),[_span(4,6)],"insertion in repeated phrase"
	)
	for index in range(5):
		_expect_equal(InlineDiff.changed_spans("a b a b","a b x a b"),result,
			"repeated-token diff is deterministic %d" % index)


func _test_eol_and_original_offsets() -> void:
	_expect_diff("a\r\nb\rc\r","a\nb\nc\n",_no_spans(),_no_spans(),
		"CRLF and lone CR compare as LF")
	_expect_diff("a \r\n\tb","a \n\tb",_no_spans(),_no_spans(),
		"normalization applies within whitespace runs too")
	_expect_diff("one\r\ntwo\rthree","one\nTWO\nthree",[_span(5,8)],[_span(4,7)],
		"lone CR before changed word retains exact source offset")

	var original: String = "\ufeffα\r\nbeta\rγ"
	var modified: String = "\ufeffα\nBETA\nγ"
	_expect_diff(original,modified,[_span(4,8)],[_span(3,7)],
		"mixed EOL normalization never changes returned character offsets")
	_expect_equal(original.substr(4,4),"beta","original CRLF-sensitive span is exactly beta")
	_expect_equal(modified.substr(3,4),"BETA","modified span is exactly BETA")
	_expect_diff("\ufeffα\r\nbeta\rγ","\ufeffα\nbeta\nγ",_no_spans(),_no_spans(),
		"BOM is ordinary content and normalized EOL alone is unchanged")

	_expect_diff("a\r\nb","a\nnew b",_no_spans(),[_span(2,6)],
		"insertion after CRLF uses modified, not normalized, offsets")
	_expect_diff("a\r\n b","a\nb",[_span(3,4)],_no_spans(),
		"only significant whitespace differs when line endings normalize")


func _test_eol_matrix() -> void:
	# Every string of up to two characters over a, space, tab, CR, and LF.
	var pool: PackedStringArray = PackedStringArray(["a", " ", "\t", "\r", "\n"])
	var texts: PackedStringArray = PackedStringArray([""])
	for length in range(1,3):
		var combination_count: int = 1
		for index in range(length):
			combination_count *= pool.size()
		for code in range(combination_count):
			var parts: PackedStringArray = PackedStringArray()
			var value: int = code
			for index in range(length):
				parts.append(pool[value % pool.size()])
				value = int(value / pool.size())
			texts.append("".join(parts))
	for original_index in range(texts.size()):
		for modified_index in range(texts.size()):
			var original: String = texts[original_index]
			var modified: String = texts[modified_index]
			var label: String = "EOL matrix %d -> %d" % [original_index,modified_index]
			var result: Dictionary = InlineDiff.changed_spans(original,modified)
			_verify_result(original,modified,result,label)
			if _test_normalize_eol(original) == _test_normalize_eol(modified):
				_expect_equal(result["original"],_no_spans(),label + ": original EOL equivalence")
				_expect_equal(result["modified"],_no_spans(),label + ": modified EOL equivalence")


func _test_unicode() -> void:
	_expect_diff("βeta α","βeta β",[_span(5,6)],[_span(5,6)],"Greek letters and Greek code-point offsets")
	var cjk_result: Dictionary = _expect_diff(
		"你好世界","你好 天地",[_span(2,4)],[_span(2,5)],
		"CJK retains common prefix and includes inserted separator"
	)
	_expect_equal(InlineDiff.segments("你好 天地",cjk_result["modified"]),[
		{"text": "你好", "changed": false},
		{"text": " 天地", "changed": true},
	],"CJK unchanged prefix remains a lightly tinted run")
	_expect_diff("قيمة ١","قيمة ٢",[_span(5,6)],[_span(5,6)],
		"Unicode letters and Arabic decimal digits are identifier characters")
	_expect_diff("😀 café","😺 café",[_span(0,1)],[_span(0,1)],
		"emoji is one Godot character and following Unicode word is unchanged")
	_expect_diff("😀","😀 世界",_no_spans(),[_span(1,4)],"insert Unicode word after emoji")
	_expect_diff("\ufefffoo","\ufeffbar",[_span(1,4)],[_span(1,4)],
		"BOM remains a separate unchanged symbol")

	_expect_diff("cafe\u0301 noir","café clair",[_span(0,5),_span(6,10)],
		[_span(0,4),_span(5,10)],"Unicode spelling is not normalized for comparison")
	_expect_diff("cafe\u0301 noir","cafe\u0301 noir",_no_spans(),_no_spans(),
		"identical combining sequence is unchanged")
	_expect_diff("a\u00a0b","a\u00a0c",[_span(2,3)],[_span(2,3)],
		"Unicode no-break space is one unchanged whitespace token")
	_expect_diff("a\u2003b","a b",[_span(1,2)],[_span(1,2)],
		"Unicode em space differs from an ordinary space")


func _test_segments() -> void:
	_expect_equal(InlineDiff.segments("unchanged",[]),[
		{"text": "unchanged", "changed": false},
	],"no changed spans produces one unchanged run")
	_expect_equal(InlineDiff.segments("changed",[_span(0,7)]),[
		{"text": "changed", "changed": true},
	],"full changed span produces one changed run")
	_expect_equal(InlineDiff.segments("abcdef",[_span(1,3),_span(3,5)]),[
		{"text": "a", "changed": false},
		{"text": "bcde", "changed": true},
		{"text": "f", "changed": false},
	],"touching changed spans merge")
	_expect_equal(InlineDiff.segments("abcdef",[_span(3,5),_span(1,4)]),[
		{"text": "a", "changed": false},
		{"text": "bcde", "changed": true},
		{"text": "f", "changed": false},
	],"unsorted overlapping spans merge")
	_expect_equal(InlineDiff.segments("abcdef",[_span(4,6),_span(0,1)]),[
		{"text": "a", "changed": true},
		{"text": "bcd", "changed": false},
		{"text": "ef", "changed": true},
	],"disjoint spans sort without merging unchanged gap")
	_expect_equal(InlineDiff.segments("abc",[_span(0,0),_span(1,1),_span(3,3)]),[
		{"text": "abc", "changed": false},
	],"zero-length spans do not create empty changed runs")

	var malformed: Array[Dictionary] = [
		{"start": "1", "end": 2},
		{"start": 1, "end": 2.0},
		{"start": true, "end": 3},
		{"end": 2},
		{"start": 0},
		{"start": 3, "end": 1},
		{"start": -4, "end": 1},
		{"start": 2, "end": 99},
		{"start": 2147483647, "end": 2147483647},
		{"start": 2, "end": 3, "extra": "ignored"},
	]
	var malformed_snapshot: Array[Dictionary] = []
	malformed_snapshot.assign(malformed)
	_expect_equal(InlineDiff.segments("abcdef",malformed),[
		{"text": "a", "changed": true},
		{"text": "b", "changed": false},
		{"text": "cdef", "changed": true},
	],"malformed spans are safe, clamped or ignored, and valid spans merge")
	_expect_equal(malformed,malformed_snapshot,"segments does not mutate supplied spans")
	_expect_equal(InlineDiff.segments("abc",[
		{"start": "bad", "end": null},
		{"start": 2.5, "end": false},
		{},
	]),[{"text": "abc", "changed": false}],"entirely malformed spans preserve text")
	_expect_equal(InlineDiff.segments("",malformed),[],"empty text safely handles malformed spans")

	var result: Dictionary = _expect_diff(
		"prefix old suffix","prefix new suffix",[_span(7,10)],[_span(7,10)],
		"segments integration diff"
	)
	_expect_equal(InlineDiff.segments("prefix old suffix",result["original"]),[
		{"text": "prefix ", "changed": false},
		{"text": "old", "changed": true},
		{"text": " suffix", "changed": false},
	],"inline display keeps prefix and suffix unchanged")


func _test_bounded_fallback() -> void:
	var half_length: int = int(InlineDiff.MAX_TOTAL_CHARACTERS / 2)
	var long_suffix: String = "x".repeat(half_length - 4)
	var original: String = "old " + long_suffix
	var modified: String = "new " + long_suffix
	_expect_equal(original.length() + modified.length(),InlineDiff.MAX_TOTAL_CHARACTERS,
		"character boundary fixture has the exact combined limit")
	_expect_diff(original,modified,[_span(0,3)],[_span(0,3)],
		"exactly maximum combined characters still has an exact word diff")

	var over_original: String = original + "a"
	var over_modified: String = modified + "b"
	_expect_diff(over_original,over_modified,[_span(0,over_original.length())],
		[_span(0,over_modified.length())],"over character cap uses safe whole-string fallback")

	var huge_original: String = "x".repeat(InlineDiff.MAX_TOTAL_CHARACTERS + 1)
	_expect_diff(huge_original,"",[_span(0,huge_original.length())],_no_spans(),
		"large empty-side deletion is exact and has no invented modified span")

	var token_base: String = "a ".repeat(255) + "c"
	var token_modified: String = token_base + " d"
	_expect_equal(token_base.length() + token_modified.length(),1024,
		"token boundary fixture has exactly 511 plus 513 tokens and 1024 characters")
	_expect_diff(token_base,token_modified,_no_spans(),
		[_span(token_base.length(),token_modified.length())],
		"exactly maximum combined tokens permits linear pure insertion")
	var token_over_modified: String = token_modified + " e"
	_expect_diff(token_base,token_over_modified,[_span(0,token_base.length())],
		[_span(0,token_over_modified.length())],"over combined token cap safely falls back")

	# 128 tokens remain after removing the common "tail": 128 * 128 is exactly
	# MAX_LCS_CELLS. Each old/new word is four characters including its space.
	var at_cap_original: String = "old ".repeat(64) + "tail"
	var at_cap_modified: String = "new ".repeat(64) + "tail"
	var expected_original: Array[Dictionary] = []
	var expected_modified: Array[Dictionary] = []
	for index in range(64):
		expected_original.append(_span(index * 4,index * 4 + 3))
		expected_modified.append(_span(index * 4,index * 4 + 3))
	_expect_diff(at_cap_original,at_cap_modified,expected_original,expected_modified,
		"exactly maximum LCS cells retains exact words and unchanged spaces")

	var over_cap_original: String = "old ".repeat(65) + "tail"
	var over_cap_modified: String = "new ".repeat(65) + "tail"
	_expect_diff(over_cap_original,over_cap_modified,
		[_span(0,over_cap_original.length())],[_span(0,over_cap_modified.length())],
		"one over maximum LCS cells safely falls back before table allocation")


func _next_random() -> int:
	_rng_state = (_rng_state * 1664525 + 1013904223) & 0x7fffffff
	return _rng_state


func _random_text() -> String:
	var pool: PackedStringArray = PackedStringArray([
		"a", "b", "alpha", "alpha", "12", "_id", "é", "😀", "cafe\u0301", "你好", "世界",
		",", ";", "()", " ", "  ", "\t", "\n", "\r\n", "\r", "\u00a0", "\u2003"
	])
	var parts: PackedStringArray = PackedStringArray()
	var count: int = _next_random() % 15
	for index in range(count):
		parts.append(pool[_next_random() % pool.size()])
	return "".join(parts)


func _small_token_texts() -> PackedStringArray:
	var texts: PackedStringArray = PackedStringArray([""])
	for length in range(1,4):
		var combination_count: int = 1
		for index in range(length):
			combination_count *= 3
		for code in range(combination_count):
			var tokens: PackedStringArray = PackedStringArray()
			var value: int = code
			for index in range(length):
				match value % 3:
					0:
						tokens.append("a")
					1:
						tokens.append("b")
					2:
						tokens.append(";")
				value = int(value / 3)
			texts.append(" ".join(tokens))
	return texts


func _test_small_token_matrix() -> void:
	# One-character tokens separated by single spaces cannot merge token
	# boundaries. Every pair therefore has an independent maximal token LCS oracle.
	var texts: PackedStringArray = _small_token_texts()
	for original_index in range(texts.size()):
		for modified_index in range(texts.size()):
			var original: String = texts[original_index]
			var modified: String = texts[modified_index]
			var label: String = "token matrix %d -> %d" % [original_index,modified_index]
			var result: Dictionary = InlineDiff.changed_spans(original,modified)
			_verify_result(original,modified,result,label)
			_verify_minimal_alignment(original,modified,result,label)


func _test_randomized_sequences() -> void:
	for case_index in range(512):
		var original: String = _random_text()
		var modified: String = _random_text()
		var label: String = "random sequence %d" % case_index
		var result: Dictionary = InlineDiff.changed_spans(original,modified)
		_verify_result(original,modified,result,label)
		if case_index < 20:
			_expect_equal(InlineDiff.changed_spans(original,modified),result,
				label + ": deterministic")


func _test_character_kind(text: String, index: int) -> int:
	var code: int = text.unicode_at(index)
	if _test_is_whitespace(code):
		return 1
	if (code >= 48 and code <= 57) or (code >= 65 and code <= 90) \
			or (code >= 97 and code <= 122) or code == 95:
		return 2
	if code >= 128:
		var character: String = text.substr(index,1)
		if character.is_valid_unicode_identifier() \
				or ("a" + character).is_valid_unicode_identifier():
			return 2
	return 0


func _test_is_whitespace(code: int) -> bool:
	return (code >= 9 and code <= 13) or code == 32 or code == 0x0085 \
			or code == 0x00A0 or code == 0x1680 \
			or (code >= 0x2000 and code <= 0x200A) \
			or code == 0x2028 or code == 0x2029 or code == 0x202F \
			or code == 0x205F or code == 0x3000


func _test_normalize_eol(text: String) -> String:
	return text.replace("\r\n","\n").replace("\r","\n")


func _tokens_for_test(text: String) -> Array[Dictionary]:
	var tokens: Array[Dictionary] = []
	var index: int = 0
	while index < text.length():
		var start: int = index
		var kind: int = _test_character_kind(text,index)
		index += 1
		if kind != 0:
			while index < text.length() and _test_character_kind(text,index) == kind:
				index += 1
		var token_text: String = text.substr(start,index - start)
		tokens.append({
			"text": token_text,
			"key": _test_normalize_eol(token_text) if kind == 1 else token_text,
			"start": start,
			"end": index,
		})
	return tokens


func _token_keys_for_test(tokens: Array[Dictionary]) -> PackedStringArray:
	var keys: PackedStringArray = PackedStringArray()
	for token in tokens:
		keys.append(token["key"])
	return keys


func _next_test_character(text: String, index: int) -> Dictionary:
	var code: int = text.unicode_at(index)
	var end: int = index + 1
	if code == 13 and index + 1 < text.length() and text.unicode_at(index + 1) == 10:
		code = 10
		end = index + 2
	elif code == 13:
		code = 10
	return {"code": code, "end": end}


func _verify_edit_reconstruction(
	original: String,
	modified: String,
	result: Dictionary,
	label: String
) -> void:
	# Walk both exact strings and replace only the returned ranges. Unlike a
	# token-boundary-only oracle, this also handles boundary-aware character
	# trimming, insertions without an original span, and EOL normalization.
	var original_spans: Array[Dictionary] = result["original"]
	var modified_spans: Array[Dictionary] = result["modified"]
	var original_index: int = 0
	var modified_index: int = 0
	var original_position: int = 0
	var modified_position: int = 0
	var rebuilt: String = ""
	while original_position < original.length() or modified_position < modified.length():
		while original_index < original_spans.size():
			var span: Dictionary = original_spans[original_index]
			var end: int = span["end"]
			if end <= original_position:
				original_index += 1
			else:
				break
		while modified_index < modified_spans.size():
			var span: Dictionary = modified_spans[modified_index]
			var end: int = span["end"]
			if end <= modified_position:
				modified_index += 1
			else:
				break

		var original_changed: bool = false
		var modified_changed: bool = false
		var original_span: Dictionary = {}
		var modified_span: Dictionary = {}
		if original_index < original_spans.size():
			original_span = original_spans[original_index]
			var original_start: int = original_span["start"]
			var original_end: int = original_span["end"]
			original_changed = original_position >= original_start and original_position < original_end
		if modified_index < modified_spans.size():
			modified_span = modified_spans[modified_index]
			var modified_start: int = modified_span["start"]
			var modified_end: int = modified_span["end"]
			modified_changed = modified_position >= modified_start and modified_position < modified_end

		if original_changed or modified_changed:
			if original_changed:
				_expect_equal(original_position,original_span["start"],
					label + ": original changed range starts at edit boundary")
				original_position = original_span["end"]
				original_index += 1
			if modified_changed:
				_expect_equal(modified_position,modified_span["start"],
					label + ": modified changed range starts at edit boundary")
				var modified_end: int = modified_span["end"]
				rebuilt += modified.substr(modified_position,modified_end - modified_position)
				modified_position = modified_end
				modified_index += 1
			continue

		if original_position >= original.length() or modified_position >= modified.length():
			_expect(false,label + ": no unmatched unchanged text at an end boundary")
			return
		var original_unit: Dictionary = _next_test_character(original,original_position)
		var modified_unit: Dictionary = _next_test_character(modified,modified_position)
		_expect_equal(original_unit["code"],modified_unit["code"],
			label + ": unchanged character alignment")
		var original_end: int = original_unit["end"]
		var modified_end: int = modified_unit["end"]
		rebuilt += modified.substr(modified_position,modified_end - modified_position)
		original_position = original_end
		modified_position = modified_end

	_expect_equal(original_index,original_spans.size(),label + ": every original span consumed")
	_expect_equal(modified_index,modified_spans.size(),label + ": every modified span consumed")
	_expect_equal(rebuilt,modified,label + ": changed ranges reconstruct modified exactly")


func _token_alignment_for_test(tokens: Array[Dictionary], spans: Array[Dictionary]) -> Dictionary:
	var keys: PackedStringArray = PackedStringArray()
	var aligned: bool = true
	for token in tokens:
		var token_start: int = token["start"]
		var token_end: int = token["end"]
		var fully_changed: bool = false
		var partially_changed: bool = false
		for span in spans:
			var span_start: int = span["start"]
			var span_end: int = span["end"]
			if token_start < span_end and token_end > span_start:
				if token_start >= span_start and token_end <= span_end:
					fully_changed = true
				else:
					partially_changed = true
					aligned = false
		if not fully_changed and not partially_changed:
			keys.append(token["key"])
	return {"aligned": aligned, "keys": keys}


func _lcs_length_for_test(left: PackedStringArray, right: PackedStringArray) -> int:
	if left.is_empty() or right.is_empty():
		return 0
	var stride: int = right.size() + 1
	var table: PackedInt32Array = PackedInt32Array()
	table.resize((left.size() + 1) * stride)
	for left_index in range(left.size() - 1,-1,-1):
		for right_index in range(right.size() - 1,-1,-1):
			var index: int = left_index * stride + right_index
			if left[left_index] == right[right_index]:
				table[index] = table[(left_index + 1) * stride + right_index + 1] + 1
			else:
				table[index] = maxi(
					table[(left_index + 1) * stride + right_index],
					table[left_index * stride + right_index + 1]
				)
	return table[0]


func _verify_minimal_alignment(
	original: String,
	modified: String,
	result: Dictionary,
	label: String
) -> void:
	# Used by the separated one-character token matrix, where an independent
	# LCS proves the unchanged token sequence is maximal. General Unicode/EOL
	# randomized cases use the exact edit reconstruction above instead.
	var original_tokens: Array[Dictionary] = _tokens_for_test(original)
	var modified_tokens: Array[Dictionary] = _tokens_for_test(modified)
	var original_spans: Array[Dictionary] = result["original"]
	var modified_spans: Array[Dictionary] = result["modified"]
	var original_alignment: Dictionary = _token_alignment_for_test(original_tokens,original_spans)
	var modified_alignment: Dictionary = _token_alignment_for_test(modified_tokens,modified_spans)
	var aligned: bool = original_alignment["aligned"] and modified_alignment["aligned"]
	if not _expect(aligned,label + ": changed ranges preserve matrix token boundaries"):
		return
	var original_unchanged: PackedStringArray = original_alignment["keys"]
	var modified_unchanged: PackedStringArray = modified_alignment["keys"]
	_expect_equal(original_unchanged,modified_unchanged,label + ": unchanged tokens align exactly")
	var original_keys: PackedStringArray = _token_keys_for_test(original_tokens)
	var modified_keys: PackedStringArray = _token_keys_for_test(modified_tokens)
	var lcs_length: int = _lcs_length_for_test(original_keys,modified_keys)
	_expect_equal(original_unchanged.size(),lcs_length,label + ": maximal unchanged token sequence")
	_expect_equal(modified_unchanged.size(),lcs_length,label + ": both sides share maximal alignment")
