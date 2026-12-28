#!/usr/bin/env bash

payload="$(cat)"

[ -z "${REPOSITORY_LEAKS_REVIEWING-}" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0
command -v git >/dev/null 2>&1 || exit 0

hooks_directory="$(dirname "$0")"
. "$hooks_directory/lib/payload.sh"
. "$hooks_directory/lib/tool.sh"
. "$hooks_directory/lib/permission.sh"
. "$hooks_directory/lib/settings.sh"

skipped() {
  jq --null-input --compact-output --arg message "repository-leaks skipped the review, so the push goes ahead unreviewed: $1" \
    '{systemMessage: $message}'
  exit 0
}

unquoted() {
  local word="$1"
  word="${word#[\"\']}"
  word="${word%[\"\']}"
  printf '%s' "$word"
}

resolved_directory() {
  local base="$1" target
  target="$(unquoted "$2")"
  case "$target" in
    "" | "~") target="$HOME" ;;
    "~/"*) target="$HOME/${target#\~/}" ;;
    /*) ;;
    *) target="$base/$target" ;;
  esac
  if [ -d "$target" ]; then
    (cd "$target" && pwd)
  else
    printf '%s' "$base"
  fi
}

command_line=""
while IFS= read -r entry; do
  command_line="$(jq --raw-output '.command' <<< "$entry")"
  break
done < <(tool_entries "$payload")
[ -n "$command_line" ] || exit 0

directory="$(hook_field "$payload" cwd)" || directory="$PWD"
[ -d "$directory" ] || directory="$PWD"
settings_from_project "$directory"

push_directory=""
push_arguments=()
while IFS= read -r segment; do
  read -r -a words <<< "$segment"
  index=0
  while [ "$index" -lt "${#words[@]}" ] && [[ "${words[$index]}" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; do
    index=$((index + 1))
  done
  [ "$index" -lt "${#words[@]}" ] || continue

  if [ "${words[$index]}" = "cd" ]; then
    directory="$(resolved_directory "$directory" "${words[$((index + 1))]-}")"
    continue
  fi
  [ "${words[$index]}" = "git" ] || continue

  git_directory="$directory"
  index=$((index + 1))
  while [ "$index" -lt "${#words[@]}" ]; do
    case "${words[$index]}" in
      -C)
        git_directory="$(resolved_directory "$git_directory" "${words[$((index + 1))]-}")"
        index=$((index + 2))
        ;;
      -c | --git-dir | --work-tree | --namespace | --exec-path) index=$((index + 2)) ;;
      -*) index=$((index + 1)) ;;
      *) break ;;
    esac
  done
  [ "$(unquoted "${words[$index]-}")" = "push" ] || continue

  push_directory="$git_directory"
  push_arguments=("${words[@]:$((index + 1))}")
  break
done < <(printf '%s\n' "$command_line" | awk '{ gsub(/&&|\|\||[;|&()`]/, "\n"); print }')

[ -n "$push_directory" ] || exit 0
git -C "$push_directory" rev-parse --git-dir >/dev/null 2>&1 || exit 0

remote=""
refspecs=()
whole_sets=()
takes_a_value=""
for word in "${push_arguments[@]}"; do
  word="$(unquoted "$word")"
  if [ -n "$takes_a_value" ]; then
    [ "$takes_a_value" = "remote" ] && remote="$word"
    takes_a_value=""
    continue
  fi
  case "$word" in
    -n | --dry-run | -d | --delete) exit 0 ;;
    --all | --branches) whole_sets+=(--branches) ;;
    --tags) whole_sets+=(--tags) ;;
    --mirror) whole_sets+=(--branches --tags) ;;
    --repo) takes_a_value="remote" ;;
    --repo=*) remote="${word#--repo=}" ;;
    -o | --push-option | --receive-pack | --exec) takes_a_value="ignored" ;;
    -*) ;;
    *)
      if [ -z "$remote" ]; then
        remote="$word"
      else
        refspecs+=("$word")
      fi
      ;;
  esac
done

settings_from_project "$push_directory"

in_repository() { git -C "$push_directory" "$@"; }

if [ -z "$remote" ]; then
  branch="$(in_repository symbolic-ref --quiet --short HEAD 2>/dev/null)"
  remote="$(in_repository config --get "branch.$branch.pushRemote" 2>/dev/null \
    || in_repository config --get remote.pushDefault 2>/dev/null \
    || in_repository config --get "branch.$branch.remote" 2>/dev/null \
    || printf 'origin')"
fi

if in_repository remote | grep --quiet --line-regexp --fixed-strings -- "$remote"; then
  already_there="--remotes=$remote"
else
  already_there="--remotes"
fi

revisions=()
next_is_a_tag=""
for refspec in "${refspecs[@]}"; do
  if [ "$refspec" = "tag" ]; then
    next_is_a_tag=1
    continue
  fi
  if [ -n "$next_is_a_tag" ]; then
    refspec="refs/tags/$refspec"
    next_is_a_tag=""
  fi
  refspec="${refspec#+}"
  source="${refspec%%:*}"
  [ -n "$source" ] || continue
  in_repository rev-parse --verify --quiet "$source^{commit}" >/dev/null 2>&1 && revisions+=("$source")
done
if [ "${#refspecs[@]}" -eq 0 ] && [ "${#whole_sets[@]}" -eq 0 ]; then
  revisions=(HEAD)
fi
[ "${#revisions[@]}" -gt 0 ] || [ "${#whole_sets[@]}" -gt 0 ] || exit 0

pushed=("${revisions[@]}" "${whole_sets[@]}" --not "$already_there")

new_commits="$(in_repository rev-list --no-merges "${pushed[@]}" 2>/dev/null)" \
  || skipped "git could not list the commits being pushed."
[ -n "$new_commits" ] || exit 0

ignored_paths='(^|/)(node_modules|bower_components)/|(^|/)(deno\.lock|npm-shrinkwrap\.json|package-lock\.json|pnpm-lock\.yaml|yarn\.lock|gradle\.lockfile)$|\.lockb?$|(^|/)go\.(mod|sum|work|work\.sum)$|(^|/)vendor/modules\.txt$|(^|/)(gradlew|gradlew\.bat|mvnw|mvnw\.cmd)$|\.(bmp|gif|jpe?g|png|svg|tiff?|ico|webp|eot|otf|ttf|woff2?|docx?|xlsx?|pdf|bin|socket|vsidx|v2|suo|wsuo|dll|pdb|exe|gltf|gem|zip|gz|tgz|jar)$'

added_lines="$(in_repository log --patch --no-merges --no-color --no-ext-diff --no-textconv --unified=0 \
  --format='repository-leaks-commit %h%n%B%nrepository-leaks-patch' "${pushed[@]}" 2>/dev/null \
  | ignored_paths="$ignored_paths" awk '
    BEGIN { ignored = ENVIRON["ignored_paths"] }
    /^repository-leaks-commit / { commit = $2; in_message = 1; message_line = 0; next }
    in_message && /^repository-leaks-patch$/ { in_message = 0; in_header = 0; next }
    in_message {
      message_line++
      if ($0 ~ /[^[:space:]]/) print "commit " commit " message:" message_line ": " $0
      next
    }
    /^diff --git / { in_header = 1; skipping = 1; next }
    in_header && /^\+\+\+ / {
      path = substr($0, 5)
      sub(/^"?b\//, "", path)
      sub(/"$/, "", path)
      skipping = (path == "/dev/null" || tolower(path) ~ ignored)
      next
    }
    /^@@ / {
      in_header = 0
      hunk = $3
      sub(/^\+/, "", hunk)
      sub(/,.*/, "", hunk)
      line = hunk + 0
      next
    }
    in_header { next }
    /^\+/ {
      if (!skipping) print path ":" line ": " substr($0, 2)
      line++
    }
  ')" || skipped "git could not read the commits being pushed."

[ -n "$added_lines" ] || exit 0

own_ticket_keys="$(setting_value OWN_TICKET_KEYS)"
if [ -n "$own_ticket_keys" ]; then
  added_lines="$(printf '%s\n' "$added_lines" | own_ticket_keys="$own_ticket_keys" LC_ALL=C perl -pe '
    BEGIN {
      $keys = join "|", grep { /^[A-Za-z][A-Za-z0-9_]*$/ } split /[\s,]+/, $ENV{own_ticket_keys};
    }
    next unless $keys && /^(.*?:\d+: )(.*)$/s;
    ($location, $text) = ($1, $2);
    $text =~ s/(?<![A-Za-z0-9_-])(?:$keys)-\d+(?![A-Za-z0-9_])/[own ticket]/gi;
    $_ = $location . $text;
  ')" || skipped "perl could not read the ticket keys."
fi

limit="$(setting_value MAX_LINES)"
[ "$limit" -gt 0 ] 2>/dev/null || limit=400
total="$(printf '%s\n' "$added_lines" | grep --count '')"
cut_note=""
if [ "$total" -gt "$limit" ]; then
  added_lines="$(printf '%s\n' "$added_lines" | head -n "$limit")"
  cut_note=" Only the first $limit of the $total added lines were read."
fi

reviewer="$(command -v claude)" || skipped "the claude command is not on this PATH."
model="$(setting_value MODEL)"
timeout="$(setting_value TIMEOUT)"
[ "$timeout" -gt 0 ] 2>/dev/null || timeout=20

instructions='You check text that is about to be published in a public git repository. Each line you are given is text the pushed commits add, written as "location: text", where the location is a file path and line number, or a commit and a line of its message.

Decide whether any of it looks copied from real work instead of invented: the name of a real company or client the author works with, a colleague'"'"'s name, handle or email address, an internal hostname, URL, IP range, repository, project code name, ticket key, account, environment or team name, or wording that reads like it was pasted out of a private system, chat or document.

These are fine and are never findings: well-known public products, companies, services and open-source projects named as tools; the author'"'"'s own public repositories; AI attribution trailers such as Co-Authored-By; [own ticket], which stands for a ticket of the repository itself; and plainly made-up examples such as example.com, Acme, Jane Doe or foo.

When unsure, prefer a finding: a person reads every finding before the push goes ahead.

Reply with the single word NONE when nothing looks copied. Otherwise reply with one line per finding and nothing else, each written as "location: reason", where location is copied exactly from the line you are flagging and reason is under fifteen words.'

reply_file="$(mktemp)"
trap 'rm -f "$reply_file"' EXIT

started="$SECONDS"
printf 'The lines the pushed commits add:\n\n%s\n' "$added_lines" \
  | REPOSITORY_LEAKS_REVIEWING=1 "$reviewer" --print --safe-mode --model "$model" --tools "" \
    --no-session-persistence --system-prompt "$instructions" >"$reply_file" 2>/dev/null &
reviewer_process=$!
perl -e 'sleep shift; kill "TERM", shift' "$timeout" "$reviewer_process" >/dev/null 2>&1 &
watcher_process=$!

{ wait "$reviewer_process"; } 2>/dev/null
reviewer_status=$?
kill "$watcher_process" 2>/dev/null
{ wait "$watcher_process"; } 2>/dev/null
watcher_status=$?
[ "$watcher_status" -ne 0 ] || skipped "the review took more than $timeout seconds."

[ "$reviewer_status" -eq 0 ] || skipped "the reviewer exited with status $reviewer_status after $((SECONDS - started)) seconds."

reply="$(tr -d '\r`' < "$reply_file" | sed -e 's/^[[:space:]]*[-*][[:space:]]*//' -e 's/[[:space:]]*$//' | grep --invert-match --extended-regexp '^$')"

if printf '%s\n' "$reply" | grep --quiet --ignore-case --extended-regexp '^NONE\.?$' \
  && [ "$(printf '%s\n' "$reply" | grep --count '')" -eq 1 ]; then
  exit 0
fi

findings="$(printf '%s\n' "$reply" | grep --extended-regexp '^[^[:space:]].*:[0-9]+: .+')"
[ -n "$findings" ] || skipped "the reviewer's answer was neither NONE nor a list of findings."

reason="repository-leaks thinks these added lines may be copied from real work instead of invented:
$(printf '%s\n' "$findings" | sed 's/^/  /')
Check each one before this push publishes it, and allow the push if they are invented. This is a probabilistic second look on top of gitleaks, not a gate.$cut_note"

hook_permission ask "$reason"
exit 0
