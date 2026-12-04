#!/bin/bash
#
# Tests the Helm charts of this repository, without a cluster:
#   - helm lint and helm template of each values scenario: .dummy.values.yaml alone, then layered
#     with each ci/*-values.yaml file of the chart,
#   - the rendered manifests validated against the Kubernetes and CRD schemas (kubeconform),
#   - the unit tests of the tests/ directory of the chart (helm-unittest).
#
# Needs helm, plus docker when kubeconform or the helm-unittest plugin is not installed.
# Usage: bin/test-charts.sh [chart directory...]   (default: every chart of charts/)

set -euo pipefail

cd "$(dirname "$0")/.."
REPO_DIR=$(pwd)

KUBE_VERSION=${KUBE_VERSION:-1.34.0}
KUBECONFORM_IMAGE=${KUBECONFORM_IMAGE:-ghcr.io/yannh/kubeconform:v0.8.0}
HELM_UNITTEST_IMAGE=${HELM_UNITTEST_IMAGE:-helmunittest/helm-unittest:4.3.1-1.2.1}
# Schemas of the CRDs (cert-manager, Traefik...), at a fixed commit of the catalog
CRD_SCHEMAS_URL='https://raw.githubusercontent.com/datreeio/CRDs-catalog/49729e49e8f062933e3716a26540d41b0cd0856c/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
WORK_DIR=${CHARTS_TEST_DIR:-${REPO_DIR}/.charts-test}
# Extra options of the `docker run` commands (resource limits...)
read -ra DOCKER_RUN_ARGS <<< "${DOCKER_RUN_ARGS:-}"

if [ -t 1 ]; then
  C_BOLD=$'\e[1m'; C_RED=$'\e[31m'; C_GREEN=$'\e[32m'; C_RESET=$'\e[0m'
else
  C_BOLD=; C_RED=; C_GREEN=; C_RESET=
fi

FAILURES=()

function title { echo; echo "${C_BOLD}==> $*${C_RESET}"; }
function ok { echo "${C_GREEN}OK${C_RESET} $*"; }
function ko { echo "${C_RED}FAILED${C_RESET} $*"; FAILURES+=("$*"); }

function kubeconform {
  if type -P kubeconform > /dev/null; then
    command kubeconform "$@"
  else
    docker run --rm -i "${DOCKER_RUN_ARGS[@]}" "${KUBECONFORM_IMAGE}" "$@"
  fi
}

function helm_unittest {
  local chart_dir=$1
  if helm plugin list 2> /dev/null | awk 'NR > 1 { print $1 }' | grep -qx unittest; then
    helm unittest --strict "${chart_dir}"
  else
    docker run --rm "${DOCKER_RUN_ARGS[@]}" -u "$(id -u):$(id -g)" -e HOME=/tmp \
      -v "${chart_dir}:/apps" "${HELM_UNITTEST_IMAGE}" --strict .
  fi
}

# Copies the chart into the work dir and builds its dependencies. The private dependencies
# (phrasea-parade, phrasea-lend: ECR) are dropped when they can not be pulled: Helm refuses a
# chart with a missing dependency, even a disabled one.
PRIVATE_DEPENDENCIES=(phrasea-parade phrasea-lend)

function prepare_chart {
  local src=$1 dst=$2 dep dropped=

  rm -rf "${dst}"
  mkdir -p "$(dirname "${dst}")"
  cp -a "${src}" "${dst}"

  helm dependency list "${dst}" 2> /dev/null | tail -n +2 | awk 'NF && $3 !~ /^oci:\/\// { print $1, $3 }' \
    | while read -r name url; do helm repo add "${name}" "${url}" --force-update > /dev/null; done

  if helm dependency build "${dst}" > "${dst}.dependencies.log" 2>&1; then
    return
  fi
  for dep in "${PRIVATE_DEPENDENCIES[@]}"; do
    grep -q "name: *${dep}\$" "${dst}/Chart.yaml" || continue
    awk -v dep="name: ${dep}" '
      function flush() { if (!index(item, dep "\n")) printf "%s", item; item = "" }
      /^dependencies:/ { print; deps = 1; next }
      deps && /^[^ #-]/ { flush(); deps = 0 }
      deps && /^ *- / { flush() }
      deps { item = item $0 "\n"; next }
      { print }
      END { flush() }
    ' "${dst}/Chart.yaml" > "${dst}/Chart.yaml.tmp"
    mv "${dst}/Chart.yaml.tmp" "${dst}/Chart.yaml"
    rm -f "${dst}"/charts/"${dep}"-*.tgz
    dropped="${dropped} ${dep}"
  done
  if [ -z "${dropped}" ]; then
    cat "${dst}.dependencies.log"
    return 1
  fi
  rm -f "${dst}/Chart.lock"
  echo "Private dependencies can not be pulled (no access to their ECR registry): dropped${dropped}"
  helm dependency build "${dst}" > "${dst}.dependencies.log" 2>&1 \
    || { cat "${dst}.dependencies.log"; return 1; }
}

function test_scenario {
  local chart_dir=$1 name=$2; shift 2
  local values_args=("$@")
  local manifests
  manifests="${WORK_DIR}/$(basename "${chart_dir}")-${name}.yaml"
  local template_args=(--kube-version "${KUBE_VERSION}" --api-versions networking.k8s.io/v1/Ingress)

  # Not --strict: helm lint has no --api-versions, so the Ingresses render as v1beta1 there
  if ! helm lint "${chart_dir}" --kube-version "${KUBE_VERSION}" "${values_args[@]}"; then
    ko "${name}: helm lint"
    return
  fi
  if ! helm template phrasea "${chart_dir}" --namespace phrasea "${template_args[@]}" "${values_args[@]}" > "${manifests}"; then
    ko "${name}: helm template"
    return
  fi
  if ! kubeconform -strict -summary -kubernetes-version "${KUBE_VERSION}" \
      -schema-location default -schema-location "${CRD_SCHEMAS_URL}" < "${manifests}"; then
    ko "${name}: kubeconform (manifests in ${manifests})"
    return
  fi
  ok "${name} ($(grep -c '^kind:' "${manifests}") resources)"
}

function test_chart {
  local src chart chart_dir
  src=$(realpath "$1")
  chart=$(basename "${src}")
  chart_dir="${WORK_DIR}/${chart}"

  title "${chart}: dependencies"
  prepare_chart "${src}" "${chart_dir}" || { ko "${chart}: dependencies"; return; }

  local base=()
  [ -f "${chart_dir}/.dummy.values.yaml" ] && base=(-f "${chart_dir}/.dummy.values.yaml")

  title "${chart}: scenario default"
  test_scenario "${chart_dir}" default "${base[@]}"
  local file name
  for file in "${chart_dir}"/ci/*-values.yaml; do
    [ -e "${file}" ] || continue
    name=$(basename "${file}" -values.yaml)
    title "${chart}: scenario ${name}"
    test_scenario "${chart_dir}" "${name}" "${base[@]}" -f "${file}"
  done

  if [ -d "${chart_dir}/tests" ]; then
    title "${chart}: unit tests"
    if helm_unittest "${chart_dir}"; then
      ok "${chart}: unit tests"
    else
      ko "${chart}: unit tests"
    fi
  fi
}

mkdir -p "${WORK_DIR}"
if [ $# -eq 0 ]; then
  set -- charts/*/
fi
for chart in "$@"; do
  test_chart "${chart%/}"
done

echo
if [ ${#FAILURES[@]} -gt 0 ]; then
  echo "${C_RED}${C_BOLD}${#FAILURES[@]} failure(s):${C_RESET}"
  printf '  - %s\n' "${FAILURES[@]}"
  exit 1
fi
echo "${C_GREEN}${C_BOLD}Every test passed${C_RESET}"
