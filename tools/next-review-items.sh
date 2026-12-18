#!/usr/bin/env bash
# Choose the review items a watch-pr round must answer, or how long to wait
# when there are none, or that the PR is over.
#
# The watch-pr round is the caller. It reads no GitHub itself; without facts it
# answers NEED, pinning the PR to origin's repository and the number given.
#
# Silent failures this guards. A thread is never matched against `handled`
# lines: a reply makes the last author the viewer and drops it, and a
# reviewer's later reply must bring it back. Url, login and type are one list
# element, so a bot's comment cannot take a human's author from a list that
# drifted out of step. A url in the viewer's own comment body counts as an
# answer only when no digit follows, so #issuecomment-45 is not answered by
# a link to #issuecomment-456.
#
# State file: `dude-watch interval=<n>` (0 after ITEMS), then `handled <item>`
# lines the caller appends and this script never rewrites. `<item>` is the item
# exactly as printed after ITEMS; a review's unmarked URL also counts for its
# body. The caller passes the path printed after ITEMS back as --state, as it
# does after WAIT. A caller restarting a watch may create the file with only
# `dude-watch interval=0` plus its kept `handled` lines and pass it on the first
# call: otherwise a no-claim body, which nothing links to, is returned again on
# every restart.
#
# Facts: contracts/facts.md.
# Review-body marker: contracts/review-body-marker.md.
# Conventions: contracts/script-conventions.md.
# STOP slugs: contracts/stop-registry.md.
#
# Usage: next-review-items.sh <pr-number> [--state <file>] [--facts <file>]
# Output: ITEMS <state-file> + "<item> bot|human"... | WAIT <seconds> <state-file>
#         | NEED <token>... | STOP <slug>
set -euo pipefail

usage() {
  echo "Usage: $0 <pr-number> [--state <file>] [--facts <file>]" >&2
  exit 2
}

FACTS=''
STATE=''
ARGS=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --state)
      if [ "$#" -lt 2 ] || [ -z "$2" ] || [ -n "$STATE" ]; then usage; fi
      STATE="$2"
      shift 2
      ;;
    --facts)
      if [ "$#" -lt 2 ] || [ -z "$2" ] || [ -n "$FACTS" ]; then usage; fi
      FACTS="$2"
      shift 2
      ;;
    *)
      ARGS+=("$1")
      shift
      ;;
  esac
done

[ "${#ARGS[@]}" -eq 1 ] || usage
PR="${ARGS[0]}"
[[ "$PR" =~ ^[0-9]+$ ]] || usage

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
FACTS_SH="${SCRIPT_DIR}/facts.sh"

STATE_OWNED=''
TMP_OWNED=''
cleanup() {
  if [ -n "$STATE_OWNED" ]; then rm -f -- "$STATE_OWNED" || true; fi
  if [ -n "$TMP_OWNED" ]; then rm -f -- "$TMP_OWNED" || true; fi
}
trap cleanup EXIT

stop() {
  echo "STOP $1"
  exit 0
}

INTERVAL=0
HANDLED=''
if [ -n "$STATE" ]; then
  if [ ! -f "$STATE" ] || [ ! -r "$STATE" ]; then stop watch-state-invalid; fi
  first=1
  while IFS= read -r line || [ -n "$line" ]; do
    if [ "$first" = 1 ]; then
      first=0
      [[ "$line" =~ ^dude-watch\ interval=(0|[1-9][0-9]*)$ ]] || stop watch-state-invalid
      INTERVAL="${BASH_REMATCH[1]}"
    elif [[ "$line" =~ ^handled\ ([^[:space:]]+)$ ]]; then
      HANDLED="${HANDLED}${BASH_REMATCH[1]}"$'\n'
    elif [ -n "$line" ]; then
      stop watch-state-invalid
    fi
  done <"$STATE"
  [ "$first" = 0 ] || stop watch-state-invalid
fi

if ! REPO="$(bash "${SCRIPT_DIR}/origin-repo.sh")"; then
  stop repo-lookup-failed
fi

if ! VERDICT="$(bash "$FACTS_SH" check "$FACTS" \
  "repo=${REPO}" "pr.number=${PR}" viewer.login 'pr.state:OPEN,MERGED,CLOSED' \
  'pr.unresolved-thread[]' 'pr.review[]' 'pr.comment[]' 'pr.viewer-comment.body-file[]')"; then
  stop facts-read-failed
fi
case "$VERDICT" in
  OK) ;;
  "NEED "?* | "STOP "?*)
    echo "$VERDICT"
    exit 0
    ;;
  *) stop facts-answer-malformed ;;
esac

# fact <var> <name>: assign the value into the caller's variable. The value is
# never printed: called as $(fact ...) the exit 0 would land in a subshell,
# leaving the caller running and reading "STOP ..." back as data.
fact() {
  local value
  if ! value="$(bash "$FACTS_SH" get "$FACTS" "$2")"; then
    stop facts-read-failed
  fi
  printf -v "$1" '%s' "$value"
}

PR_STATE=''
ME=''
THREADS=''
REVIEWS=''
COMMENTS=''
BODY_FILES=''
fact PR_STATE pr.state
fact ME viewer.login

case "$PR_STATE" in
  MERGED | CLOSED)
    if [ -n "$STATE" ]; then rm -f -- "$STATE"; fi
    if [ "$PR_STATE" = MERGED ]; then stop pr-merged; fi
    stop pr-closed
    ;;
esac

fact THREADS pr.unresolved-thread
fact REVIEWS pr.review
fact COMMENTS pr.comment
fact BODY_FILES pr.viewer-comment.body-file

# check_items <list> <url-fragment>: every element is `<url> <login> <type>`.
check_items() {
  local line fields
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    read -r -a fields <<<"$line"
    [ "${#fields[@]}" -eq 3 ] || stop review-item-malformed
    case "${fields[0]}" in
      https://*"$2"*) ;;
      *) stop review-item-malformed ;;
    esac
  done <<<"$1"
}
check_items "$THREADS" '#discussion_r'
check_items "$REVIEWS" '#pullrequestreview-'
check_items "$COMMENTS" '#issuecomment-'

BODIES=''
while IFS= read -r path; do
  [ -n "$path" ] || continue
  if [ ! -f "$path" ] || [ ! -r "$path" ]; then stop review-item-malformed; fi
  BODIES="${BODIES}$(cat -- "$path")"$'\n'
done <<<"$BODY_FILES"

in_bodies() {
  local rest="$BODIES" after
  while [[ "$rest" == *"$1"* ]]; do
    after="${rest#*"$1"}"
    if [[ "${after:0:1}" != [0-9] ]]; then return 0; fi
    rest="$after"
  done
  return 1
}

# answered <item> <url>: a `handled` line names the item as printed or, for a
# review body, the plain review URL; a viewer comment links the plain URL.
answered() {
  grep -Fxq -- "$1" <<<"$HANDLED" || grep -Fxq -- "$2" <<<"$HANDLED" || in_bodies "$2"
}

add_item() {
  local kind=human
  if [ "$2" = Bot ]; then kind=bot; fi
  ITEMS="${ITEMS}$1 ${kind}"$'\n'
}

ITEMS=''
while read -r url login type; do
  [ -n "$url" ] || continue
  [ "$login" != "$ME" ] || continue
  add_item "$url" "$type"
done <<<"$THREADS"
while read -r url login type; do
  [ -n "$url" ] || continue
  [ "$login" != "$ME" ] || continue
  item="body-only:${url}"
  if answered "$item" "$url"; then continue; fi
  add_item "$item" "$type"
done <<<"$REVIEWS"
while read -r url login type; do
  [ -n "$url" ] || continue
  [ "$login" != "$ME" ] || continue
  [ "$type" != Bot ] || continue
  if answered "$url" "$url"; then continue; fi
  add_item "$url" "$type"
done <<<"$COMMENTS"

if [ -n "$ITEMS" ]; then
  NEXT=0
elif [ "$INTERVAL" -eq 0 ]; then
  NEXT=60
else
  NEXT=$((INTERVAL * 2))
  if [ "$NEXT" -gt 900 ]; then NEXT=900; fi
fi

if [ -z "$STATE" ]; then
  STATE="$(mktemp "${TMPDIR:-/tmp}/dude-watch.XXXXXX")"
  STATE_OWNED="$STATE"
  printf 'dude-watch interval=%s\n' "$NEXT" >"$STATE"
else
  TMP_OWNED="$(mktemp "${STATE}.XXXXXX")"
  printf 'dude-watch interval=%s\n' "$NEXT" >"$TMP_OWNED"
  tail -n +2 -- "$STATE" >>"$TMP_OWNED"
  mv -f -- "$TMP_OWNED" "$STATE"
  TMP_OWNED=''
fi

if [ -n "$ITEMS" ]; then
  echo "ITEMS ${STATE}"
  printf '%s' "$ITEMS"
else
  echo "WAIT ${NEXT} ${STATE}"
fi
STATE_OWNED=''
