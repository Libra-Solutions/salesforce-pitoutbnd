#!/usr/bin/env bash
set -euo pipefail

args=(--manifest "$MANIFEST" --test-level "$TEST_LEVEL" --target-org ci-sandbox --wait 60 --json)
case "${1:-}" in
  validate) args+=(--dry-run) ;;
  deploy) ;;
  *) echo "::error::Expected validate or deploy."; exit 1 ;;
esac

for name in SF_INSTANCE_URL SF_CONSUMER_KEY SF_CONSUMER_SECRET; do
  if [[ -z "${!name}" ]]; then
    echo "::error::Missing GitHub environment secret $name."
    exit 1
  fi
done
if [[ ! "$SF_INSTANCE_URL" =~ ^https://[a-zA-Z0-9-]+[.]sandbox[.]my[.]salesforce[.]com/?$ ]]; then
  echo "::error::SF_INSTANCE_URL must be an HTTPS sandbox My Domain URL."
  exit 1
fi

instance="${SF_INSTANCE_URL%/}"
response=$(curl --silent --show-error --fail \
  --proto '=https' --connect-timeout 15 --max-time 60 \
  --data-urlencode "grant_type=client_credentials" \
  --data-urlencode "client_id=$SF_CONSUMER_KEY" \
  --data-urlencode "client_secret=$SF_CONSUMER_SECRET" \
  "$instance/services/oauth2/token") \
  || { echo "::error::Sandbox client credentials authentication failed."; exit 1; }
token=$(jq -er '.access_token | select(type == "string" and length > 0)' <<< "$response") \
  || { echo "::error::Salesforce did not return an access token."; exit 1; }
echo "::add-mask::$token"
SF_ACCESS_TOKEN="$token" sf org login access-token --instance-url "$instance" --alias ci-sandbox --no-prompt
unset SF_CONSUMER_KEY SF_CONSUMER_SECRET response token

sf data query --query "SELECT IsSandbox FROM Organization" --target-org ci-sandbox --json \
  | jq -e '.result.records[0].IsSandbox == true' > /dev/null \
  || { echo "::error::Target org could not be verified as a sandbox."; exit 1; }

result=$(sf project deploy start "${args[@]}") \
  || { printf '%s\n' "$result"; exit 1; }
printf '%s\n' "$result"
if ! jq -e '.result.done == true and .result.success == true and .result.status == "Succeeded"' <<< "$result" > /dev/null; then
  echo "::error::Salesforce did not confirm a completed, successful deployment. Check the deployment ID above before retrying."
  exit 1
fi
