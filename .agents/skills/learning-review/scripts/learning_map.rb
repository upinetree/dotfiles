# frozen_string_literal: true

# 学びマップ（_learning-map.md）の読み取りの共通部品。
# 構造: `### グループ` の下に `#### テーマ`、テーマの下に `- ` で始まる 1 行 1 項目。
module LearningMap
  LINK = /\[\[(\d{8}_\d{6})[^\]|]*(?:\|[^\]]*)?\]\]/
  HEADING = /\A\#{2,4} /

  module_function

  def read(path)
    File.read(path, encoding: Encoding::UTF_8).split("\n", -1)
  end

  def link_ids(text)
    text.scan(LINK).flatten
  end

  def item?(line)
    line.start_with?("- ")
  end

  def heading?(line)
    line.match?(HEADING)
  end

  # i 以降で最初の見出し行の位置（無ければ末尾）
  def next_heading(lines, i)
    i += 1 while i < lines.size && !heading?(lines[i])
    i
  end

  def themes(lines)
    group = ""
    themes = []
    lines.each do |line|
      if line.start_with?("### ")
        group = line.delete_prefix("### ")
        themes << nil
      elsif line.start_with?("#### ")
        themes << {name: line.delete_prefix("#### "), group: group, items: 0, ids: []}
      elsif (t = themes.last)
        t[:items] += 1 if item?(line)
        t[:ids].concat(link_ids(line))
      end
    end
    themes.compact
  end
end
