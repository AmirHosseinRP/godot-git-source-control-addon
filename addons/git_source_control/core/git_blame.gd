@tool
extends RefCounted

## Pure helpers for `git blame --porcelain` output and for the compact inline
## blame text shown next to a selected line.
##
## This script deliberately has no class_name. Use it through a preload().
##
## `git blame --porcelain` emits one header record per blamed source line:
##   <40-hex sha> <original line> <final line> [<lines in this group>]
## followed, for the first line of every commit, by the commit's metadata lines
## (author, author-mail, author-time, summary, filename) and finally the line
## content itself, prefixed by a single TAB. Metadata is therefore cached per
## commit and reused by every following line that mentions the same sha.
##
## Uncommitted working-tree lines use the all-zero sha and the author
## "Not Committed Yet". They are reported with uncommitted=true so the UI can
## label them instead of inventing a contributor.
##
## Parsing is line-oriented and never trusts Git output beyond these rules:
## a malformed record produces an empty result and a nonempty error, never a
## partially trusted line list.

const _UNCOMMITTED_SHA: String = "0000000000000000000000000000000000000000"


## Parse the stdout of `git blame --porcelain -- <path>`.
## Returns {"error": String, "lines": Array[Dictionary]} where every line is
## {"line": int, "commit": String, "author": String, "author_mail": String,
##  "author_time": int, "summary": String, "boundary": bool, "uncommitted": bool}.
## "line" is the 1-based line number in the blamed file.
static func parse_porcelain(data: String) -> Dictionary:
	var lines: Array[Dictionary] = []
	if data.is_empty():
		return {"error": "", "lines": lines}
	var source: String = data.replace("\r\n", "\n").replace("\r", "\n")
	var records: PackedStringArray = source.split("\n", true)
	var commits: Dictionary = {}
	var current: Dictionary = {}
	var have_current: bool = false
	var index: int = 0
	while index < records.size():
		var record: String = records[index]
		index += 1
		if record.begins_with("\t"):
			# The blamed source line itself. It closes the current record and is
			# never part of the metadata, even when it looks like a header.
			if have_current:
				lines.append(_finish_line(current, commits))
				current = {}
				have_current = false
			continue
		if record.is_empty():
			continue
		if not have_current:
			var header: Dictionary = _parse_header(record)
			if header.is_empty():
				return {"error": "malformed blame record: expected '<sha> <orig> <final>'", "lines": []}
			current = header
			have_current = true
			continue
		# Metadata for the commit of the current record.
		var separator: int = record.find(" ")
		var key: String = record if separator < 0 else record.substr(0, separator)
		var value: String = "" if separator < 0 else record.substr(separator + 1)
		if key == "boundary":
			current["boundary"] = true
			continue
		if not _METADATA_KEYS.has(key):
			# Unknown porcelain keys are ignored on purpose: Git may add new
			# ones, and they are never required to describe a line's origin.
			continue
		if not commits.has(current["commit"]):
			commits[current["commit"]] = {}
		var commit: Dictionary = commits[current["commit"]]
		commit[key] = value
	if have_current:
		# A truncated final record without its TAB line is still a real line.
		lines.append(_finish_line(current, commits))
	return {"error": "", "lines": lines}


## Rebuild the blamed file's exact text from its --porcelain output. Every
## blamed line is echoed after the commit metadata with a leading TAB, so this
## gives the caller the file the line numbers refer to without a second Git
## command. Trailing newline state follows Git's own echo of each line.
static func reconstruct_text(data: String) -> String:
	if data.is_empty():
		return ""
	var source: String = data.replace("\r\n", "\n").replace("\r", "\n")
	var records: PackedStringArray = source.split("\n", true)
	var parts: PackedStringArray = PackedStringArray()
	for record in records:
		if record.begins_with("\t"):
			parts.append(record.substr(1))
	if parts.is_empty():
		return ""
	return "\n".join(parts) + "\n"


## Build the compact inline text, for example "a.rezapanah, 4 days ago, initial commit".
## Returns an empty String when the line has no usable origin information.
static func format_inline(info: Dictionary, now_unix: int = -1) -> String:
	var author: String = contributor_name(info)
	var summary: String = str(info.get("summary", "")).strip_edges()
	var parts: PackedStringArray = PackedStringArray()
	if not author.is_empty():
		parts.append(author)
	var stamp: String = relative_time(int(info.get("author_time", 0)), now_unix)
	if not stamp.is_empty():
		parts.append(stamp)
	if not summary.is_empty():
		parts.append(summary)
	if parts.is_empty():
		return ""
	return ", ".join(parts)


## The contributor shown in front of a selected line. The configured author
## name is preferred; the e-mail local part is the fallback, so a repository
## that only sets user.email still shows a useful handle.
static func contributor_name(info: Dictionary) -> String:
	var author: String = str(info.get("author", "")).strip_edges()
	if not author.is_empty() and author != "Not Committed Yet":
		return author
	var mail: String = str(info.get("author_mail", "")).strip_edges().trim_prefix("<").trim_suffix(">")
	var at: int = mail.find("@")
	if at > 0:
		var local: String = mail.substr(0, at).strip_edges()
		if not local.is_empty():
			return local
	return author


## "4 days ago" style relative time. A timestamp in the future (clock skew, or
## a commit made on another machine) is reported as "just now" rather than as a
## negative duration.
static func relative_time(unix_time: int, now_unix: int = -1) -> String:
	if unix_time <= 0:
		return ""
	var now: int = now_unix if now_unix >= 0 else int(Time.get_unix_time_from_system())
	var delta: int = now - unix_time
	if delta < 60:
		return "just now"
	if delta < 3600:
		var minutes: int = int(delta / 60.0)
		return "%d minute%s ago" % [minutes, "" if minutes == 1 else "s"]
	if delta < 86400:
		var hours: int = int(delta / 3600.0)
		return "%d hour%s ago" % [hours, "" if hours == 1 else "s"]
	if delta < 604800:
		var days: int = int(delta / 86400.0)
		return "%d day%s ago" % [days, "" if days == 1 else "s"]
	if delta < 2592000:
		var weeks: int = int(delta / 604800.0)
		return "%d week%s ago" % [weeks, "" if weeks == 1 else "s"]
	if delta < 31536000:
		var months: int = int(delta / 2592000.0)
		return "%d month%s ago" % [months, "" if months == 1 else "s"]
	var years: int = int(delta / 31536000.0)
	return "%d year%s ago" % [years, "" if years == 1 else "s"]


## True when this blamed line has no committed origin yet.
static func is_uncommitted(info: Dictionary) -> bool:
	return bool(info.get("uncommitted", false)) or str(info.get("commit", "")) == _UNCOMMITTED_SHA


const _METADATA_KEYS: Array[String] = [
	"author", "author-mail", "author-time", "author-tz",
	"committer", "committer-mail", "committer-time", "committer-tz",
	"summary", "filename", "previous",
]


static func _parse_header(record: String) -> Dictionary:
	var fields: PackedStringArray = record.split(" ", true)
	if fields.size() < 3:
		return {}
	var sha: String = fields[0]
	if not _is_sha(sha):
		return {}
	var original_line: int = _parse_positive_int(fields[1])
	var final_line: int = _parse_positive_int(fields[2])
	if original_line < 0 or final_line < 0:
		return {}
	var group: int = 1
	if fields.size() >= 4 and not fields[3].is_empty():
		group = _parse_positive_int(fields[3])
		if group < 0:
			return {}
	return {
		"commit": sha,
		"original_line": original_line,
		"line": final_line,
		"group": group,
		"boundary": false,
	}


static func _finish_line(current: Dictionary, commits: Dictionary) -> Dictionary:
	var commit_sha: String = str(current.get("commit", ""))
	var commit: Dictionary = commits.get(commit_sha, {})
	var author: String = str(commit.get("author", ""))
	var uncommitted: bool = commit_sha == _UNCOMMITTED_SHA or author == "Not Committed Yet"
	var line: Dictionary = {
		"line": int(current.get("line", 0)),
		"commit": commit_sha,
		"author": author,
		"author_mail": str(commit.get("author-mail", "")),
		"author_time": _parse_positive_int(str(commit.get("author-time", "0"))),
		"summary": str(commit.get("summary", "")),
		"boundary": bool(current.get("boundary", false)),
		"uncommitted": uncommitted,
	}
	if uncommitted:
		line["summary"] = "Uncommitted changes"
		line["author_time"] = 0
	return line


static func _is_sha(text: String) -> bool:
	if text.length() != 40:
		return false
	for character in text:
		var code: int = character.unicode_at(0)
		var is_digit: bool = code >= 48 and code <= 57
		var is_lower_hex: bool = code >= 97 and code <= 102
		var is_upper_hex: bool = code >= 65 and code <= 70
		if not is_digit and not is_lower_hex and not is_upper_hex:
			return false
	return true


static func _parse_positive_int(text: String) -> int:
	if text.is_empty():
		return -1
	var value: int = 0
	for character in text:
		var digit: int = character.unicode_at(0) - 48
		if digit < 0 or digit > 9:
			return -1
		value = value * 10 + digit
		if value > 9223372036854775807:
			return -1
	return value
