# CLAUDE.md

This repository is the runtime wrapper for OM1.

## Project layout
- `om1/`: upstream OM1 repository as a git submodule (treat as read-only vendor code).
- `agent_configs/`: project-specific agent configuration files.
- `services/`: custom services owned by this repository.
- `extensions/`: OM1 extension modules (custom inputs/actions/connectors) owned by this repository.
- `scripts/`: setup and developer utility scripts.
- `docs/`: architecture and operational documentation.

## Rules of engagement
1. Keep upstream OM1 clean: do not edit files in `om1/` unless explicitly doing a tracked upstream update.
2. Put all project-specific behavior in this wrapper repo (`agent_configs/`, `extensions/`, `services/`, `scripts/`).
3. Prefer composition and adapter layers over patching upstream source.
4. Keep integration points explicit and documented in `docs/`.
