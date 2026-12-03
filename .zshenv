# 非対話シェル（zsh -c / zsh -lc）でも mise 管理のツールを解決できるようにする。
# mise activate は .zshrc にあるが対話シェルでしか読まれず、サブエージェント等の
# シェルから codex 等が見えない問題への対策（.zshenv は全起動形態で読まれる）。
# ここで足した shims が後から効かなくなる起動形態が 2 つある。
# - login シェル（zsh -lc）: 後続の /etc/zprofile（path_helper）が shims をシステム
#   パスの後ろに並べ替えるため、/usr/bin と競合する ruby/python は system 版が勝つ。
#   hook は .claude/hooks/ruby で Ruby を絶対パス参照してこれを避ける。
# - Claude Code の Bash ツール: 各コマンドを zsh -c で起動したあとにシェルスナップショットを
#   source し、その末尾の export PATH= が PATH を丸ごと置き換える。Claude 本体が mise を含まない
#   PATH で起動された回はスナップショットの PATH もそうなり、ruby/python が system 版になる。
#   SessionStart hook（.claude/hooks/mise-shims-env.sh）が CLAUDE_ENV_FILE 経由で、スナップショットの
#   後に shims を足し直す。
export PATH="$HOME/.local/share/mise/shims:$PATH"

# エージェント（Claude Code・Codex。AGENT_SHELL はそれぞれの設定で注入する）は bash の書き方で
# コマンドを書くので、bash に無い展開を外す。nomatch は引用符なしの --include=*.py や URL の ?ref= を
# no matches found で落とし、equals は echo ==== のような = で始まる語をコマンドのパスに展開する。
# Codex は .zshrc を読まないので、全起動形態で読まれるここに置く（noclobber は .zshrc 側で外す）
# エージェントのシェルは LANG が空で渡され、Ruby の既定の外部エンコーディングが US-ASCII になる。
# 日本語を含むファイルを読む rubocop・rspec -e が invalid byte sequence で落ちるので、空のときだけ補う
if [[ "$AGENT_SHELL" == "1" ]]; then
  setopt no_nomatch no_equals
  [[ -n "$LANG$LC_ALL" ]] || export LANG=en_US.UTF-8
fi
