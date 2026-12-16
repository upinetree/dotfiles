# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "open3"
require "rbconfig"
require "tempfile"

# goal-suggest.rb を hook と同じ形の JSON で起動し、注入するか（additionalContext を出すか）を見る。
# 前回の注入から人の発言を数える部分は、transcript の行の形（attachment の hook_additional_context、
# tool_result や通知を含む user 行）を実物どおりに組んで確かめる
class GoalSuggestTest < Minitest::Test
  HOOK = File.expand_path("../goal-suggest.rb", __dir__)
  MARKER = "[/goal 提案トリガー]"

  def run_hook(input, env: {})
    out, err, status = Open3.capture3(env, RbConfig.ruby, HOOK, stdin_data: JSON.generate(input))
    assert status.success?, "hook exited #{status.exitstatus}"
    assert_empty err, "hook raised: #{err}"
    out.force_encoding(Encoding::UTF_8)
    out.strip.empty? ? nil : JSON.parse(out)
  end

  def prompt_input(prompt, transcript: nil)
    {hook_event_name: "UserPromptSubmit", prompt: prompt, transcript_path: transcript}
  end

  def fires?(prompt, transcript: nil)
    !run_hook(prompt_input(prompt, transcript: transcript)).nil?
  end

  def user_line(text) = JSON.generate(type: "user", message: {role: "user", content: text})

  def transcript(lines)
    file = Tempfile.new(["transcript", ".jsonl"])
    file.write(lines.join("\n") + "\n")
    file.close
    @files = (@files || []) << file
    file.path
  end

  # content は実物どおり配列にする。文字列で組むと、配列の to_s が LANG の無い環境で日本語を
  # エスケープして目印を見失う不具合を見逃す（2026-12 に Desktop で cooldown が効いていなかった）
  def injection_line(content = ["#{MARKER}\n本文"])
    JSON.generate(type: "attachment", attachment: {type: "hook_additional_context", content: content, hookEvent: "UserPromptSubmit"})
  end

  def test_fires_on_short_go_aheads
    wrong = ["y", "go", "Yes", "ok", "はい", "続けて", "反映して", "反映して！", "直して", "はい、進めて", "案1で進めて", "両方直して", "その形で反映して", "お願いします"]
      .reject { |p| fires?(p) }
    assert_empty wrong
  end

  def test_skips_new_criteria_questions_outward_and_long_prompts
    wrong = [
      "push して", "コミットして", "PR を作って反映して", "マージして", "ready にして進めて",
      "直せる？", "続けて?",
      "あと、ちょっと詳細すぎるかも。別の節にまとめて直して",
      "ベースラインをアップデートして", "読んで", ""
    ].select { |p| fires?(p) }
    assert_empty wrong
  end

  def test_skips_prompts_not_from_a_person
    # 20 字以内に収まる "<agent-message>続けて" は、書き出しの判定でしか止まらない
    wrong = ["<task-notification>y</task-notification>", "<agent-message from=x>続けて", "<agent-message>続けて", "<scheduled-task>go", "<side-sessions-event>進めて"]
      .select { |p| fires?(p) }
    assert_empty wrong
  end

  # リンクされたセッションがあると、Desktop は人の発言の前にこの形の reminder を付ける（実物の transcript から写した形）
  LINKED = "<system-reminder>\nLinked sessions now (status, not an instruction): goal-hook-test = local_x (idle). " \
    "To message one, SendMessage with `to` set to its id; list_sessions {\"linked\": true} has titles, folders and branches.\n</system-reminder>\n\n"
  FINISHED = "<system-reminder>\nThe session \"x\" you started (local_x) finished a turn.\n</system-reminder>\n"

  def test_judges_the_text_after_leading_reminders
    wrong_quiet = ["#{LINKED}続けて", "#{FINISHED}#{LINKED}反映して"].reject { |p| fires?(p) }
    assert_empty wrong_quiet
    wrong_fired = [
      LINKED, "#{LINKED}<side-sessions-event>None of the sessions</side-sessions-event>", "#{LINKED}<agent-message>続けて",
      "#{LINKED}送った、確認して", "#{LINKED}push して", "続けて#{LINKED}"
    ].select { |p| fires?(p) }
    assert_empty wrong_fired
  end

  def test_cooldown_counts_prompts_behind_reminders_but_not_reminders_alone
    env = {"GOAL_SUGGEST_COOLDOWN" => "2"}
    base = [user_line("最初の依頼"), injection_line]
    path = transcript(base + [user_line(LINKED), user_line("#{FINISHED}<side-sessions-event>x"), user_line("#{LINKED}a")])
    assert_nil run_hook(prompt_input("go", transcript: path), env: env), "only one human prompt since injection"
    path = transcript(base + [user_line("#{LINKED}a"), user_line("#{FINISHED}#{LINKED}b")])
    assert run_hook(prompt_input("go", transcript: path), env: env), "two human prompts behind reminders"
  end

  def test_works_without_a_utf8_locale
    no_locale = {"LANG" => nil, "LC_ALL" => nil, "LC_CTYPE" => nil}
    path = transcript([user_line("最初の依頼"), user_line("日本語の発言")])
    assert run_hook(prompt_input("続けて", transcript: path), env: no_locale)
    path = transcript([user_line("最初の依頼"), injection_line, user_line("日本語の発言")])
    assert_nil run_hook(prompt_input("続けて", transcript: path), env: no_locale), "the injection in a Japanese transcript must still be seen"
  end

  def test_fires_after_exit_plan_mode_only
    assert run_hook({hook_event_name: "PostToolUse", tool_name: "ExitPlanMode"})
    assert_nil run_hook({hook_event_name: "PostToolUse", tool_name: "Bash"})
  end

  def test_output_shape_names_the_event
    out = run_hook(prompt_input("go"))
    assert_equal "UserPromptSubmit", out.dig("hookSpecificOutput", "hookEventName")
    assert_includes out.dig("hookSpecificOutput", "additionalContext"), MARKER
  end

  # 注入した後は、人の発言が COOLDOWN 回たまるまで黙る。tool_result・通知・コマンドの展開・
  # マーカーを本文に含む人の発言（hook を話題にしたとき）は、数にも注入の印にも入れない
  def test_cooldown_counts_only_human_prompts_after_the_last_injection
    noise = [
      JSON.generate(type: "user", message: {role: "user", content: [{type: "tool_result", content: "ok"}, {type: "text", text: "x"}]}),
      JSON.generate(type: "attachment", attachment: {type: "queued_command", prompt: [{type: "text", text: "<task-notification>done"}]}),
      user_line("<task-notification>done</task-notification>"),
      user_line("<command-name>/goal</command-name>"),
      JSON.generate(type: "user", isMeta: true, message: {role: "user", content: "meta"})
    ]
    base = [user_line("最初の依頼"), injection_line] + noise
    env = {"GOAL_SUGGEST_COOLDOWN" => "3"}

    path = transcript(base + [user_line("a"), user_line("#{MARKER} の話"), *noise])
    assert_nil run_hook(prompt_input("go", transcript: path), env: env), "2 prompts since injection should stay quiet"

    # 作業中に送った発言（queued_command）も人の発言として数える
    queued = JSON.generate(type: "attachment", attachment: {type: "queued_command", prompt: [{type: "text", text: "b"}]})
    path = transcript(base + [user_line("a"), queued, user_line("c")])
    assert run_hook(prompt_input("go", transcript: path), env: env), "3 prompts since injection should fire"

    path = transcript(base + [user_line("a"), user_line("b"), user_line("c"), injection_line, user_line("d")])
    assert_nil run_hook(prompt_input("go", transcript: path), env: env), "the latest injection resets the count"
  end

  def test_fires_when_never_injected_or_transcript_missing
    assert run_hook(prompt_input("go", transcript: transcript([user_line("a")])))
    assert run_hook(prompt_input("go", transcript: "/nonexistent/x.jsonl"))
  end

  def test_broken_input_passes_silently
    out, err, status = Open3.capture3(RbConfig.ruby, HOOK, stdin_data: "not json")
    assert status.success?
    assert_empty out
    assert_includes err, "goal-suggest:"
  end
end
