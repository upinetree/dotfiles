#!/usr/bin/env ruby
# frozen_string_literal: true

# PreToolUse(Bash) hook: `gh api` の書き込みと、ローカルのファイルを外へ送りうる形に確認を出す。
# PATCH のうち issue / PR の本文とコメントの本文の書き換えは確認なしで通す。
#
# 背景: 以前は settings.json の ask ルール `Bash(gh api *-X PATCH*)` で PATCH を一律に
# 確認していた。ask ルールは allow ルールより先に評価され、具体的な allow でも
# フックの allow でも上書きできない（permissions の "Manage permissions" と
# "Extend permissions with hooks"）。除外を書く構文も無いため、ask ルールを外して
# 判定をこのフックに移した。フックが返す ask は auto mode でも確認を出す。
#
# 受け持つ範囲: allow `Bash(gh api:*)` に一致して auto mode の分類器を通らないもの、つまり
# gh api として実行されるコマンド呼び出しだけを判定する。コミットメッセージや heredoc の本文に
# 書いた gh api は実行されないので見ない。bash -c '...'・eval・$G api のように gh を文字列や
# 変数で隠す形は allow ルールに一致しないので、分類器に任せる。
#
# 引数に変数展開・コマンド置換（$(...) と `...`）・$'...' を含む gh api も、Claude Code は allow
# ルールで許可せず分類器に回すので、判定せずに通す。フックが ask を返すと分類器の前に確認が出て、
# 値を直書きした for ループの読み取りまで止めていた。一方 $((...)) の算術展開は allow ルールに
# 一致して分類器を通らないので、確認に回す側に残す。この振り分けはドキュメントに書かれておらず、
# Claude Code 2.1.316 で、同じコマンドの展開ありと展開なしを実行し、transcript の
# permissionDecision.reasonType（classifier か subcommandResults か）を比べて確かめた。版を上げて
# 疑わしくなったら同じ方法で測り直す。
#
# 前に置く代入も同じ線で分ける。値に展開・置換があれば分類器に回り、値を直書きした代入は確認に
# 回す。Claude Code は LANG のような一部の変数の代入を外して allow ルールと照合するので、
# LANG=C gh api ... は分類器を通らない。外す変数の一覧は公開されていないので、名前では分けない
# （2.1.319 で LANG=C と LANG=$(echo C) を比べて確かめた）。
#
# コマンドの読み分けは shfmt の構文木に任せる。heredoc・コメント・行継続・引用符をこのフックで
# 真似て読むと、真似きれなかった所でシェルとの解釈がずれ、実行される gh api を見落とし続けた。
# shfmt が無い・構文を読めない（zsh だけの書き方など）ときは、gh api らしい文字列があれば確認に回す。
#
# 通すもの:
#   - GET・HEAD（-X GET にフィールドを付けた検索も含む）
#   - gh api graphql の読み取り。GraphQL は書き込みに mutation キーワードが要るので、
#     クエリにその語が無ければ読み取りとみなす
#   - 次のエンドポイントへの PATCH で、送るフィールドが body だけのもの
#       repos/<o>/<r>/issues/<n>            issue の本文
#       repos/<o>/<r>/pulls/<n>             PR の本文
#       repos/<o>/<r>/issues/comments/<id>  issue・PR の会話のコメント
#     body だけに限るのは、同じエンドポイントで state・base・assignees なども変えられるため。
#     --input で渡すときは、scratchpad の中のファイルを絶対パスで渡し、その JSON のキーが body だけで、
#     gh api がコマンド全体で唯一の呼び出しのときに限る。ほかの呼び出しが同じコマンドにあると、
#     フックが読んだあと実行までにファイルが書き換わりうる
#
# 確認に回すもの:
#   - POST・PUT・DELETE。settings.json の ask ルール（`Bash(gh api *-X DELETE*)` など）にも
#     残しているが、文字列の一致なので -X=DELETE のような書き方を見落とす。-X を書かずに
#     フィールドを渡すと gh は POST にするので、REST へのその形も含める
#   - -F key=@<path> が Claude Code の scratchpad（/private/tmp/claude-<uid>/）の外のファイルを
#     読む形。allow `Bash(gh api:*)` のもとでは、~/.ssh などの中身を issue に書き込む流出の
#     経路になる。本文を長く書くときは scratchpad にファイルを置いて送る。共有の /tmp を
#     許さないのは、ほかのユーザーが symlink を仕込めるため。確認してから gh が読むまでに
#     自分の別のプロセスがファイルを差し替える形は防げない
#   - gh api graphql の query をファイルで渡す形。読み取りのクエリで確認を通したあと、
#     mutation に差し替えられる
#   - --hostname と URL のエンドポイント。GitHub 以外のホストへ送れる
#   - --input。上の条件に当たらなければ中身を確かめられない
#   - gh api の引数の算術展開（$((...))）と、gh を xargs などから呼ぶ形・GH_HOST=x のような値を
#     直書きした代入を前に置く形。実行される引数や送り先を文字列から読めない
#
# 差し戻すもの（deny。引用符で囲んで出し直させる）:
#   - gh api の引数の引用符の外のグロブ・ブレース展開（PAT?H、{PATCH,}）。展開後の引数が読めないのは
#     上と同じだが、確認を出しても判断の材料が無い。危ないのは一致や展開で引数が書き換わるときで、
#     その値は確認する人にも見えない。実際に出た確認は URL の ?ref= を引用符なしで書いたものばかりで、
#     引用符で囲めばエージェントだけで片が付く（2026-11 には、当時エージェントの zsh で有効だった
#     nomatch のせいで、承認した 6 回とも no matches found で実行されなかった）
#   - 上の確認に回す gh api を、ほかのコマンド（パイプ・;・&&・ループ・置換の中も含む）とまとめた形。
#     確認ダイアログには全体が出るので、人は送る中身を作る準備のスクリプトまで読まないと判断できない。
#     2026-12-15〜16（UTC）の --input の確認は 8 件中 5 件が、本文を作る python と PATCH を 1 つにまとめた
#     12〜25 行のコマンドで、2 か所への PATCH のうち理由に出たのは 1 つ目だけの回もあった。
#     単独で出し直させれば、ダイアログには gh api の 1 行だけが出る
#
# 入力 : stdin に PreToolUse の JSON（.tool_input.command を使う）
# 出力 : 確認に回すときは permissionDecision=ask、差し戻すときは deny を JSON で stdout。
#        それ以外は無出力 exit 0（無出力なら settings の allow `Bash(gh api:*)` で通る）。

require "json"
require "open3"

ALLOWED_ENDPOINT = %r{\A/?repos/[^/]+/[^/]+/(issues/\d+|pulls/\d+|issues/comments/\d+)\z}
# macOS では /tmp が /private/tmp への symlink なので、realpath で比べる
SCRATCHPAD_ROOT = "/private/tmp/claude-#{Process.uid}/"
# gh のプレースホルダー。シェルは , か .. を含まない { } を展開しないが、確実に安全なものだけ許す
GH_PLACEHOLDER = /\{(owner|repo|branch)\}/
# 引用符の外にあると zsh がブレース展開・グロブ・チルダ展開で語を書き換えうる文字
GLOB_CHARS = /[{}*?\[\]~]/
RAW_FIELD_FLAGS = %w[-f --raw-field].freeze
# -F / --field は値が @ で始まるとファイル（@- は stdin）から読む
FILE_FIELD_FLAGS = %w[-F --field].freeze
FIELD_FLAGS = (RAW_FIELD_FLAGS + FILE_FIELD_FLAGS).freeze
METHOD_FLAGS = %w[-X --method].freeze
# gh api の値を取るフラグと値を取らないフラグ。ここに無いフラグは読み違えうるので確認に回す
VALUE_FLAGS = (FIELD_FLAGS + METHOD_FLAGS + %w[-H --header --jq -q -t --template --hostname --cache -p --preview --input]).freeze
BOOL_FLAGS = %w[-i --include --paginate --slurp --silent --verbose --allow-escape-sequences].freeze
# hook は GUI から起動した Claude Code の PATH で動くので、Homebrew の既定の場所も探す
SHFMT_CANDIDATES = ["shfmt", "/opt/homebrew/bin/shfmt", "/usr/local/bin/shfmt", "/home/linuxbrew/.linuxbrew/bin/shfmt"].freeze

class Unreadable < StandardError; end

# 理由にはコマンドの語や例外のメッセージを埋め込むので、不正な UTF-8 を置き換えてから JSON にする。
# ここで例外が出るとフックが異常終了し、確認で済むコマンドまで止まる（settings の onFailure: block。
# block が無ければ、逆に allow で確認なしに通ってしまう）
def decide(decision, reason)
  reason = reason.dup.force_encoding(Encoding::UTF_8).scrub("?")
  puts JSON.generate(
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: decision,
      permissionDecisionReason: reason
    }
  )
  exit 0
end

# judge の中から判定を返す。コマンド全体の呼び出しを見終えてから、どれを返すかを決める
def ask(reason) = throw(:verdict, ["ask", reason])

def deny(reason) = throw(:verdict, ["deny", reason])

# gh api を含みうるかの粗い判定。含まなければ shfmt を起動せずに通す。引用符とバックスラッシュを
# 落として g"h" api も拾い、行継続（g\<改行>h）を消した形でも見る。ファイル名の gh-api-... は数えない
def mentions_gh_api?(cmd)
  [cmd, cmd.gsub("\\\n", "")].any? do |text|
    text.delete("'\"\\").scan(/(?<![\w-])gh(?![\w-])(?=\s*(\S*))/).flatten.any? { |t| t.match?(/\Aapi\b|[$`{}*?\[\]]/) }
  end
end

def shfmt_ast(cmd)
  SHFMT_CANDIDATES.each do |bin|
    out, err, status = Open3.capture3(bin, "--to-json", "-ln", "bash", stdin_data: cmd)
    # 出力は default external で読まれ、LANG の無い hook 環境では US-ASCII になる。
    # 日本語を含むコマンドで JSON.parse が InvalidByteSequenceError を投げ、読み取りまで確認に回っていた
    out.force_encoding(Encoding::UTF_8)
    err.force_encoding(Encoding::UTF_8)
    return JSON.parse(out) if status.success?

    raise Unreadable, "構文を shfmt が読めませんでした（#{err.lines.first.to_s.strip}。zsh だけの書き方など）"
  rescue Errno::ENOENT
    next
  end
  raise Unreadable, "構文を読む shfmt が見つかりませんでした（brew install shfmt で入ります）"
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

# 語の部品を、シェルが渡す文字列にする。変数展開・置換・$'...' のように文字列から値が決まらない
# 部品があれば dynamic、そのうち Claude Code が分類器に回す種類（冒頭のコメント）なら classified、
# 引用符の外にグロブ・ブレース展開・=cmd 展開になりうる文字があれば glob
def read_word(word)
  text = +""
  unquoted = +""
  dynamic = false
  classified = false
  word.fetch("Parts", []).each do |part|
    classified ||= classified_part?(part)
    case part["Type"]
    when "Lit"
      # shfmt は Lit の値にバックスラッシュを残すので、シェルと同じく外す。残すと g\h api を
      # gh と読めず見落とす。グロブの判定は外す前の値で見て、\* なども確認に回る側に倒す
      text << part["Value"].gsub("\\\n", "").gsub(/\\(.)/m, '\1')
      unquoted << part["Value"]
    when "SglQuoted"
      dynamic = true if part["Dollar"]
      text << part["Value"]
    when "DblQuoted"
      part.fetch("Parts", []).each do |inner|
        # 二重引用符の中のバックスラッシュは $ ` " \ 改行の前でだけ外れる
        if inner["Type"] == "Lit"
          text << inner["Value"].gsub(/\\([$`"\\\n])/) { ($1 == "\n") ? "" : $1 }
        else
          dynamic = true
          classified ||= classified_part?(inner)
        end
      end
    else
      dynamic = true
    end
  end
  glob = unquoted.gsub(GH_PLACEHOLDER, "").match?(GLOB_CHARS) || unquoted.start_with?("=")
  {text: text, dynamic: dynamic, classified: classified, glob: glob}
end

def classified_part?(part)
  %w[ParamExp CmdSubst].include?(part["Type"]) || (part["Type"] == "SglQuoted" && part["Dollar"])
end

# gh の位置。$G のように値の決まらない語は、allow ルールにも一致しないので分類器に任せる。
# {gh,} や =gh のように展開で gh になりうる語は数える。~/.claude/settings.json のような
# パスまで拾わないよう、gh の文字と展開の記号だけでできた語に限る
def gh_word?(word)
  return false if word[:dynamic]

  word[:text].match?(%r{(\A|/)gh\z}) || (word[:glob] && word[:text].match?(/\A[gh{},*?\[\]=]*g[gh{},*?\[\]=]*\z/))
end

def api_like?(word)
  return false if word.nil?

  word[:text] == "api" || word[:dynamic] || (word[:glob] && word[:text].match?(/\A[api{},*?\[\]]+\z/))
end

# `gh api ...` の語を読み、method・エンドポイント・フィールド・--input と --hostname の
# 有無を取り出す。知らないフラグや 2 つ目の位置引数があれば Unreadable を投げる
def parse(words)
  method = nil
  endpoint = nil
  fields = []
  input = false
  hostname = nil
  i = 2
  while i < words.size
    w = words[i]
    flag, value =
      if (m = w.match(/\A(--[a-z-]+)=(.*)\z/m)) then [m[1], m[2]]
      # pflag はくっつけた短いフラグの値の先頭の = を 1 つ落とす（-X=PATCH は PATCH になる）
      elsif (m = w.match(/\A(-[a-zA-Z])=?(.+)\z/m)) then [m[1], m[2]]
      elsif w.start_with?("-") then [w, nil]
      end

    if flag.nil?
      raise Unreadable, "位置引数が 2 つあります（#{endpoint} と #{w}）" if endpoint
      endpoint = w
    elsif VALUE_FLAGS.include?(flag)
      if value.nil?
        i += 1
        raise Unreadable, "#{flag} の値がありません" if i >= words.size
        value = words[i]
      end
      if METHOD_FLAGS.include?(flag)
        # 英字だけでない method は読み違えている見込みが高いので、書き込みでないと決めつけない
        raise Unreadable, "method を読み取れません（#{value}）" unless value.match?(/\A[A-Za-z]+\z/)
        method = value
      end
      if FIELD_FLAGS.include?(flag)
        name, val = value.split("=", 2)
        file = val[1..] if FILE_FIELD_FLAGS.include?(flag) && val.to_s.start_with?("@")
        fields << {name: name, value: val.to_s, file: file}
      end
      input = value if flag == "--input"
      hostname = value if flag == "--hostname"
    elsif BOOL_FLAGS.include?(flag) && value.nil?
      nil
    else
      raise Unreadable, "知らないフラグ #{w} があります（値を取るかどうかで後ろの引数の読み方が変わります。gh に増えたフラグならフックの一覧に足してください）"
    end
    i += 1
  end
  {method: method.to_s.upcase, endpoint: endpoint.to_s, fields: fields, input: input, hostname: hostname}
end

# 相対パスは cwd 次第で、symlink は scratchpad の外を指しうるので、絶対パスを realpath にして比べる。
# scratchpad の根が自分だけのもの（所有者が自分で、ほかの人に権限が無い）でなければ、どれも許さない
def allowed_file?(path)
  return false unless path.start_with?("/")

  root = File.stat(SCRATCHPAD_ROOT)
  return false unless root.directory? && root.uid == Process.uid && (root.mode & 0o077).zero?

  real = File.realpath(path)
  real.start_with?(SCRATCHPAD_ROOT) && File.stat(real).file?
rescue SystemCallError
  false
end

# query を 2 つ渡して後ろに mutation を置く形を見落とさないよう、query がちょうど 1 つのときだけ
# 読む。gh 2.103 は query の重複や query[x] を実行前にエラーにするが、その挙動には頼らない。
# ファイルで渡す query は、ここで読んだあと gh が読むまでに差し替えられるので読まない
def graphql_query(fields)
  queries = fields.select { |f| f[:name] == "query" || f[:name].to_s.start_with?("query[") }
  return nil unless queries.size == 1 && queries[0][:name] == "query" && queries[0][:file].nil?

  queries[0][:value]
end

# コマンド全体が 1 つのコマンド呼び出しだけでできているか。文はプロセス置換などの中も数える。
# zsh はコマンドの無いリダイレクト（> f <<<'...'）を cat として実行するので、CallExpr の無い文も
# ファイルを書き換えうる。構文木の文は Type を持たず、Cmd か Redirs を持つ
def alone?(ast, calls)
  stmts = ast.fetch("Stmts", [])
  calls.size == 1 && count_stmts(ast) == 1 && stmts[0].dig("Cmd", "Type") == "CallExpr" && !stmts[0]["Background"]
end

def count_stmts(node)
  case node
  when Hash
    own = (!node.key?("Type") && (node.key?("Cmd") || node.key?("Redirs"))) ? 1 : 0
    own + node.each_value.sum { |v| count_stmts(v) }
  when Array
    node.sum { |v| count_stmts(v) }
  else
    0
  end
end

# --input のファイルが body だけを送る JSON なら nil、そうでなければ確認に回す理由を返す。
# -F body=@<path> と同じく、読むのは scratchpad の中の普通のファイルだけにする
def input_problem(path, alone)
  return "ほかのコマンドと同じ実行なので、実行までにファイルが書き換わりうるとして中身を読んでいません" unless alone
  return "フックが中身を読むのは、Claude Code の scratchpad の中のファイルを絶対パスで渡したときだけです" unless allowed_file?(path)
  return "ファイルが大きすぎるので中身を読んでいません" if File.size(path) > 1_000_000

  json = JSON.parse(File.read(path, encoding: "UTF-8"))
  return "ファイルの中身が JSON のオブジェクトではありません" unless json.is_a?(Hash)
  return nil if json.keys == ["body"]

  json.empty? ? "ファイルの JSON にキーがありません" : "ファイルの JSON は #{json.keys.join(", ")} を送ります"
rescue JSON::ParserError, SystemCallError, ArgumentError, EncodingError
  "ファイルの中身を JSON として読めませんでした"
end

# 1 つのコマンド呼び出しを判定する。gh api でなければ何もせず、止めるときは ask か deny を throw する。
# alone はコマンド全体がこの呼び出しだけでできているか
def judge(call, alone)
  words = call.fetch("Args", []).map { |w| read_word(w) }
  idx = words.each_index.find { |i| gh_word?(words[i]) && api_like?(words[i + 1]) }
  return if idx.nil?
  assigned = call.fetch("Assigns", []).filter_map { |a| a["Value"] }.map { |w| read_word(w) }
  return if (words + assigned).any? { |w| w[:classified] }

  # 確認の理由はダイアログでユーザーが読む。先頭で何を確かめてほしいかを実際の語で示し、
  # このフックが判定せずに止めた理由を後ろに添える
  unless idx.zero?
    prefix = words[0...idx].map { |w| w[:text] }.join(" ")
    ask("#{prefix} を通して呼ぶ gh api が、書き込みや送り先・認証の変更にならないか確認してください。#{prefix} が" \
        "環境変数や引数を足すとき（env なら GH_HOST など、xargs なら stdin から渡る URL や -X）はフックがそれを判定できず、" \
        "Claude Code は xargs などを外して allow と照合するので、分類器も通らないことがあります")
  end
  if call["Assigns"]&.any?
    names = call["Assigns"].map { |a| a.dig("Name", "Value") }.join(", ")
    ask("gh api の前の代入 #{names} で、送り先や認証が変わっていないか確認してください（GH_HOST・GH_TOKEN などで変わります）。" \
        "LANG のように外して allow と照合される変数があり、分類器を通らないことがあります（値を $(...) で作る代入は分類器に任せています）")
  end
  globbed = words.select { |w| w[:glob] }.map { |w| w[:text] }
  if globbed.any?
    deny("引用符の外の #{globbed.join(" ")} は、シェルがグロブ・ブレース展開で書き換えうるので実行しませんでした。" \
         "展開後の引数はコマンドから読めず、この形は分類器も通りません。" \
         "引用符で囲んで実行し直してください（例: gh api 'repos/o/r/contents/a.rb?ref=abc'）")
  end
  if words.any? { |w| w[:dynamic] }
    ask("算術展開 $((...)) などで実行時に決まる gh api の引数が、書き込みにならないか確認してください。" \
        "値はコマンドから読めず、この形は分類器も通りません")
  end

  begin
    req = parse(words.map { |w| w[:text] })
  rescue Unreadable => e
    ask("gh api が書き込みでないか、コマンドを読んで確認してください。フックが形を読み取れませんでした: #{e.message}")
  end

  if req[:hostname]
    ask("--hostname #{req[:hostname].empty? ? "（空）" : req[:hostname]} が意図した送り先か確認してください。GitHub 以外へも送れます")
  end
  if req[:endpoint].include?("://")
    ask("エンドポイントの URL #{req[:endpoint]} が意図した送り先か確認してください。GitHub 以外へも送れます")
  end
  outside = req[:fields].select { |f| f[:file] && !allowed_file?(f[:file]) }
  if outside.any?
    ask("-F #{outside.map { |f| "#{f[:name]}=@#{f[:file]}" }.join(" ")} で送るファイル（@- は stdin）の中身を、GitHub へ書き出してよいか確認してください。" \
        "~/.ssh などの中身を外へ出す経路になるので、確認なしで通すのは Claude Code の scratchpad の中の普通のファイルだけです")
  end

  method = req[:method]
  implied = method.empty?
  method = (req[:fields].any? || req[:input]) ? "POST" : "GET" if implied

  if req[:endpoint].delete_prefix("/") == "graphql"
    if req[:input]
      ask("--input で渡す gh api graphql の本文が mutation（書き込み）でないか確認してください。中身はコマンドから読めません")
    end
    query = graphql_query(req[:fields])
    if query.nil?
      ask("gh api graphql の本文が mutation（書き込み）でないか確認してください。" \
          "query が無い・2 つ以上ある・ファイルで渡されているので、フックは本文を読めません")
    end
    if query.match?(/\bmutation\b/)
      ask("gh api graphql の mutation（書き込み）を実行してよいか確認してください。確認なしで通すのは query（読み取り）だけです")
    end
    return
  end

  return if ["GET", "HEAD"].include?(method)
  unless method == "PATCH"
    ask("#{method} #{req[:endpoint]}（書き込み）を実行してよいか確認してください。" \
        "#{"-X が無くてもフィールドを付けると gh は POST で送ります。" if implied}" \
        "確認なしで通すのは、issue・PR の本文とコメントの body だけを書き換える PATCH です")
  end

  unless req[:endpoint].match?(ALLOWED_ENDPOINT)
    ask("PATCH #{req[:endpoint]} を実行してよいか確認してください。確認なしで通す PATCH は issue・PR の本文とコメントに限っています")
  end
  if req[:input]
    # --input と一緒に渡したフィールドは、gh が URL のクエリ文字列に付ける
    problem = req[:fields].any? ? "--input と一緒に -f / -F も渡しています" : input_problem(req[:input], alone)
    return if problem.nil?

    ask("PATCH #{req[:endpoint]} に --input #{req[:input]} で渡す本文が、body 以外を変えないか確認してください。#{problem}。" \
        "確認なしで通すのは、body だけを持つ JSON ファイルを scratchpad に置いて絶対パスで渡し、その gh api を単独のコマンドで実行するときです")
  end
  names = req[:fields].map { |f| f[:name] }
  if names.empty?
    ask("PATCH #{req[:endpoint]} を実行してよいか確認してください。送るフィールドが無いので、body だけの書き換えではありません")
  end
  unless names == ["body"]
    ask("PATCH #{req[:endpoint]} で #{names.join(", ")} を変えてよいか確認してください。" \
        "同じエンドポイントで state・assignees なども変えられるので、確認なしで通すのは body だけです")
  end
end

# judge が返した [decision, reason]。止めないなら nil
def verdict(call, alone)
  catch(:verdict) do
    judge(call, alone)
    nil
  end
end

# テストがフラグの一覧を gh と突き合わせるために require するので、直接起動したときだけ判定する
if $PROGRAM_NAME == __FILE__
  begin
    data = JSON.parse($stdin.read.force_encoding(Encoding::UTF_8).scrub)
    cmd = data.dig("tool_input", "command").to_s
    exit 0 unless mentions_gh_api?(cmd)

    begin
      ast = shfmt_ast(cmd)
    rescue Unreadable => e
      decide("ask", "このコマンドの gh api が書き込みでないか、コマンドを読んで確認してください。" \
                    "実行される gh api をフックが見分けられません: #{e.message}")
    end
    calls = []
    each_call(ast) { |call| calls << call }
    alone = alone?(ast, calls)
    verdicts = calls.filter_map { |call| verdict(call, alone) }
    exit 0 if verdicts.empty?

    denied = verdicts.find { |decision, _| decision == "deny" }
    decide(*denied) if denied
    decide(*verdicts.first) if alone
    decide("deny", "確認の要る gh api を、ほかのコマンドとまとめて実行しようとしたので止めました。まとめたままでは、" \
                   "確認ダイアログで人がコマンド全体を読まないと判断できません。送るファイルを作る準備や結果の確かめは別のコマンドにし、" \
                   "gh api だけを単独のコマンドで実行し直してください（出力の整形はパイプでなく --jq で）。" \
                   "確認が要る理由: #{verdicts.map(&:last).join(" / ")}")
  rescue SystemExit
    raise
  rescue => e
    # 判定に失敗したら通さずに確認へ倒す（以前の ask ルールと同じ側に失敗させる）
    detail = begin
      "（#{e.class}: #{e.message.dup.force_encoding(Encoding::UTF_8).scrub("?").lines.first.to_s.strip[0, 120]}）"
    rescue
      ""
    end
    decide("ask", "gh api が書き込みでないか、コマンドを読んで確認してください。" \
                  "gh-api-patch-guard の判定がエラーで止まりました（フックの不具合）#{detail}")
  end
end
