#!/usr/bin/env bash

. "$(dirname "$0")/built.sh"

HOOK="$BUILT_HOOKS/review-push.sh"

pass=0
fail=0

assert_eq() {
  local label="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then
    printf "  OK  %s\n" "$label"
    pass=$((pass + 1))
  else
    printf "  KO  %s - expected '%s', got '%s'\n" "$label" "$expected" "$actual"
    fail=$((fail + 1))
  fi
}

assert_holds() {
  local label="$1" outcome="$2"
  if [ "$outcome" = "0" ]; then
    printf "  OK  %s\n" "$label"
    pass=$((pass + 1))
  else
    printf "  KO  %s\n" "$label"
    fail=$((fail + 1))
  fi
}

sandbox="$(mktemp -d)"
trap 'rm -rf "$sandbox" "${BUILT_ROOT-}"' EXIT

export HOME="$sandbox/home"
export GIT_CONFIG_GLOBAL="$sandbox/gitconfig"
export GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME/.config/gitleaks"
printf 'Zephyrcrest\n' > "$HOME/.config/gitleaks/leak-terms.txt"
printf 'Zephyrcrest\n' > "$HOME/.leak-terms"
git config --file "$GIT_CONFIG_GLOBAL" user.name "Sample Author"
git config --file "$GIT_CONFIG_GLOBAL" user.email "sample.author@example.com"
git config --file "$GIT_CONFIG_GLOBAL" commit.gpgsign false
git config --file "$GIT_CONFIG_GLOBAL" init.defaultBranch main

stub="$sandbox/stub"
mkdir -p "$stub"
cat > "$stub/claude" <<'STUB'
#!/usr/bin/env bash
cat > "$STUB_RECORD/prompt"
printf '%s\n' "$@" > "$STUB_RECORD/arguments"
[ -z "${STUB_SLEEP-}" ] || sleep "$STUB_SLEEP"
printf '%s\n' "${STUB_REPLY-NONE}"
exit "${STUB_STATUS-0}"
STUB
chmod +x "$stub/claude"
export PATH="$stub:$PATH"
export STUB_RECORD="$sandbox/record"
mkdir -p "$STUB_RECORD"

repository="$sandbox/repository"
git init --quiet --bare "$sandbox/remote.git"
git init --quiet "$repository"
printf 'A sample project.\n' > "$repository/README.md"
git -C "$repository" add README.md
git -C "$repository" commit --quiet --message "Start the sample project"
git -C "$repository" remote add origin "$sandbox/remote.git"
git -C "$repository" push --quiet --set-upstream origin main 2>/dev/null

commit_file() {
  local path="$1" content="$2" message="$3"
  mkdir -p "$(dirname "$repository/$path")"
  printf '%s' "$content" > "$repository/$path"
  git -C "$repository" add "$path"
  git -C "$repository" commit --quiet --message "$message"
}

forget_review() { rm -f "$STUB_RECORD/prompt" "$STUB_RECORD/arguments"; }

reviewed() { [ -f "$STUB_RECORD/prompt" ] && echo yes || echo no; }

hook_output() {
  local command_line="$1" directory="${2:-$repository}"
  forget_review
  jq --null-input --compact-output --arg command "$command_line" --arg cwd "$directory" \
    '{hook_event_name: "PreToolUse", tool_name: "Bash", tool_input: {command: $command}, cwd: $cwd}' \
    | bash "$HOOK"
}

decision_of() {
  [ -n "$1" ] || { echo none; return 0; }
  printf '%s' "$1" | jq --raw-output '.hookSpecificOutput.permissionDecision // "none"'
}

printf "Test group: a command that pushes nothing is ignored\n"

output="$(hook_output 'git status')"
assert_eq "git status says nothing" "" "$output"
assert_eq "and calls no reviewer" "no" "$(reviewed)"

output="$(hook_output 'ls -la')"
assert_eq "a command that is not git says nothing" "" "$output"

output="$(hook_output 'git log --oneline -- push')"
assert_eq "a git command that only mentions push says nothing" "" "$output"
assert_eq "and calls no reviewer" "no" "$(reviewed)"

output="$(hook_output 'git push')"
assert_eq "a push with no new commits says nothing" "" "$output"
assert_eq "and calls no reviewer" "no" "$(reviewed)"

commit_file "src/greeting.txt" $'Hello from the sample app.\nIt greets nobody in particular.\n' "Add a greeting"

output="$(hook_output 'git push --dry-run')"
assert_eq "a dry run is not reviewed" "no" "$(reviewed)"

output="$(REPOSITORY_LEAKS_REVIEWING=1 hook_output 'git push')"
assert_eq "a push made from inside a review is not reviewed again" "no" "$(reviewed)"

printf "\nTest group: a clean diff allows the push\n"

output="$(STUB_REPLY=NONE hook_output 'git push')"
assert_eq "a NONE answer gives no decision, so the push goes on as usual" "none" "$(decision_of "$output")"
assert_eq "and prints nothing" "" "$output"
assert_eq "the reviewer was asked" "yes" "$(reviewed)"
grep --quiet --fixed-strings 'src/greeting.txt:1: Hello from the sample app.' "$STUB_RECORD/prompt"
assert_holds "the reviewer read each added line with its file and line" "$?"
grep --quiet --fixed-strings 'src/greeting.txt:2: It greets nobody in particular.' "$STUB_RECORD/prompt"
assert_holds "and the next line's number" "$?"
grep --quiet --extended-regexp '^commit [0-9a-f]+ message:1: Add a greeting$' "$STUB_RECORD/prompt"
assert_holds "and the commit message" "$?"
grep --quiet --fixed-strings 'A sample project.' "$STUB_RECORD/prompt"
assert_holds "but nothing the remote already has" "$((1 - $?))"
grep --quiet --line-regexp -- '--safe-mode' "$STUB_RECORD/arguments"
assert_holds "the reviewer runs with no plugins or hooks of its own" "$?"
grep --quiet --line-regexp -- 'haiku' "$STUB_RECORD/arguments"
assert_holds "on the small model by default" "$?"
output="$(STUB_REPLY='none.' hook_output 'git push')"
assert_eq "a lower-case none with a full stop is still clean" "none" "$(decision_of "$output")"
assert_eq "and still prints nothing" "" "$output"

printf "\nTest group: a flagged diff asks\n"

commit_file "src/partner.txt" $'Shipping partner list\nQuillfeather Freight, account 4471\n' "Add the partner list"
output="$(STUB_REPLY='- `src/partner.txt:2: names a freight client and an account number`' hook_output 'git push origin main')"
assert_eq "a finding asks" "ask" "$(decision_of "$output")"
reason="$(printf '%s' "$output" | jq --raw-output '.hookSpecificOutput.permissionDecisionReason')"
printf '%s\n' "$reason" | grep --quiet --fixed-strings 'src/partner.txt:2: names a freight client and an account number'
assert_holds "the reason quotes the file and line of the finding" "$?"
printf '%s\n' "$reason" | grep --quiet --fixed-strings 'not a gate'
assert_holds "and says it is a warning, not a gate" "$?"
grep --quiet --fixed-strings 'src/greeting.txt:1:' "$STUB_RECORD/prompt"
assert_holds "every commit not yet on the remote is read" "$?"

output="$(STUB_REPLY=$'src/partner.txt:1: a real list title\nsrc/partner.txt:2: an account number' hook_output 'git push')"
reason="$(printf '%s' "$output" | jq --raw-output '.hookSpecificOutput.permissionDecisionReason')"
assert_eq "two findings are both quoted" "2" "$(printf '%s\n' "$reason" | grep --count 'src/partner.txt:[12]:')"

printf "\nTest group: a review that fails lets the push go ahead with one line\n"

started="$SECONDS"
output="$(REPOSITORY_LEAKS_TIMEOUT=1 STUB_SLEEP=5 hook_output 'git push')"
elapsed=$((SECONDS - started))
assert_eq "a timeout gives no decision" "none" "$(decision_of "$output")"
assert_eq "and prints one line" "1" "$(printf '%s\n' "$output" | grep --count '')"
printf '%s' "$output" | jq --raw-output '.systemMessage' | grep --quiet 'skipped the review.*took more than 1 seconds'
assert_holds "saying the review was skipped because it ran out of time" "$?"
[ "$elapsed" -lt 4 ]
assert_holds "and it does not wait for the reviewer to finish" "$?"

output="$(STUB_STATUS=1 STUB_REPLY='Failed to authenticate' hook_output 'git push')"
assert_eq "a reviewer that fails gives no decision" "none" "$(decision_of "$output")"
printf '%s' "$output" | jq --raw-output '.systemMessage' | grep --quiet 'skipped the review.*exited with status 1'
assert_holds "and says it skipped" "$?"

output="$(STUB_REPLY='I could not decide about these lines.' hook_output 'git push')"
assert_eq "an answer that is neither NONE nor findings gives no decision" "none" "$(decision_of "$output")"
printf '%s' "$output" | jq --raw-output '.systemMessage' | grep --quiet 'skipped the review'
assert_holds "and says it skipped" "$?"

no_claude="$sandbox/no-claude"
mkdir -p "$no_claude"
for tool in jq git bash perl; do ln -sf "$(command -v "$tool")" "$no_claude/$tool"; done
output="$(PATH="$no_claude:/usr/bin:/bin" hook_output 'git push')"
printf '%s' "$output" | jq --raw-output '.systemMessage' | grep --quiet 'claude command is not on this PATH'
assert_holds "no claude command at all skips with a line" "$?"

printf "\nTest group: what the reviewer is given\n"

git -C "$repository" push --quiet origin main 2>/dev/null
printf '{\n  "lockfileVersion": 3,\n  "name": "sample"\n}\n' > "$repository/package-lock.json"
printf 'GIF89a\001\000\001\000\000\377\000,' > "$repository/pixel.gif"
printf '\000\001\002binary\000' > "$repository/blob.dat"
mkdir -p "$repository/notes"
printf 'Remember to water the office fern.\n' > "$repository/notes/todo.txt"
git -C "$repository" add package-lock.json pixel.gif blob.dat notes/todo.txt
git -C "$repository" commit --quiet --message "Add notes and generated files"

output="$(hook_output 'git push')"
grep --quiet --fixed-strings 'notes/todo.txt:1: Remember to water the office fern.' "$STUB_RECORD/prompt"
assert_holds "a text file is read" "$?"
grep --quiet --fixed-strings 'package-lock.json' "$STUB_RECORD/prompt"
assert_holds "a lock file is not" "$((1 - $?))"
grep --quiet --fixed-strings 'pixel.gif' "$STUB_RECORD/prompt"
assert_holds "an image is not" "$((1 - $?))"
grep --quiet --fixed-strings 'blob.dat' "$STUB_RECORD/prompt"
assert_holds "a file git calls binary is not" "$((1 - $?))"
grep --quiet --fixed-strings 'src/greeting.txt' "$STUB_RECORD/prompt"
assert_holds "a commit already on the remote is not" "$((1 - $?))"
grep --quiet --fixed-strings 'Zephyrcrest' "$STUB_RECORD/prompt" "$STUB_RECORD/arguments"
assert_holds "a term list on disk never reaches the reviewer" "$((1 - $?))"

git -C "$repository" push --quiet origin main 2>/dev/null
commit_file "notes/long.txt" $'one\ntwo\nthree\nfour\nfive\n' "Add a long note"
output="$(REPOSITORY_LEAKS_MAX_LINES=3 STUB_REPLY='notes/long.txt:1: a test finding' hook_output 'git push')"
assert_eq "a diff over the limit is cut to that many lines" "3" \
  "$(grep --count --extended-regexp '^(commit [0-9a-f]+ message|notes/long.txt):[0-9]+: ' "$STUB_RECORD/prompt")"
grep --quiet --fixed-strings 'notes/long.txt:3: three' "$STUB_RECORD/prompt"
assert_holds "keeping the first lines" "$((1 - $?))"
printf '%s' "$output" | jq --raw-output '.hookSpecificOutput.permissionDecisionReason' \
  | grep --quiet --fixed-strings 'Only the first 3 of the 6 added lines were read.'
assert_holds "and a finding says how much was read" "$?"

printf "\nTest group: the push is found however the command reaches it\n"

output="$(hook_output "git -C $repository push origin main" "$sandbox")"
assert_eq "git -C names the repository" "yes" "$(reviewed)"

output="$(hook_output "cd repository && git push" "$sandbox")"
assert_eq "a cd before the push names the repository" "yes" "$(reviewed)"

output="$(hook_output "git status && git push --force-with-lease origin HEAD:main")"
assert_eq "a push after another command, with a refspec" "yes" "$(reviewed)"

output="$(hook_output "git push origin :old-branch")"
assert_eq "deleting a remote branch pushes nothing new" "no" "$(reviewed)"

output="$(hook_output "git push --repo=$sandbox/remote.git")"
assert_eq "a remote given by path still finds the new commits" "yes" "$(reviewed)"

git -C "$repository" push --quiet origin main 2>/dev/null
git -C "$repository" checkout --quiet -b side
commit_file "side.txt" $'A side branch note.\n' "Add a side note"
git -C "$repository" checkout --quiet main
output="$(hook_output "git push origin side")"
grep --quiet --fixed-strings 'side.txt:1: A side branch note.' "$STUB_RECORD/prompt"
assert_holds "a new branch is read for its commits the remote lacks" "$?"

printf "Test group: the ids of the repository's own tickets\n"

git -C "$repository" checkout --quiet -b tickets
commit_file "tickets.txt" $'See ABC-12, abc-13, XABC-14, ABC-15th and NOP-16.\nABC-17 is for Zephyrcrest.\n' "Fix the labels (ABC-12)"
prompt_holds() { grep --quiet --fixed-strings -- "$1" "$STUB_RECORD/prompt"; echo "$?"; }

output="$(hook_output 'git push origin tickets')"
assert_holds "with no keys named, the message is read whole" "$(prompt_holds 'Fix the labels (ABC-12)')"

mkdir -p "$repository/.repository-leaks"
printf '{ "OWN_TICKET_KEYS": "ABC, XYZ" }\n' > "$repository/.repository-leaks/settings.json"
output="$(hook_output 'git push origin tickets')"
assert_holds "an own id in the message is not read" "$(prompt_holds 'Fix the labels ([own ticket])')"
assert_holds "in either case, and no other key is touched" \
  "$(prompt_holds 'tickets.txt:1: See [own ticket], [own ticket], XABC-14, ABC-15th and NOP-16.')"
assert_holds "the rest of a line that names one is still read" "$(prompt_holds 'tickets.txt:2: [own ticket] is for Zephyrcrest.')"

output="$(STUB_REPLY='tickets.txt:2: names a company' hook_output 'git push origin tickets')"
assert_eq "and a finding in it still asks" "ask" "$(decision_of "$output")"

output="$(hook_output "git -C $repository push origin tickets" "$sandbox")"
assert_holds "the keys are those of the repository pushed" "$(prompt_holds 'Fix the labels ([own ticket])')"

other="$sandbox/other"
git clone --quiet "$sandbox/remote.git" "$other" 2>/dev/null
git -C "$other" commit --quiet --allow-empty --message "Fix the export (ABC-12)"
output="$(hook_output "git -C $other push origin HEAD:other")"
assert_holds "and never those of the folder the command starts in" "$(prompt_holds 'Fix the export (ABC-12)')"

printf "\n%d passed, %d failed\n" "$pass" "$fail"
[ "$fail" -eq 0 ]
