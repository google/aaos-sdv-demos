# AGENTS.md — `aaos-sdv-demos`

Public repository (`google/aaos-sdv-demos`) containing container image definitions, AAOS 26Q2 & CARLA build/setup utilities, sample APEX sources (`car-controller`), and the SOME/IP vehicle simulation bridge (`someip-bridge`).

---

## 1. Repository Map

| Path | Purpose |
| :--- | :--- |
| `docker/` | Cloud Workstations container definition (`Dockerfile`, `docker-bake.hcl`) layered onto `cicd-foundation` ASfP without GNOME/Guacamole, plus `Xtigervnc` + `openbox` + `tint2` + `Selkies` under `systemd/sdv-desktop.target`. |
| `build-utils/aaos-utils/` | AAOS 26Q2 checkout, patching, and build helpers (`checkout_aaos.sh`, `deploy_aaos_26q2_entry_point.sh`, `build_soong_target.sh`, `update_apex.sh`, `patch_applier/patch_aaos.py`, `patch_applier/patches.json`). |
| `build-utils/carla915-utils/` | CARLA 0.9.15 & map installation script (`setup_carla.sh`). |
| `build-utils/recipe/` | Environment presets (`base.sh`) controlling `DEMO_BUILD_BRANCH`, `DEMO_BUILD_CARLA_VERSION`, `DEMO_BUILD_AAOS_PATCHES`, `DEMO_BUILD_CARLA_MAP`, and `DEMO_BUILD_PREINSTALL_CARLA`. |
| `car-controller/` | Source, VSIDL catalog, orchestration configs, and Android.bp definitions for the `CarController` APEX (`aaos-26q2` compatible). |
| `someip-bridge/` | Python SOME/IP bridge service (`uv` + Python 3.10), `pyproject.toml`/`uv.lock`, and CARLA client control logic. |

---

## 2. Container Image Architecture (`docker/`)

- `docker/docker-bake.hcl` defines the `preflight` -> `common` -> `remote-desktop` (`INSTALL_GUACAMOLE=false`) -> `asfp` -> `sdv-demos` layer chain (skipping the `gnome` layer).
- `docker/Dockerfile` installs the headless desktop stack (`Xtigervnc` on `:0`, `openbox`, `tint2`, Selkies 2.x with NVENC), `uv` + `/google/someip-bridge/.venv` (Python 3.10 with CARLA `0.9.15`, `someipy`, `pygame-ce`, `numpy`), and copies `build-utils/` and `someip-bridge/` under `/google/`.
- Desktop services run under `sdv-desktop.target` (`docker/systemd/`).
- Local container build command:
  ```bash
  BUILDX_BAKE_ENTITLEMENTS_FS=0 docker buildx bake -f docker/docker-bake.hcl sdv-demos
  ```

---

## 3. Downstream Compatibility & Packaging Conventions

Downstream infrastructure and CI/workflow pipelines may clone `main` directly and consume this repository (for example, overlaying additional `docker buildx bake` targets onto `target "sdv-demos"`, auditing installed third-party packages/licenses, or invoking `/google/aaos-utils/` and `/google/carla915-utils/` inside builder workstations). Keep these contracts intact:

1. **Preserve `docker-bake.hcl` Contracts**: Do not rename `target "sdv-demos"` or break existing `docker-bake.hcl` variables (`IMAGE`, `CACHE_REPO`, `GCP_REGION`, `CICD_WORKSTATIONS_DIR`, `CICD_FOUNDATION_REF`) without coordinating with downstream callers. In particular, `CICD_FOUNDATION_REF` must continue accepting a full 40-character commit SHA override (required by BuildKit git context loaders).
2. **Keep Installed Packages & Versions Explicit**: When adding, upgrading, or removing APT packages, Python wheels, or external archives in `docker/Dockerfile` or `build-utils/carla915-utils/setup_carla.sh`, pin or document versions explicitly so downstream third-party license manifests stay accurate.
3. **Preserve Patch Tag, Entrypoint & Runtime Interfaces**:
   - Keep `build-utils/aaos-utils/patch_applier/patches.json` tags (such as `base`, `sdv-nexus`, `dark-light-mode`, `ivi-no-gas-extra`, `hackathon-task`, `qwiklabs-task`) and `build-utils/recipe/base.sh` (`DEMO_BUILD_AAOS_PATCHES`, `DEMO_BUILD_PREINSTALL_CARLA`) backward-compatible with callers that append or override flags.
   - Maintain CLI flags on `deploy_aaos_26q2_entry_point.sh` (`--skip-repo-sync`) and `setup_carla.sh` (`-y`, `--yes`, `--skip-license-agreement`).
   - Preserve workstation runtime/test interfaces expected by downstream consumers and acceptance suites: `bats` pre-installed in `docker/Dockerfile`, `/healthz` readiness endpoint on port `80`, `AGY_ADC_AUTH` env handling, and interactive `~/.bashrc` aliases (`launch_2vm`, `clear_2vm`).

---

## 4. Public Repository Hygiene

- This is a **public open-source repository** (`CONTRIBUTING.md`, `LICENSE`).
- Use standard Apache 2.0 license headers on new scripts and configuration files matching existing files.
- **NEVER** include internal project IDs, internal URLs, credentials, API keys, or personal workstation paths in commits or docs.
