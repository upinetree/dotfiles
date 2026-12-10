# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "open3"
require "rbconfig"

# bash-command-guard.rb を PreToolUse と同じ形の JSON で起動し、差し戻すか（deny）通すか（pass）を見る。
# pass には、禁止の語を実行しない形で含むもの（コミットメッセージ・heredoc・grep の引数）と、
# 値を取るフラグの値に禁止の文字が入るものを置く。文字列の一致で判定すると誤って止める形である
class BashCommandGuardTest < Minitest::Test
  HOOK = File.expand_path("../bash-command-guard.rb", __dir__)

  def run_hook(cmd)
    out, err, status = Open3.capture3(RbConfig.ruby, HOOK, stdin_data: JSON.generate(tool_name: "Bash", tool_input: {command: cmd}))
    assert status.success?, "hook exited #{status.exitstatus}: #{cmd}"
    # フックは例外を通す側に倒して stderr に書くので、stderr が空でなければ判定せずに素通りしている
    assert_empty err, "hook raised: #{cmd}"
    out.strip.empty? ? [:pass, nil] : JSON.parse(out).dig("hookSpecificOutput").values_at("permissionDecision", "permissionDecisionReason").then { |d, r| [d.to_sym, r] }
  end

  def assert_all(expect, cmds, reason: nil)
    wrong = cmds.reject do |cmd|
      decision, text = run_hook(cmd)
      decision == expect && (reason.nil? || text.include?(reason))
    end
    assert_empty wrong, "expected #{expect}:\n#{wrong.map(&:inspect).join("\n")}"
  end

  def test_deny_sed_in_place
    assert_all(:deny, [
      %(sed -i '' 's/a/b/' f.txt),
      %(sed -i.bak s/a/b/ f.txt),
      %(sed --in-place s/a/b/ f.txt),
      %(gsed --in-pl=.bak s/a/b/ f.txt),
      %(sed -Ei 's/a/b/' f.txt),
      %(sed -n -i p f.txt),
      %(/usr/bin/sed -i s/a/b/ f.txt),
      %(cat f.txt && sed -i s/a/b/ f.txt),
      %(find . -name '*.rb' -exec sed -i '' s/a/b/ {} +),
      %(ls | xargs -n 1 sed -i s/a/b/),
      %(env LANG=C sed -i s/a/b/ f.txt)
    ], reason: "Edit ツール")
  end

  def test_deny_git_commit_all
    assert_all(:deny, [
      %(git commit -a -m x),
      %(git commit -am x),
      %(git commit -vam x),
      %(git commit --all -m x),
      %(git commit --amend -a --no-edit),
      %(git -C ~/.dotfiles commit -am x),
      %(git -c user.name=x commit -a)
    ], reason: "git diff --staged")
  end

  def test_deny_gh_pr_create_without_draft
    assert_all(:deny, [
      %(gh pr create --title t --body b),
      %(gh pr create -t draft -b done),
      %(gh pr create --draft=false -t t),
      %(gh pr create -d=false -t t),
      %(gh pr new -f),
      %(git push -u origin x && gh pr create -f)
    ], reason: "--draft")
  end

  def test_pass
    assert_all(:pass, [
      %(sed -n 1,20p f.txt),
      %(sed -e 's/-i/x/' f.txt),
      %(sed 's/a/-i/' f.txt),
      %(sed -f fix.sed f.txt > out.txt),
      %(grep -n "sed -i" f.txt),
      %(echo 'sed -i x f'),
      %(ruby -e 'system("sed -i x f")'),
      %(git commit -m "sed -i と git commit -a を hook で止める"),
      %(git commit -m -a),
      %(git commit -F msg.txt),
      %(git commit --allow-empty -m x),
      %(git commit -m x -- a.rb),
      %(git -c core.x=a commit -m x),
      %(git add -A),
      %(git add --all),
      %(git log --all --oneline),
      "git commit -F - <<'EOF'\nfix: -a や -am を使わない\n\ngh pr create は --draft で\nEOF",
      "cat <<'EOF'\nsed -i '' s/a/b/ f\nEOF",
      %(gh pr create --draft -t t -b b),
      %(gh pr create -d -t t),
      %(gh pr create -fd),
      %(gh pr create --draft=true -f),
      %(gh pr create --dry-run -t t),
      %(gh pr view 1),
      %(gh pr list --state open),
      # 値が実行時に決まる引数は読めないので通す
      %(gh pr create $FLAGS),
      %(git commit $ARGS)
    ])
  end

  # shfmt が bash として読めない構文（zsh だけの書き方）は判定せずに通す。止めすぎない側に倒した仕様を固定する
  def test_unparseable_passes
    assert_all(:pass, [%(sed -i s/a/b/ f.txt; print ${(j:,:)arr})])
  end
end
