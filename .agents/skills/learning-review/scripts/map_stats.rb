#!/usr/bin/env ruby
# frozen_string_literal: true

# 学びマップのテーマ別の件数と、出典リンクの総数を出す。
#
# usage: map_stats.rb MAP [--group 知識] [--until YYYYMMDD_HHMMSS] [--reports N]
#
# 1 行目の TOTAL_LINKS / UNIQUE_IDS は、テーマを分け直す前後で一致しなければならない値。
# テーマごとのレポート数は出典リンクの id を `YYYYMMDD_HHMMSS` 全体で一意に数える
# （日付だけで数えると同じ日の別レポートが 1 件に潰れる）。

require "optparse"
require_relative "learning_map"

Encoding.default_external = Encoding::UTF_8
ARGV.map! { _1.dup.force_encoding(Encoding::UTF_8) }

opts = {group: "", until: "99999999_999999", reports: 0}
OptionParser.new do |o|
  o.on("--group PREFIX", "この文字列で始まる ### グループだけ出す") { opts[:group] = _1 }
  o.on("--until ID", "この id 以下だけ数える") { opts[:until] = _1 }
  o.on("--reports N", Integer, "割合の母数（対象期間のレポート数）") { opts[:reports] = _1 }
end.parse!

lines = LearningMap.read(ARGV.fetch(0))
links = LearningMap.link_ids(lines.join("\n"))
themes = LearningMap.themes(lines)
items = lines.count { LearningMap.item?(_1) }
puts "TOTAL_LINKS #{links.size} UNIQUE_IDS #{links.uniq.size} ITEMS #{items} THEMES #{themes.size}"

rows = themes.select { _1[:group].start_with?(opts[:group]) }.map do |t|
  [t[:ids].select { _1 <= opts[:until] }.uniq.size, t]
end
rows.each_with_index.sort_by { |(n, _), i| [-n, i] }.map(&:first).each do |n, t|
  pct = opts[:reports].positive? ? format(" %5.1f%%", n * 100.0 / opts[:reports]) : ""
  puts format("%4d%s items=%3d %s", n, pct, t[:items], t[:name])
end
