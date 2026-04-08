# extensions

OM1 extension modules owned by this wrapper repo.

Why this folder exists:
- We keep `om1/` upstream code pure.
- OM1 discovers actions/inputs via package paths (`actions.*`, `inputs.*`).
- `scripts/run_robot_control.py` injects this folder into OM1 package discovery.

Current modules:
- `actions/tessa_response/`: unified output action (`assistant_say` + `robot_cmd`)
- `inputs/plugins/whisper_asr.py`: `WhisperASRInput` adapter
- `tessa/structured_output.py`: schema validation helpers
