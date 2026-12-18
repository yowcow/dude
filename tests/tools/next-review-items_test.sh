#!/usr/bin/env bash
# Table test for tools/next-review-items.sh: which review items a watch-pr
# round must answer, how long to wait when there are none, and when the PR is
# over. Every row asserts 0 gh calls: the script reads facts and origin only.
#
# RED verification (see tests/README.md): the script is new, so there is no
# pre-fix version to run; before it existed every row failed (no such file).
# Mutants measured in a copy under `mktemp -d` (tools/ siblings beside it):
# - dropping the `Bot` exclusion for conversation comments fails
#   'comment: bot conversation comment is dropped';
# - dropping the not-a-digit check after a URL in a viewer comment body fails
#   'viewer link: longer id does not count';
# - dropping `-x` from the `handled` match fails
#   'handled: longer id does not count';
# - applying handled lines to threads fails
#   'thread: handled line does not hide a thread';
# - comparing `handled` lines with the unmarked review URL only fails
#   'handled: marked no-claim review body is not returned';
# - comparing `handled` lines with the marked item only fails
#   'handled: no-claim review body is not returned';
# - checking viewer-comment links with the marked item fails
#   'viewer link: review body linked from a later body file is not returned';
# - printing the review's plain URL fails
#   'review: marked body returned, viewer-last thread is not'.
set -euo pipefail

# shellcheck source-path=SCRIPTDIR
# shellcheck source=../lib/harness.sh
# shellcheck disable=SC1091
. "$(dirname -- "${BASH_SOURCE[0]}")/../lib/harness.sh"
# shellcheck source-path=SCRIPTDIR
# shellcheck source=../lib/gitrepo.sh
# shellcheck disable=SC1091
. "$(dirname -- "${BASH_SOURCE[0]}")/../lib/gitrepo.sh"

SUT="${SUT:-${REPO_ROOT}/tools/next-review-items.sh}"

failed=0
total=0

TMPDIR="$HARNESS_TMP"
export TMPDIR

WORK="$(git_repo_scratch work)"
git_repo_init "$WORK" main
git_repo_remote "$WORK" origin 'https://github.com/Acme/Widgets.git'

U=https://github.com/acme/widgets/pull/12
T11="$U#discussion_r11"
T12="$U#discussion_r12"
R21="$U#pullrequestreview-21"
M21="body-only:$R21"
C31="$U#issuecomment-31"
C45="$U#issuecomment-45"
C456="$U#issuecomment-456"
NEED_ALL='NEED repo=acme/widgets pr.number=12 viewer.login pr.state pr.unresolved-thread pr.review pr.comment pr.viewer-comment.body-file\n'
NONE=''

# emit <name> <newline-separated elements>
emit() {
  local n=0 line
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    printf '%s=%s\n' "$1" "$line"
    n=$((n + 1))
  done <<<"$2"
  printf '%s.total=%s\n' "$1" "$n"
}

# facts <pr.state> <threads> <reviews> <comments> <body-files>  prints a fixture's path
facts() {
  {
    printf 'repo=acme/widgets\npr.number=12\nviewer.login=me\npr.state=%s\n' "$1"
    emit pr.unresolved-thread "$2"
    emit pr.review "$3"
    emit pr.comment "$4"
    emit pr.viewer-comment.body-file "$5"
  } | facts_file
}

# facts_sed <facts-file> <sed-expr>  prints the path of an edited copy
facts_sed() {
  sed "$2" "$1" | facts_file
}

# The facts of an open PR with nothing to answer.
IDLE_FACTS="$(facts OPEN "$NONE" "$NONE" "$NONE" "$NONE")"

# body <text>  prints the path of a file holding the text as given
body() {
  local f
  f="$(mktemp "${HARNESS_TMP}/body.XXXXXX")"
  printf '%s' "$1" >"$f"
  printf '%s\n' "$f"
}

# state_file <interval> [<handled-item>...]  prints a state file's path
state_file() {
  local f h interval="$1"
  shift
  f="$(mktemp "${HARNESS_TMP}/state.XXXXXX")"
  printf 'dude-watch interval=%s\n' "$interval" >"$f"
  for h in "$@"; do
    printf 'handled %s\n' "$h" >>"$f"
  done
  printf '%s\n' "$f"
}

# shellcheck disable=SC2317,SC2329 # reached through tally
check_missing() {
  if [ -e "$2" ]; then
    printf 'FAIL %s: %s still exists\n' "$1" "$2"
    return 1
  fi
}

# shellcheck disable=SC2317,SC2329 # reached through tally
check_content() {
  check_eq "$1" "$(printf '%b' "$2")" "$(cat "$3")"
}

# state_row <name> <facts> <state> <want-stdout>  one call with a given state;
# `<state>` in the answer stands for the state file's path.
state_row() {
  local name="$1" f="$2" s="$3" want="$4"
  row_start
  run_in "$WORK" 12 --state "$s" --facts "$f"
  assert_row "$name" 0 "${want//<state>/$s}" 0
}

row_start
run_in "$WORK" 12
assert_row 'no facts: NEED pins repo and pr' 0 "$NEED_ALL" 0

row_start
TMPDIR="$(git_repo_scratch tmp-need)"
export TMPDIR
run_in "$WORK" 12
assert_row 'first call NEED leaves no state file' 0 "$NEED_ALL" 0
tally check_eq 'first call NEED: no file left' '' "$(find "$TMPDIR" -type f)"
TMPDIR="$HARNESS_TMP"
export TMPDIR

S="$(state_file 0)"
state_row 'thread: last comment by someone else' "$(facts OPEN "$T11 alice User" "$NONE" "$NONE" "$NONE")" "$S" "ITEMS <state>\n$T11 human\n"

S="$(state_file 0)"
state_row 'thread: last comment by viewer is dropped' "$(facts OPEN "$T11 me User" "$NONE" "$NONE" "$NONE")" "$S" 'WAIT 60 <state>\n'

S="$(state_file 0)"
state_row 'comment: bot conversation comment is dropped' "$(facts OPEN "$NONE" "$NONE" "$C31 ci-bot Bot" "$NONE")" "$S" 'WAIT 60 <state>\n'

S="$(state_file 0)"
state_row 'bot review body and bot thread are kept' "$(facts OPEN "$T12 copilot Bot" "$R21 Copilot Bot" "$NONE" "$NONE")" "$S" "ITEMS <state>\n$T12 bot\n$M21 bot\n"

S="$(state_file 0)"
state_row 'human comment kept, viewer review and comment dropped' \
  "$(facts OPEN "$NONE" "$R21 me User" "$(printf '%s\n%s' "$C31 alice User" "$C45 me User")" "$NONE")" "$S" "ITEMS <state>\n$C31 human\n"

S="$(state_file 0 "$R21")"
state_row 'handled: no-claim review body is not returned' "$(facts OPEN "$NONE" "$R21 alice User" "$NONE" "$NONE")" "$S" 'WAIT 60 <state>\n'

S="$(state_file 0 "$M21")"
state_row 'handled: marked no-claim review body is not returned' "$(facts OPEN "$NONE" "$R21 alice User" "$NONE" "$NONE")" "$S" 'WAIT 60 <state>\n'

S="$(state_file 0)"
state_row 'review: marked body returned, viewer-last thread is not' "$(facts OPEN "$T11 me User" "$R21 alice User" "$NONE" "$NONE")" "$S" "ITEMS <state>\n$M21 human\n"

S="$(state_file 0)"
state_row 'comment: account type other than Bot or User is human' "$(facts OPEN "$NONE" "$NONE" "$C31 acme Organization" "$NONE")" "$S" "ITEMS <state>\n$C31 human\n"

S="$(state_file 0 "$C31")"
state_row 'handled: comment is not returned' "$(facts OPEN "$NONE" "$NONE" "$C31 alice User" "$NONE")" "$S" 'WAIT 60 <state>\n'

S="$(state_file 0 "$C456")"
state_row 'handled: longer id does not count' "$(facts OPEN "$NONE" "$NONE" "$C45 alice User" "$NONE")" "$S" "ITEMS <state>\n$C45 human\n"

S="$(state_file 0 "$T11")"
state_row 'thread: handled line does not hide a thread' "$(facts OPEN "$T11 alice User" "$NONE" "$NONE" "$NONE")" "$S" "ITEMS <state>\n$T11 human\n"

S="$(state_file 0)"
B="$(body "see $C45
")"
state_row 'viewer link: answered comment is not returned' "$(facts OPEN "$NONE" "$NONE" "$C45 alice User" "$B")" "$S" 'WAIT 60 <state>\n'

S="$(state_file 0)"
B="$(body "see $C45")"
state_row 'viewer link: link at the end of the body counts' "$(facts OPEN "$NONE" "$NONE" "$C45 alice User" "$B")" "$S" 'WAIT 60 <state>\n'

S="$(state_file 0)"
B="$(body "see $C456
")"
state_row 'viewer link: longer id does not count' "$(facts OPEN "$NONE" "$NONE" "$C45 alice User" "$B")" "$S" "ITEMS <state>\n$C45 human\n"

S="$(state_file 0)"
B="$(body "see $C456 and $C45
")"
state_row 'viewer link: exact link after a longer id counts' "$(facts OPEN "$NONE" "$NONE" "$C45 alice User" "$B")" "$S" 'WAIT 60 <state>\n'

S="$(state_file 0)"
B1="$(body "unrelated
")"
B2="$(body "see $R21
")"
state_row 'viewer link: review body linked from a later body file is not returned' \
  "$(facts OPEN "$NONE" "$R21 alice User" "$NONE" "$(printf '%s\n%s' "$B1" "$B2")")" "$S" 'WAIT 60 <state>\n'

# first call without --state: the script creates the file
row_start
TMPDIR="$(git_repo_scratch tmp-items)"
export TMPDIR
run_in "$WORK" 12 --facts "$(facts OPEN "$NONE" "$NONE" "$C31 alice User" "$NONE")"
NEWF="$(find "$TMPDIR" -type f | head -1)"
assert_row 'first call answers pre-existing items' 0 "ITEMS ${NEWF}\n$C31 human\n" 0
tally check_eq 'first call ITEMS: one state file' 1 "$(find "$TMPDIR" -type f | wc -l | tr -d ' ')"
tally check_content 'first call ITEMS: interval 0' 'dude-watch interval=0\n' "$NEWF"

row_start
TMPDIR="$(git_repo_scratch tmp-wait)"
export TMPDIR
run_in "$WORK" 12 --facts "$IDLE_FACTS"
NEWF="$(find "$TMPDIR" -type f | head -1)"
assert_row 'first call with nothing: WAIT 60' 0 "WAIT 60 ${NEWF}\n" 0
tally check_eq 'first call WAIT: one state file' 1 "$(find "$TMPDIR" -type f | wc -l | tr -d ' ')"
tally check_content 'first call WAIT: interval 60' 'dude-watch interval=60\n' "$NEWF"
TMPDIR="$HARNESS_TMP"
export TMPDIR

# idle rounds: the interval doubles to the cap
row_start
S="$(state_file 0)"
seq_out=''
for _ in 1 2 3 4 5 6; do
  run_in "$WORK" 12 --state "$S" --facts "$IDLE_FACTS"
  seq_out="${seq_out}$(cat "$SUT_STDOUT")|"
done
assert_row 'idle: last round holds the cap' 0 "WAIT 900 ${S}\n" 0
want_seq=''
for n in 60 120 240 480 900 900; do want_seq="${want_seq}WAIT ${n} ${S}|"; done
tally check_eq 'idle: interval doubles to the cap' "$want_seq" "$seq_out"

row_start
S="$(state_file 480)"
run_in "$WORK" 12 --state "$S" --facts "$(facts OPEN "$NONE" "$NONE" "$C31 alice User" "$NONE")"
first_out="$(cat "$SUT_STDOUT")"
run_in "$WORK" 12 --state "$S" --facts "$IDLE_FACTS"
assert_row 'items reset the interval' 0 "WAIT 60 ${S}\n" 0
tally check_eq 'items reset the interval: first answer' "$(printf 'ITEMS %s\n%s human' "$S" "$C31")" "$first_out"

# the caller's handled lines survive the script's rewrite
S="$(state_file 60 "$C31")"
state_row 'state: handled lines survive a WAIT' "$IDLE_FACTS" "$S" 'WAIT 120 <state>\n'
tally check_content 'state: handled lines survive a WAIT: content' "dude-watch interval=120\nhandled $C31\n" "$S"

S="$(state_file 240 "$C31")"
state_row 'state: handled lines survive ITEMS' "$(facts OPEN "$NONE" "$NONE" "$C45 alice User" "$NONE")" "$S" "ITEMS <state>\n$C45 human\n"
tally check_content 'state: handled lines survive ITEMS: content' "dude-watch interval=0\nhandled $C31\n" "$S"

# the PR is over
S="$(state_file 120)"
state_row 'merged: STOP and the state is removed' "$(facts MERGED "$NONE" "$NONE" "$C31 alice User" "$NONE")" "$S" 'STOP pr-merged\n'
tally check_missing 'merged: state removed' "$S"

S="$(state_file 120)"
state_row 'closed: STOP and the state is removed' "$(facts CLOSED "$NONE" "$NONE" "$C31 alice User" "$NONE")" "$S" 'STOP pr-closed\n'
tally check_missing 'closed: state removed' "$S"

# a state that is not ours
state_row 'state: missing file' "$IDLE_FACTS" "${HARNESS_TMP}/no-such-state" 'STOP watch-state-invalid\n'

S="$(mktemp "${HARNESS_TMP}/state.XXXXXX")"
printf 'dude-wait round=1\n' >"$S"
state_row 'state: foreign header' "$IDLE_FACTS" "$S" 'STOP watch-state-invalid\n'

S="$(state_file 0)"
printf 'done %s\n' "$C31" >>"$S"
state_row 'state: bad trailing line' "$IDLE_FACTS" "$S" 'STOP watch-state-invalid\n'
tally check_content 'state: bad trailing line keeps the file' "dude-watch interval=0\ndone $C31\n" "$S"

# elements the contract does not allow
malformed_row() {
  state_row "$1" "$2" "$(state_file 0)" 'STOP review-item-malformed\n'
}
malformed_row 'malformed: two fields' "$(facts OPEN "$NONE" "$NONE" "$C31 alice" "$NONE")"
malformed_row 'malformed: api url without fragment' "$(facts OPEN "$NONE" "https://api.github.com/repos/acme/widgets/pulls/12/reviews/21 alice User" "$NONE" "$NONE")"
malformed_row 'malformed: thread list holding a comment url' "$(facts OPEN "$C31 alice User" "$NONE" "$NONE" "$NONE")"
malformed_row 'malformed: unreadable body file' "$(facts OPEN "$NONE" "$NONE" "$NONE" "${HARNESS_TMP}/no-such-body")"

# the facts self-check
row_start
run_in "$WORK" 12 --facts "$(facts_sed "$IDLE_FACTS" 's/^pr.number=12$/pr.number=13/')"
assert_row 'pr number mismatch' 0 'STOP fact-mismatch\n' 0

row_start
run_in "$WORK" 12 --facts "$(facts_sed "$(facts OPEN "$NONE" "$NONE" "$C31 alice User" "$NONE")" 's/^pr.comment.total=1$/pr.comment.total=2/')"
assert_row 'list total disagrees' 0 'STOP fact-count\n' 0

row_start
run_in "$WORK" 12 --facts "$(facts DRAFT "$NONE" "$NONE" "$NONE" "$NONE")"
assert_row 'state enum' 0 'STOP fact-enum\n' 0

NOORIGIN="$(git_repo_scratch noorigin)"
git_repo_init "$NOORIGIN" main
row_start
run_in "$NOORIGIN" 12 --facts "$IDLE_FACTS"
assert_row 'no origin: repo lookup fails' 0 'STOP repo-lookup-failed\n' 0

# usage
row_start
run_in "$WORK"
assert_row 'usage: no arguments' 2 '' 0

row_start
run_in "$WORK" abc
assert_row 'usage: non-numeric pr' 2 '' 0

row_start
run_in "$WORK" 12 --state
assert_row 'usage: --state without value' 2 '' 0

row_start
run_in "$WORK" 12 --since x
assert_row 'usage: unknown flag' 2 '' 0

row_start
run_in "$WORK" 12 --state a --state b
assert_row 'usage: --state given twice' 2 '' 0

harness_exit "$failed" "$total"
