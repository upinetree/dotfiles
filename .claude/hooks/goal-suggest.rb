#!/usr/bin/env ruby
# frozen_string_literal: true

# UserPromptSubmit / PostToolUse(ExitPlanMode) hook: /goal を提案してよい場面かをモデルに判断させる。
#
# /goal はユーザーが打つコマンドで Claude からは始められないので、良い場面で提案させるしかない。CLAUDE.md に
# 「条件を満たす段に入ったら提案する」と書いていた間、応答で /goal に触れたのは 607 セッション中 5 つだった
# （2026-11-19〜12-13）。「段に入った」と判断する決まった場面が無かったためと見て、場面を次の 2 つに結びつける。
#
#   - ユーザーが新しい基準を出さずに短く先へ促した（「y」「go」「はい、進めて」「反映して」）。
#     /goal の条件のうち「残る判断に人が要らない」を、ユーザーの振る舞いで拾う
#   - plan が承認された（ExitPlanMode の PostToolUse）。基準が出そろった時点に当たる
#
# 促しが 2 回続いたときだけ拾う案は、2026-12 に過去 288 セッションを測ると 5 セッションでしか起きず捨てた。
# 1 回で拾うと 76 セッションに当たるので、同じセッションでは前回の注入から人の発言が COOLDOWN_PROMPTS 回
# 続くまで黙る。作業の段が変われば、もう一度提案できる。
#
# 提案するかどうか（/goal がもう動いているか、このターンで終わるか）はモデルが会話全体を見て決める。
# hook は安いゲートだけを担う。
#
# 入力 : stdin に UserPromptSubmit（.prompt）か PostToolUse（.tool_name）の JSON。どちらも .transcript_path を使う
# 出力 : 拾うときだけ additionalContext を JSON で stdout。それ以外は無出力 exit 0。例外も通す側に倒す。

require "json"

module GoalSuggest
  MARKER = "[/goal 提案トリガー]"
  COOLDOWN_PROMPTS = Integer(ENV.fetch("GOAL_SUGGEST_COOLDOWN", "10"))
  MAX_PROMPT_CHARS = 20

  # 人以外が送る UserPromptSubmit の書き出し。report-session-trigger.sh のゲート0 と同じ理由で除く
  NON_HUMAN_PREFIXES = [
    "<task-notification", "<scheduled-task", "Another Claude session sent a message:", "<agent-message",
    "<side-sessions-event", "<ci-monitor-event"
  ].freeze

  # transcript の user 行のうち、人の発言でないもの（コマンドの展開・注意書き・compaction の要約）
  TRANSCRIPT_NON_HUMAN_PREFIXES = (NON_HUMAN_PREFIXES + [
    "<command-", "<local-command", "Caveat:", "[Request interrupted", "<system-reminder", "<bash-"
  ]).freeze

  WHOLE = /\A(y|yes|ok|okay|go|lgtm|はい|うん|ええ|いいよ|いいね|どうぞ|続行|それで|それでいこう)\z/i
  # 対象や選択肢を添えた形（「案1で進めて」「両方直して」「はい、反映して」）も、末尾の動詞で拾う
  TAIL = /(進めて|続けて|続きを?(やって|お願い)?|やって|反映して|直して|そうして|お願い(します)?|よろしく)\z/
  # 外向きの操作への返事は、作業の続きでなく締めなので拾わない
  OUTWARD = /push|PR|プルリク|コミット|commit|マージ|merge|投稿|送信|送って|ready|リリース|デプロイ|deploy/i

  # Desktop は、リンクされたセッションがあると人の発言の前に状態の system-reminder（200 字を超える）を付ける。
  # 2026-12 にサブセッションの「続けて」で確認した。付いたままだと短い促しにも人の発言にも見えない
  LEADING_REMINDER = %r{\A\s*<system-reminder>.*?</system-reminder>}m

  module_function

  def strip_leading_reminders(text)
    text = text.to_s
    text = text.sub(LEADING_REMINDER, "") while LEADING_REMINDER.match?(text)
    text
  end

  def go_ahead?(prompt)
    text = strip_leading_reminders(prompt).strip.sub(/[。．.！!〜～w]+\z/, "")
    return false if text.empty? || text.length > MAX_PROMPT_CHARS
    return false if text.end_with?("?", "？") || OUTWARD.match?(text)
    WHOLE.match?(text) || TAIL.match?(text)
  end

  def human_origin?(prompt)
    head = strip_leading_reminders(prompt).lstrip
    NON_HUMAN_PREFIXES.none? { |p| head.start_with?(p) }
  end

  # 最後に注入してから人が何回発言したか。注入したことが無ければ nil
  def prompts_since_last_injection(transcript_path)
    return nil unless transcript_path && File.file?(transcript_path)
    since = nil
    File.foreach(transcript_path, encoding: Encoding::UTF_8) do |line|
      next unless line.include?(MARKER) || line.include?('"type":"user"') || line.include?('"queued_command"')
      entry = begin
        JSON.parse(line)
      rescue JSON::ParserError
        next
      end
      attachment = entry["attachment"]
      if attachment.is_a?(Hash) && attachment["type"] == "hook_additional_context" && injected_text(attachment).include?(MARKER)
        since = 0
      elsif since && human_prompt_entry?(entry)
        since += 1
      end
    end
    since
  end

  # content は文字列の配列で記録される。配列のまま to_s すると、LANG の無い環境では日本語が \u63D0 の形に
  # エスケープされて MARKER と一致せず、毎回「注入したことが無い」と判定してしまう
  def injected_text(attachment) = Array(attachment["content"]).join("\n")

  # 作業中に送った発言は user 行でなく attachment の queued_command として残る（UserPromptSubmit は発火する）
  def human_prompt_entry?(entry)
    attachment = entry["attachment"]
    content = if attachment.is_a?(Hash) && attachment["type"] == "queued_command"
      attachment["prompt"]
    elsif entry["type"] == "user" && !entry["isMeta"] && !entry["isSidechain"] && !entry["isCompactSummary"]
      entry.dig("message", "content")
    end
    if content.is_a?(Array)
      return false if content.any? { |c| c.is_a?(Hash) && c["type"] == "tool_result" }
      content = content.filter_map { |c| c["text"] if c.is_a?(Hash) && c["type"] == "text" }.join
    end
    return false unless content.is_a?(String)
    text = strip_leading_reminders(content).lstrip
    !text.empty? && TRANSCRIPT_NON_HUMAN_PREFIXES.none? { |p| text.start_with?(p) }
  end

  def cooled_down?(transcript_path)
    since = prompts_since_last_injection(transcript_path)
    since.nil? || since >= COOLDOWN_PROMPTS
  end

  def trigger?(input)
    case input["hook_event_name"]
    when "UserPromptSubmit"
      prompt = input["prompt"]
      human_origin?(prompt) && go_ahead?(prompt)
    when "PostToolUse"
      input["tool_name"] == "ExitPlanMode"
    else
      false
    end
  end

  def context(event)
    scene = (event == "PostToolUse") ? "plan が承認された。" : "ユーザーが新しい基準を出さずに短く先へ促した。"
    <<~TEXT
      #{MARKER}
      #{scene}作業はそのまま進め、このターンの終わりに `/goal` を提案するかを決める。

      次のどれかに当たるなら何もしない（この判断に触れる必要もない）: すでに `/goal` が動いている、このターンで作業が終わる、次の一手がユーザーの判断や外向きの操作（push・PR 作成・投稿）への承認である。

      次をすべて満たすときだけ、貼り付けてそのまま使える `/goal <条件>` を 1 つコードブロックで添えて提案する。
      - 終わりの状態が 1 つに決まっていて、測れる（テストの結果・終了コード・件数・空になったキュー・受け入れ条件の充足）
      - その確かめ方を、Claude の出力として会話に出せる。評価モデルはツールを使わず、会話だけを見て判定する。そのため条件には、何で確かめるかまで書く（「`npm test` が exit 0」「`git status` が clean」）
      - 残る判断に人が要らない。各ターンの出力を見て人が新しい基準を出している段で自走させると、誤った基準のまま進む

      条件には次を入れる（全体で 4,000 字まで）。
      - 途中で変えてはいけないもの（例:「ほかのテストファイルを変えない」）
      - ターン数か時間の上限
      - 人の判断が要る事態が出たら止める、という句（方針に関わる指摘や、新しい基準が要る場面）

      `/goal` は権限モードを変えないので、無人で回すなら auto mode と組み合わせるよう添える。次のターンを一定の時間ごとに始めたいなら `/loop`、同じ判定をセッションをまたいでかけたいなら Stop hook が合う。
    TEXT
  end

  def run(stdin)
    # LANG の無い環境では既定が US-ASCII になり、日本語を読むと例外で黙って落ちる。Desktop のセッションから
    # 呼ばれた hook がこれに当たっていた（2026-12）。transcript の読み込みも同じ理由で UTF-8 を指定している
    input = JSON.parse(stdin.dup.force_encoding(Encoding::UTF_8).scrub)
    return nil unless trigger?(input)
    return nil unless cooled_down?(input["transcript_path"])
    event = input["hook_event_name"]
    JSON.generate(hookSpecificOutput: {hookEventName: event, additionalContext: context(event)})
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    out = GoalSuggest.run($stdin.read)
    puts out if out
  rescue => e
    warn "goal-suggest: #{e.class}: #{e.message}"
  end
  exit 0
end
