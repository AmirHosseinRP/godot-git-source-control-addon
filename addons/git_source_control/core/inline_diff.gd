@tool
extends RefCounted

## Pure GDScript inline word-level diff helpers. This script deliberately has no
## class_name, no EditorInterface dependency, and can be used through a preload.
##
## changed_spans() returns exactly {"original": Array[Dictionary],
## "modified": Array[Dictionary]}. Each ordered, nonempty, nonoverlapping span
## has integer "start" and "end" fields. Offsets are Godot String character
## (Unicode code-point) offsets into the exact supplied string; end is exclusive.
## Empty and identical inputs (including EOL-equivalent inputs) have no spans.
## A pure insertion has no original span and a pure deletion has no modified
## span; a zero-length insertion boundary is never invented.
##
## Words/identifiers, whitespace runs, and individual punctuation/symbols are
## separate tokens. Identifier detection uses Godot's Unicode identifier rules,
## including Unicode digits and combining marks. Case and Unicode normalization
## are not ignored. Only CRLF and lone CR are treated as LF for comparison:
## returned text and offsets always retain the supplied, unnormalized strings.
## Contiguous changed tokens are coalesced, so an inserted or deleted word can
## include its adjoining separator whitespace. Whitespace is otherwise significant.
##
## Common prefixes and suffixes are trimmed first at token boundaries, then at
## character boundaries when token boundaries differ. Thus `foobar` <-> `foo bar`
## highlights only the separator, while `old_value` -> `new_value` remains a
## whole-identifier replacement. Trimming always preserves the original offsets.
## Remaining tokens use a deterministic LCS, preferring deletion when insertion/
## deletion LCS ties have equal remaining length. Work is bounded by the public
## constants below. Above a limit, unequal input safely marks each nonempty side
## in full instead of allocating an unbounded table. This fallback is conservative,
## not minimal; no truncation metadata or zero-length span is added to the result.

## Combined original + modified character limit before unequal input is tokenized.
## Equal and EOL-equivalent inputs bypass this limit with a linear comparison.
const MAX_TOTAL_CHARACTERS: int = 16384

## Combined original + modified token limit, including unchanged prefixes/suffixes.
const MAX_TOTAL_TOKENS: int = 1024

## Maximum (original middle tokens * modified middle tokens) LCS table size after
## common prefix/suffix trimming. Pure insertions and deletions do not build a table.
const MAX_LCS_CELLS: int = 16384

enum CharacterKind { SYMBOL, WHITESPACE, WORD }


## Return changed token ranges in the exact original and modified strings.
static func changed_spans(original: String, modified: String) -> Dictionary:
	if _equal_ignoring_eol(original, modified):
		return _empty_result()

	# Empty sides are exact and do not need tokenization or an LCS table.
	if original.is_empty() or modified.is_empty():
		return _whole_string_result(original,modified)

	if original.length() + modified.length() > MAX_TOTAL_CHARACTERS:
		return _whole_string_result(original,modified)

	var original_tokens: Dictionary = _tokenize(original)
	var modified_tokens: Dictionary = _tokenize(modified)
	var original_keys: PackedStringArray = original_tokens["keys"]
	var modified_keys: PackedStringArray = modified_tokens["keys"]
	if _same_keys(original_keys,modified_keys):
		return _empty_result()

	if original_keys.size() + modified_keys.size() > MAX_TOTAL_TOKENS:
		return _whole_string_result(original,modified)

	var bounds: Dictionary = _refine_middle_bounds(
		original,modified,original_tokens,modified_tokens
	)
	var valid_bounds: bool = bounds["ok"]
	if not valid_bounds:
		return _whole_string_result(original,modified)
	var original_start: int = bounds["original_start"]
	var original_end: int = bounds["original_end"]
	var modified_start: int = bounds["modified_start"]
	var modified_end: int = bounds["modified_end"]

	# An empty trimmed side is an exact insertion/deletion at this boundary.
	# It never creates a zero-length span in the side that has no text.
	if original_start == original_end or modified_start == modified_end:
		var original_spans: Array[Dictionary] = _raw_range_span(original_start,original_end)
		var modified_spans: Array[Dictionary] = _raw_range_span(modified_start,modified_end)
		return {"original": original_spans, "modified": modified_spans}

	var original_middle: String = original.substr(original_start,original_end - original_start)
	var modified_middle: String = modified.substr(modified_start,modified_end - modified_start)
	var original_middle_tokens: Dictionary = _tokenize(original_middle,original_start)
	var modified_middle_tokens: Dictionary = _tokenize(modified_middle,modified_start)
	var result: Dictionary = _result_for_tokens(original_middle_tokens,modified_middle_tokens)
	var valid_result: bool = result["ok"]
	if not valid_result:
		return _whole_string_result(original,modified)
	return result["result"]


## Split text into contiguous {"text": String, "changed": bool} runs. Concatenating
## their text fields reconstructs text exactly. Adjacent changed spans are merged,
## and no adjacent returned runs have the same changed flag. Empty text returns [].
##
## Input spans are not mutated. Entries with missing or non-integer endpoints are
## ignored. Integer endpoints are clamped to [0, text.length()]; reversed and
## empty ranges are ignored. Unsorted, overlapping, and touching valid ranges are
## accepted and coalesced. Invalid input never prevents exact text reconstruction.
static func segments(text: String, spans: Array[Dictionary]) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if text.is_empty():
		return result

	var text_length: int = text.length()
	var valid_spans: Array[Dictionary] = []
	for span in spans:
		if not span.has("start") or not span.has("end"):
			continue
		var start_value: Variant = span["start"]
		var end_value: Variant = span["end"]
		if typeof(start_value) != TYPE_INT or typeof(end_value) != TYPE_INT:
			continue
		var start: int = start_value
		var end: int = end_value
		if start >= end:
			continue
		start = clampi(start,0,text_length)
		end = clampi(end,0,text_length)
		if start >= end:
			continue
		valid_spans.append({"start": start, "end": end})

	valid_spans.sort_custom(_span_less)
	var merged_spans: Array[Dictionary] = []
	for span in valid_spans:
		var start: int = span["start"]
		var end: int = span["end"]
		if not merged_spans.is_empty():
			var last: Dictionary = merged_spans[merged_spans.size() - 1]
			var last_end: int = last["end"]
			if start <= last_end:
				last["end"] = maxi(last_end,end)
				continue
		merged_spans.append({"start": start, "end": end})

	var cursor: int = 0
	for span in merged_spans:
		var start: int = span["start"]
		var end: int = span["end"]
		if start > cursor:
			result.append({"text": text.substr(cursor,start - cursor), "changed": false})
		result.append({"text": text.substr(start,end - start), "changed": true})
		cursor = end
	if cursor < text_length:
		result.append({"text": text.substr(cursor), "changed": false})
	return result


static func _empty_result() -> Dictionary:
	var original_spans: Array[Dictionary] = []
	var modified_spans: Array[Dictionary] = []
	return {"original": original_spans, "modified": modified_spans}


static func _whole_string_result(original: String, modified: String) -> Dictionary:
	return {
		"original": _whole_string_spans(original),
		"modified": _whole_string_spans(modified),
	}


static func _whole_string_spans(text: String) -> Array[Dictionary]:
	var spans: Array[Dictionary] = []
	if not text.is_empty():
		spans.append({"start": 0, "end": text.length()})
	return spans


static func _equal_ignoring_eol(original: String, modified: String) -> bool:
	if original == modified:
		return true

	# Compare characters without allocating normalized copies or changing indices.
	# A CRLF consumes two source characters but compares as one normalized LF.
	var original_index: int = 0
	var modified_index: int = 0
	var original_length: int = original.length()
	var modified_length: int = modified.length()
	while original_index < original_length and modified_index < modified_length:
		var original_code: int = original.unicode_at(original_index)
		var modified_code: int = modified.unicode_at(modified_index)
		if _is_eol(original_code) and _is_eol(modified_code):
			original_index += 2 if original_code == 13 \
					and original_index + 1 < original_length \
					and original.unicode_at(original_index + 1) == 10 else 1
			modified_index += 2 if modified_code == 13 \
					and modified_index + 1 < modified_length \
					and modified.unicode_at(modified_index + 1) == 10 else 1
		elif original_code != modified_code:
			return false
		else:
			original_index += 1
			modified_index += 1
	return original_index == original_length and modified_index == modified_length


static func _is_eol(code: int) -> bool:
	return code == 10 or code == 13


static func _normalize_eol(text: String) -> String:
	# CRLF must be replaced first so that it becomes one LF, not two.
	return text.replace("\r\n", "\n").replace("\r", "\n")


static func _tokenize(text: String, base_offset: int = 0) -> Dictionary:
	var keys: PackedStringArray = PackedStringArray()
	var starts: PackedInt32Array = PackedInt32Array()
	var ends: PackedInt32Array = PackedInt32Array()
	var index: int = 0
	var text_length: int = text.length()
	while index < text_length:
		var start: int = index
		var kind: int = _character_kind(text,index)
		index += 1
		if kind != CharacterKind.SYMBOL:
			while index < text_length and _character_kind(text,index) == kind:
				index += 1
		var token: String = text.substr(start,index - start)
		# Only whitespace comparison keys normalize EOL. starts/ends and token text
		# continue to describe characters in the exact supplied input string.
		keys.append(_normalize_eol(token) if kind == CharacterKind.WHITESPACE else token)
		starts.append(start + base_offset)
		ends.append(index + base_offset)
	return {"keys": keys, "starts": starts, "ends": ends}


static func _character_kind(text: String, index: int) -> int:
	var code: int = text.unicode_at(index)
	if _is_whitespace(code):
		return CharacterKind.WHITESPACE
	if _is_word_character(text.substr(index,1),code):
		return CharacterKind.WORD
	return CharacterKind.SYMBOL


static func _is_word_character(character: String, code: int) -> bool:
	if (code >= 48 and code <= 57) or (code >= 65 and code <= 90) \
			or (code >= 97 and code <= 122) or code == 95:
		return true
	if code < 128:
		return false
	# Unicode digits and combining marks may be identifier continuations even
	# when they cannot start a valid identifier on their own. A fixed ASCII
	# letter prefix asks Godot to apply its own Unicode continuation rules.
	return character.is_valid_unicode_identifier() \
			or ("a" + character).is_valid_unicode_identifier()


static func _is_whitespace(code: int) -> bool:
	# The Unicode White_Space set, rather than ASCII spaces alone. C1 controls
	# other than NEL, and the BOM, remain individual symbols.
	return (code >= 9 and code <= 13) or code == 32 or code == 0x0085 \
			or code == 0x00A0 or code == 0x1680 \
			or (code >= 0x2000 and code <= 0x200A) \
			or code == 0x2028 or code == 0x2029 or code == 0x202F \
			or code == 0x205F or code == 0x3000


static func _same_keys(left: PackedStringArray, right: PackedStringArray) -> bool:
	if left.size() != right.size():
		return false
	for index in range(left.size()):
		if left[index] != right[index]:
			return false
	return true


static func _common_prefix(left: PackedStringArray, right: PackedStringArray) -> int:
	var count: int = 0
	var limit: int = mini(left.size(),right.size())
	while count < limit and left[count] == right[count]:
		count += 1
	return count


static func _common_suffix(
	left: PackedStringArray,
	right: PackedStringArray,
	prefix_count: int
) -> int:
	var count: int = 0
	var left_index: int = left.size() - 1
	var right_index: int = right.size() - 1
	while left_index >= prefix_count and right_index >= prefix_count \
			and left[left_index] == right[right_index]:
		count += 1
		left_index -= 1
		right_index -= 1
	return count


static func _raw_range_span(start: int, end: int) -> Array[Dictionary]:
	var spans: Array[Dictionary] = []
	if start < end:
		spans.append({"start": start, "end": end})
	return spans


static func _result_for_tokens(original_tokens: Dictionary, modified_tokens: Dictionary) -> Dictionary:
	var original_keys: PackedStringArray = original_tokens["keys"]
	var modified_keys: PackedStringArray = modified_tokens["keys"]
	if _same_keys(original_keys,modified_keys):
		return {"ok": false}
	var prefix_count: int = _common_prefix(original_keys,modified_keys)
	var suffix_count: int = _common_suffix(original_keys,modified_keys,prefix_count)
	var original_middle_end: int = original_keys.size() - suffix_count
	var modified_middle_end: int = modified_keys.size() - suffix_count
	var original_changed: PackedByteArray = PackedByteArray()
	var modified_changed: PackedByteArray = PackedByteArray()

	if prefix_count == original_middle_end or prefix_count == modified_middle_end:
		original_changed = _flags_with_middle_changed(
			original_keys.size(),prefix_count,original_middle_end
		)
		modified_changed = _flags_with_middle_changed(
			modified_keys.size(),prefix_count,modified_middle_end
		)
	else:
		var original_middle_count: int = original_middle_end - prefix_count
		var modified_middle_count: int = modified_middle_end - prefix_count
		if original_middle_count * modified_middle_count > MAX_LCS_CELLS:
			return {"ok": false}
		var alignment: Dictionary = _align_middle(
			original_keys,modified_keys,
			prefix_count,original_middle_end,prefix_count,modified_middle_end
		)
		var valid: bool = alignment["ok"]
		if not valid:
			return {"ok": false}
		original_changed = alignment["original_changed"]
		modified_changed = alignment["modified_changed"]

	if original_changed.size() != original_keys.size() \
			or modified_changed.size() != modified_keys.size():
		return {"ok": false}
	var original_spans: Array[Dictionary] = _spans_from_flags(original_tokens,original_changed)
	var modified_spans: Array[Dictionary] = _spans_from_flags(modified_tokens,modified_changed)
	return {"ok": true, "result": {"original": original_spans, "modified": modified_spans}}


static func _refine_middle_bounds(
	original: String,
	modified: String,
	original_tokens: Dictionary,
	modified_tokens: Dictionary
) -> Dictionary:
	var original_keys: PackedStringArray = original_tokens["keys"]
	var modified_keys: PackedStringArray = modified_tokens["keys"]
	var token_prefix: int = _common_prefix(original_keys,modified_keys)
	var token_suffix: int = _common_suffix(original_keys,modified_keys,token_prefix)
	var original_start: int = 0
	var modified_start: int = 0
	var original_end: int = original.length()
	var modified_end: int = modified.length()
	if token_prefix > 0:
		var last_prefix_index: int = token_prefix - 1
		var original_ends: PackedInt32Array = original_tokens["ends"]
		var modified_ends: PackedInt32Array = modified_tokens["ends"]
		original_start = original_ends[last_prefix_index]
		modified_start = modified_ends[last_prefix_index]
	if token_suffix > 0:
		var original_suffix_index: int = original_keys.size() - token_suffix
		var modified_suffix_index: int = modified_keys.size() - token_suffix
		var original_starts: PackedInt32Array = original_tokens["starts"]
		var modified_starts: PackedInt32Array = modified_tokens["starts"]
		original_end = original_starts[original_suffix_index]
		modified_end = modified_starts[modified_suffix_index]

	if original_start > original_end or modified_start > modified_end:
		return {"ok": false}
	var original_prefix: int = original_start
	var modified_prefix: int = modified_start
	var original_suffix: int = original_end
	var modified_suffix: int = modified_end

	# EOL-aware common character prefix, without crossing the other suffix bound.
	while original_prefix < original_suffix and modified_prefix < modified_suffix:
		var original_unit: Dictionary = _next_character(original,original_prefix)
		var modified_unit: Dictionary = _next_character(modified,modified_prefix)
		var original_code: int = original_unit["code"]
		var modified_code: int = modified_unit["code"]
		if original_code != modified_code:
			break
		original_prefix = original_unit["end"]
		modified_prefix = modified_unit["end"]

	# A CRLF is one comparison unit, even when the other side has an LF.
	while original_suffix > original_prefix and modified_suffix > modified_prefix:
		var original_unit: Dictionary = _previous_character(original,original_suffix)
		var modified_unit: Dictionary = _previous_character(modified,modified_suffix)
		var original_previous_start: int = original_unit["start"]
		var modified_previous_start: int = modified_unit["start"]
		if original_previous_start < original_prefix or modified_previous_start < modified_prefix:
			break
		var original_code: int = original_unit["code"]
		var modified_code: int = modified_unit["code"]
		if original_code != modified_code:
			break
		original_suffix = original_previous_start
		modified_suffix = modified_previous_start

	# Do not split a word on both sides. If the boundaries match, undo character
	# trimming across that whole token. If they differ (e.g. a new separator),
	# retain the common character prefix/suffix instead.
	var original_prefix_kind: int = _inside_token(
		original,original_prefix,original_start,original_end
	)
	var modified_prefix_kind: int = _inside_token(
		modified,modified_prefix,modified_start,modified_end
	)
	if original_prefix_kind >= 0 and original_prefix_kind == modified_prefix_kind:
		original_prefix = _token_start(original,original_prefix,original_start)
		modified_prefix = _token_start(modified,modified_prefix,modified_start)

	var original_suffix_kind: int = _inside_token(
		original,original_suffix,original_start,original_end
	)
	var modified_suffix_kind: int = _inside_token(
		modified,modified_suffix,modified_start,modified_end
	)
	if original_suffix_kind >= 0 and original_suffix_kind == modified_suffix_kind:
		original_suffix = _token_end(original,original_suffix,original_end)
		modified_suffix = _token_end(modified,modified_suffix,modified_end)

	if original_prefix > original_suffix or modified_prefix > modified_suffix:
		return {"ok": false}
	if original_prefix == original_suffix and modified_prefix == modified_suffix:
		# Equal normalized input was handled above; reaching here means an
		# internal consistency failure, for which the caller has a safe fallback.
		return {"ok": false}
	return {
		"ok": true,
		"original_start": original_prefix,
		"original_end": original_suffix,
		"modified_start": modified_prefix,
		"modified_end": modified_suffix,
	}


static func _next_character(text: String, index: int) -> Dictionary:
	var code: int = text.unicode_at(index)
	var end: int = index + 1
	if code == 13 and index + 1 < text.length() and text.unicode_at(index + 1) == 10:
		code = 10
		end = index + 2
	elif code == 13:
		code = 10
	return {"code": code, "end": end}


static func _previous_character(text: String, end: int) -> Dictionary:
	var index: int = end - 1
	var code: int = text.unicode_at(index)
	if code == 10 and index > 0 and text.unicode_at(index - 1) == 13:
		return {"code": 10, "start": index - 1}
	if code == 13:
		code = 10
	return {"code": code, "start": index}


static func _inside_token(text: String, cut: int, range_start: int, range_end: int) -> int:
	if cut <= range_start or cut >= range_end:
		return -1
	var left_kind: int = _character_kind(text,cut - 1)
	var right_kind: int = _character_kind(text,cut)
	# Whitespace runs are diff tokens, but character trimming can isolate only
	# inserted/deleted whitespace. Only identifiers require whole-token expansion.
	if left_kind == right_kind and right_kind == CharacterKind.WORD:
		return right_kind
	return -1


static func _token_start(text: String, cut: int, range_start: int) -> int:
	var kind: int = _character_kind(text,cut)
	var index: int = cut
	while index > range_start and _character_kind(text,index - 1) == kind:
		index -= 1
	return index


static func _token_end(text: String, cut: int, range_end: int) -> int:
	var kind: int = _character_kind(text,cut)
	var index: int = cut
	while index < range_end and _character_kind(text,index) == kind:
		index += 1
	return index


static func _flags_with_middle_changed(
	token_count: int,
	middle_start: int,
	middle_end: int
) -> PackedByteArray:
	var flags: PackedByteArray = PackedByteArray()
	flags.resize(token_count)
	flags.fill(0)
	for index in range(middle_start,middle_end):
		flags[index] = 1
	return flags


static func _align_middle(
	original_keys: PackedStringArray,
	modified_keys: PackedStringArray,
	original_start: int,
	original_end: int,
	modified_start: int,
	modified_end: int
) -> Dictionary:
	var left: PackedStringArray = original_keys.slice(original_start,original_end)
	var right: PackedStringArray = modified_keys.slice(modified_start,modified_end)
	var table: PackedInt32Array = _lcs_table(left,right)
	if table.is_empty():
		return {"ok": false}

	var original_changed: PackedByteArray = _flags_with_middle_changed(
		original_keys.size(),original_start,original_end
	)
	var modified_changed: PackedByteArray = _flags_with_middle_changed(
		modified_keys.size(),modified_start,modified_end
	)
	var stride: int = right.size() + 1
	var left_index: int = 0
	var right_index: int = 0
	while left_index < left.size() and right_index < right.size():
		if left[left_index] == right[right_index]:
			original_changed[original_start + left_index] = 0
			modified_changed[modified_start + right_index] = 0
			left_index += 1
			right_index += 1
		elif table[(left_index + 1) * stride + right_index] \
				>= table[left_index * stride + right_index + 1]:
			left_index += 1
		else:
			right_index += 1
	return {
		"ok": true,
		"original_changed": original_changed,
		"modified_changed": modified_changed,
	}


static func _lcs_table(left: PackedStringArray, right: PackedStringArray) -> PackedInt32Array:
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
	return table


static func _spans_from_flags(
	tokens: Dictionary,
	changed: PackedByteArray
) -> Array[Dictionary]:
	var spans: Array[Dictionary] = []
	var starts: PackedInt32Array = tokens["starts"]
	var ends: PackedInt32Array = tokens["ends"]
	var index: int = 0
	while index < changed.size():
		if changed[index] == 0:
			index += 1
			continue
		var start: int = starts[index]
		var end: int = ends[index]
		index += 1
		while index < changed.size() and changed[index] != 0:
			end = ends[index]
			index += 1
		spans.append({"start": start, "end": end})
	return spans


static func _span_less(left: Dictionary, right: Dictionary) -> bool:
	var left_start: int = left["start"]
	var right_start: int = right["start"]
	if left_start != right_start:
		return left_start < right_start
	var left_end: int = left["end"]
	var right_end: int = right["end"]
	return left_end < right_end
