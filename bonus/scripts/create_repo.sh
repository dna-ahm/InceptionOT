#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_DIR="${APP_DIR:-${REPO_ROOT}/confs/iot-app}"

K8S_NAMESPACE="${K8S_NAMESPACE:-gitlab}"
GITLAB_SERVICE="${GITLAB_SERVICE:-gitlab-webservice-default}"
LOCAL_PORT="${LOCAL_PORT:-18181}"
GITLAB_URL="http://127.0.0.1:${LOCAL_PORT}"

# Matches confs/Application.yml:
# http://gitlab-webservice-default.gitlab.svc.cluster.local:8181/mkd/iot-dahmane.git
GITLAB_GROUP="${GITLAB_GROUP:-mkd}"
REPO_NAME="${REPO_NAME:-iot-dahmane}"
DEFAULT_BRANCH="${DEFAULT_BRANCH:-main}"
GITLAB_TOKEN="${GITLAB_TOKEN:-}"

for cmd in kubectl curl git jq; do
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    echo "Error: required command '${cmd}' is not installed." >&2
    exit 1
  fi
done

if [[ ! -d "${APP_DIR}" ]] || [[ -z "$(ls -A "${APP_DIR}")" ]]; then
  echo "Error: app directory '${APP_DIR}' does not exist or is empty." >&2
  exit 1
fi

PF_PID=""
TMP_DIR=""

cleanup() {
  if [[ -n "${PF_PID}" ]] && kill -0 "${PF_PID}" 2>/dev/null; then
    kill "${PF_PID}" 2>/dev/null || true
    wait "${PF_PID}" 2>/dev/null || true
  fi
  if [[ -n "${TMP_DIR}" ]] && [[ -d "${TMP_DIR}" ]]; then
    rm -rf "${TMP_DIR}"
  fi
}
trap cleanup EXIT

urlencode() {
  jq -rn --arg v "$1" '$v | @uri'
}

api_request() {
  local method="$1"
  local endpoint="$2"
  local data="${3:-}"
  local response

  if [[ -n "${data}" ]]; then
    response="$(curl -sS -w $'\n%{http_code}' -X "${method}" \
      -H "PRIVATE-TOKEN: ${GITLAB_TOKEN}" \
      -H "Content-Type: application/json" \
      -d "${data}" \
      "${GITLAB_URL}/api/v4${endpoint}")"
  else
    response="$(curl -sS -w $'\n%{http_code}' -X "${method}" \
      -H "PRIVATE-TOKEN: ${GITLAB_TOKEN}" \
      "${GITLAB_URL}/api/v4${endpoint}")"
  fi

  API_HTTP_CODE="${response##*$'\n'}"
  API_BODY="${response%$'\n'*}"
}

echo "Waiting for GitLab deployments in namespace '${K8S_NAMESPACE}' to be ready..."
kubectl rollout status deployment/gitlab-webservice-default -n "${K8S_NAMESPACE}" --timeout=15m
kubectl rollout status deployment/gitlab-toolbox -n "${K8S_NAMESPACE}" --timeout=10m

if [[ -z "${GITLAB_TOKEN}" ]]; then
  echo "Generating GitLab root personal access token via toolbox pod..."
  TOOLBOX_POD="$(kubectl get pods -n "${K8S_NAMESPACE}" -l app=toolbox --field-selector=status.phase=Running -o jsonpath='{.items[0].metadata.name}')"
  if [[ -z "${TOOLBOX_POD}" ]]; then
    echo "Error: no running gitlab-toolbox pod found in namespace '${K8S_NAMESPACE}'." >&2
    exit 1
  fi

  RUBY_SCRIPT=$(cat <<'RUBY'
user = User.find_by_username('root')
abort('GitLab root user not found') unless user
attrs = {
  scopes: ['api', 'read_repository', 'write_repository'],
  name: "iot-setup-#{Time.now.to_i}",
  expires_at: 30.days.from_now
}
if PersonalAccessToken.column_names.include?('organization_id') && defined?(Organizations::Organization)
  org = Organizations::Organization.respond_to?(:default_organization) ? Organizations::Organization.default_organization : Organizations::Organization.first
  attrs[:organization] = org if org
end
token = user.personal_access_tokens.create!(attrs)
abort('Failed to generate personal access token') if token.token.to_s.empty?
puts "GITLAB_PAT=#{token.token}"
RUBY
)

  GITLAB_TOKEN="$(kubectl exec -n "${K8S_NAMESPACE}" "${TOOLBOX_POD}" -- gitlab-rails runner "${RUBY_SCRIPT}" | sed -n 's/^GITLAB_PAT=//p' | head -n 1 | tr -d '\r')"
  if [[ -z "${GITLAB_TOKEN}" ]]; then
    echo "Error: failed to extract GitLab personal access token." >&2
    exit 1
  fi
fi

echo "Port-forwarding svc/${GITLAB_SERVICE} to ${GITLAB_URL}..."
kubectl port-forward -n "${K8S_NAMESPACE}" "svc/${GITLAB_SERVICE}" "${LOCAL_PORT}:8181" >/dev/null 2>&1 &
PF_PID=$!

echo "Waiting for GitLab API to respond..."
API_READY=false
for _ in $(seq 1 60); do
  if ! kill -0 "${PF_PID}" 2>/dev/null; then
    echo "Error: kubectl port-forward exited unexpectedly." >&2
    exit 1
  fi
  HTTP_CODE="$(curl -s -o /dev/null -w '%{http_code}' -H "PRIVATE-TOKEN: ${GITLAB_TOKEN}" "${GITLAB_URL}/api/v4/version" || true)"
  if [[ "${HTTP_CODE}" == "200" ]]; then
    API_READY=true
    break
  fi
  sleep 2
done

if [[ "${API_READY}" != "true" ]]; then
  echo "Error: GitLab API did not become ready at ${GITLAB_URL} in time." >&2
  exit 1
fi

ENCODED_GROUP="$(urlencode "${GITLAB_GROUP}")"
api_request GET "/namespaces/${ENCODED_GROUP}"
if [[ "${API_HTTP_CODE}" == "200" ]]; then
  NAMESPACE_ID="$(jq -r '.id' <<<"${API_BODY}")"
  echo "Using existing GitLab namespace '${GITLAB_GROUP}' (id=${NAMESPACE_ID})."
elif [[ "${API_HTTP_CODE}" == "404" ]]; then
  echo "Creating public GitLab group '${GITLAB_GROUP}'..."
  GROUP_PAYLOAD="$(jq -nc --arg name "${GITLAB_GROUP}" --arg path "${GITLAB_GROUP}" \
    '{name: $name, path: $path, visibility: "public"}')"
  api_request POST "/groups" "${GROUP_PAYLOAD}"
  if [[ "${API_HTTP_CODE}" != "201" && "${API_HTTP_CODE}" != "200" ]]; then
    echo "Error: failed to create group '${GITLAB_GROUP}' (HTTP ${API_HTTP_CODE}): ${API_BODY}" >&2
    exit 1
  fi
  NAMESPACE_ID="$(jq -r '.id' <<<"${API_BODY}")"
else
  echo "Error: failed to query namespace '${GITLAB_GROUP}' (HTTP ${API_HTTP_CODE}): ${API_BODY}" >&2
  exit 1
fi

ENCODED_PROJECT="$(urlencode "${GITLAB_GROUP}/${REPO_NAME}")"
api_request GET "/projects/${ENCODED_PROJECT}"
if [[ "${API_HTTP_CODE}" == "200" ]]; then
  echo "Repository '${GITLAB_GROUP}/${REPO_NAME}' already exists."
  CURRENT_VISIBILITY="$(jq -r '.visibility' <<<"${API_BODY}")"
  if [[ "${CURRENT_VISIBILITY}" != "public" ]]; then
    echo "Updating repository visibility to public..."
    api_request PUT "/projects/${ENCODED_PROJECT}" '{"visibility":"public"}'
    if [[ "${API_HTTP_CODE}" != "200" ]]; then
      echo "Error: failed to set repository visibility to public (HTTP ${API_HTTP_CODE}): ${API_BODY}" >&2
      exit 1
    fi
  fi
elif [[ "${API_HTTP_CODE}" == "404" ]]; then
  echo "Creating public GitLab repository '${GITLAB_GROUP}/${REPO_NAME}'..."
  PROJECT_PAYLOAD="$(jq -nc \
    --arg name "${REPO_NAME}" \
    --arg path "${REPO_NAME}" \
    --argjson namespace_id "${NAMESPACE_ID}" \
    '{name: $name, path: $path, namespace_id: $namespace_id, visibility: "public", initialize_with_readme: false}')"
  api_request POST "/projects" "${PROJECT_PAYLOAD}"
  if [[ "${API_HTTP_CODE}" != "201" && "${API_HTTP_CODE}" != "200" ]]; then
    echo "Error: failed to create repository '${GITLAB_GROUP}/${REPO_NAME}' (HTTP ${API_HTTP_CODE}): ${API_BODY}" >&2
    exit 1
  fi
else
  echo "Error: failed to query repository '${GITLAB_GROUP}/${REPO_NAME}' (HTTP ${API_HTTP_CODE}): ${API_BODY}" >&2
  exit 1
fi

TMP_DIR="$(mktemp -d)"
AUTH_REMOTE="http://oauth2:${GITLAB_TOKEN}@127.0.0.1:${LOCAL_PORT}/${GITLAB_GROUP}/${REPO_NAME}.git"

echo "Cloning '${GITLAB_GROUP}/${REPO_NAME}'..."
git clone "${AUTH_REMOTE}" "${TMP_DIR}/repo"
cd "${TMP_DIR}/repo"

git config user.name "root"
git config user.email "root@gitlab.local"

if git show-ref --verify --quiet "refs/heads/${DEFAULT_BRANCH}"; then
  git checkout "${DEFAULT_BRANCH}"
elif git show-ref --verify --quiet "refs/remotes/origin/${DEFAULT_BRANCH}"; then
  git checkout -b "${DEFAULT_BRANCH}" "origin/${DEFAULT_BRANCH}"
else
  git checkout -B "${DEFAULT_BRANCH}"
fi

find . -mindepth 1 -maxdepth 1 ! -name '.git' -exec rm -rf {} +
cp -R "${APP_DIR}/." .

git add -A
if git diff --cached --quiet; then
  echo "Repository '${GITLAB_GROUP}/${REPO_NAME}' is already up to date with ${APP_DIR}."
else
  git commit -m "Add iot-app Kubernetes manifests"
  git push -u origin "${DEFAULT_BRANCH}"
  echo "Successfully pushed ${APP_DIR} to ${GITLAB_GROUP}/${REPO_NAME} (branch: ${DEFAULT_BRANCH})."
fi

echo "In-cluster repo URL: http://${GITLAB_SERVICE}.${K8S_NAMESPACE}.svc.cluster.local:8181/${GITLAB_GROUP}/${REPO_NAME}.git"
