@tool
extends RefCounted
## VS Code-inspired colors, with darker equivalents for light editor themes.

const DARK_COLORS := {
	"added": Color("#73c991"),
	"modified": Color("#6ca5ff"),
	"deleted": Color("#f48771"),
	"untracked": Color("#73c991"),
	"staged": Color("#73c991"),
	"conflict": Color("#f48771"),
	"ignored": Color("#9a9eaa"),
}
const LIGHT_COLORS := {
	"added": Color("#267b43"),
	"modified": Color("#1769aa"),
	"deleted": Color("#c13f32"),
	"untracked": Color("#267b43"),
	"staged": Color("#267b43"),
	"conflict": Color("#c13f32"),
	"ignored": Color("#747b87"),
}

## Inline diff colours. The whole line gets the lighter tint; only the changed
## words use the stronger foreground and background colours.
const DARK_DIFF_COLORS := {
	"added_line": Color("#a9cdb4"),
	"removed_line": Color("#dfb3ad"),
	"added_line_background": Color("#263b2e"),
	"removed_line_background": Color("#422b28"),
	"added_word": Color("#79e79a"),
	"removed_word": Color("#ff9585"),
	"added_word_background": Color("#386346"),
	"removed_word_background": Color("#713c35"),
}
const LIGHT_DIFF_COLORS := {
	"added_line": Color("#315f40"),
	"removed_line": Color("#763f39"),
	"added_line_background": Color("#eaf6ed"),
	"removed_line_background": Color("#fcecea"),
	"added_word": Color("#0d702d"),
	"removed_word": Color("#a42319"),
	"added_word_background": Color("#c8ebd1"),
	"removed_word_background": Color("#f6c9c3"),
}


static func color_for(key: String, dark_theme: bool = true) -> Color:
	var palette := DARK_COLORS if dark_theme else LIGHT_COLORS
	return palette.get(key, palette["modified"])


static func for_status(status: Dictionary, dark_theme: bool = true) -> Color:
	return color_for(str(status.get("color_key", "modified")), dark_theme)


## Git Changes rows use the visible code as the colour authority. In particular,
## a staged-only M is still blue, rather than inheriting the generic staged green.
static func for_change_entry(status: Dictionary, dark_theme: bool = true) -> Color:
	if bool(status.get("conflict", false)):
		return color_for("conflict", dark_theme)
	if bool(status.get("untracked", false)):
		return color_for("untracked", dark_theme)
	if bool(status.get("ignored", false)):
		return color_for("ignored", dark_theme)
	match str(status.get("display_code", "")).to_upper():
		"D":
			return color_for("deleted", dark_theme)
		"A", "R", "C":
			return color_for("added", dark_theme)
		"M", "T":
			return color_for("modified", dark_theme)
	return for_status(status, dark_theme)


static func diff_color_for(key: String, dark_theme: bool = true) -> Color:
	var palette := DARK_DIFF_COLORS if dark_theme else LIGHT_DIFF_COLORS
	return palette.get(key, color_for("modified", dark_theme))


static func diff_colors_for(kind: String, dark_theme: bool = true) -> Dictionary:
	var prefix := "removed" if kind == "removed" else "added"
	return {
		"line_text": diff_color_for(prefix + "_line", dark_theme),
		"line_background": diff_color_for(prefix + "_line_background", dark_theme),
		"word_text": diff_color_for(prefix + "_word", dark_theme),
		"word_background": diff_color_for(prefix + "_word_background", dark_theme),
	}


static func secondary_text_color(dark_theme: bool = true) -> Color:
	return Color(0.72, 0.76, 0.83, 1.0) if dark_theme else Color(0.32, 0.37, 0.45, 1.0)


static func warning_text_color(dark_theme: bool = true) -> Color:
	return Color("#f0b76b") if dark_theme else Color("#945400")
