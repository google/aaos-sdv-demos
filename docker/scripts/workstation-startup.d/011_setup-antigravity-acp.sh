#!/bin/bash
# Copyright 2026 Google LLC
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     https://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

set -euo pipefail

# Stage pre-installed antigravity-acp binaries into ASfP's cache path under
# /home/user and, when AGY_ADC_AUTH=true, pre-configure Gemini Enterprise Agent
# Platform (ADC) auth so ASfP's Agent panel works without browser sign-in.

TARGET_USER="${WORKSTATION_USER:-user}"
HOME_DIR="/home/${TARGET_USER}"
if [[ ! -d "${HOME_DIR}" ]]; then
  exit 0
fi

TARGET_UID="$(id -u "${TARGET_USER}" 2>/dev/null || echo 1000)"
TARGET_GID="$(id -g "${TARGET_USER}" 2>/dev/null || echo 1000)"

ensure_user_dir() {
  local dir="$1"
  mkdir -p "${dir}"
  local cur="${dir}"
  while [[ "${cur}" != "${HOME_DIR}" && "${cur}" != "/" ]]; do
    if [[ "$(stat -c '%u:%g' "${cur}" 2>/dev/null || true)" == "0:0" ]]; then
      chown "${TARGET_UID}:${TARGET_GID}" "${cur}"
    fi
    cur="$(dirname "${cur}")"
  done
}

# 1. Stage antigravity-acp binaries into ~/.android/studio/agent/binaries/antigravity-acp/linux-x86_64
ACP_SRC_DIR="/opt/antigravity-acp"
if [[ -x "${ACP_SRC_DIR}/agy_acp_server.par" ]]; then
  ACP_BIN_DIR="${HOME_DIR}/.android/studio/agent/binaries/antigravity-acp/linux-x86_64"
  ensure_user_dir "${ACP_BIN_DIR}"
  for bin_name in agy_acp_server.par localharness_external; do
    if [[ -e "${ACP_SRC_DIR}/${bin_name}" ]] && \
       [[ ! -e "${ACP_BIN_DIR}/${bin_name}" || -L "${ACP_BIN_DIR}/${bin_name}" ]]; then
      ln -sf "${ACP_SRC_DIR}/${bin_name}" "${ACP_BIN_DIR}/${bin_name}"
    fi
  done
  chown -h "${TARGET_UID}:${TARGET_GID}" "${ACP_BIN_DIR}"/* 2>/dev/null || true
fi

# 2. Seed ADC (agent-platform) settings.json only when AGY_ADC_AUTH=true
if [[ "${AGY_ADC_AUTH:-}" == "true" ]]; then
  ACP_CFG_DIR="${HOME_DIR}/.gemini/antigravity-acp"
  ensure_user_dir "${ACP_CFG_DIR}"
  if [[ ! -f "${ACP_CFG_DIR}/settings.json" ]]; then
    ACP_GCP_LOCATION="${GOOGLE_CLOUD_LOCATION:-global}"
    python3 -c '
import json, sys
cfg = {
    "auth": {"type": "agent-platform"},
    "gcp": {"location": sys.argv[1]},
}
with open(sys.argv[2], "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=2)
    f.write("\n")
' "${ACP_GCP_LOCATION}" "${ACP_CFG_DIR}/settings.json"
    chown "${TARGET_UID}:${TARGET_GID}" "${ACP_CFG_DIR}/settings.json"
    chmod 644 "${ACP_CFG_DIR}/settings.json"
  fi
fi
