extends SceneTree
## Pure-logic tests for the inline-blame helpers. No Git process is started.

const GitBlame = preload("res://addons/git_source_control/core/git_blame.gd")

var _assertions: int = 0
var _failures: int = 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	_test_parse_empty_and_single_line()
	_test_parse_repeated_commits_and_groups()
	_test_parse_uncommitted_lines()
	_test_parse_unicode_summary_and_crlf()
	_test_parse_malformed_input()
	_test_reconstruct_text()
	_test_contributor_name_fallbacks()
	_test_relative_time_buckets()
	_test_relative_time_edges()
	_test_format_inline()
	_test_is_uncommitted()
	_finish()


func _finish() -> void:
	var exit_code: int = 0 if _failures == 0 else 1
	print("git_blame_test: %d passed, %d failed, %d assertions" % [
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


func _expect_contains(actual: String, expected: String, label: String) -> bool:
	return _expect(actual.contains(expected), label + " (expected substring '%s' in '%s')" % [
		expected, actual
	])


const _SHA_A: String = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const _SHA_B: String = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
const _SHA_ZERO: String = "0000000000000000000000000000000000000000"


func _record(sha: String, original_line: int, final_line: int, content: String) -> String:
	return "%s %d %d\n" % [sha, original_line, final_line] + "\t" + content + "\n"


func _metadata(sha: String, author: String, mail: String, unix_time: int, summary: String, original_line: int = 1, final_line: int = 1) -> String:
	return "%s %d %d\nauthor %s\nauthor-mail %s\nauthor-time %d\nauthor-tz +0000\ncommitter %s\ncommitter-mail %s\ncommitter-time %d\ncommitter-tz +0000\nsummary %s\nfilename sample.gd\n" % [
		sha, original_line, final_line, author, mail, unix_time, author, mail, unix_time, summary
	]


func _test_parse_empty_and_single_line() -> void:
	var empty: Dictionary = GitBlame.parse_porcelain("")
	_expect_equal(empty.get("error"), "", "empty blame output is not an error")
	_expect_equal((empty.get("lines", []) as Array).size(), 0, "empty blame output has no lines")

	var single: String = _metadata(_SHA_A, "a.rezapanah", "<a.rezapanah@example.com>", 1700000000, "initial commit") \
			+ "\textends RefCounted\n"
	var parsed: Dictionary = GitBlame.parse_porcelain(single)
	_expect_equal(parsed.get("error"), "", "single-line blame parses without error")
	var lines: Array = parsed.get("lines", [])
	if not _expect_equal(lines.size(), 1, "single-line blame yields exactly one line"):
		return
	var line: Dictionary = lines[0]
	_expect_equal(int(line.get("line", 0)), 1, "single-line blame keeps the 1-based line number")
	_expect_equal(str(line.get("commit", "")), _SHA_A, "single-line blame keeps the full commit sha")
	_expect_equal(str(line.get("author", "")), "a.rezapanah", "single-line blame keeps the author name")
	_expect_equal(str(line.get("author_mail", "")), "<a.rezapanah@example.com>", "single-line blame keeps the author e-mail")
	_expect_equal(int(line.get("author_time", 0)), 1700000000, "single-line blame keeps the author timestamp")
	_expect_equal(str(line.get("summary", "")), "initial commit", "single-line blame keeps the commit summary")
	_expect_equal(bool(line.get("uncommitted", true)), false, "a committed line is not marked uncommitted")
	_expect_equal(bool(line.get("boundary", true)), false, "an ordinary line is not a boundary commit")


func _test_parse_repeated_commits_and_groups() -> void:
	var data: String = _metadata(_SHA_A, "Ann", "<ann@example.com>", 1700000000, "first commit") \
			+ "\tline one\n" \
			+ _record(_SHA_A, 2, 2, "line two") \
			+ _metadata(_SHA_B, "Bob", "<bob@example.com>", 1700100000, "second commit", 3, 3) \
			+ "\tline three\n"
	var parsed: Dictionary = GitBlame.parse_porcelain(data)
	_expect_equal(parsed.get("error"), "", "repeated-commit blame parses without error")
	var lines: Array = parsed.get("lines", [])
	if not _expect_equal(lines.size(), 3, "three blamed lines are parsed"):
		return
	_expect_equal(str(lines[0].get("author", "")), "Ann", "first line uses the first commit's author")
	_expect_equal(str(lines[1].get("author", "")), "Ann", "the repeated commit reuses its cached author")
	_expect_equal(str(lines[1].get("summary", "")), "first commit", "the repeated commit reuses its cached summary")
	_expect_equal(str(lines[2].get("author", "")), "Bob", "the second commit supplies its own author")
	_expect_equal(str(lines[2].get("summary", "")), "second commit", "the second commit supplies its own summary")
	_expect_equal(int(lines[2].get("line", 0)), 3, "the third line keeps its final line number")

	# A grouped record ("<sha> <orig> <final> <count>") still yields one line per
	# echoed source line and keeps increasing final line numbers.
	var grouped: String = _metadata(_SHA_A, "Ann", "<ann@example.com>", 1700000000, "grouped") \
			+ "\tone\n" \
			+ _record(_SHA_A, 2, 2, "two") \
			+ _record(_SHA_A, 3, 3, "three")
	var grouped_lines: Array = GitBlame.parse_porcelain(grouped).get("lines", [])
	_expect_equal(grouped_lines.size(), 3, "grouped records produce one entry per source line")
	_expect_equal(int(grouped_lines[2].get("line", 0)), 3, "grouped records keep their own final line numbers")


func _test_parse_uncommitted_lines() -> void:
	var data: String = _metadata(_SHA_A, "Ann", "<ann@example.com>", 1700000000, "initial commit") \
			+ "\tcommitted line\n" \
			+ _metadata(_SHA_ZERO, "Not Committed Yet", "<not.committed.yet>", 0, "Version of sample.gd from sample.gd") \
			+ "\tlocally edited line\n"
	var parsed: Dictionary = GitBlame.parse_porcelain(data)
	_expect_equal(parsed.get("error"), "", "uncommitted blame parses without error")
	var lines: Array = parsed.get("lines", [])
	if not _expect_equal(lines.size(), 2, "committed and uncommitted lines are both parsed"):
		return
	_expect_equal(bool(lines[0].get("uncommitted", true)), false, "the committed line is not uncommitted")
	_expect_equal(bool(lines[1].get("uncommitted", false)), true, "the all-zero sha marks an uncommitted line")
	_expect_equal(str(lines[1].get("summary", "")), "Uncommitted changes", "an uncommitted line gets a readable summary")
	_expect_equal(int(lines[1].get("author_time", 1)), 0, "an uncommitted line has no invented timestamp")
	_expect(GitBlame.is_uncommitted(lines[1]), "is_uncommitted() recognises the uncommitted entry")
	_expect(not GitBlame.is_uncommitted(lines[0]), "is_uncommitted() rejects a committed entry")
	_expect(not GitBlame.is_uncommitted({}), "is_uncommitted() treats an empty dictionary as not uncommitted without crashing")


func _test_parse_unicode_summary_and_crlf() -> void:
	var data: String = _metadata(_SHA_A, "علی رضاپناه", "<ali@example.com>", 1700000000, "اصلاح اولیه") \
			+ "\tمحتوای فارسی\n"
	var parsed: Dictionary = GitBlame.parse_porcelain(data)
	_expect_equal(parsed.get("error"), "", "Unicode blame output parses without error")
	var lines: Array = parsed.get("lines", [])
	if not _expect_equal(lines.size(), 1, "Unicode blame output yields one line"):
		return
	_expect_equal(str(lines[0].get("author", "")), "علی رضاپناه", "Unicode author names survive blame parsing")
	_expect_equal(str(lines[0].get("summary", "")), "اصلاح اولیه", "Unicode commit summaries survive blame parsing")

	var crlf: String = _metadata(_SHA_A, "Ann", "<ann@example.com>", 1700000000, "crlf") + "\tline\r\n"
	var crlf_parsed: Dictionary = GitBlame.parse_porcelain(crlf)
	_expect_equal(crlf_parsed.get("error"), "", "CRLF blame output parses without error")
	_expect_equal((crlf_parsed.get("lines", []) as Array).size(), 1, "CRLF blame output still yields one line")


func _test_parse_malformed_input() -> void:
	var bad_sha: Dictionary = GitBlame.parse_porcelain("notasha 1 1\nauthor X\n\tcontent\n")
	_expect(not str(bad_sha.get("error", "")).is_empty(), "a malformed blame header produces an error")
	_expect_equal((bad_sha.get("lines", []) as Array).size(), 0, "a malformed blame header yields no trusted lines")

	var bad_number: Dictionary = GitBlame.parse_porcelain(_SHA_A + " x 1\n\tcontent\n")
	_expect(not str(bad_number.get("error", "")).is_empty(), "a non-numeric line number produces an error")

	var bad_group: Dictionary = GitBlame.parse_porcelain(_SHA_A + " 1 1 zzz\n\tcontent\n")
	_expect(not str(bad_group.get("error", "")).is_empty(), "a non-numeric group size produces an error")

	var bare_header: Dictionary = GitBlame.parse_porcelain(_SHA_A + " 1 1\n")
	_expect_equal((bare_header.get("lines", []) as Array).size(), 1, "a header without its echoed line still reports the line")

	var unknown_keys: String = _SHA_A + " 1 1\nsome-future-key value\nauthor Ann\nauthor-mail <a@b.c>\nauthor-time 1\nsummary ok\n\tcontent\n"
	var unknown_parsed: Dictionary = GitBlame.parse_porcelain(unknown_keys)
	_expect_equal(unknown_parsed.get("error"), "", "unknown porcelain keys are ignored instead of failing")
	_expect_equal((unknown_parsed.get("lines", []) as Array).size(), 1, "unknown porcelain keys do not lose the line")


func _test_reconstruct_text() -> void:
	var data: String = _metadata(_SHA_A, "Ann", "<ann@example.com>", 1700000000, "s") \
			+ "\tfirst\n" + _record(_SHA_A, 2, 2, "second")
	_expect_equal(GitBlame.reconstruct_text(data), "first\nsecond\n", "reconstruct_text rebuilds the exact blamed file text")
	_expect_equal(GitBlame.reconstruct_text(""), "", "reconstruct_text of empty output is empty")
	_expect_equal(GitBlame.reconstruct_text("no echoed lines here\n"), "", "reconstruct_text without echoed lines is empty")
	_expect_equal(GitBlame.reconstruct_text(_metadata(_SHA_A, "Ann", "<a@b.c>", 1, "s") + "\tonly line"), "only line\n", "reconstruct_text handles a final line without a trailing newline in the echo")


func _test_contributor_name_fallbacks() -> void:
	_expect_equal(GitBlame.contributor_name({"author": "a.rezapanah"}), "a.rezapanah", "the author name is the contributor")
	_expect_equal(GitBlame.contributor_name({"author": "  Ann  "}), "Ann", "the author name is trimmed")
	_expect_equal(GitBlame.contributor_name({"author": "", "author_mail": "<a.rezapanah@example.com>"}), "a.rezapanah", "the e-mail local part is the fallback contributor")
	_expect_equal(GitBlame.contributor_name({"author": "Not Committed Yet", "author_mail": "<a@b.c>"}), "a", "an uncommitted author falls back to the e-mail local part")
	_expect_equal(GitBlame.contributor_name({"author": "", "author_mail": ""}), "", "no contributor information yields an empty name")
	_expect_equal(GitBlame.contributor_name({}), "", "an empty dictionary yields no contributor")
	_expect_equal(GitBlame.contributor_name({"author": "", "author_mail": "no-at-sign"}), "", "an e-mail without @ yields no local part")


func _test_relative_time_buckets() -> void:
	var now: int = 1700000000
	_expect_equal(GitBlame.relative_time(now - 5, now), "just now", "a few seconds ago is 'just now'")
	_expect_equal(GitBlame.relative_time(now - 59, now), "just now", "59 seconds ago is 'just now'")
	_expect_equal(GitBlame.relative_time(now - 60, now), "1 minute ago", "60 seconds ago is one minute")
	_expect_equal(GitBlame.relative_time(now - 120, now), "2 minutes ago", "120 seconds ago is two minutes")
	_expect_equal(GitBlame.relative_time(now - 3600, now), "1 hour ago", "one hour ago is singular")
	_expect_equal(GitBlame.relative_time(now - 7200, now), "2 hours ago", "two hours ago is plural")
	_expect_equal(GitBlame.relative_time(now - 86400, now), "1 day ago", "one day ago is singular")
	_expect_equal(GitBlame.relative_time(now - 86400 * 4, now), "4 days ago", "four days ago is plural")
	_expect_equal(GitBlame.relative_time(now - 604800, now), "1 week ago", "one week ago is singular")
	_expect_equal(GitBlame.relative_time(now - 604800 * 3, now), "3 weeks ago", "three weeks ago is plural")
	_expect_equal(GitBlame.relative_time(now - 2592000, now), "1 month ago", "one month ago is singular")
	_expect_equal(GitBlame.relative_time(now - 2592000 * 2, now), "2 months ago", "two months ago is plural")
	_expect_equal(GitBlame.relative_time(now - 31536000, now), "1 year ago", "one year ago is singular")
	_expect_equal(GitBlame.relative_time(now - 31536000 * 2, now), "2 years ago", "two years ago is plural")


func _test_relative_time_edges() -> void:
	var now: int = 1700000000
	_expect_equal(GitBlame.relative_time(0, now), "", "a zero timestamp has no relative time")
	_expect_equal(GitBlame.relative_time(-1, now), "", "a negative timestamp has no relative time")
	_expect_equal(GitBlame.relative_time(now + 500, now), "just now", "a future timestamp is reported as 'just now' rather than a negative duration")
	_expect(not GitBlame.relative_time(now - 86400, -1).is_empty(), "relative_time() defaults to the current clock when now_unix is omitted")


func _test_format_inline() -> void:
	var info: Dictionary = {"author": "a.rezapanah", "author_mail": "<a@b.c>", "author_time": 1700000000, "summary": "initial commit"}
	_expect_equal(GitBlame.format_inline(info, 1700000000 + 86400 * 4), "a.rezapanah, 4 days ago, initial commit", "the inline text is 'contributor, relative time, commit message'")
	_expect_equal(GitBlame.format_inline({"author": "Ann", "summary": "only message"}, 1700000000), "Ann, only message", "missing timestamps are skipped rather than shown as 'just now'")
	_expect_equal(GitBlame.format_inline({"author": "", "author_mail": "", "author_time": 0, "summary": ""}, 1700000000), "", "no origin information produces no text at all")
	_expect_equal(GitBlame.format_inline({}, 1700000000), "", "an empty dictionary produces no text")
	_expect_equal(GitBlame.format_inline({"author": "Ann", "author_time": 0, "summary": "  spaced  "}, 1700000000), "Ann, spaced", "the commit summary is trimmed")
	_expect_equal(GitBlame.format_inline({"author": "", "author_mail": "<handle@example.com>", "author_time": 1700000000, "summary": "s"}, 1700000000), "handle, just now, s", "the e-mail local part is used when the author name is missing")


func _test_is_uncommitted() -> void:
	_expect(GitBlame.is_uncommitted({"uncommitted": true}), "the uncommitted flag is authoritative")
	_expect(GitBlame.is_uncommitted({"commit": _SHA_ZERO}), "the all-zero sha is authoritative")
	_expect(not GitBlame.is_uncommitted({"commit": _SHA_A, "uncommitted": false}), "an ordinary commit is not uncommitted")
	_expect(not GitBlame.is_uncommitted({"author": "Ann"}), "missing fields are not treated as uncommitted")
