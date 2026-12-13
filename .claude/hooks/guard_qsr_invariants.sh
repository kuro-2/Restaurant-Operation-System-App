#!/usr/bin/env bash
# PreToolUse guard for Edit|Write. Reads the tool call JSON on stdin.
# Exit code 2 blocks the edit and shows the message to the agent.
# Blocks:
#   1. package:flutter/material.dart imports (deprecated in Flutter 3.50 → material_ui)
#   2. raw Color(0x...) literals in apps/*/lib/features/** (use context.qsr tokens)
#   3. UPDATE / DELETE / TRUNCATE on immutable ledgers in SQL
set -u
input="$(cat)"

# Extract file path and new content without jq (portable to Git Bash on Windows).
extract() {
  node -e '
    let s = ""; process.stdin.on("data", d => s += d).on("end", () => {
      try {
        const j = JSON.parse(s); const t = j.tool_input || {};
        const content = [t.content, t.new_string, ...(Array.isArray(t.edits) ? t.edits.map(e => e.new_string) : [])]
          .filter(Boolean).join("\n");
        process.stdout.write((t.file_path || "") + "\u0000" + content);
      } catch { process.stdout.write("\u0000"); }
    });' 2>/dev/null
}
payload="$(printf '%s' "$input" | extract | tr '\0' '\n')"
file="$(printf '%s' "$payload" | head -n1)"
content="$(printf '%s' "$payload" | tail -n +2)"
norm="$(printf '%s' "$file" | tr '\\' '/')"

fail() { echo "QSR invariant violated: $1" >&2; exit 2; }

case "$norm" in
  *.dart)
    if printf '%s' "$content" | grep -qE "import ['\"]package:flutter/material\.dart['\"]"; then
      fail "use package:material_ui/material_ui.dart instead of package:flutter/material.dart ($file)"
    fi
    case "$norm" in
      *apps/*/lib/features/*)
        if printf '%s' "$content" | grep -qE "Color\(0x[0-9A-Fa-f]{6,8}\)"; then
          fail "raw Color(0x...) in feature code; read colors from context.qsr ($file)"
        fi ;;
    esac ;;
  *.sql)
    if printf '%s' "$content" | grep -qiE "(update|delete[[:space:]]+from|truncate)[[:space:]]+(table[[:space:]]+)?(public\.)?(loyalty_ledger_entries|gift_card_ledger_entries|customer_consent_ledger|privacy_erasure_and_audit_logs)\b"; then
      # allow test files that assert the mutation is rejected
      case "$norm" in *supabase/tests/*) ;; *) fail "immutable ledger mutation; post a compensating entry instead ($file)";; esac
    fi ;;
esac
exit 0
