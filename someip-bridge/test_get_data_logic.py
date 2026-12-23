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

"""Unit tests for CARLA 1.0 vehicle telemetry calculations in get_data_logic."""

import math
import sys
import types
import unittest

if "carla" not in sys.modules:
    sys.modules["carla"] = types.ModuleType("carla")

import get_data_logic


def _make_carla10_vehicle(
    *,
    vehicle_id=1,
    velocity=(10.0, 0.0, 0.0),
    steer=0.0,
    gear=1,
    max_rpm=6500.0,
    final_ratio=3.421,
    forward_gear_ratios=(3.615, 1.952, 0.683),
    wheel_radius=37.5,
):
    wheels = [
        types.SimpleNamespace(
            wheel_radius=wheel_radius,
            max_steer_angle=70.0,
            location=types.SimpleNamespace(x=1.5, y=-0.9, z=0.3),
        ),
        types.SimpleNamespace(
            wheel_radius=wheel_radius,
            max_steer_angle=70.0,
            location=types.SimpleNamespace(x=1.5, y=0.9, z=0.3),
        ),
        types.SimpleNamespace(
            wheel_radius=wheel_radius,
            max_steer_angle=0.0,
            location=types.SimpleNamespace(x=-1.5, y=-0.9, z=0.3),
        ),
        types.SimpleNamespace(
            wheel_radius=wheel_radius,
            max_steer_angle=0.0,
            location=types.SimpleNamespace(x=-1.5, y=0.9, z=0.3),
        ),
    ]
    physics = types.SimpleNamespace(
        max_rpm=max_rpm,
        final_ratio=final_ratio,
        forward_gear_ratios=list(forward_gear_ratios),
        wheels=wheels,
    )
    control = types.SimpleNamespace(steer=steer, throttle=0.5, brake=0.0, gear=gear, hand_brake=False)
    vel = types.SimpleNamespace(x=velocity[0], y=velocity[1], z=velocity[2])
    return types.SimpleNamespace(
        id=vehicle_id,
        is_alive=True,
        get_physics_control=lambda: physics,
        get_control=lambda: control,
        get_velocity=lambda: vel,
    )


class TestGetDataLogicCarla10(unittest.TestCase):
    def test_get_max_speed_data_uses_forward_gear_ratios_and_wheel_radius(self):
        vehicle = _make_carla10_vehicle()
        expected_ms = (6500.0 / 60.0) * (1.0 / (3.421 * 0.683)) * (2.0 * math.pi * 0.375)
        expected_mph = expected_ms * 2.23694
        self.assertAlmostEqual(get_data_logic.get_max_speed_data(vehicle), expected_mph, places=4)

    def test_get_wheel_tick_data_accumulates_ticks_with_carla10_wheel_fields(self):
        get_data_logic._wheel_tick_last_vehicle_id = None
        get_data_logic.reset_wheel_ticks()
        v = _make_carla10_vehicle(vehicle_id=42, velocity=(10.0, 0.0, 0.0), steer=0.5)
        # First call initializes baseline timestamp
        reset_cnt, fl0, fr0, rr0, rl0 = get_data_logic.get_wheel_tick_data(v)
        self.assertEqual((fl0, fr0, rr0, rl0), (0, 0, 0, 0))
        # Simulate 0.1s elapsed
        get_data_logic._wheel_tick_last_timestamp -= 0.1
        reset_cnt2, fl1, fr1, rr1, rl1 = get_data_logic.get_wheel_tick_data(v)
        self.assertEqual(reset_cnt2, reset_cnt)
        # Right turn (steer > 0): left wheels travel farther than right wheels
        self.assertGreater(rl1, rr1)
        self.assertGreater(fl1, fr1)
        self.assertGreater(rr1, 0)

    def test_physics_control_is_cached_per_vehicle_id(self):
        get_data_logic._cached_physics_control_vehicle_id = None
        get_data_logic._cached_physics_control = None
        calls = 0
        base = _make_carla10_vehicle(vehicle_id=101)
        orig_get_phys = base.get_physics_control

        def counted_get_phys():
            nonlocal calls
            calls += 1
            return orig_get_phys()

        base.get_physics_control = counted_get_phys
        get_data_logic.get_vehicle_dynamics(base)
        get_data_logic.get_max_speed_data(base)
        get_data_logic.get_wheel_tick_data(base)
        get_data_logic.get_wheel_tick_data(base)
        self.assertEqual(calls, 1)

        base2 = _make_carla10_vehicle(vehicle_id=102)
        base2.get_physics_control = counted_get_phys
        get_data_logic.get_max_speed_data(base2)
        self.assertEqual(calls, 2)

    def test_gnss_caches_world_map(self):
        get_data_logic._cached_map_key = None
        get_data_logic._cached_map = None
        map_calls = 0
        geo = types.SimpleNamespace(latitude=1.0, longitude=2.0, altitude=3.0)

        def make_world(world_id):
            def get_map():
                nonlocal map_calls
                map_calls += 1
                return types.SimpleNamespace(transform_to_geolocation=lambda _loc: geo)

            return types.SimpleNamespace(id=world_id, get_map=get_map)

        veh = types.SimpleNamespace(
            is_alive=True,
            get_location=lambda: types.SimpleNamespace(x=0.0, y=0.0, z=0.0),
            get_velocity=lambda: types.SimpleNamespace(x=0.0, y=0.0, z=0.0),
            get_transform=lambda: types.SimpleNamespace(rotation=types.SimpleNamespace(yaw=0.0)),
        )
        w1 = make_world(1)
        get_data_logic.get_gnss_data(w1, veh)
        get_data_logic.get_gnss_data(w1, veh)
        self.assertEqual(map_calls, 1)

        w2 = make_world(2)
        get_data_logic.get_gnss_data(w2, veh)
        self.assertEqual(map_calls, 2)


if __name__ == "__main__":
    unittest.main()
