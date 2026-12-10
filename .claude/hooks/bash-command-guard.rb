#!/usr/bin/env ruby
# frozen_string_literal: true

# PreToolUse(Bash) hook: CLAUDE.md に文章で書いていた禁止のうち、コマンドの形で見分けられる 3 つを差し戻す（deny）。
#
#   - sed -i（--in-place も）: GNU と BSD で -i の引数の取り方が違い、BSD で -i '' がエラーを出しつつ
#     後ろのファイル引数は処理する（部分適用）。エラーを未実行と読んで再実行すると二重に適用される
#   - git commit -a / --all（-am のようにまとめた形も）: ユーザーが同じツリーを並行して編集していることがあり、
#     その未コミット変更や無関係な差分を巻き込む
#   - draft でない gh pr create: draft でない PR は作った時点で CODEOWNERS などへレビュー依頼の通知が飛び、
#     後から draft に戻しても、すでに購読した人への通知は止まらない
#
# 文章の規則は読み落とされるので、形で決まるものはここで止める。ask でなく deny にするのは、どれも代わりの
# 手段があり、人に確認させる判断が残らないため。Codex の PreToolUse も deny を受け取る（0.156 は ask を受け付けない）。
#
# 実行されるコマンド呼び出しだけを見る。コミットメッセージ・heredoc・grep のパターンに書いた sed -i などで
# 止めないよう、コマンドの読み分けは shfmt の構文木に任せる（gh-api-patch-guard.rb と同じ理由）。
# bash -c '...'・eval・変数に入れたコマンドは見ない。抜け道を塞ぐガードではなく、普段の書き方の取りこぼしを
# 止めるもの。shfmt が無い・構文を読めない・フックが例外で止まったときは何もせず通す。
#
# 入力 : stdin に PreToolUse の JSON（.tool_input.command を使う）
# 出力 : 止めるときは permissionDecision=deny を JSON で stdout。それ以外は無出力 exit 0。

require "json"
require "open3"

SHFMT_CANDIDATES = ["shfmt", "/opt/homebrew/bin/shfmt", "/usr/local/bin/shfmt", "/home/linuxbrew/.linuxbrew/bin/shfmt"].freeze

REASONS = {
  sed: "sed -i（--in-place）でファイルを書き換えず、Edit ツールで編集してください。" \
       "GNU と BSD で -i の引数の取り方が違い、BSD では -i '' がエラーを出しつつ後ろのファイル引数は処理するため、" \
       "エラーを未実行と読んで再実行すると二重に適用されます。一括置換が要るなら、件数を確かめてから 1 回だけ書き込むスクリプトにしてください",
  commit: "git commit -a / --all を使わず、git add <path> で対象のファイルを明示してステージし、" \
          "git diff --staged で中身を確かめてからコミットしてください。同じツリーをユーザーが並行して編集していることがあり、" \
          "-a はその未コミット変更や無関係な差分を巻き込みます",
  pr: "gh pr create に --draft を付けて、draft で作ってください。draft でない PR は作った時点で CODEOWNERS などへ" \
      "レビュー依頼の通知が飛び、後から draft に戻しても止まりません。ready にする（gh pr ready）のは、" \
      "ユーザーが中身を確かめて ready にするよう言ったときだけです"
}.freeze

def shfmt_ast(cmd)
  SHFMT_CANDIDATES.each do |bin|
    out, _err, status = Open3.capture3(bin, "--to-json", "-ln", "bash", stdin_data: cmd)
    # LANG の無い hook 環境では出力が US-ASCII として読まれ、日本語を含むコマンドで JSON.parse が落ちる
    return status.success? ? JSON.parse(out.force_encoding(Encoding::UTF_8)) : nil
  rescue Errno::ENOENT
    next
  end
  nil
end

def each_call(node, &block)
  case node
  when Hash
    yield node if node["Type"] == "CallExpr"
    node.each_value { |v| each_call(v, &block) }
  when Array
    node.each { |v| each_call(v, &block) }
  end
end

# 語をシェルが渡す文字列にする。変数展開などで値が文字列から決まらない語は nil。
# shfmt は空の値（'' など）の Value を JSON から省くので、無ければ空文字として読む
def word_text(word)
  word.fetch("Parts", []).each_with_object(+"") do |part, text|
    case part["Type"]
    when "Lit" then text << part["Value"].to_s.gsub("\\\n", "").gsub(/\\(.)/m, '\1')
    when "SglQuoted"
      return nil if part["Dollar"]
      text << part["Value"].to_s
    when "DblQuoted"
      part.fetch("Parts", []).each do |inner|
        return nil unless inner["Type"] == "Lit"
        text << inner["Value"].to_s.gsub(/\\([$`"\\\n])/) { ($1 == "\n") ? "" : $1 }
      end
    else
      return nil
    end
  end
end

# 前に置くだけのコマンド（env・xargs・find -exec など）を外して、実行される本体の語の並びを返す
def commands_in(words)
  return [] if words.empty? || words[0].nil?

  name = File.basename(words[0])
  rest = words[1..]
  case name
  when "command", "nohup", "time"
    commands_in(rest.drop_while { |w| w.nil? || w.start_with?("-") })
  when "env"
    commands_in(rest.drop_while { |w| w.nil? || w.start_with?("-") || w.match?(/\A\w+=/) })
  when "xargs"
    i = 0
    while i < rest.size && rest[i]&.start_with?("-")
      i += 1 if %w[-I -L -n -P -s -E -d -a].include?(rest[i])
      i += 1
    end
    commands_in(rest[i..] || [])
  when "find"
    result = []
    rest.each_with_index do |w, i|
      next unless %w[-exec -execdir -ok -okdir].include?(w)
      body = rest[(i + 1)..].take_while { |x| x != ";" && x != "+" }
      result.concat(commands_in(body))
    end
    result
  else
    [words]
  end
end

def sed_in_place?(args)
  skip = false
  args.each do |a|
    if skip
      skip = false
      next
    end
    next if a.nil?
    break if a == "--"

    if a.start_with?("--")
      name = a.split("=", 2)[0]
      # GNU の長いオプションは一意な前方一致でも受け付ける（--i だけで --in-place になる）
      return true if name.size >= 3 && "--in-place".start_with?(name)
      skip = true if %w[--expression --file --line-length].include?(name) && !a.include?("=")
    elsif a.start_with?("-") && a.size > 1
      a[1..].each_char.with_index(1) do |c, idx|
        return true if c == "i"
        next unless %w[e f l].include?(c)
        skip = true if idx == a.size - 1
        break
      end
    end
  end
  false
end

GIT_GLOBAL_VALUE = %w[-C -c --git-dir --work-tree --namespace --config-env].freeze
COMMIT_VALUE_LONG = %w[--message --file --reuse-message --reedit-message --fixup --squash --author --date
  --template --cleanup --trailer --pathspec-from-file].freeze

def git_commit_all?(args)
  i = 0
  i += GIT_GLOBAL_VALUE.include?(args[i]) ? 2 : 1 while i < args.size && args[i]&.start_with?("-")
  return false unless args[i] == "commit"

  skip = false
  args[(i + 1)..].each do |a|
    if skip
      skip = false
      next
    end
    next if a.nil?
    break if a == "--"

    if a.start_with?("--")
      name = a.split("=", 2)[0]
      return true if name == "--all"
      skip = true if COMMIT_VALUE_LONG.include?(name) && !a.include?("=")
    elsif a.start_with?("-") && a.size > 1
      a[1..].each_char.with_index(1) do |c, idx|
        return true if c == "a"
        # -u と -S は値を続けて書く形だけを取るので、残りを値として読み飛ばす
        break if %w[u S].include?(c)
        next unless %w[m F C c t].include?(c)
        skip = true if idx == a.size - 1
        break
      end
    end
  end
  false
end

PR_VALUE_SHORT = %w[a B b F H l m p r T t R].freeze
PR_VALUE_LONG = %w[--assignee --attach --base --body --body-file --head --label --milestone --project
  --recover --reviewer --template --title --repo].freeze

# pflag の ParseBool と同じ値を受け付ける
def flag_bool(value)
  return true if value.nil?
  return true if %w[1 t T TRUE true True].include?(value)
  return false if %w[0 f F FALSE false False].include?(value)
  nil
end

def gh_pr_create_ready?(args)
  return false unless args[0] == "pr" && %w[create new].include?(args[1])

  draft = false
  skip = false
  args[2..].each do |a|
    if skip
      skip = false
      next
    end
    return false if a.nil?
    break if a == "--"

    if a.start_with?("--")
      name, value = a.split("=", 2)
      # --dry-run は PR を作らない
      return false if name == "--dry-run" && flag_bool(value)
      draft = flag_bool(value) if name == "--draft"
      skip = true if PR_VALUE_LONG.include?(name) && value.nil?
    elsif a.start_with?("-") && a.size > 1
      body = a[1..]
      body.each_char.with_index(1) do |c, idx|
        if c == "d"
          draft = (body[idx] == "=") ? flag_bool(body[(idx + 1)..]) : true
          break if body[idx] == "="
          next
        end
        next unless PR_VALUE_SHORT.include?(c)
        skip = true if idx == body.size
        break
      end
    end
  end
  draft != true
end

def violations(call)
  words = call.fetch("Args", []).map { |w| word_text(w) }
  commands_in(words).filter_map do |cmd|
    args = cmd[1..]
    case File.basename(cmd[0])
    when "sed", "gsed" then :sed if sed_in_place?(args)
    when "git" then :commit if git_commit_all?(args)
    when "gh" then :pr if gh_pr_create_ready?(args)
    end
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    data = JSON.parse($stdin.read.force_encoding(Encoding::UTF_8).scrub)
    cmd = data.dig("tool_input", "command").to_s
    exit 0 unless cmd.match?(/sed|commit|\bpr\b/)

    ast = shfmt_ast(cmd)
    exit 0 if ast.nil?

    found = []
    each_call(ast) { |call| found.concat(violations(call)) }
    exit 0 if found.empty?

    puts JSON.generate(
      hookSpecificOutput: {
        hookEventName: "PreToolUse",
        permissionDecision: "deny",
        permissionDecisionReason: found.uniq.map { |k| REASONS.fetch(k) }.join("\n")
      }
    )
    exit 0
  rescue SystemExit
    raise
  rescue => e
    # 通す側に倒すが、フックの不具合で黙って素通りしていることがテストで見えるよう stderr に残す
    warn "bash-command-guard: #{e.class}: #{e.message}"
    exit 0
  end
end
