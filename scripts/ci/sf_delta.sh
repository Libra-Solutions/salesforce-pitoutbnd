#!/usr/bin/env bash
set -euo pipefail

base="${1:?Pass the baseline commit SHA}"
if git diff --quiet "$base" HEAD -- force-app; then
  echo "No force-app changes to deploy."
  exit 0
else
  diff_status=$?
  if [[ "$diff_status" != 1 ]]; then
    exit "$diff_status"
  fi
fi

npm install --global @salesforce/cli@2.159.7
mkdir -p "$HOME/.config/sf"
printf '["sfdx-git-delta"]\n' > "$HOME/.config/sf/unsignedPluginAllowList.json"
sf plugins install sfdx-git-delta@6.45.1

out=$(mktemp -d "$RUNNER_TEMP/sf-delta.XXXXXX")
# Apply .forceignore so the manifest matches what the deploy zip contains. Without it, ignored files
# (for example IntegrationSettings.* custom metadata) are named in package.xml but missing from the
# zip, and Salesforce rejects the whole deployment.
sf sgd source delta --from "$base" --to HEAD --source-dir force-app --output-dir "$out" --ignore-file .forceignore

manifest="$out/package/package.xml"
destructive="$out/destructiveChanges/destructiveChanges.xml"
if [[ ! -s "$manifest" || ! -s "$destructive" ]]; then
  echo "::error::Delta generation did not produce both manifests."
  exit 1
fi
if grep -q '<members>' "$destructive"; then
  echo "::error::Destructive metadata changes require a separate, reviewed deployment."
  cat "$destructive"
  exit 1
fi
if ! grep -q '<members>' "$manifest"; then
  echo "No deployable Salesforce metadata changed."
  exit 0
fi

cat "$manifest"
test_level=NoTestRun
if grep -Eq '<name>(ApexClass|ApexTrigger)</name>' "$manifest"; then
  test_level=RunLocalTests
fi
{
  echo "manifest=$manifest"
  echo "test_level=$test_level"
} >> "$GITHUB_OUTPUT"
