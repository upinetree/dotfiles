# 組み込みの `Artifact` ツールで行うとき

組み込みの `Artifact` ツールしか無い環境では、次のように読み替える（2026-10 に使っていたときの挙動で、その後は確かめ直していない。手順の順番と添付の形は同じ）。

| MCP                                           | `Artifact` ツール                                                            |
| --------------------------------------------- | ---------------------------------------------------------------------------- |
| `slug`                                        | `url`                                                                        |
| `list_files`                                  | `action:"list"`・`scope:"files"`                                             |
| `read_file` の `path(s)`                      | `action:"read"` に `path(s)`。バージョン ID は結果の頭の `from version <ID>` |
| `read_artifact`                               | `action:"read"` に `url` だけ                                                |
| `publish_files`                               | `action:"publish"`。ページは `file_path`、添付は `files`                     |
| `get_artifact`・`base_version`・`shared_live` | 使わない。`url` だけの read で全行読んだバージョンが base になる             |

- publish の前に、`url` だけの read でページを取って全行読む。`path:"index.html"` の read だけでは publish が拒否される。
  上書きする添付も、先に read か `list` で見ておく
- 編集して publish するファイルは、read の保存ファイルから外枠（`<!doctype html>…<body>` と `</body></html>`）を外したものにする
- 添付には `contentType` に `text/plain` を付ける（`; charset=utf-8` を付けると拒否される）
- 他人の Artifact で存在しない path を読むと `HTTP 415` で失敗する。添付の有無は `list` で確かめる
