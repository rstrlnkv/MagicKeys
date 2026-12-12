#!/usr/bin/env bash
# Offline fixture: the configured origin is a temporary local repository.
set -euo pipefail

src=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
git init -q -b stable repo
git init -q --bare remote
cd repo
git config user.name Fixture
git config user.email fixture@example.test
mkdir scripts
cp "$src/scripts/build-number.sh" scripts/
git add -- scripts/build-number.sh
git commit -qm base
git remote add origin "$tmp/remote"
git push -q origin stable
git switch -qc beta
git commit -qm beta --allow-empty
git push -q origin beta
git switch -qc dev stable
git commit -qm dev --allow-empty
git push -q origin dev
git switch -qc feature
git commit -qm feature --allow-empty

expect() {
  local wanted=$1; shift
  local actual
  actual=$(bash scripts/build-number.sh "$@")
  [[ "$actual" == "$wanted" ]] || { printf 'Expected %s; got %s\n' "$wanted" "$actual" >&2; exit 1; }
}
reject() {
  local reason=$1; shift
  if "$@" >"$tmp/stdout" 2>"$tmp/stderr"; then
    printf 'Unexpected success: %s\n' "$reason" >&2
    exit 1
  fi
  [[ ! -s "$tmp/stdout" ]]
  grep -Fq "$reason" "$tmp/stderr"
}
expect 4
git tag v1.2.3.DEV.4
expect 4
expect 4 v1.2.3.DEV.4
git switch --detach -q dev
reject 'tag does not identify this commit' bash scripts/build-number.sh v1.2.3.DEV.4
reject 'checkout' bash -c 'cd "$1"; mkdir -p foreign/scripts; cp scripts/build-number.sh foreign/scripts; bash foreign/scripts/build-number.sh' _ "$PWD"
git switch -q -c rival beta
git commit -qm rival --allow-empty
reject 'belongs to another commit' bash scripts/build-number.sh
git switch -q feature
git tag -d v1.2.3.DEV.4 >/dev/null
git tag -a v1.2.3.BETA.80 -m fixture
expect 80 v1.2.3.BETA.80
reject 'below v1.2.3.BETA.80' bash scripts/build-number.sh
reject 'Git environment redirects' env GIT_DIR= bash scripts/build-number.sh
git push -q origin --delete beta
reject 'missing refs/remotes/origin/beta' bash scripts/build-number.sh
printf 'Build number: 10 local fixture checks passed.\n'
