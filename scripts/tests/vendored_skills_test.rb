# frozen_string_literal: true

require "minitest/autorun"
require "fileutils"
require "open3"
require "tmpdir"
require_relative "../vendored_skills"

# 他人の skill の中身は git の管理外に置くので、手元のコピーが lock の版そのものかを確かめるのは tree SHA の計算だけになる。
# その計算が git と同じ値を出すこと、中身のどの種類の違いでも値が変わること、lock と違う中身や未レビューの版を
# install が置かないことを見る。upstream への取得は、tarball を返す偽の gh に差し替える
class VendoredSkillsTest < Minitest::Test
  GIT_ENV = {"GIT_CONFIG_GLOBAL" => File::NULL, "GIT_CONFIG_SYSTEM" => File::NULL}.freeze

  def setup
    @tmp = Dir.mktmpdir("vendored-skills-test-")
    @root = File.join(@tmp, "root")
    FileUtils.mkdir_p(File.join(@root, ".agents/skills/vendor"))
    @skills = VendoredSkills.new(root: @root)
    @path = ENV["PATH"]
  end

  def teardown
    ENV["PATH"] = @path
    FileUtils.rm_rf(@tmp)
  end

  def tree_sha_of(dir) = @skills.send(:tree_sha_of, dir)

  # 並び順（ディレクトリは "a/" として比べる）、実行ビット、symlink、入れ子、空ディレクトリを含む tree
  def build_tree(dir)
    FileUtils.mkdir_p(File.join(dir, "a/nested"))
    FileUtils.mkdir_p(File.join(dir, "empty"))
    File.write(File.join(dir, "a-b"), "1\n")
    File.write(File.join(dir, "a.txt"), "2\n")
    File.write(File.join(dir, "a/nested/file.md"), "日本語\n")
    File.write(File.join(dir, "run.py"), "print(1)\n")
    File.chmod(0o755, File.join(dir, "run.py"))
    File.binwrite(File.join(dir, "bin.dat"), "\x00\xff\x01".b)
    File.symlink("a.txt", File.join(dir, "link"))
    dir
  end

  def git_tree_sha(dir)
    repo = File.join(@tmp, "repo-#{File.basename(dir)}")
    run = ->(*args) { Open3.capture2e(GIT_ENV, "git", "--git-dir", repo, "--work-tree", dir, *args).then { |out, st| st.success? ? out.strip : flunk(out) } }
    Open3.capture2e(GIT_ENV, "git", "init", "--quiet", "--bare", repo)
    run.call("-c", "core.autocrlf=false", "add", "--all", "--force")
    run.call("write-tree")
  end

  def test_tree_sha_matches_git
    dir = build_tree(File.join(@tmp, "tree"))
    assert_equal git_tree_sha(dir), tree_sha_of(dir)
  end

  def test_tree_sha_changes_with_each_kind_of_difference
    base = tree_sha_of(build_tree(File.join(@tmp, "base")))
    mutations = {
      "中身の書き換え" => ->(d) { File.write(File.join(d, "a/nested/file.md"), "日本語!\n") },
      "ファイルの追加" => ->(d) { File.write(File.join(d, "a/extra.pyc"), "x") },
      "ファイルの削除" => ->(d) { File.delete(File.join(d, "a-b")) },
      "実行ビットの付与" => ->(d) { File.chmod(0o755, File.join(d, "a.txt")) },
      "実行ビットの除去" => ->(d) { File.chmod(0o644, File.join(d, "run.py")) },
      "改名" => ->(d) { File.rename(File.join(d, "a.txt"), File.join(d, "b.txt")) },
      "symlink の向き先" => ->(d) {
        File.delete(File.join(d, "link"))
        File.symlink("/etc/passwd", File.join(d, "link"))
      },
      "ファイルを symlink に" => ->(d) {
        File.delete(File.join(d, "a-b"))
        File.symlink("a.txt", File.join(d, "a-b"))
      }
    }
    unchanged = mutations.reject do |name, mutate|
      dir = build_tree(File.join(@tmp, "mutated-#{name}"))
      mutate.call(dir)
      tree_sha_of(dir) != base
    end
    assert_empty unchanged.keys
    # 空のディレクトリは git の tree に現れないので、足しても値は変わらない
    with_empty = build_tree(File.join(@tmp, "with-empty"))
    FileUtils.mkdir(File.join(with_empty, "another-empty"))
    assert_equal base, tree_sha_of(with_empty)
  end

  LOCK_ENTRY = {
    "skill" => "demo", "repo" => "owner/repo", "path" => "skills/demo", "ref" => "v1.0.0",
    "commit" => "a" * 40, "tree_sha" => "b" * 40
  }.freeze

  def lock_yaml(overrides = {}) = [LOCK_ENTRY.merge(overrides)].to_yaml

  def test_lock_round_trips
    File.write(File.join(@root, VendoredSkills::LOCK_FILE), lock_yaml)
    @skills.send(:write_lock, @skills.send(:locked))
    written = File.read(File.join(@root, VendoredSkills::LOCK_FILE))
    assert_equal VendoredSkills::LOCK_HEADER + lock_yaml.delete_prefix("---\n"), written
    # link.sh がこの行の形で名前を拾う
    assert_includes written.lines(chomp: true), "- skill: demo"
  end

  def test_lock_rejects_values_that_would_escape_the_url_or_the_directory
    bad = {
      "skill" => ["../demo", "a/b", "", ".hidden", nil],
      "repo" => ["owner/repo/extra", "owner", "owner/repo?x=1", "../repo"],
      "path" => ["../skills/demo", "skills/../../demo", "/abs/demo", "skills//demo", "skills/./demo"],
      "ref" => ["-rf", "v1 x", "v1?x", 1.0],
      "commit" => ["abc", "g" * 40, nil],
      "tree_sha" => ["b" * 39, nil]
    }
    accepted = bad.flat_map do |key, values|
      values.reject do |value|
        _, err = capture_io { assert_raises(SystemExit) { @skills.send(:lock_entries, lock_yaml(key => value)) } }
        err.include?(key)
      rescue Minitest::Assertion
        false
      end.map { |value| "#{key}=#{value.inspect}" }
    end
    assert_empty accepted
    assert_equal ["demo"], @skills.send(:lock_entries, lock_yaml("path" => ".claude/skills/demo")).map(&:name)
  end

  # 偽の gh は、引数を見ずに FAKE_TARBALL の中身を返す
  def fake_gh(tarball)
    bin = File.join(@tmp, "bin")
    FileUtils.mkdir_p(bin)
    File.write(File.join(bin, "gh"), "#!/bin/sh\ncat \"#{tarball}\"\n")
    File.chmod(0o755, File.join(bin, "gh"))
    ENV["PATH"] = "#{bin}:#{@path}"
  end

  def tarball_of(source_root)
    tarball = File.join(@tmp, "#{File.basename(source_root)}.tar.gz")
    assert system("tar", "-czf", tarball, "-C", File.dirname(source_root), File.basename(source_root))
    tarball
  end

  def upstream_with_demo
    top = File.join(@tmp, "owner-repo-aaaaaaa")
    build_tree(File.join(top, "skills/demo"))
    File.write(File.join(top, "README.md"), "outside the skill\n")
    top
  end

  def write_lock_and_review(tree_sha, verdict: "ok")
    File.write(File.join(@root, VendoredSkills::LOCK_FILE), lock_yaml("tree_sha" => tree_sha))
    review = [{"skill" => "demo", "ref" => "v1.0.0", "tree_sha" => tree_sha, "verdict" => verdict}]
    File.write(File.join(@root, VendoredSkills::REVIEWS_FILE), review.to_yaml)
  end

  def installed = File.join(@root, VendoredSkills::SKILLS_DIR, "demo")

  def test_install_places_the_locked_tree_and_check_sees_it_intact
    top = upstream_with_demo
    expected = tree_sha_of(File.join(top, "skills/demo"))
    fake_gh(tarball_of(top))
    write_lock_and_review(expected)
    out, = capture_io { @skills.run(["install"]) }
    assert_includes out, "INSTALLED: demo"
    assert_equal expected, tree_sha_of(installed)
    refute File.exist?(File.join(installed, "..", "README.md"))
    out, = capture_io { @skills.run(["check", "--offline"]) }
    assert_includes out, "OK: demo v1.0.0 tree #{expected} (reviewed, intact)"
  end

  def test_install_refuses_a_tree_that_differs_from_the_lock
    fake_gh(tarball_of(upstream_with_demo))
    write_lock_and_review("c" * 40)
    out, = capture_io { assert_raises(SystemExit) { @skills.run(["install"]) } }
    assert_includes out, "MISMATCH: demo"
    refute File.exist?(installed)
  end

  def test_install_refuses_an_unreviewed_or_rejected_tree
    top = upstream_with_demo
    fake_gh(tarball_of(top))
    write_lock_and_review(tree_sha_of(File.join(top, "skills/demo")), verdict: "rejected")
    out, = capture_io { assert_raises(SystemExit) { @skills.run(["install"]) } }
    assert_includes out, "UNREVIEWED: demo"
    refute File.exist?(installed)
  end

  def test_check_flags_modified_missing_and_unlocked_copies
    top = upstream_with_demo
    expected = tree_sha_of(File.join(top, "skills/demo"))
    fake_gh(tarball_of(top))
    write_lock_and_review(expected)
    out, = capture_io { assert_raises(SystemExit) { @skills.run(["check", "--offline"]) } }
    assert_includes out, "MISSING: demo"

    capture_io { @skills.run(["install"]) }
    File.write(File.join(installed, "a/nested/file.md"), "書き換え\n")
    FileUtils.mkdir_p(File.join(@root, VendoredSkills::SKILLS_DIR, "stray"))
    out, = capture_io { assert_raises(SystemExit) { @skills.run(["check", "--offline"]) } }
    assert_includes out, "MODIFIED: demo"
    assert_includes out, "UNLOCKED: .agents/skills/vendor/stray"

    # 書き換えられたコピーは、取り出し直すときに消さずに退かす
    out, = capture_io { @skills.run(["install"]) }
    aside = out[/、(\S+) に退かしました/, 1]
    assert_equal "書き換え\n", File.read(File.join(aside, "a/nested/file.md"))
    assert_equal expected, tree_sha_of(installed)
  ensure
    FileUtils.rm_rf(aside) if aside
  end

  # update は review が記録した直後に、同じプロセスで check を呼ぶ
  def test_a_recorded_review_is_seen_by_the_same_process
    write_lock_and_review("b" * 40, verdict: "rejected")
    skill = @skills.send(:locked).first
    refute @skills.send(:reviewed?, skill)
    @skills.send(:record_review, {"skill" => "demo", "ref" => "v1.0.0", "tree_sha" => "b" * 40, "verdict" => "ok"})
    assert @skills.send(:reviewed?, skill)
  end

  # 差分レビューの起点は、作業ツリーの lock（update が書き換えた後）でなく HEAD の lock の版で、レビュー済みのときだけ
  def test_review_base_is_the_reviewed_version_locked_at_head
    git = ->(*args) { Open3.capture2e(GIT_ENV, "git", "-C", @root, *args).then { |out, status| status.success? || flunk(out) } }
    git.call("init", "--quiet")
    write_lock_and_review("b" * 40)
    git.call("add", "--all")
    git.call("-c", "user.name=test", "-c", "user.email=test@example.com", "commit", "--quiet", "--message", "lock")
    base_for = lambda do |tree|
      skills = VendoredSkills.new(root: @root)
      skills.send(:reviewed_base, skills.send(:lock_entries, lock_yaml("tree_sha" => tree)).first)
    end
    assert_equal "b" * 40, base_for.call("c" * 40)&.tree_sha
    assert_nil base_for.call("b" * 40)
    write_lock_and_review("b" * 40, verdict: "rejected")
    assert_nil base_for.call("c" * 40)
  end

  def test_fetch_refuses_a_path_that_leaves_the_tarball_through_a_symlink
    outside = File.join(@tmp, "outside")
    FileUtils.mkdir_p(File.join(outside, "demo"))
    File.write(File.join(outside, "demo/secret"), "keep\n")
    top = File.join(@tmp, "owner-repo-bbbbbbb")
    FileUtils.mkdir_p(top)
    File.symlink(outside, File.join(top, "skills"))
    fake_gh(tarball_of(top))
    write_lock_and_review("c" * 40)
    _, err = capture_io { assert_raises(SystemExit) { @skills.run(["install"]) } }
    assert_includes err, "skills/demo がディレクトリとして見つかりません"
    assert_equal "keep\n", File.read(File.join(outside, "demo/secret"))
    refute File.exist?(installed)
  end
end

# link.sh は vendor/ の中を lock にある名前だけ link する（管理外の場所なので、置かれただけのディレクトリを link しない）
class LinkListTest < Minitest::Test
  REPO = File.expand_path("../..", __dir__)

  def test_vendor_skills_are_linked_only_when_locked
    Dir.mktmpdir("link-list-test-") do |root|
      FileUtils.mkdir_p(File.join(root, "scripts"))
      %w[link.sh lib.sh].each { |name| FileUtils.cp(File.join(REPO, "scripts", name), File.join(root, "scripts")) }
      %w[own vendor/locked vendor/stray vendor/locked-suffix].each { |name| FileUtils.mkdir_p(File.join(root, ".agents/skills", name)) }
      File.write(File.join(root, ".agents/vendored-skills.lock.yml"), "# header\n- skill: locked\n  repo: o/r\n")
      out, err, status = Open3.capture3("bash", "scripts/link.sh", "--list", chdir: root)
      assert status.success?, err
      skills = out.split("\0").grep(/skills/).map { |pair| pair.split(":", 2) }
      assert_equal [
        [".agents/skills/own", "~/.agents/skills/own"],
        [".agents/skills/own", "~/.claude/skills/own"],
        [".agents/skills/vendor/locked", "~/.agents/skills/locked"],
        [".agents/skills/vendor/locked", "~/.claude/skills/locked"]
      ], skills
    end
  end
end
