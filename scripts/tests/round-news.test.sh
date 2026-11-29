#!/usr/bin/env bash
# 自律行動の回の頭の知らせ(なぎさん 2026-11-30)を確かめる。
# - 家 API の scripts/round_news.py <id> の出力(体のいま・眠っていた間に届いたもの・返していない手紙)をプロンプトに入れる
# - dry-run では --peek(覚えを動かさない)。夜の今日をふり返る回では呼ばない
# - 体を起こすのは家なので、プロンプトは「自分で body_wake しなくていい」と言う(「body_wake で起きてから動く」は言わない)
# - 手紙の相手とやりとりの様子を見る mail_recipients・penpal_list を許す
# claude・家 API の python は偽物を置く。claude・AWS には触らない。
#
# Usage: bash scripts/tests/round-news.test.sh
set -u

HERE="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$HERE/autonomous-action.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

export PETIT_DATA_DIR="$WORK/data"
export PETIT_REPOS_DIR="$WORK/repos"
export PETIT_MCP_DIR="$WORK/mcp"
CHAR="$PETIT_DATA_DIR/characters/mio"
API="$PETIT_REPOS_DIR/m5-petit-app"
mkdir -p "$CHAR/config" "$CHAR/state" "$API/scripts" "$API/.venv/bin" "$PETIT_MCP_DIR" "$WORK/bin"
echo '{"active_hours": [[0, 24]]}' > "$CHAR/config/settings.json"
for f in tutorial_state.py settings_state.py maintenance_state.py record_usage.py archive_stream.py \
         diary_material.py body_news.py read_mailbox.py round_news.py; do echo '# placeholder' > "$API/scripts/$f"; done
cat > "$API/.venv/bin/python" <<'PY'
#!/usr/bin/env bash
echo "$*" >> "$FAKE_PY_CALLS"
case "$1" in
  *settings_state.py) echo "settings: run camera=on speaker=on sns=on" ;;
  *tutorial_state.py) echo "tutorial: done" ;;
  *maintenance_state.py) echo "maintenance: off" ;;
  *diary_material.py) printf '## 今日の会話（古い順）\n[09:00] なぎ: おはよう\n' ;;
  *read_mailbox.py) echo 0 ;;
  *round_news.py) printf '## 体のいま\n- 体: 電池が切れて眠っているみたい。起こさなくていい。\n## まだ返していない手紙（返す義務ではなく、気づくための目印）\n- まある（`maaru`）: 11/19 19:20に届いた（4 日前）\n' ;;
esac
exit 0
PY
chmod +x "$API/.venv/bin/python"
cat > "$WORK/bin/claude" <<'SH'
#!/usr/bin/env bash
cat > "$FAKE_CLAUDE_PROMPT"
printf '%s\n' "$*" > "$FAKE_CLAUDE_ARGS"
echo '{"type":"result","subtype":"success","is_error":false,"session_id":"s1","total_cost_usd":0.01,"num_turns":2}'
SH
chmod +x "$WORK/bin/claude"
export FAKE_PY_CALLS="$WORK/py-calls" FAKE_CLAUDE_PROMPT="$WORK/prompt" FAKE_CLAUDE_ARGS="$WORK/args"
DATE="2026-11-30 14:00"

fails=0
check() {  # 名前 条件の終了コード
  if [ "$2" -eq 0 ]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}
reset() { rm -rf "$PETIT_DATA_DIR/logs" "$CHAR/state/.heartbeat-session-"*; : > "$FAKE_PY_CALLS"; : > "$FAKE_CLAUDE_PROMPT"; : > "$FAKE_CLAUDE_ARGS"; }
run() { env PATH="$WORK/bin:$PATH" PETIT_WAKE_FOR_ACTION=0 "$@" > /dev/null 2>&1; }

# 1. いつもの回: 知らせをプロンプトに入れる
reset
run PETIT_HOUSE_TABLE=t "$BASH" "$SCRIPT" mio --date "$DATE"
grep -q "round_news.py mio$" "$FAKE_PY_CALLS"; check "round_news.py <id> を呼ぶ(覚えを動かす)" $?
grep -q "## 体のいま" "$FAKE_CLAUDE_PROMPT" && grep -q "起こさなくていい" "$FAKE_CLAUDE_PROMPT"; check "体のいまをプロンプトに入れる" $?
grep -q "まある（\`maaru\`）: 11/19 19:20に届いた" "$FAKE_CLAUDE_PROMPT"; check "返していない手紙をプロンプトに入れる" $?
grep -q "自分で body_wake しなくていい" "$FAKE_CLAUDE_PROMPT"; check "体を起こすのは家だと言う" $?
! grep -q "body_wake で起きてから動く" "$FAKE_CLAUDE_PROMPT"; check "「body_wake で起きてから動く」は言わない" $?
grep -q "mcp__house__mail_recipients" "$FAKE_CLAUDE_ARGS" && grep -q "mcp__house__penpal_list" "$FAKE_CLAUDE_ARGS"
check "mail_recipients・penpal_list を許す" $?

# 2. dry-run は --peek
reset
run PETIT_HOUSE_TABLE=t "$BASH" "$SCRIPT" mio --dry-run --date "$DATE"
grep -q "round_news.py mio --peek" "$FAKE_PY_CALLS"; check "dry-run では --peek" $?

# 3. 夜の今日をふり返る回では呼ばない
reset
run PETIT_HOUSE_TABLE=t "$BASH" "$SCRIPT" mio --date "2026-11-30 20:30" --diary
! grep -q "round_news.py" "$FAKE_PY_CALLS"; check "今日をふり返る回では呼ばない" $?

if [ "$fails" -gt 0 ]; then echo "$fails 件失敗"; exit 1; fi
echo "すべて通った"
