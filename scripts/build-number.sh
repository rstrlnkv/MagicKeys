#!/usr/bin/env bash
# Print the Core build number. For a prerelease rebuild, pass its exact tag.
set -euo pipefail

fail() { printf 'Build number: %s\n' "$*" >&2; exit 1; }
[[ $# -le 1 ]] || fail 'expected at most one prerelease tag'
[[ ! ${GIT_DIR+x} && ! ${GIT_WORK_TREE+x} && ! ${GIT_INDEX_FILE+x} && ! ${GIT_COMMON_DIR+x} ]] ||
  fail 'Git environment redirects the checkout'

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
g() { git -C "$root" "$@"; }
top=$(g rev-parse --show-toplevel 2>/dev/null) || fail 'not in a Git checkout'
[[ $(cd -- "$top" && pwd -P) == "$root" ]] || fail 'checkout does not own the repository root'
[[ $(g rev-parse --is-shallow-repository) == false ]] || fail 'shallow history'
head=$(g rev-parse --verify 'HEAD^{commit}' 2>/dev/null) || fail 'no HEAD commit'
[[ -z $(g for-each-ref --format='%(refname)' refs/replace/) ]] || fail 'replace refs are present'
grafts=$(g rev-parse --git-path info/grafts)
[[ "$grafts" = /* || "$grafts" = [A-Za-z]:* ]] || grafts="$root/$grafts"
[[ ! -s "$grafts" ]] || fail 'grafts are present'

GIT_TERMINAL_PROMPT=0 g fetch --quiet --prune --tags origin || fail 'failed to fetch origin'
refs=(refs/remotes/origin/dev refs/remotes/origin/beta refs/remotes/origin/stable)
for ref in "${refs[@]}"; do
  g rev-parse --verify --quiet "$ref^{commit}" >/dev/null || fail "missing $ref"
done

tag_pattern='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(DEV|BETA)\.([1-9][0-9]*)$'
if [[ $# = 1 ]]; then
  [[ $1 =~ $tag_pattern ]] || fail 'expected a Core DEV or BETA tag'
  number=${BASH_REMATCH[5]}
  tagged=$(g rev-parse --verify --quiet "refs/tags/$1^{commit}") || fail 'tag not found'
  [[ "$tagged" == "$head" ]] || fail 'tag does not identify this commit'
  printf '%s\n' "$number"
  exit 0
fi

count=$(g rev-list --count "${refs[@]}" "$head") || fail 'cannot count commits'
[[ $count =~ ^[1-9][0-9]*$ ]] || fail 'invalid commit count'
tags=$(g tag --list) || fail 'cannot enumerate tags'
while IFS= read -r tag; do
  [[ $tag =~ $tag_pattern ]] || continue
  number=${BASH_REMATCH[5]}
  if [[ ${#number} -gt ${#count} ]] ||
     { [[ ${#number} -eq ${#count} ]] && [[ "$number" > "$count" ]]; }; then
    fail "count $count is below $tag"
  fi
  if [[ "$number" == "$count" ]]; then
    tagged=$(g rev-parse --verify "refs/tags/$tag^{commit}") || fail 'tag is not a commit'
    [[ "$tagged" == "$head" ]] || fail "count $count belongs to another commit ($tag)"
  fi
done <<< "$tags"
printf '%s\n' "$count"
