#!/bin/zsh

set -u
set -o pipefail

if (( $# < 1 || $# > 2 )); then
  print -u2 "Usage: $0 <jobs.tsv|-> [output_dir]"
  print -u2 $'TSV columns: title\tdate\trecording_url\tpassword'
  exit 2
fi

jobs_file="$1"
output_dir="${2:-$PWD}"
mkdir -p "$output_dir"

process_recording() {
  local title="$1"
  local date="$2"
  local recording_url="$3"
  local password="$4"
  local short_code share_id recording_id safe_title output_file tmpdir
  local page_index last_pid next_last_pid more

  tmpdir="$(mktemp -d "${TMPDIR:-/tmp}/tencent-transcript.XXXXXX")" || return 1
  trap "rm -rf ${(q)tmpdir}" EXIT

  short_code="${recording_url%%\?*}"
  short_code="${short_code%/}"
  short_code="${short_code##*/}"
  if [[ -z "$short_code" ]]; then
    print -u2 "[$title] Invalid recording URL"
    return 1
  fi

  print "[$title] Resolving link"
  if ! curl -fsS "https://meeting.tencent.com/cw/$short_code" -o "$tmpdir/share.html"; then
    print -u2 "[$title] Failed to open recording link"
    return 1
  fi

  share_id="$(rg -o 'id=[0-9a-f-]{36}' "$tmpdir/share.html" | head -n 1 | cut -d= -f2)"
  if [[ -z "$share_id" ]]; then
    print -u2 "[$title] Could not resolve the share ID"
    return 1
  fi

  if ! curl -fsS --get \
    'https://meeting.tencent.com/wemeet-tapi/v2/meetlog/public/record-detail/get-multi-record-info' \
    --data-urlencode "pwd=$password" \
    --data-urlencode "auth_share_id=$share_id" \
    --data-urlencode "uni_record_share_id=$share_id" \
    --data-urlencode 'mock=1' \
    --data-urlencode 'platform=Web' \
    --data-urlencode 'c_lang=zh-CN' \
    -H "Referer: https://meeting.tencent.com/cw/$short_code" \
    -o "$tmpdir/record-info.json"; then
    print -u2 "[$title] Failed to query recording metadata"
    return 1
  fi

  if [[ "$(jq -r '.code // -1' "$tmpdir/record-info.json")" != "0" ]]; then
    print -u2 "[$title] Password validation or metadata lookup failed"
    return 1
  fi

  recording_id="$(jq -r '.data.base_infos[0].recording_id // empty' "$tmpdir/record-info.json")"
  if [[ -z "$recording_id" ]]; then
    print -u2 "[$title] No recording file was found"
    return 1
  fi

  print "[$title] Downloading transcript"
  if ! curl -fsS --get \
    'https://meeting.tencent.com/wemeet-cloudrecording-webapi/v1/minutes/detail' \
    --data-urlencode "id=$share_id" \
    --data-urlencode "pwd=$password" \
    --data-urlencode 'page_source=record' \
    --data-urlencode "recording_id=$recording_id" \
    --data-urlencode 'lang=zh' \
    --data-urlencode 'minutes_version=0' \
    --data-urlencode 'limit=20' \
    --data-urlencode 'return_ori=0' \
    --data-urlencode 'start_pid=0' \
    --data-urlencode 'return_ori_minutes_translating=1' \
    --data-urlencode 'fview=1' \
    -H "Referer: https://meeting.tencent.com/cw/$short_code" \
    -o "$tmpdir/page_0.json"; then
    print -u2 "[$title] Failed to download the first transcript page"
    return 1
  fi

  if [[ "$(jq -r '.code // -1' "$tmpdir/page_0.json")" != "0" ]]; then
    print -u2 "[$title] Transcript API rejected the request"
    return 1
  fi

  page_index=0
  more="$(jq -r '.more // false' "$tmpdir/page_0.json")"
  last_pid="$(jq -r '.minutes.paragraphs[-1].pid // empty' "$tmpdir/page_0.json")"

  while [[ "$more" == "true" ]]; do
    (( page_index += 1 ))
    if (( page_index > 100 )) || [[ -z "$last_pid" ]]; then
      print -u2 "[$title] Transcript pagination did not terminate"
      return 1
    fi

    if ! curl -fsS --get \
      'https://meeting.tencent.com/wemeet-cloudrecording-webapi/v1/minutes/detail' \
      --data-urlencode "id=$share_id" \
      --data-urlencode "pwd=$password" \
      --data-urlencode 'page_source=record' \
      --data-urlencode "recording_id=$recording_id" \
      --data-urlencode 'lang=zh' \
      --data-urlencode "pid=$last_pid" \
      --data-urlencode 'minutes_version=0' \
      --data-urlencode 'return_ori_minutes_translating=1' \
      --data-urlencode 'return_ori=0' \
      --data-urlencode 'fview=0' \
      -H "Referer: https://meeting.tencent.com/cw/$short_code" \
      -o "$tmpdir/page_$page_index.json"; then
      print -u2 "[$title] Failed to download transcript page $page_index"
      return 1
    fi

    if [[ "$(jq -r '.code // -1' "$tmpdir/page_$page_index.json")" != "0" ]]; then
      print -u2 "[$title] Transcript page $page_index was rejected"
      return 1
    fi

    next_last_pid="$(jq -r '.minutes.paragraphs[-1].pid // empty' "$tmpdir/page_$page_index.json")"
    more="$(jq -r '.more // false' "$tmpdir/page_$page_index.json")"
    if [[ "$more" == "true" && "$next_last_pid" == "$last_pid" ]]; then
      print -u2 "[$title] Transcript pagination stopped making progress"
      return 1
    fi
    last_pid="$next_last_pid"
  done

  safe_title="$(printf '%s' "$title" | sed 's#[/:]#-#g')"
  output_file="$output_dir/${safe_title}_逐字稿.md"

  if ! jq -s -r --arg title "$title" --arg date "$date" '
    def pad2: tostring | if length < 2 then "0" + . else . end;
    def timestamp:
      (. / 1000 | floor) as $total
      | ($total / 3600 | floor | pad2) + ":"
        + (($total % 3600) / 60 | floor | pad2) + ":"
        + ($total % 60 | pad2);
    def paragraph_text: [.sentences[].words[].text] | join("");
    ([.[].minutes.paragraphs[]]
      | unique_by(.pid | tonumber)
      | sort_by(.pid | tonumber)
      | map(select((paragraph_text | length) > 0))) as $paragraphs
    | "# " + $title + "\n\n**日期：** " + $date + "\n\n"
      + ($paragraphs | map(
          "[" + (.start_time | timestamp) + "] "
          + (.speaker.user_name // "未知发言人") + "："
          + paragraph_text
        ) | join("\n\n"))
      + "\n"
  ' "$tmpdir"/page_*.json > "$tmpdir/transcript.md"; then
    print -u2 "[$title] Failed to render Markdown"
    return 1
  fi

  mv "$tmpdir/transcript.md" "$output_file"
  print "[$title] Done: $output_file"
}

input_fd=0
if [[ "$jobs_file" != "-" ]]; then
  exec 3< "$jobs_file"
  input_fd=3
fi

typeset -a worker_pids
while IFS=$'\t' read -r title date recording_url password <&$input_fd; do
  [[ -z "${title//[[:space:]]/}" ]] && continue
  [[ "$title" == \#* ]] && continue
  if [[ -z "$date" || -z "$recording_url" || -z "$password" ]]; then
    print -u2 "Skipping malformed row: $title"
    continue
  fi
  process_recording "$title" "$date" "$recording_url" "$password" &
  worker_pids+=("$!")
done

exit_status=0
for worker_pid in "${worker_pids[@]}"; do
  wait "$worker_pid" || exit_status=1
done

exit "$exit_status"
