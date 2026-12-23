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
VENV_DIR="${SCRIPT_DIR}/.venv"
CARLA_DIR="${CARLA_DIR:-$HOME/Workspace/carla-installation}"
MANUAL_CONTROL_CLIENT_PATH="${SCRIPT_DIR}/external_utils/manual_control.py"
CAMERA_CLIENT_PATH="${SCRIPT_DIR}/external_utils/camera_display.py"

# --- Argument Parsing ---
# Accepted modes (--mode=MODE):
#   auto:         (Default) Bridge spawns a vehicle and enables CARLA autopilot.
#   manual-wasd:  Launches CARLA's manual_control.py for keyboard control.
#   manual-wheel: Bridge waits for an external "hero" vehicle (e.g., from a steering wheel client).
#   --doNotRunBridge: If set, the bridge script is not started.
#   --quality=QUALITY: Set CARLA quality level (Low, Epic).
#   --spawnCameraClient: Launches the camera display client locally.
#   --enable-camera-stream: Streams rear-view camera to Cuttlefish virtio-media FIFO (/tmp/v4l2_fifo).
#   --camera-fifo-path=PATH: Custom FIFO path for rear camera stream (also enables camera streaming).
#   --enable-front-camera-stream: Streams front-facing camera on demand to Cuttlefish FIFO (/tmp/v4l2_front_fifo) while a reader is attached.
#   --front-camera-fifo-path=PATH: Custom FIFO path for front camera stream (also enables front camera streaming).
#   -d, --carla-dir=DIR: Custom CARLA installation directory (default: ~/Workspace/carla-installation)
MODE=""
RUN_BRIDGE=true
SPAWN_CAMERA=false
ENABLE_CAMERA_STREAM=false
CAMERA_FIFO_PATH=""
ENABLE_FRONT_CAMERA_STREAM=false
FRONT_CAMERA_FIFO_PATH=""
QUALITY="Epic"
OPENGL=false
REMOTE_BRIDGE=""
REMOTE_PATH="$HOME/Workspace/sdv-demos/someip-bridge"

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
    --spawnCameraClient)
      SPAWN_CAMERA=true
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
    --opengl)
      OPENGL=true
      shift
      ;;
    --remote-bridge=*)
      REMOTE_BRIDGE="${1#*=}"
      shift
      ;;
    --remote-path=*)
      REMOTE_PATH="${1#*=}"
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
      echo "  --mode=MODE                 Simulation mode: auto, manual-wasd, manual-wheel"
      echo "  -d, --carla-dir=DIR         CARLA installation path (default: ~/Workspace/carla-installation)"
      echo "  --quality=QUALITY           CARLA render quality (default: Epic, or Low)"
      echo "  --opengl                    Use OpenGL renderer instead of Vulkan"
      echo "  --spawnCameraClient         Launch external camera display window"
      echo "  --enable-camera-stream          Stream rear-view camera to Cuttlefish FIFO (/tmp/v4l2_fifo)"
      echo "  --camera-fifo-path=PATH         Custom named pipe path for rear camera stream"
      echo "  --enable-front-camera-stream    Stream front-facing camera on demand to Cuttlefish FIFO (/tmp/v4l2_front_fifo)"
      echo "  --front-camera-fifo-path=PATH   Custom named pipe path for front camera stream"
      echo "  --doNotRunBridge            Launch CARLA simulator only without SOME/IP bridge"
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

# --- Python Runtime & Virtual Environment Management ---
PYTHON_EXEC="python3"
if [ -d "$VENV_DIR" ]; then
  # shellcheck source=/dev/null
  source "$VENV_DIR/bin/activate"
elif command -v python3.7 > /dev/null 2>&1; then
  PYTHON_EXEC="$(command -v python3.7)"
elif [ -x "/opt/python3.7/bin/python3.7" ]; then
  PYTHON_EXEC="/opt/python3.7/bin/python3.7"
elif [ -x "/usr/local/bin/python3.7" ]; then
  PYTHON_EXEC="/usr/local/bin/python3.7"
else
  echo "Error: Neither virtual environment '$VENV_DIR' nor Python 3.7 was found."
  echo "Are you not using containerised demo? Run ./setup_someip_bridge.sh --with-pyenv to provision system."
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
  pkill -9 -f "CarlaUE4-Linux-Shipping" 2> /dev/null

  # If we used a remote bridge, make sure the remote processes are cleaned up
  if [ -n "$REMOTE_BRIDGE" ]; then
    echo "Cleaning up remote processes on $REMOTE_BRIDGE..."
    ssh "$REMOTE_BRIDGE" "pkill -f carla_someip_client.py" 2> /dev/null || true
  fi

  pkill -9 -f "carla_someip_client.py" 2> /dev/null
  pkill -9 -f "manual_control.py" 2> /dev/null
  pkill -9 -f "camera_display.py" 2> /dev/null
  pkill -9 -f "steering_control.py" 2> /dev/null

  echo "Cleanup complete."
  exit "$exit_code"
}

# Register the cleanup function for signals and exit
trap 'cleanup 0' SIGINT SIGTERM SIGHUP EXIT

# --- Launch Sequence ---
RENDERER_FLAG=""
if [ "$OPENGL" = true ]; then
  RENDERER_FLAG="-opengl"
fi

echo "Starting CARLA Simulator from $CARLA_PATH (Quality: $QUALITY, Renderer: ${RENDERER_FLAG:-Vulkan})..."
# OPTIMISATION: Use SDL_VIDEODRIVER=dummy to bypass SDL2 window-event polling and -ResX=1 -ResY=1 so the invisible -RenderOffScreen server spectator viewport renders 1x1 pixel instead of wasting 50% of GPU fillrate on a hidden 1280x720 pass
SDL_VIDEODRIVER=dummy "$CARLA_PATH" $RENDERER_FLAG -quality-level="$QUALITY" -carla-rpc-port="$CARLA_MAIN_PORT" -RenderOffScreen -nosound -ResX=1 -ResY=1 &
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

if [ "$SPAWN_CAMERA" = true ]; then
  echo "Starting Camera Display Client..."
  "$PYTHON_EXEC" "$CAMERA_CLIENT_PATH" --host 127.0.0.1 --res 1280x720 &
  CAMERA_CLIENT_PID=$!
  MONITORED_PIDS+=("$CAMERA_CLIENT_PID")
fi

if [ "$MODE" == "manual-wasd" ]; then
  echo "Starting Manual Control (+ spawning car)..."
  "$PYTHON_EXEC" "$MANUAL_CONTROL_CLIENT_PATH" -p "$CARLA_MAIN_PORT" --autopilot --filter="vehicle.mini*" &
  MANUAL_CONTROL_PID=$!
  MONITORED_PIDS+=("$MANUAL_CONTROL_PID")

  echo "Waiting for car to spawn..."
  sleep 5
fi

if [ "$RUN_BRIDGE" = true ]; then
  CAMERA_BRIDGE_ARGS=()
  CAMERA_BRIDGE_ARGS_STR=""
  if [ "$ENABLE_CAMERA_STREAM" = true ]; then
    CAMERA_BRIDGE_ARGS+=("--enable-camera-stream")
    CAMERA_BRIDGE_ARGS_STR+=" --enable-camera-stream"
  fi
  if [ -n "$CAMERA_FIFO_PATH" ]; then
    CAMERA_BRIDGE_ARGS+=("--camera-fifo-path=$CAMERA_FIFO_PATH")
    CAMERA_BRIDGE_ARGS_STR+=" --camera-fifo-path='$CAMERA_FIFO_PATH'"
  fi
  if [ "$ENABLE_FRONT_CAMERA_STREAM" = true ]; then
    CAMERA_BRIDGE_ARGS+=("--enable-front-camera-stream")
    CAMERA_BRIDGE_ARGS_STR+=" --enable-front-camera-stream"
  fi
  if [ -n "$FRONT_CAMERA_FIFO_PATH" ]; then
    CAMERA_BRIDGE_ARGS+=("--front-camera-fifo-path=$FRONT_CAMERA_FIFO_PATH")
    CAMERA_BRIDGE_ARGS_STR+=" --front-camera-fifo-path='$FRONT_CAMERA_FIFO_PATH'"
  fi

  if [ -n "$REMOTE_BRIDGE" ]; then
    # --- Remote Bridge Setup ---
    echo "Starting REMOTE CARLA-SOME/IP Bridge on $REMOTE_BRIDGE..."
    # Forward CARLA ports (2000, 2001, 2002) from A to B and run the bridge on B
    ssh -tt -o ExitOnForwardFailure=yes -o ServerAliveInterval=10 \
      -R 2000:localhost:2000 -R 2001:localhost:2001 -R 2002:localhost:2002 "$REMOTE_BRIDGE" \
      "cd $REMOTE_PATH && ( [ -x .venv/bin/python ] && .venv/bin/python carla_someip_client.py --mode='$MODE'$CAMERA_BRIDGE_ARGS_STR || ( command -v python3.7 > /dev/null 2>&1 && python3.7 carla_someip_client.py --mode='$MODE'$CAMERA_BRIDGE_ARGS_STR || python3 carla_someip_client.py --mode='$MODE'$CAMERA_BRIDGE_ARGS_STR ) )" &
    BRIDGE_PID=$!
    MONITORED_PIDS+=("$BRIDGE_PID")
  else
    # --- Local Bridge Setup ---
    echo "Starting local CARLA-SOME/IP Bridge with mode: $MODE ${CAMERA_BRIDGE_ARGS[*]}"
    "$PYTHON_EXEC" "${SCRIPT_DIR}/carla_someip_client.py" --mode="$MODE" "${CAMERA_BRIDGE_ARGS[@]}" &
    BRIDGE_PID=$!
    MONITORED_PIDS+=("$BRIDGE_PID")
  fi
else
  echo "Skipping CARLA-SOME/IP Bridge and SOME/IP setup as requested."
fi

# Wait for any monitored component (e.g., Pygame manual_control window,
# CARLA server, or SOME/IP bridge) to exit, then tear down the entire stack.
wait -n "${MONITORED_PIDS[@]}"

# If any component exits on its own, trigger cleanup
cleanup
