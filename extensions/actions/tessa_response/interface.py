from dataclasses import dataclass

from actions.base import Interface


@dataclass
class TessaResponseInput:
    """
    Input for the tessa_response action.

    Parameters
    ----------
    action : str
        JSON string payload with this exact shape:
        {"assistant_say": "...", "robot_cmd": null | {...}}

    Notes
    -----
    Always send a JSON string in `action`.
    """

    # OM1 may pass an empty dict payload when the model emits "{}";
    # keep a safe default so action dataclass initialization never crashes.
    action: str = "{}"


@dataclass
class TessaResponse(Interface[TessaResponseInput, TessaResponseInput]):
    """
    Unified response action for Tessa.

    Expects one JSON string that contains both assistant speech and robot command.
    """

    input: TessaResponseInput
    output: TessaResponseInput
