#!/usr/bin/env bash
# Give repositories the GitHub App credentials the shared dependabot-auto-merge
# workflow uses to merge with an App token. noamsto is a personal account with
# no account-wide Actions secrets, so each repository needs its own copy.
set -euo pipefail

readonly owner=noamsto
readonly var_name=VENDOR_HASH_APP_CLIENT_ID
readonly secret_name=VENDOR_HASH_APP_PRIVATE_KEY
readonly caller=.github/workflows/dependabot-auto-merge.yml

usage() {
  echo "usage: ${0##*/} --client-id <id> --key-file <path.pem> [--dry-run] (--all | <repo>...)" >&2
  exit 2
}

die() {
  echo "error: $*" >&2
  exit 1
}

client_id=
key_file=
dry_run=0
all=0
failed=0
repos=()

while (($#)); do
  case $1 in
    --client-id) (($# >= 2)) || usage; client_id=$2; shift 2 ;;
    --key-file) (($# >= 2)) || usage; key_file=$2; shift 2 ;;
    --dry-run) dry_run=1; shift ;;
    --all) all=1; shift ;;
    -h | --help) usage ;;
    -*) echo "unknown option: $1" >&2; usage ;;
    *) repos+=("$1"); shift ;;
  esac
done

[[ -n $client_id ]] || die "--client-id must be non-empty"
[[ -n $key_file ]] || usage
if ((all)); then
  ((${#repos[@]} == 0)) || die "--all and explicit repos are mutually exclusive"
else
  ((${#repos[@]} > 0)) || usage
fi

[[ -f $key_file ]] || die "key file not found: $key_file"
[[ -r $key_file ]] || die "key file not readable: $key_file"
[[ $(head -c 10 -- "$key_file") == "-----BEGIN" ]] || die "key file does not start with -----BEGIN: $key_file"
gh auth status >/dev/null 2>&1 || die "gh is not authenticated (run: gh auth login)"

if ((all)); then
  err=$(mktemp)
  trap 'rm -f -- "$err"' EXIT
  list=$(gh repo list "$owner" --no-archived --source --limit 1000 --json nameWithOwner --jq '.[].nameWithOwner') ||
    die "gh repo list failed"
  mapfile -t candidates <<<"$list"
  for repo in "${candidates[@]}"; do
    # This repo holds the reusable workflow itself, not a caller of it.
    [[ -z $repo || $repo == "$owner/.github" ]] && continue
    if gh api "repos/$repo/contents/$caller" >/dev/null 2>"$err"; then
      repos+=("$repo")
    elif ! grep -q 'HTTP 404' "$err"; then
      echo "$repo: failed: $(head -n 1 "$err")"
      failed=1
    fi
  done
else
  for i in "${!repos[@]}"; do
    [[ ${repos[i]} != */*/* ]] || die "repo must be name or owner/name: ${repos[i]}"
    [[ ${repos[i]} == */* ]] || repos[i]=$owner/${repos[i]}
  done
fi

for repo in "${repos[@]}"; do
  if ((dry_run)); then
    echo "$repo: would set variable $var_name and secret $secret_name"
    continue
  fi
  if out=$(gh variable set "$var_name" --body "$client_id" -R "$repo" 2>&1) &&
    out=$(gh secret set "$secret_name" -R "$repo" <"$key_file" 2>&1); then
    echo "$repo: set"
  else
    echo "$repo: failed: ${out%%$'\n'*}"
    failed=1
  fi
done

echo
echo "Install the App on these repositories: https://github.com/settings/installations"
echo "Then wire the caller per .github/workflows/README.md (dependabot-auto-merge, App token form)."
exit "$failed"
