# frozen_string_literal: true

require "minitest/autorun"
require "fileutils"
require "json"
require "open3"
require "tmpdir"

# 使い捨てのリポジトリに commit-msg hook を張り、実際にコミットして止まるかを見る。claude は偽物に差し替える。
# ここで確かめるのは、判定の結果がコミットの成否につながること、判定できないときに止まること、渡す中身。
# LLM の判定そのものは対象外（company_info_judge.rb --commit <rev> を過去のコミットにかけて確かめる）
class CompanyInfoJudgeTest < Minitest::Test
  SCRIPT = File.expand_path("../company_info_judge.rb", __dir__)

  def setup
    @dir = Dir.mktmpdir
    @repo = File.join(@dir, "repo")
    @terms = File.join(@dir, "terms")
    FileUtils.mkdir_p([@repo, @terms])
    File.write(File.join(@terms, "company-terms.txt"), "社名: ACME-TERM\n")
    git("init", "-q")
    write("old.txt", "SECRET-OLD\n")
    git("add", "-A")
    git("commit", "-q", "-m", "init")
    hook = File.join(@repo, ".git/hooks/commit-msg")
    FileUtils.mkdir_p(File.dirname(hook))
    File.write(hook, "#!/bin/sh\nexec '#{RbConfig.ruby}' '#{SCRIPT}' \"$1\"\n")
    File.chmod(0o755, hook)
    fake_claude(findings: [])
  end

  def teardown = FileUtils.remove_entry(@dir)

  def test_passes_when_nothing_is_found
    assert_committed commit("feat: x")
  end

  def test_stops_and_shows_the_finding
    fake_claude(findings: [{place: "a.txt", quote: "ACME", reason: "社名"}])
    _, err = assert_stopped commit("feat: x")
    assert_includes err, "a.txt: ACME"
  end

  def test_stops_when_claude_cannot_judge
    {
      "存在しない" => nil,
      "JSON でない" => "echo 'Please log in'",
      "空の出力" => "exit 1",
      "is_error" => "echo '#{JSON.generate(is_error: true, result: "limit", structured_output: {findings: []})}'",
      "findings が無い" => "echo '#{JSON.generate(is_error: false, result: "ok")}'",
      "終わらない" => "sleep 30"
    }.each do |name, body|
      body ? fake_claude_body("cat > /dev/null\n#{body}") : FileUtils.rm_f(claude)
      _, err = assert_stopped commit("feat: x", "COMPANY_INFO_TIMEOUT" => "1"), name
      assert_includes err, "判定できなかった", name
    end
  end

  def test_stops_when_the_terms_are_missing_or_empty
    File.write(File.join(@terms, "company-terms.txt"), "\n")
    assert_stopped commit("feat: x")
    FileUtils.rm(File.join(@terms, "company-terms.txt"))
    assert_stopped commit("feat: x")
  end

  def test_skips_on_a_machine_without_the_work_repository
    fake_claude(findings: [{place: "a", quote: "b", reason: "c"}])
    _, err = assert_committed commit("feat: x", "COMPANY_TERMS_REPO" => File.join(@dir, "none"))
    assert_includes err, "省きます"
  end

  def test_stops_when_the_diff_is_too_large
    write("big.txt", "x" * 400_000)
    git("add", "-A")
    assert_stopped commit("feat: x")
  end

  def test_sends_additions_paths_and_message_but_not_deletions
    git("rm", "-q", "old.txt")
    write("new-name.txt", "ADDED-LINE\n")
    git("add", "-A")
    assert_committed commit("feat: MESSAGE-WORD")
    input = File.read(File.join(@dir, "input"))
    %w[ADDED-LINE new-name.txt MESSAGE-WORD].each { |word| assert_includes input, word }
    refute_includes input, "SECRET-OLD"
    assert_includes File.read(File.join(@dir, "args")), "ACME-TERM"
  end

  def test_hides_the_git_environment_and_runs_outside_the_repository
    assert_committed commit("feat: x")
    env = File.read(File.join(@dir, "env"))
    assert_includes env, "PWD=" # 陽性対照: env を書き出せている
    refute_match(/^GIT_/, env)
    refute_match(/^PWD=.*\/repo$/, env)
  end

  private

  def claude = File.join(@dir, "claude")

  def fake_claude(findings:)
    out = JSON.generate(is_error: false, structured_output: {findings: findings})
    fake_claude_body("cat > '#{@dir}/input'\nprintf '%s\\n' \"$@\" > '#{@dir}/args'\nenv > '#{@dir}/env'\ncat <<'JSON'\n#{out}\nJSON")
  end

  def fake_claude_body(body)
    File.write(claude, "#!/bin/sh\n#{body}\n")
    File.chmod(0o755, claude)
  end

  def write(name, text) = File.write(File.join(@repo, name), text)

  def git(*args, env: {})
    Open3.capture3({"CLAUDE_BIN" => claude, "COMPANY_TERMS_REPO" => @terms}.merge(env),
      "git", "-C", @repo, "-c", "user.name=t", "-c", "user.email=t@example.com", *args)
  end

  def commit(message, env = {})
    before = count
    out, err, status = git("commit", "--allow-empty", "-m", message, env: env)
    [out, err, status.success?, count - before]
  end

  def count = git("rev-list", "--count", "HEAD").first.to_i

  def assert_committed(result)
    assert_equal [true, 1], result[2..], result[1]
    result
  end

  def assert_stopped(result, name = nil)
    assert_equal [false, 0], result[2..], "#{name}: #{result[1]}"
    result
  end
end
