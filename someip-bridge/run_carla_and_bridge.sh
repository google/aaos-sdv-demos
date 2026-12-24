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

# --- Configuration ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CARLA_DIR="${CARLA_DIR:-$HOME/Workspace/carla-installation}"
MANUAL_CONTROL_CLIENT_PATH="${SCRIPT_DIR}/external_utils/manual_control.py"
STEERING_WHEEL_CLIENT_PATH="${SCRIPT_DIR}/external_utils/manual_control_steeringwheel.py"

# --- Argument Parsing ---
# Accepted modes (--mode=MODE):
#   auto:         (Default) Bridge spawns a vehicle and enables CARLA autopilot.
#   manual-wasd:  Launches CARLA's manual_control.py for keyboard control.
#   manual-wheel: Launches CARLA's manual_control_steeringwheel.py for wheel control.
#   --doNotRunBridge: If set, the bridge script is not started.
#   --quality=QUALITY: Set CARLA quality level (Low, Epic).
#   --enable-camera-stream: Streams rear-view camera to Cuttlefish virtio-media FIFO (/tmp/v4l2_fifo).
#   --camera-fifo-path=PATH: Custom FIFO path for rear camera stream (also enables camera streaming).
#   --enable-front-camera-stream: Streams front-facing camera on demand to Cuttlefish FIFO (/tmp/v4l2_front_fifo) while a reader is attached.
#   --front-camera-fifo-path=PATH: Custom FIFO path for front camera stream (also enables front camera streaming).
#   -d, --carla-dir=DIR: Custom CARLA installation directory (default: ~/Workspace/carla-installation)
MODE=""
RUN_BRIDGE=true
ENABLE_CAMERA_STREAM=false
CAMERA_FIFO_PATH=""
ENABLE_FRONT_CAMERA_STREAM=false
FRONT_CAMERA_FIFO_PATH=""
QUALITY="Epic"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode=*)
      MODE="${1#*=}"
      shift
      ;;
    --doNotRunBridge)
      RUN_BRIDGE=false
      shift
      ;;
    --enable-camera-stream)
      ENABLE_CAMERA_STREAM=true
      shift
      ;;
    --camera-fifo-path=*)
      CAMERA_FIFO_PATH="${1#*=}"
      ENABLE_CAMERA_STREAM=true
      shift
      ;;
    --enable-front-camera-stream)
      ENABLE_FRONT_CAMERA_STREAM=true
      shift
      ;;
    --front-camera-fifo-path=*)
      FRONT_CAMERA_FIFO_PATH="${1#*=}"
      ENABLE_FRONT_CAMERA_STREAM=true
      shift
      ;;
    --quality=*)
      QUALITY="${1#*=}"
      shift
      ;;
    -d | --carla-dir | --install-dir)
      CARLA_DIR="$2"
      shift 2
      ;;
    --carla-dir=* | --install-dir=*)
      CARLA_DIR="${1#*=}"
      shift
      ;;
    -d=*)
      CARLA_DIR="${1#*=}"
      shift
      ;;
    -h | --help)
      echo "Usage: $(basename "$0") [options]"
      echo "  --mode=MODE                     Simulation mode: auto, manual-wasd, manual-wheel"
      echo "  -d, --carla-dir=DIR             CARLA installation path (default: ~/Workspace/carla-installation)"
      echo "  --quality=QUALITY               CARLA render quality (default: Epic, or Low)"
      echo "  --enable-camera-stream          Stream rear-view camera to Cuttlefish FIFO (/tmp/v4l2_fifo)"
      echo "  --camera-fifo-path=PATH         Custom named pipe path for rear camera stream"
      echo "  --enable-front-camera-stream    Stream front-facing camera on demand to Cuttlefish FIFO (/tmp/v4l2_front_fifo)"
      echo "  --front-camera-fifo-path=PATH   Custom named pipe path for front camera stream"
      echo "  --doNotRunBridge                Launch CARLA simulator only without SOME/IP bridge"
      exit 0
      ;;
    *)
      shift
      ;;
  esac
done

# Expand tilde if present
CARLA_DIR="${CARLA_DIR/#\~/$HOME}"
CARLA_PATH="$CARLA_DIR/CarlaUE4.sh"
CARLA_MAIN_PORT="2000"

if [ ! -f "$CARLA_PATH" ]; then
  echo "Error: CARLA executable '$CARLA_PATH' not found."
  echo "Please specify a valid CARLA directory using -d <path> or --carla-dir=<path>."
  exit 1
fi

# --- Python Runtime Resolution ---
if [ -x "${SCRIPT_DIR}/.venv/bin/python" ]; then
  PYTHON_EXEC="${SCRIPT_DIR}/.venv/bin/python"
elif [ -x "/google/someip-bridge/.venv/bin/python" ]; then
  PYTHON_EXEC="/google/someip-bridge/.venv/bin/python"
else
  echo "Error: Python virtual environment not found in '${SCRIPT_DIR}/.venv' or '/google/someip-bridge/.venv'."
  echo "Run 'cd ${SCRIPT_DIR} && uv sync --locked --no-dev' to provision it."
  exit 1
fi

# --- Cleanup Logic ---
MONITORED_PIDS=()

cleanup() {
  local exit_code="${1:-0}"
  trap - SIGINT SIGTERM SIGHUP EXIT
  echo -e "\nShutting down simulation stack..."

  if [ -n "${CARLA_PID:-}" ] && kill -0 "$CARLA_PID" 2> /dev/null; then
    kill "$CARLA_PID" 2> /dev/null || true
  fi

  # Aggressive sweep for components (handles orphaning)
  pkill -9 -f "CarlaUE4-Linux-Shipping" 2> /dev/null || true
  pkill -9 -f "carla_someip_client.py" 2> /dev/null || true
  pkill -9 -f "manual_control.py" 2> /dev/null || true
  pkill -9 -f "manual_control_steeringwheel.py" 2> /dev/null || true

  echo "Cleanup complete."
  exit "$exit_code"
}

# Register the cleanup function for signals and exit
trap 'cleanup 0' SIGINT SIGTERM SIGHUP EXIT

# --- Launch Sequence ---
echo "Starting CARLA Simulator from $CARLA_PATH (Quality: $QUALITY)..."
# OPTIMISATION: Use SDL_VIDEODRIVER=dummy to bypass SDL2 window-event polling and -ResX=1 -ResY=1 so the invisible -RenderOffScreen server spectator viewport renders 1x1 pixel instead of wasting GPU fillrate on a hidden 1280x720 pass
SDL_VIDEODRIVER=dummy "$CARLA_PATH" -quality-level="$QUALITY" -carla-rpc-port="$CARLA_MAIN_PORT" -RenderOffScreen -nosound -ResX=1 -ResY=1 &
CARLA_PID=$!
MONITORED_PIDS+=("$CARLA_PID")

# Note: Extra maps (Town15) are installed by setup_carla.sh
CARLA_MAP="${DEMO_BUILD_CARLA_MAP:-Town15}"
echo "Waiting for CARLA simulator to become ready (target map: ${CARLA_MAP})..."
if ! "$PYTHON_EXEC" "${SCRIPT_DIR}/wait_for_carla.py" \
  --map="$CARLA_MAP" \
  --pid="$CARLA_PID"; then
  echo "Error: CARLA startup or map initialization failed; aborting." >&2
  cleanup 1
fi

if [ "$MODE" == "manual-wasd" ]; then
  echo "Starting Manual Control (+ spawning car)..."
  "$PYTHON_EXEC" "$MANUAL_CONTROL_CLIENT_PATH" -p "$CARLA_MAIN_PORT" --autopilot --filter="vehicle.mini*" &
  MONITORED_PIDS+=("$!")

  echo "Waiting for car to spawn..."
  sleep 5
elif [ "$MODE" == "manual-wheel" ]; then
  echo "Starting Steering Wheel Control (+ spawning car)..."
  "$PYTHON_EXEC" "$STEERING_WHEEL_CLIENT_PATH" -p "$CARLA_MAIN_PORT" --filter="vehicle.mini*" &
  MONITORED_PIDS+=("$!")

  echo "Waiting for car to spawn..."
  sleep 5
fi

if [ "$RUN_BRIDGE" = true ]; then
  CAMERA_BRIDGE_ARGS=()
  if [ "$ENABLE_CAMERA_STREAM" = true ]; then
    CAMERA_BRIDGE_ARGS+=("--enable-camera-stream")
  fi
  if [ -n "$CAMERA_FIFO_PATH" ]; then
    CAMERA_BRIDGE_ARGS+=("--camera-fifo-path=$CAMERA_FIFO_PATH")
  fi
  if [ "$ENABLE_FRONT_CAMERA_STREAM" = true ]; then
    CAMERA_BRIDGE_ARGS+=("--enable-front-camera-stream")
  fi
  if [ -n "$FRONT_CAMERA_FIFO_PATH" ]; then
    CAMERA_BRIDGE_ARGS+=("--front-camera-fifo-path=$FRONT_CAMERA_FIFO_PATH")
  fi

  echo "Starting CARLA-SOME/IP Bridge with mode: $MODE ${CAMERA_BRIDGE_ARGS[*]}"
  "$PYTHON_EXEC" "${SCRIPT_DIR}/carla_someip_client.py" --mode="$MODE" "${CAMERA_BRIDGE_ARGS[@]}" &
  MONITORED_PIDS+=("$!")
else
  echo "Skipping CARLA-SOME/IP Bridge and SOME/IP setup as requested."
fi

# Wait for any monitored component (e.g., Pygame manual_control window,
# CARLA server, or SOME/IP bridge) to exit, then tear down the entire stack.
wait -n "${MONITORED_PIDS[@]}"

# If any component exits on its own, trigger cleanup
cleanup