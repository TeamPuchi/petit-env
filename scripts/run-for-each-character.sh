#!/usr/bin/env bash
# CHARACTER_IDS(カンマ区切り)の各キャラに対して、指定したジョブを順に実行する。
#
# supercronicのcrontab(cron/petit.cron)から呼ばれる想定。キャラごとに個別のcron行を
# 書く代わりに、この1本の窓口スクリプトがCHARACTER_IDS環境変数を動的に展開する。
#
# Usage:
#   run-for-each-character.sh <autonomous|desire|diary|sleep|memory-sleep>
set -u

JOB="${1:-}"
if [ -z "$JOB" ]; then
  echo "Usage: $0 <autonomous|desire|diary|sleep|memory-sleep>" >&2
  exit 1
fi

PETIT_DATA_DIR="${PETIT_DATA_DIR:-/data}"
REPOS_DIR="${PETIT_REPOS_DIR:-/opt/petit/repos}"

IFS=',' read -ra CHARS <<< "${CHARACTER_IDS:-}"
if [ "${#CHARS[@]}" -eq 0 ] || [ -z "${CHARS[0]}" ]; then
  echo "[run-for-each-character] CHARACTER_IDS が未設定。何もしない。" >&2
  exit 0
fi

# --- 眠り(2026-12-08 なぎさん「まあるとぴたが起きないようにしておいて」) ---
# 運営が眠らせた子(accounts 表の P#<pid>/META の sleeping が true)は、ジョブを問わず何もしない
# (autonomous・desire・diary・sleep・memory-sleep のすべて。会話は家 API が 423 で断る)。
# 判定は家 API の scripts/sleep_state.py <id> gate:
#   0 = 動いてよい → 続ける / 3 = 眠っている → そのキャラは何もせず次へ / それ以外 = 読めない → 普段どおり続ける
# 読めないときに止める側へ倒さないのは、表に届かないだけで全部のぷちの日記・記憶の整理を落とさないため
# (眠らせた子は機体の行の locked でも止めてあり、自律行動はおやすみモードの関所でも止まる)。
# 対象外: 家の表が無い環境(PETIT_HOUSE_TABLE 未設定)・関所の入っていない古い家 API・PETIT_SLEEP_GATE=0。
# 起こし方は petit-infra の docs/maintenance.md「ぷちを眠らせる・起こす」。
SLEEP_GATE="$REPOS_DIR/m5-petit-app/scripts/sleep_state.py"
if [ -x "$REPOS_DIR/m5-petit-app/.venv/bin/python" ]; then
  GATE_PY=("$REPOS_DIR/m5-petit-app/.venv/bin/python")            # 焼き込み済み
else
  GATE_PY=(uv run --directory "$REPOS_DIR/m5-petit-app" python)   # dev
fi

for c in "${CHARS[@]}"; do
  CHARACTER_ID="$(echo "$c" | xargs)"
  [ -z "$CHARACTER_ID" ] && continue

  if [ -n "${PETIT_HOUSE_TABLE:-}" ] && [ "${PETIT_SLEEP_GATE:-1}" != "0" ] && [ -f "$SLEEP_GATE" ]; then
    SLEEP_OUT="$(timeout 30 "${GATE_PY[@]}" "$SLEEP_GATE" "$CHARACTER_ID" gate 2>/dev/null)"
    SLEEP_CODE=$?
    SLEEP_OUT="$(printf '%s' "$SLEEP_OUT" | tail -n 1)"
    if [ "$SLEEP_CODE" -eq 3 ]; then
      echo "[run-for-each-character] 眠っているので ${JOB} をしない (character=$CHARACTER_ID $SLEEP_OUT)" >&2
      continue
    elif [ "$SLEEP_CODE" -ne 0 ]; then
      echo "[run-for-each-character] 眠りの印を読めないので普段どおり続ける (character=$CHARACTER_ID exit=$SLEEP_CODE $SLEEP_OUT)" >&2
    fi
  fi

  case "$JOB" in
    autonomous)
      /opt/petit/scripts/autonomous-action.sh "$CHARACTER_ID"
      ;;
    desire)
      if [ -f "$REPOS_DIR/petit-desire/pyproject.toml" ]; then
        # 欲求 MCP（desire-system）と同じ置き場を見る。gen-mcp-config.sh が作った env をそのまま使う
        # （家の表 STATE#DESIRES か desires.json か・記憶の置き場の決め方を1か所にするため。memory-sleep と同じ）。
        MCP_JSON="${PETIT_MCP_DIR:-/opt/petit/run/mcp}/$CHARACTER_ID.json"
        [ -f "$MCP_JSON" ] || /opt/petit/scripts/gen-mcp-config.sh "$CHARACTER_ID" >&2
        mapfile -t DESIRE_ENV < <(jq -r '.mcpServers["desire-system"].env // {} | to_entries[] | "\(.key)=\(.value)"' "$MCP_JSON" 2>/dev/null | tr -d '\r')
        if [ "${#DESIRE_ENV[@]}" -eq 0 ]; then
          DESIRE_ENV=("CHARACTER_ID=$CHARACTER_ID" "PETIT_DATA_DIR=$PETIT_DATA_DIR")
        fi
        if [ -x "$REPOS_DIR/petit-desire/.venv/bin/desire-updater" ]; then
          DESIRE_CMD=("$REPOS_DIR/petit-desire/.venv/bin/desire-updater")   # 焼き込み済み
        else
          DESIRE_CMD=(uv run --directory "$REPOS_DIR/petit-desire" desire-updater)   # dev
        fi
        # 表・SNS が詰まっても次の回（5分後）と重ならないよう打ち切る（autonomous-action.sh の desire-status と同じ形）
        env "${DESIRE_ENV[@]}" timeout 60 "${DESIRE_CMD[@]}" "$CHARACTER_ID"
      else
        echo "[run-for-each-character] $REPOS_DIR/petit-desire が未同期。desireスキップ (character=$CHARACTER_ID)" >&2
      fi
      ;;
    diary)
      # 夜の「今日をふり返る回」(T4・なぎさん 2026-10-12 D4): ぷち自身が、今日の会話・記憶・体の記録・ノートの変更を
      # 見返して日記を書く(house の diary_write → DIARY#<date>)。いつもの自律行動と同じ道具・SOUL を持つ回
      # (autonomous-action.sh --diary)。cron は 20:30(PETIT_DIARY_AT)。会話のセッションはここでは切らない(sleep が切る)。
      # 家 API の scripts/diary_material.py が無い古い版・家の表が無い環境では、autonomous-action.sh が何もせず抜ける。
      /opt/petit/scripts/autonomous-action.sh "$CHARACTER_ID" --diary
      ;;
    sleep)
      # 日付の変わり目にぷちが寝る(cron 4:00・記憶の整理 memory-sleep 4:05 の前): 会話のセッションを切る(今までどおり)。
      # きのう(JST)の日記が無ければ(夜の回で書けなかった日)、その前に今までの形(家 API が材料を並べて fresh session の
      # ぷちに書かせる)で書く。書くのは家 API の scripts/go_to_sleep.py。go_to_sleep.py の無い古い家 API では
      # write_diary.py(その版では日記を書いてセッションも切る)。家の表が無い環境では何もしない。
      HOUSE_API_DIR="$REPOS_DIR/m5-petit-app"
      GO_TO_SLEEP="$HOUSE_API_DIR/scripts/go_to_sleep.py"
      [ -f "$GO_TO_SLEEP" ] || GO_TO_SLEEP="$HOUSE_API_DIR/scripts/write_diary.py"
      if [ -z "${PETIT_HOUSE_TABLE:-}" ]; then
        echo "[run-for-each-character] PETIT_HOUSE_TABLE が未設定。sleepスキップ (character=$CHARACTER_ID)" >&2
      elif [ ! -f "$GO_TO_SLEEP" ]; then
        echo "[run-for-each-character] $GO_TO_SLEEP が無い。sleepスキップ (character=$CHARACTER_ID)" >&2
      else
        if [ -x "$HOUSE_API_DIR/.venv/bin/python" ]; then
          HOUSE_PY=("$HOUSE_API_DIR/.venv/bin/python")            # 焼き込み済み
        else
          HOUSE_PY=(uv run --directory "$HOUSE_API_DIR" python)   # dev
        fi
        # 標準出力は1行(日付と結果だけ。日記の本文は出さない)。claude が詰まっても次のキャラへ進めるよう打ち切る
        echo "[sleep] $(date -Iseconds) $CHARACTER_ID: $(timeout 300 "${HOUSE_PY[@]}" "$GO_TO_SLEEP" "$CHARACTER_ID" 2>&1 | tail -n 1)"
      fi
      ;;
    memory-sleep)
      if [ -f "$REPOS_DIR/petit-memory/scripts/sleep.py" ]; then
        # 記憶 MCP と同じ置き場(sqlite/dynamo・表名・pid)を見る。gen-mcp-config.sh が作った
        # memory の env をそのまま使う(置き場の決め方を1か所にするため・K14)。
        MCP_JSON="${PETIT_MCP_DIR:-/opt/petit/run/mcp}/$CHARACTER_ID.json"
        [ -f "$MCP_JSON" ] || /opt/petit/scripts/gen-mcp-config.sh "$CHARACTER_ID" >&2
        mapfile -t MEMORY_ENV < <(jq -r '.mcpServers.memory.env // {} | to_entries[] | "\(.key)=\(.value)"' "$MCP_JSON" 2>/dev/null)
        if [ -x "$REPOS_DIR/petit-memory/.venv/bin/python" ]; then
          MEMORY_PY=("$REPOS_DIR/petit-memory/.venv/bin/python")   # 焼き込み済み(CPU 版 torch)
        else
          MEMORY_PY=(uv run python)                               # dev
        fi
        (
          cd "$REPOS_DIR/petit-memory" && \
          env "${MEMORY_ENV[@]}" "${MEMORY_PY[@]}" scripts/sleep.py
        )
      else
        echo "[run-for-each-character] $REPOS_DIR/petit-memory が未同期。memory-sleepスキップ (character=$CHARACTER_ID)" >&2
      fi
      ;;
    *)
      echo "Unknown job: $JOB" >&2
      exit 1
      ;;
  esac
  sleep 2  # キャラ間で少しずらす(同時起動によるリソース競合を緩和)
done
