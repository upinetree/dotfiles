#!/usr/bin/env ruby
# frozen_string_literal: true

# 学びマップの 1 テーマの項目を、移動表（JSON）どおりに残す・新テーマ・既存テーマへ振り分ける。
#
# usage: move_items.rb PLAN.json SRC_MAP DST_MAP
#
# PLAN.json:
# {
#   "source": "元のテーマ名（#### を除く）",
#   "keep": {"name": "残すテーマの新しい名前", "description": "見出しの説明"},
#   "new": {"K1": {"name": "新テーマ名", "description": "説明"}},
#   "moves": [["項目本文の先頭の文字列", "keep" | "K1" | "既存テーマ名"]]
# }
#
# - moves は元のテーマの項目と同じ順・同じ件数で並べる。先頭の文字列が合わない項目があれば止まり、
#   移動表と項目の対応がずれたまま書き込まない
# - 項目は 1 行ごとそのまま移す。出典リンクはマップの通算カウントの母数なので、本文ごと書き換えない
# - 新テーマは元のテーマの直後に new の順で置き、既存テーマへの移動はそのテーマの最後の項目の後に足す
# - 残す項目が 0 件なら元のテーマを消す（keep は省略できる）
# - 書き込む前に、項目の行の多重集合と出典リンクの総数・一意な id 数が前後で一致することを確かめる

require "json"
require_relative "learning_map"

Encoding.default_external = Encoding::UTF_8
ARGV.map! { _1.dup.force_encoding(Encoding::UTF_8) }

def die(msg)
  warn "ERROR: #{msg}"
  exit 1
end

def theme_block(name, description, items, trailer = [])
  out = ["#### #{name}", ""]
  out += [description, ""] unless description.to_s.empty?
  out += items
  out += [""] + trailer unless trailer.empty?
  out
end

plan_path, src, dst = ARGV
die "usage: move_items.rb PLAN.json SRC_MAP DST_MAP" unless dst
plan = JSON.parse(File.read(plan_path, encoding: Encoding::UTF_8))
lines = LearningMap.read(src)

head = "#### #{plan.fetch("source")}"
die "元のテーマの見出しが 1 つに定まらない: #{head}" unless lines.count(head) == 1
h = lines.index(head)
nh = LearningMap.next_heading(lines, h + 1)
body = lines[(h + 1)...nh]
idx = body.each_index.select { LearningMap.item?(body[_1]) }
die "元のテーマに項目が無い" if idx.empty?
die "元のテーマの項目の間に項目以外の行がある（手で整えてから流す）" unless idx == (idx.first..idx.last).to_a
items = body[idx.first..idx.last]
trailer = body[(idx.last + 1)..].reject { _1.strip.empty? }

moves = plan.fetch("moves")
die "移動表 #{moves.size} 件と項目 #{items.size} 件が合わない" unless moves.size == items.size
new_themes = plan.fetch("new", {})
buckets = {"keep" => []}
new_themes.each_key { buckets[_1] = [] }
external = Hash.new { |hash, key| hash[key] = [] }
moves.zip(items).each.with_index(1) do |((prefix, to), item), n|
  die "#{n} 件目が「#{prefix}」で始まらない: #{item[0, 60]}" unless item.delete_prefix("- ").start_with?(prefix)
  buckets.key?(to) ? buckets[to] << item : external["#### #{to}"] << item
end

block = []
if buckets["keep"].any?
  keep = plan["keep"] || die("残す項目があるのに keep が無い")
  block += theme_block(keep.fetch("name"), keep["description"], buckets["keep"], trailer)
elsif trailer.any?
  die "元のテーマを消すが、項目の後に行が残っている: #{trailer.first[0, 60]}"
end
new_themes.each do |key, spec|
  die "新テーマ #{key} に項目が無い" if buckets[key].empty?
  block << "" unless block.empty?
  block += theme_block(spec.fetch("name"), spec["description"], buckets[key])
end
out = lines[0...h] + block + (block.empty? ? [] : [""]) + lines[nh..]

external.each do |dest, its|
  die "移動先の見出しが 1 つに定まらない: #{dest}" unless out.count(dest) == 1
  d = out.index(dest)
  e = LearningMap.next_heading(out, d + 1)
  last_item = ((d + 1)...e).select { LearningMap.item?(out[_1]) }.max
  die "移動先に項目が無い: #{dest}" unless last_item
  out.insert(last_item + 1, *its)
end

tally = ->(ls) { ls.select { LearningMap.item?(_1) }.tally }
die "項目の行の多重集合が前後で変わった" unless tally.call(lines) == tally.call(out)
before = LearningMap.link_ids(lines.join("\n"))
after = LearningMap.link_ids(out.join("\n"))
die "出典リンクの総数か一意な id 数が前後で変わった" unless [before.size, before.uniq.size] == [after.size, after.uniq.size]

File.write(dst, out.join("\n"))
puts "OK links=#{after.size} unique_ids=#{after.uniq.size} items=#{tally.call(out).values.sum}"
buckets.each do |key, its|
  next if its.empty?
  name = (key == "keep") ? plan["keep"]["name"] : new_themes[key]["name"]
  puts format("  %3d %s: %s", its.size, key, name)
end
external.each { |dest, its| puts format("  %3d -> %s", its.size, dest.delete_prefix("#### ")) }
