#!/bin/sh
#
# SessionStart hook: Bash ツールのコマンドで mise の shims を PATH の先頭に置く。
#
# Bash ツールは各コマンドを `zsh -c 'source <シェルスナップショット> && ...'` で動かす。
# スナップショット末尾の `export PATH=...` が ~/.zshenv の足した shims を上書きし、
# その PATH が mise を含まない回がある（Claude 本体が mise を含まない PATH で起動された回。
# 2026-12-02 時点で残っていたスナップショット 20 個のうち 4 個。その PATH で claude を起動すると
# 毎回そうなり、2.1.348 でも変わらない）。その回は ruby / python3 が /usr/bin の system 版になり、
# スクリプトが落ちた。CLAUDE_ENV_FILE の中身はスナップショットの source より後に毎コマンド
# 実行されるので、ここで足した shims はスナップショットの PATH に勝つ。
#
# PATH が正しく入っている回でも shims が先頭に来る。mise activate が shims より前に置く install
# ディレクトリではなく shims から起動されるので、版は作業ディレクトリの mise 設定で決まり
# （入っていない版を指すリポジトリでは失敗しうる。.claude/hooks/ruby の説明を参照）、起動は shim を
# 挟むぶん遅くなる（`ruby -e 0` で 36ms が 54ms、2026-12 の実測）。shims が無いときだけ足す形も
# 試したが、レビューのたびに PATH の並びや表記による漏れが見つかった。login シェルの PATH では path_helper が
# shims を /usr/bin の後ろに回すので「shims があれば足さない」では直らず、Claude Code にはその PATH を
# スナップショットに書く経路もある（2.1.334 のバイナリにあるコードで確認。手元のスナップショットで
# 使われた形跡はまだ無い）。そのため常に足す。
#
# 行の `$PATH` は書き込み時でなくコマンドごとに展開させたいので、単一引用符で書く。
# この行は単純な代入ではないので、PowerShell ツールには、ほかの hook が書いたものも含めて
# CLAUDE_ENV_FILE の変数が一つも渡らなくなる（hooks.md の「Persisted variables in PowerShell
# commands」）。pwsh を使わない macOS を前提にしている。
# SessionStart は resume / clear / compact でも発火するため、同じ行を重ねて書かない。

[ -n "$CLAUDE_ENV_FILE" ] || exit 0

line='export PATH="$HOME/.local/share/mise/shims:$PATH"'
grep -qxF "$line" "$CLAUDE_ENV_FILE" 2>/dev/null || printf '%s\n' "$line" >>"$CLAUDE_ENV_FILE"
exit 0
