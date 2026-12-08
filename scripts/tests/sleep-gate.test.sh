#!/usr/bin/env bash
# run-for-each-character.sh の眠りの関所(2026-12-08)を確かめる。
# - 家 API の scripts/sleep_state.py <id> gate が 3 の子は、ジョブを問わず何もしない(ほかの子は動く)
# - 2(読めない)なら普段どおり動く
# - 関所の無い古い家 API・PETIT_HOUSE_TABLE が無い環境・PETIT_SLEEP_GATE=0 では関所を見ない
# - 関所は case の前(autonomous・diary も同じ1か所を通る)
# 偽の python・desire-updater が引数を書き残す。claude・AWS には触らない。
#
# Usage: bash scripts/tests/sleep-gate.test.sh
set -u

HERE="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$HERE/run-for-each-character.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

export PETIT_REPOS_DIR="$WORK/repos"
export PETIT_MCP_DIR="$WORK/mcp"
export FAKE_CALLS="$WORK/calls"
APP="$PETIT_REPOS_DIR/m5-petit-app"
DESIRE="$PETIT_REPOS_DIR/petit-desire"
MEMORY="$PETIT_REPOS_DIR/petit-memory"
mkdir -p "$APP/scripts" "$APP/.venv/bin" "$DESIRE/.venv/bin" "$MEMORY/scripts" "$MEMORY/.venv/bin" "$PETIT_MCP_DIR"
echo '# placeholder' > "$APP/scripts/sleep_state.py"
echo '# placeholder' > "$APP/scripts/go_to_sleep.py"
echo '[project]' > "$DESIRE/pyproject.toml"
echo '# placeholder' > "$MEMORY/scripts/sleep.py"
for id in mio maaru; do
  echo '{"mcpServers":{"memory":{"env":{"X":"1"}},"desire-system":{"env":{"X":"1"}}}}' > "$PETIT_MCP_DIR/$id.json"
done

# 家 API の python: 関所は FAKE_SLEEPING の子に 3、FAKE_GATE_BROKEN=1 なら 2。ほかは呼ばれたことを書き残す
cat > "$APP/.venv/bin/python" <<'PY'
#!/usr/bin/env bash
if [ "${1##*/}" = "sleep_state.py" ]; then
  echo "gate $2" >> "$FAKE_CALLS"
  if [ "${FAKE_GATE_BROKEN:-0}" = "1" ]; then echo "sleeping: unreadable (ClientError)"; exit 2; fi
  case ",${FAKE_SLEEPING:-}," in *",$2,"*) echo "sleeping: on"; exit 3;; esac
  echo "sleeping: off"; exit 0
fi
echo "house $*" >> "$FAKE_CALLS"
echo "ok"
PY
cat > "$DESIRE/.venv/bin/desire-updater" <<'PY'
#!/usr/bin/env bash
echo "desire $*" >> "$FAKE_CALLS"
PY
cat > "$MEMORY/.venv/bin/python" <<'PY'
#!/usr/bin/env bash
echo "memory $* X=${X:-}" >> "$FAKE_CALLS"
PY
chmod +x "$APP/.venv/bin/python" "$DESIRE/.venv/bin/desire-updater" "$MEMORY/.venv/bin/python"

fails=0
check() {  # 名前 条件(0=ok)
  if [ "$2" -eq 0 ]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}
run() {  # ジョブ [env...]
  local job="$1"; shift
  : > "$FAKE_CALLS"
  OUT="$(env CHARACTER_IDS="mio, maaru" PETIT_HOUSE_TABLE=t "$@" bash "$SCRIPT" "$job" 2>&1)"
}

# --- 眠っている子は何もしない(ほかの子は動く) ---
run desire FAKE_SLEEPING=maaru
grep -qx "desire mio" "$FAKE_CALLS"; check "desire: 起きている子(mio)は動く" $?
! grep -qx "desire maaru" "$FAKE_CALLS"; check "desire: 眠っている子(maaru)は動かない" $?
grep -q "眠っているので desire をしない (character=maaru sleeping: on)" <<<"$OUT"; check "desire: しなかったことをログに1行" $?

run sleep FAKE_SLEEPING=maaru
grep -qx "house $APP/scripts/go_to_sleep.py mio" "$FAKE_CALLS"; check "sleep: 起きている子(mio)は寝る" $?
! grep -q "go_to_sleep.py maaru" "$FAKE_CALLS"; check "sleep: 眠っている子(maaru)は go_to_sleep.py を呼ばない" $?

run memory-sleep FAKE_SLEEPING=maaru
[ "$(grep -c '^memory scripts/sleep.py' "$FAKE_CALLS")" -eq 1 ]; check "memory-sleep: 記憶の整理は起きている子の1回だけ" $?
grep -n "" "$FAKE_CALLS" | grep -q "^1:gate mio" && grep -n "" "$FAKE_CALLS" | grep -q "^2:memory scripts/sleep.py"
check "memory-sleep: 関所 → 整理(mio) の順" $?
[ "$(tail -n 1 "$FAKE_CALLS")" = "gate maaru" ]; check "memory-sleep: maaru は関所で止まる" $?

run desire FAKE_SLEEPING=mio,maaru
! grep -q "^desire" "$FAKE_CALLS"; check "全員眠っていれば何も動かない" $?

# --- 読めないときは普段どおり ---
run desire FAKE_GATE_BROKEN=1
grep -qx "desire mio" "$FAKE_CALLS" && grep -qx "desire maaru" "$FAKE_CALLS"; check "読めない(2)ときは普段どおり動く" $?
grep -q "眠りの印を読めないので普段どおり続ける (character=maaru exit=2" <<<"$OUT"; check "読めなかったことをログに1行" $?

# --- 関所を見ない場合 ---
run desire FAKE_SLEEPING=maaru PETIT_SLEEP_GATE=0
grep -qx "desire maaru" "$FAKE_CALLS" && ! grep -q "^gate" "$FAKE_CALLS"; check "PETIT_SLEEP_GATE=0 では関所を見ない" $?
run desire FAKE_SLEEPING=maaru PETIT_HOUSE_TABLE=
grep -qx "desire maaru" "$FAKE_CALLS" && ! grep -q "^gate" "$FAKE_CALLS"; check "家の表が無い環境では関所を見ない" $?
rm "$APP/scripts/sleep_state.py"
run desire FAKE_SLEEPING=maaru
grep -qx "desire maaru" "$FAKE_CALLS" && ! grep -q "^gate" "$FAKE_CALLS"; check "関所の無い古い家 API ではいままでどおり動く" $?
echo '# placeholder' > "$APP/scripts/sleep_state.py"

# --- 関所はジョブの振り分け(case)より前の1か所 ---
GATE_LINE="$(grep -n 'SLEEP_GATE" "$CHARACTER_ID" gate' "$SCRIPT" | head -n 1 | cut -d: -f1)"
CASE_LINE="$(grep -n '^  case "$JOB" in' "$SCRIPT" | head -n 1 | cut -d: -f1)"
[ -n "$GATE_LINE" ] && [ -n "$CASE_LINE" ] && [ "$GATE_LINE" -lt "$CASE_LINE" ]
check "関所は case の前(autonomous・diary も通る)" $?
! grep -q 'purge-claude-transcripts' "$SCRIPT"; check "purge-claude-transcripts は関所を通らない(別の窓口)" $?

[ "$fails" -eq 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
