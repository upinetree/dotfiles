# Operations
#------------------
# ZLE は emacs モード。vi モードはまだ慣れないので
# fzf がキーバインドを設定する前に読み込むこと
bindkey -e

# for safe redirect
# エージェントには掛けない。bash の書き方の > が既存ファイルで失敗し、古い内容が残ったまま
# 検証が通ったように見える事故が続いた（.zshenv の AGENT_SHELL の項を参照）
[[ "$AGENT_SHELL" == "1" ]] || set -o noclobber

# completions
autoload -Uz compinit && compinit
zstyle ':completion:*' use-cache yes
zstyle ':completion:*:default' menu select=2
zstyle ':completion::complete:make:*:targets' call-command true

# word split chars
# ctrl-w などの動作に影響する
autoload -Uz select-word-style
select-word-style default
zstyle ':zle:*' word-chars ' /=;:@{}[]()<>,.|'
zstyle ':zle:*' word-style unspecified

# Histories
#------------------
export HISTFILE=${HOME}/.zsh_history
export HISTSIZE=1000
export SAVEHIST=100000

setopt extended_history
setopt hist_ignore_dups
setopt hist_ignore_all_dups
setopt hist_ignore_space
setopt hist_reduce_blanks
setopt hist_expire_dups_first
setopt hist_save_no_dups
# 複数端末感での共有とタイムスタンプ
setopt share_history

# **envs
#------------------
# homebrew
if [ -x /opt/homebrew/bin/brew ]; then
  eval "$(/opt/homebrew/bin/brew shellenv)"
fi

# direnv
type direnv &>/dev/null && eval "$(direnv hook zsh)"

# anyenv
type anyenv &>/dev/null && eval "$(anyenv init -)"

# mise
type mise &>/dev/null && eval "$(mise activate zsh)"

# NOTE: anyenv を使う環境は ~/.anyenv/envs に、そうでない環境は $HOME に配置される想定
# rbenv
if [ -d ~/.rbenv ]; then
  export PATH="$HOME/.rbenv/bin:$HOME/.rbenv/shims:$PATH"
  function rbenv() {
    unset -f rbenv
    eval "$(command rbenv init -)"
    rbenv "$@"
  }
fi

# nodenv
if [ -d ~/.nodenv ]; then
  export PATH="$HOME/.nodenv/bin:$HOME/.nodenv/shims:$PATH"
  function nodenv() {
    unset -f nodenv
    eval "$(command nodenv init -)"
    nodenv "$@"
  }
fi

# pyenv
if [ -d ~/.pyenv ]; then
  export PATH="$HOME/.pyenv/bin:$HOME/.pyenv/shims:$PATH"
  function pyenv() {
    unset -f pyenv
    eval "$(command pyenv init -)"
    pyenv "$@"
  }
fi

# rust
if [ -d ~/.cargo ]; then
  source $HOME/.cargo/env
fi

# Functions
#------------------
movtogif() {
  ffmpeg -i "$1" -vf scale=800:-1 -r 10 -f image2pipe -vcodec ppm - |
    convert -delay 10 -layers Optimize -loop 0 - "${1%.*}.gif"
}

# OSX 固有
if [ $(uname) = "Darwin" ]; then
  # 任意のコマンドが終わったら通知
  display_notification() {
    $*
    tput bel
    osascript -e 'display notification "Processes are done." with title "Back To Working!"'
  }
  alias dn=display_notification

  mute_volume() {
    osascript -e "set volume output muted true"
    osascript -e "get volume settings"
  }
  alias vmute=mute_volume

  alias ssaver='open -a ScreenSaverEngine'
fi

# Sources
#------------------
# export する環境変数を読み込む
source ~/.zsh/.exports.zsh

[ -f ~/.fzf.zsh ] && source ~/.fzf.zsh

# プラグインマネージャ
[ -d ~/.oh-my-zsh ] && source ~/.zsh/.oh-my-zsh.zsh
[ -d ~/.zplug ] && source ~/.zsh/.zplug.zsh

# alias/function を読み込む
# compdef は zplug の後に読み込まないとうまく動かない
source ~/.zsh/.aliases.zsh

# carapace-bin による補完。compinit と zplug より後で読み込んで上書きさせる
# CARAPACE_BRIDGES: carapace 未対応コマンドは既存の zsh/bash 補完にフォールバックする
if type carapace &>/dev/null; then
  export CARAPACE_BRIDGES='zsh,bash'
  zstyle ':completion:*:git:*' group-order 'main commands' 'alias commands' 'external commands'
  source <(carapace _carapace)
fi

# 環境依存の追加設定はここに定義（上書きできるよう最後に読み込む）
[ -f ~/.env.zsh ] && source ~/.env.zsh

# Profiling
#------------------
# NOTE: zprof を以下のコマンドで有効化すると表示される
# echo "zmodload zsh/zprof && zprof" > ~/.zshenv
if (which zprof >/dev/null 2>&1); then
  zprof
fi

# Auto added...
#------------------
# 以下、追加されたら処遇を検討する
