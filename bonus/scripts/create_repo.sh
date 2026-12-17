#!/usr/bin/env bash
set -euo pipefail

APP_DIR="$(cd "$(dirname "$0")/../confs/iot-app" && pwd)"
GROUP="mkd"
REPO="iot-dahmane"
PORT="18181"
URL="http://127.0.0.1:$PORT"

# 1. Wait for GitLab to be ready
kubectl rollout status deployment/gitlab-webservice-default -n gitlab --timeout=15m
kubectl rollout status deployment/gitlab-toolbox -n gitlab --timeout=10m

# 2. Generate a root personal access token
TOOLBOX_POD="$(kubectl get pods -n gitlab -l app=toolbox --field-selector=status.phase=Running -o jsonpath='{.items[0].metadata.name}')"
TOKEN="$(kubectl exec -n gitlab "$TOOLBOX_POD" -- gitlab-rails runner "
  token = User.find_by_username('root').personal_access_tokens.create!(
    scopes: ['api', 'read_repository', 'write_repository'],
    name: 'iot-setup',
    expires_at: 30.days.from_now,
    organization: Organizations::Organization.default_organization
  )
  puts \"PAT=#{token.token}\"
" | sed -n 's/^PAT=//p' | tr -d '\r')"

# 3. Port-forward GitLab and wait for the API
TMP_DIR="$(mktemp -d)"
kubectl port-forward -n gitlab svc/gitlab-webservice-default "$PORT:8181" >/dev/null 2>&1 &
PF_PID=$!
trap 'kill $PF_PID 2>/dev/null || true; rm -rf "$TMP_DIR"' EXIT

until curl -sf -H "PRIVATE-TOKEN: $TOKEN" "$URL/api/v4/version" >/dev/null; do
  sleep 2
done

# 4. Create public group & repository
curl -s -X POST "$URL/api/v4/groups" \
  -H "PRIVATE-TOKEN: $TOKEN" -H "Content-Type: application/json" \
  -d "{\"name\":\"$GROUP\",\"path\":\"$GROUP\",\"visibility\":\"public\"}" >/dev/null

GROUP_ID="$(curl -sf -H "PRIVATE-TOKEN: $TOKEN" "$URL/api/v4/namespaces/$GROUP" | jq -r '.id')"

curl -s -X POST "$URL/api/v4/projects" \
  -H "PRIVATE-TOKEN: $TOKEN" -H "Content-Type: application/json" \
  -d "{\"name\":\"$REPO\",\"path\":\"$REPO\",\"namespace_id\":$GROUP_ID,\"visibility\":\"public\"}" >/dev/null

# 5. Push confs/iot-app to the repository
cp -R "$APP_DIR/." "$TMP_DIR"
cd "$TMP_DIR"
git init -b main
git config user.name "root"
git config user.email "root@gitlab.local"
git add .
git commit -m "Add iot-app manifests"
git push "http://oauth2:$TOKEN@127.0.0.1:$PORT/$GROUP/$REPO.git" main
