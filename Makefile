.PHONY: help install copy link install_packages doctor doctor-notify pull skills-list skills-check skills-install skills-update skills-diff skills-review apps-list apps-check apps-update

help:
	@echo "make install          # copy and link files, then install packages"
	@echo "make copy             # copy config files"
	@echo "make link             # link dotfiles"
	@echo "make install_packages # install packages"
	@echo "make doctor           # check symlinks, hook runtimes/scripts and vendored skill copies"
	@echo "make doctor-notify    # send a test desktop notification"
	@echo "make pull             # git pull, preserving skip-worktree local diffs"
	@echo "make skills-list      # list vendored third-party skills, their pins and the state of the local copies"
	@echo "make skills-check     # flag vendored skills without a security-review record, whose local copy differs from the locked tree, or lagging their latest release"
	@echo "make skills-install   # fetch the locked version of every vendored skill whose local copy is missing or differs, then link"
	@echo "make skills-update NAME=<skill> REF=<tag>  # re-pin a skill to <tag> and fetch it, then run skills-review"
	@echo "make skills-diff NAME=<skill>  # diff the version locked at HEAD against the local copy"
	@echo "make skills-review NAME=<skill> [FULL=1] [DEEP=1] [BUDGET=<usd>] [DRY_RUN=1]  # headless claude review; records it only if the mechanical checks pass (DEEP=1 also reads scripts in full, split across runs; BUDGET is per claude run)"
	@echo "make apps-list        # list vendored macOS apps (mise macos-app) and installed versions"
	@echo "make apps-check       # flag vendored apps lagging their latest GitHub release"
	@echo "make apps-update NAME=<app> [REF=<tag>]  # pin an app to <tag> (default: latest) and install it"

install: link install_packages skills-install

copy:
	@bash -c "cp -f ./.bashrc ~/.bashrc"
	@bash -c "[ -f /etc/paths ] && sudo cp -f ./etc/paths /etc/paths"

link:
	@bash ./scripts/link.sh

install_packages:
	@bash ./scripts/install_packages.sh

doctor:
	@test -x "$(HOME)/.local/share/mise/shims/ruby" || { echo "FAIL: mise の Ruby shim が見つからないか実行できません。mise のセットアップを確認してください。"; exit 1; }
	@"$(HOME)/.local/share/mise/shims/ruby" ./scripts/doctor.rb

doctor-notify:
	@./.claude/hooks/ruby ./.claude/hooks/desktop-notify.rb --doctor

pull:
	@test -x "$(HOME)/.local/share/mise/shims/ruby" || { echo "FAIL: mise の Ruby shim が見つからないか実行できません。mise のセットアップを確認してください。"; exit 1; }
	@"$(HOME)/.local/share/mise/shims/ruby" ./scripts/pull.rb

skills-list:
	@"$(HOME)/.local/share/mise/shims/ruby" ./scripts/vendored_skills.rb list

skills-check:
	@"$(HOME)/.local/share/mise/shims/ruby" ./scripts/vendored_skills.rb check

# 取り出したコピーは link.sh が拾うので、続けて link を張り直す
skills-install:
	@"$(HOME)/.local/share/mise/shims/ruby" ./scripts/vendored_skills.rb install
	@bash ./scripts/link.sh

skills-update:
	@test -n "$(NAME)" -a -n "$(REF)" || { echo "usage: make skills-update NAME=<skill> REF=<tag>"; exit 1; }
	@"$(HOME)/.local/share/mise/shims/ruby" ./scripts/vendored_skills.rb update "$(NAME)" "$(REF)"

skills-diff:
	@test -n "$(NAME)" || { echo "usage: make skills-diff NAME=<skill>"; exit 1; }
	@"$(HOME)/.local/share/mise/shims/ruby" ./scripts/vendored_skills.rb diff "$(NAME)"

skills-review:
	@test -n "$(NAME)" || { echo "usage: make skills-review NAME=<skill> [FULL=1] [DEEP=1] [BUDGET=<usd>] [DRY_RUN=1]"; exit 1; }
	@"$(HOME)/.local/share/mise/shims/ruby" ./scripts/vendored_skills.rb review "$(NAME)" $(if $(FULL),--full) $(if $(DEEP),--deep) $(if $(BUDGET),--budget $(BUDGET)) $(if $(DRY_RUN),--dry-run)

apps-list:
	@"$(HOME)/.local/share/mise/shims/ruby" ./scripts/vendored_apps.rb list

apps-check:
	@"$(HOME)/.local/share/mise/shims/ruby" ./scripts/vendored_apps.rb check

apps-update:
	@test -n "$(NAME)" || { echo "usage: make apps-update NAME=<app> [REF=<tag>]"; exit 1; }
	@"$(HOME)/.local/share/mise/shims/ruby" ./scripts/vendored_apps.rb update "$(NAME)" $(REF)
