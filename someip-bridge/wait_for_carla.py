#!/usr/bin/env python3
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

"""Waits for a CARLA simulator RPC server to become ready and loads the target map."""

# pylint: disable=import-error, broad-exception-caught

import argparse
import os
import sys
import time

import carla


CARLA_HOST = "127.0.0.1"
CARLA_PORT = 2000
READY_TIMEOUT_SEC = 180.0
MAP_LOAD_TIMEOUT_SEC = 180.0
POLL_INTERVAL_SEC = 2.0


def is_pid_alive(pid):
    """Returns False if the monitored CARLA PID has exited or become a zombie."""
    if pid <= 0:
        return True
    try:
        os.kill(pid, 0)
    except OSError:
        return False
    # Detect un-reaped zombie children while the caller script is waiting on us.
    try:
        with open("/proc/{}/stat".format(pid), "r") as stat_file:
            stat_content = stat_file.read()
        close_paren = stat_content.rfind(")")
        if close_paren != -1:
            state = stat_content[close_paren + 2 : close_paren + 3]
            if state == "Z":
                return False
    except OSError:
        pass
    return True


def map_matches(active_map, target_map):
    """Matches either exact map paths or trailing map names (e.g. 'Town15')."""
    if not active_map or not target_map:
        return False
    if active_map == target_map:
        return True
    return active_map.rsplit("/", 1)[-1] == target_map.rsplit("/", 1)[-1]


def wait_for_carla(carla_pid):
    """Polls CARLA RPC until ready, returning (client, world, active_map_name)."""
    deadline = time.monotonic() + READY_TIMEOUT_SEC
    last_err = None

    while True:
        if not is_pid_alive(carla_pid):
            raise RuntimeError(
                "CARLA simulator process (PID {}) exited before becoming ready.".format(
                    carla_pid
                )
            )

        remaining = deadline - time.monotonic()
        # Create a fresh Client per attempt: CARLA's rpclib client can stay
        # stuck timing out if the same instance is reused after failing before
        # the RPC port opens.
        client = carla.Client(CARLA_HOST, CARLA_PORT)
        client.set_timeout(min(5.0, max(0.5, remaining)))
        try:
            client.get_server_version()
            remaining = deadline - time.monotonic()
            client.set_timeout(min(60.0, max(5.0, remaining)))
            world = client.get_world()
            active_map = world.get_map().name
            print(
                "CARLA simulator is ready (active map: {}).".format(active_map),
                flush=True,
            )
            return client, world, active_map
        except Exception as exc:
            last_err = exc
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise RuntimeError(
                    "CARLA simulator did not become ready within {:g}s (last error: {}).".format(
                        READY_TIMEOUT_SEC, last_err
                    )
                )
            time.sleep(min(POLL_INTERVAL_SEC, remaining))


def ensure_map_loaded(client, active_map, target_map):
    """Skips reload if target_map is already active; otherwise loads it."""
    if map_matches(active_map, target_map):
        print(
            "CARLA map '{}' is already loaded; skipping reload.".format(
                target_map
            ),
            flush=True,
        )
        return

    print(
        "Loading CARLA map '{}' (timeout: {:g}s)...".format(
            target_map, MAP_LOAD_TIMEOUT_SEC
        ),
        flush=True,
    )
    client.set_timeout(MAP_LOAD_TIMEOUT_SEC)
    try:
        world = client.load_world(target_map)
        loaded_map = world.get_map().name
    except Exception as exc:
        raise RuntimeError(
            "Failed to load CARLA map '{}': {}".format(target_map, exc)
        )

    print("Loaded CARLA map '{}'.".format(loaded_map), flush=True)
    try:
        world.wait_for_tick(10.0)
    except Exception:
        pass


def parse_args(argv=None):
    parser = argparse.ArgumentParser(
        description="Wait for CARLA RPC readiness and ensure the target map is loaded."
    )
    parser.add_argument(
        "--map", required=True, help="Target CARLA map name (e.g. Town15)."
    )
    parser.add_argument(
        "--pid",
        type=int,
        default=0,
        help="Optional CARLA process PID to fail fast if it exits.",
    )
    return parser.parse_args(argv)


def main(argv=None):
    args = parse_args(argv)
    try:
        client, _, active_map = wait_for_carla(carla_pid=args.pid)
        ensure_map_loaded(
            client=client,
            active_map=active_map,
            target_map=args.map,
        )
    except RuntimeError as exc:
        print("Error: {}".format(exc), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
