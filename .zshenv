# 非対話シェル（zsh -c / zsh -lc）でも mise 管理のツールを解決できるようにする。
# mise activate は .zshrc にあるが対話シェルでしか読まれず、サブエージェント等の
# シェルから codex 等が見えない問題への対策（.zshenv は全起動形態で読まれる）。
# 注意: login シェルでは後続の /etc/zprofile（path_helper）が shims をシステム
# パスの後ろに並べ替えるため、/usr/bin と競合する ruby/python は system 版が
# 勝つ。それらは呼び出し側で絶対パス参照する（hooks.json 方式）。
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
