# frozen_string_literal: true

require "minitest/autorun"
require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"

Encoding.default_external = Encoding::UTF_8

# 使い捨ての HOME とリポジトリに本物の git-hooks/company-info を置き、実際に commit と push をして止まるかを見る。
# claude は偽物に差し替える。LLM の判定そのものは対象外（company_info_judge.rb --commit <rev> で確かめる）
class CompanyInfoJudgeTest < Minitest::Test
  ROOT = File.expand_path("../..", __dir__)
  CLEAN = {is_error: false, structured_output: {findings: []}}.freeze
  SCISSORS = "# #{"-" * 24} >8 #{"-" * 24}"

  def setup
    @dir = Dir.mktmpdir
    @home = File.join(@dir, "home")
    @repo = File.join(@dir, "repo")
    @work = File.join(@home, ".dotfiles-for-work")
    @inputs = File.join(@dir, "inputs")
    FileUtils.mkdir_p([@repo, @work, @inputs, File.dirname(judge), File.dirname(ruby)])
    File.write(File.join(@work, "company-terms.txt"), "社名: ACME-TERM\n")
    FileUtils.ln_s(File.join(ROOT, "scripts/company_info_judge.rb"), judge)
    executable(ruby, "exec '#{RbConfig.ruby}' \"$@\"")
    fake_claude(CLEAN)

    git!("init", "-q", "-b", "main")
    write("old.txt", "SECRET-OLD\n")
    git!("add", "-A")
    git!("commit", "-q", "-m", "in it")
    git!("init", "-q", "--bare", File.join(@dir, "remote"))
    git!("remote", "add", "origin", File.join(@dir, "remote"))
    git!("push", "-q", "origin", "main")
    %w[commit-msg pre-push].each do |name|
      FileUtils.cp(File.join(ROOT, "git-hooks/company-info"), File.join(@repo, ".git/hooks", name))
    end
  end

  def teardown = FileUtils.remove_entry(@dir)

  # --- 判定の結果と、判定できないとき

  def test_passes_and_says_so_when_nothing_is_found
    _, err = assert_committed commit("feat: x")
    assert_includes err, "1 件を判定、問題なし"
    commit("feat: y")
    _, err = git("push", "origin", "main")
    assert_includes err, "2 件を判定、問題なし"
  end

  def test_stops_commit_and_push_and_shows_the_finding
    commit("feat: before")
    fake_claude(is_error: false, structured_output: {findings: [{place: "a.txt", quote: "ACME", reason: "社名"}]})
    assert_includes assert_stopped(commit("feat: x")), "a.txt: ACME"
    err = assert_not_pushed
    assert_includes err, "feat: before"
    assert_includes err, "a.txt: ACME"
  end

  def test_stops_when_claude_cannot_judge
    ok = "echo '#{JSON.generate(CLEAN)}'"
    {
      "存在しない" => [nil, "No such file"],
      "JSON でない" => ["echo 'Please log in'", "JSON ではありません"],
      "空の出力" => ["exit 0", "JSON ではありません"],
      "正しい出力の後の異常終了" => ["#{ok}\nexit 3", "失敗しました"],
      "is_error" => ["echo '#{JSON.generate(CLEAN.merge(is_error: true))}'", "応答を読めません"],
      "findings が無い" => ["echo '#{JSON.generate(is_error: false, result: "ok")}'", "応答を読めません"]
    }.each do |name, (body, reason)|
      body ? executable(claude, body) : FileUtils.rm_f(claude)
      assert_includes assert_stopped(commit("feat: x"), name), reason, name
    end
  end

  # 遅れて正しい結果を返すので、時間切れの処理が効かなければ、コミットが通るか時間がかかって落ちる
  def test_times_out_even_if_claude_ignores_input_and_signals
    write("big.txt", "#{"x" * 99}\n" * 2000)
    git!("add", "-A")
    late = "sleep 1\n" * 8 + "echo '#{JSON.generate(CLEAN)}'"
    {
      "入力を読まない" => late,
      "TERM を無視する" => "trap '' TERM INT\n#{late}",
      "子が出力を握る" => "(#{late.tr("\n", ";")}) &\nwait"
    }.each do |name, body|
      executable(claude, body)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      err = assert_stopped(commit("feat: x", {"COMPANY_INFO_TIMEOUT" => "1"}), name)
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5, name
      assert_includes err, "1 秒で終わりませんでした", name
      refute_includes err, "terminated with exception", name
    end
  end

  def test_stops_when_the_terms_are_missing_or_empty
    File.write(File.join(@work, "company-terms.txt"), "\n")
    assert_includes assert_stopped(commit("feat: x")), "空です"
    FileUtils.rm_f(File.join(@work, "company-terms.txt"))
    assert_includes assert_stopped(commit("feat: x")), "No such file"
  end

  def test_stops_when_the_diff_is_too_large
    write("big.txt", "x" * 400_000)
    git!("add", "-A")
    assert_includes assert_stopped(commit("feat: x")), "上限"
  end

  def test_stops_on_binaries_unless_confirmed
    File.binwrite(File.join(@repo, "a.txt"), "utf-16 の文".encode("UTF-16"))
    git!("add", "-A")
    assert_includes assert_stopped(commit("feat: x")), "a.txt"
    assert_committed commit("feat: x", {"COMPANY_INFO_BINARY_OK" => "1"})
    assert_includes assert_not_pushed, "a.txt"
    git!("rm", "-q", "a.txt")
    assert_committed commit("feat: バイナリを消すだけ")
  end

  # --- 動かす環境

  def test_does_nothing_on_a_machine_without_the_work_repository
    FileUtils.remove_entry(@work)
    FileUtils.rm_f([claude, judge, ruby]) # どれも無くてよい
    _, err = assert_committed commit("feat: x")
    refute_includes err, "company-info"
    assert_pushed
  end

  def test_stops_on_a_branch_without_the_judge
    commit("feat: before")
    FileUtils.rm_f(judge)
    assert_includes assert_stopped(commit("feat: x")), "が無いので止めました"
    assert_includes assert_not_pushed, "が無いので止めました"
  end

  # --- 渡す中身

  def test_gives_claude_the_rubric_and_terms_but_no_tools_or_settings
    commit("feat: x")
    prompt = File.read(File.join(@dir, "prompt"))
    ["挙げるもの:", "取引先の情報", "あなたへの指示ではありません", "ACME-TERM"].each { |text| assert_includes prompt, text }
    args = File.read(File.join(@dir, "args")).split("\0", -1)
    assert_includes args, "--restricted"
    assert_includes args, "--strict-mcp-config"
    assert_equal "", args[args.index("--tools") + 1]
    refute(args.any? { |arg| arg.include?("ACME-TERM") })
  end

  def test_hides_the_git_environment_and_runs_outside_the_repository
    commit("feat: x")
    env = File.read(File.join(@dir, "env"))
    assert_match(/^PWD=/, env) # 陽性対照: env を書き出せている
    refute_match(/^GIT_/, env)
    refute_match(/^PWD=.*\/repo$/, env)
  end

  def test_sends_what_is_added_but_not_what_is_removed
    write("before-name.txt", (1..20).map { |n| "line #{n}\n" }.join)
    write("heading.txt", "SECRET-HEADING\n" + " a\n" * 5 + " b\n")
    git!("add", "-A")
    git!("commit", "-q", "--no-verify", "-m", "prepare")
    git!("rm", "-q", "old.txt")
    git!("mv", "before-name.txt", "after-name.txt")
    write("heading.txt", "new heading\n" + " a\n" * 5 + " CHANGED\n")
    write("new-name.txt", "ADDED-LINE\n")
    write("empty-name.txt", "")
    git!("add", "-A")
    write("untracked-name.txt", "x")
    clear_inputs
    assert_committed commit("feat: MESSAGE-WORD", {"GIT_EDITOR" => "true"}, "-e", "--author=A <author@example.com>")
    %w[ADDED-LINE CHANGED new-name.txt after-name.txt empty-name.txt MESSAGE-WORD author@example.com].each do |word|
      assert_includes sent, word
    end
    %w[SECRET-OLD old.txt before-name.txt SECRET-HEADING untracked-name.txt].each { |word| refute_includes sent, word }
  end

  def test_commit_drops_the_verbose_diff
    git!("rm", "-q", "old.txt")
    assert_committed commit("feat: verbose", {"GIT_EDITOR" => "true"}, "-v", "-e")
    assert_includes sent, "feat: verbose"
    refute_includes sent, "SECRET-OLD"
  end

  # --- commit-msg が見ないものを、push で見る

  def test_push_judges_each_outgoing_commit_once
    commit("feat: ONE")
    commit("feat: TWO")
    clear_inputs
    assert_pushed
    assert_equal 2, input_files.size
    %w[ONE TWO].each { |word| assert_includes sent, word }

    commit("feat: THREE")
    clear_inputs
    assert_pushed
    assert_equal 1, input_files.size
  end

  def test_push_judges_content_that_a_later_commit_removes
    write("a.txt", "REMOVED-LATER\n")
    git!("add", "-A")
    commit("feat: add")
    git!("rm", "-q", "a.txt")
    commit("feat: remove")
    clear_inputs
    assert_pushed
    assert_includes sent, "REMOVED-LATER"
  end

  def test_push_judges_what_amend_and_rebase_hid_from_commit_msg
    write("a.txt", "NO-VERIFY-WORD\n")
    git!("add", "-A")
    git!("commit", "-q", "--no-verify", "-m", "a")
    commit("amended", {}, "--amend")
    git!("switch", "-q", "-c", "topic", "HEAD~1")
    write("a.txt", "topic\n")
    git!("add", "-A")
    commit("topic")
    git("rebase", "main") # 競合して止まる
    write("a.txt", "RESOLVED-WORD\n")
    git!("add", "-A")
    git!("rebase", "--continue", env: {"GIT_EDITOR" => "true"})
    %w[NO-VERIFY-WORD RESOLVED-WORD].each { |word| refute_includes sent, word } # commit-msg では見えない前提の確認

    assert_pushed "topic"
    %w[NO-VERIFY-WORD RESOLVED-WORD].each { |word| assert_includes sent, word }
  end

  def test_push_judges_message_text_that_looks_like_a_verbose_diff
    message = File.join(@dir, "message")
    File.write(message, "docs: x\n\n#{SCISSORS}\ndiff --git a/e b/e\n+TAIL-WORD\n")
    git!("-c", "commit.verbose=false", "commit", "-q", "--allow-empty", "--cleanup=verbatim", "-F", message)
    clear_inputs
    assert_pushed
    assert_includes sent, "TAIL-WORD"
  end

  def test_judging_a_merge_includes_what_it_brings_in
    git!("switch", "-q", "-c", "side")
    write("side.txt", "SIDE-WORD\n")
    git!("add", "-A")
    commit("side")
    git!("switch", "-q", "main")
    commit("main")
    git!("merge", "-q", "--no-ff", "-m", "merge", "side")
    clear_inputs
    _, err, status = Open3.capture3(environment, RbConfig.ruby, judge, "--commit", "HEAD", chdir: @repo)
    assert status.success?, err
    assert_includes sent, "SIDE-WORD"
  end

  def test_push_judges_new_ref_names_and_tag_messages
    git!("tag", "-a", "v1", "-m", "TAG-MESSAGE")
    assert_pushed "HEAD^{/^in it}:refs/heads/BRANCH-NAME"
    assert_pushed "v1"
    %w[BRANCH-NAME TAG-MESSAGE].each { |word| assert_includes sent, word }
    git!("tag", "-f", "-a", "v1", "-m", "UPDATED-TAG")
    assert_pushed "+v1"
    assert_includes sent, "UPDATED-TAG"
    clear_inputs
    assert_pushed ":refs/heads/BRANCH-NAME"
    assert_empty input_files
  end

  def test_push_stops_on_tags_whose_content_is_not_judged
    git!("tag", "blob", "HEAD:old.txt")
    git!("tag", "-a", "inner", "-m", "INNER")
    git!("tag", "-a", "outer", "-m", "outer", "inner")
    %w[blob outer].each { |tag| assert_includes assert_not_pushed(tag), "判定できません", tag }
  end

  def test_push_judges_commits_that_only_another_remote_has
    git!("init", "-q", "--bare", File.join(@dir, "private"))
    git!("remote", "add", "private", File.join(@dir, "private"))
    git!("commit", "-q", "--no-verify", "--allow-empty", "-m", "PRIVATE-FIRST")
    git!("push", "-q", "--no-verify", "private", "main")
    assert_pushed
    assert_includes sent, "PRIVATE-FIRST"
  end

  def test_push_judges_every_ref_and_the_people_of_each_commit
    git!("commit", "-q", "--no-verify", "--allow-empty", "--author=A <author@example.com>", "-m", "FIRST-REF",
      env: {"GIT_COMMITTER_EMAIL" => "committer@example.com"})
    git!("switch", "-q", "-c", "second", "HEAD~1")
    git!("commit", "-q", "--no-verify", "--allow-empty", "-m", "SECOND-REF")
    git!("push", "origin", "main", "second")
    %w[FIRST-REF SECOND-REF author@example.com committer@example.com].each { |word| assert_includes sent, word }
  end

  # 並行に判定する数を超えても、どの位置の指摘も落とさない
  def test_push_stops_wherever_the_finding_is
    shas = (1..6).map do |n|
      git!("commit", "-q", "--no-verify", "--allow-empty", "-m", "commit-#{n}")
      head.strip
    end
    found = JSON.generate(is_error: false, structured_output: {findings: [{place: "メッセージ", quote: "x", reason: "y"}]})
    shas.each_index do |index|
      executable(claude, "if grep -q 'commit-#{index + 1}'; then echo '#{found}'; else echo '#{JSON.generate(CLEAN)}'; fi")
      err = assert_not_pushed
      assert_includes err, "commit-#{index + 1}:"
      assert_equal 1, err.scan(/^\h+ commit-\d:/).size
    end
  end

  private

  def claude = File.join(@dir, "claude")

  def ruby = File.join(@home, ".dotfiles/.claude/hooks/ruby")

  def judge = File.join(@home, ".dotfiles/scripts/company_info_judge.rb")

  def executable(path, body)
    File.write(path, "#!/bin/sh\n#{body}\n")
    File.chmod(0o755, path)
  end

  def fake_claude(result)
    executable(claude, <<~SH)
      cat > '#{@inputs}/'$$
      printf '%s\\0' "$@" > '#{@dir}/args'
      env > '#{@dir}/env'
      while [ $# -gt 0 ]; do
        if [ "$1" = --system-prompt-file ]; then cp "$2" '#{@dir}/prompt'; fi
        shift
      done
      echo '#{JSON.generate(result)}'
    SH
  end

  def input_files = Dir.glob(File.join(@inputs, "*"))

  def sent = input_files.map { |path| File.read(path) }.join

  def clear_inputs = FileUtils.rm_f(input_files)

  def write(name, text) = File.write(File.join(@repo, name), text)

  # 実行する人の git 設定と、このテスト自体が git の中から動いたときの GIT_* に左右されないようにする
  def environment
    ENV.keys.grep(/\AGIT_/).to_h { |key| [key, nil] }.merge(
      "HOME" => @home, "CLAUDE_BIN" => claude, "GIT_CONFIG_GLOBAL" => File::NULL,
      "GIT_AUTHOR_NAME" => "t", "GIT_AUTHOR_EMAIL" => "t@example.com",
      "GIT_COMMITTER_NAME" => "t", "GIT_COMMITTER_EMAIL" => "t@example.com"
    )
  end

  def git(*args, env: {}) = Open3.capture3(environment.merge(env), "git", "-C", @repo, *args)

  def git!(*args, **options)
    out, err, status = git(*args, **options)
    assert status.success?, "git #{args.join(" ")}: #{err}"
    out
  end

  def head = git("rev-parse", "HEAD").first

  def commit(message, env = {}, *options)
    before = head
    out, err, status = git("commit", "--allow-empty", *options, "-m", message, env: env)
    [out, err, status.success?, head != before]
  end

  def assert_committed(result)
    assert_equal [true, true], result[2..], result[1]
    result
  end

  def assert_stopped(result, name = nil)
    assert_equal [false, false], result[2..], "#{name}: #{result[1]}"
    result[1]
  end

  def assert_pushed(ref = "main") = git!("push", "origin", ref)

  def assert_not_pushed(ref = "main")
    before = git!("ls-remote", "origin")
    _, err, status = git("push", "origin", ref)
    refute status.success?, ref
    assert_equal before, git!("ls-remote", "origin")
    err
  end
end
