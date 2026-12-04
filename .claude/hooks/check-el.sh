#!/usr/bin/env bash
# PostToolUse hook: paren/read-check an .el file right after Claude edits it.
f=$(python3 -c 'import json,sys; print(json.load(sys.stdin).get("tool_input",{}).get("file_path",""))')
[[ "$f" == *.el ]] || exit 0
out=$("$CLAUDE_PROJECT_DIR/.claude/skills/validate-config/check.sh" --no-load "$f" 2>&1) && exit 0
echo "$out" >&2
exit 2
