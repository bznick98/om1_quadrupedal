import re
from typing import Any, Dict, Optional

ALLOWED_INTENTS = {
    "move",
    "gesture",
    "attitude",
    "navigation",
    "task",
    "map",
    "chat",
    "interrupt",
    "update_priority",
}

INTENT_ACTIONS = {
    "move": {
        "forward",
        "backward",
        "left",
        "right",
        "turn_left",
        "turn_right",
        "stop",
        "east",
        "west",
        "south",
        "north",
    },
    "gesture": {
        "stand_up",
        "lie_down",
        "passive",
        "jump",
        "front_jump",
        "backflip",
        "shake_hand",
        "two_leg_stand",
        "two_leg_move",
    },
    "attitude": {"height", "roll", "pitch", "yaw"},
    "navigation": {"go_to", "follow_me", "return_base"},
    "task": {"search", "patrol", "inspect", "track"},
    "map": {"save", "delete", "list"},
}

ALLOWED_ROBOT_KEYS = {
    "intent",
    "action",
    "value",
    "location_name",
    "target_name",
    "condition_trigger",
    "condition_action",
    "priority",
    "map_name",
}

ZH_RE = re.compile(r"[\u4e00-\u9fff]")


class StructuredOutputError(ValueError):
    """Raised when structured output does not follow required schema."""


def contains_chinese(text: str) -> bool:
    """Return True if text contains CJK Unified Ideographs."""
    return bool(ZH_RE.search(text))


def fallback_message(raw_text: str = "") -> str:
    """Generate a language-aware fallback sentence."""
    if contains_chinese(raw_text):
        return "抱歉，我没有理解这个指令，请再说一遍。"
    return "Sorry, I couldn't understand that command. Please repeat it."


def _is_flat_dict(obj: Dict[str, Any]) -> bool:
    for value in obj.values():
        if isinstance(value, (dict, list)):
            return False
    return True


def validate_structured_response(payload: Dict[str, Any]) -> Dict[str, Any]:
    """
    Validate and normalize structured response payload.

    Expected shape:
    {
      "assistant_say": str,
      "robot_cmd": null | flat object
    }
    """
    if not isinstance(payload, dict):
        raise StructuredOutputError("payload must be an object")

    if "assistant_say" not in payload or "robot_cmd" not in payload:
        raise StructuredOutputError(
            "payload must contain assistant_say and robot_cmd"
        )

    assistant_say = payload["assistant_say"]
    if not isinstance(assistant_say, str):
        raise StructuredOutputError("assistant_say must be a string")

    robot_cmd: Optional[Dict[str, Any]]
    robot_cmd_raw = payload["robot_cmd"]
    if robot_cmd_raw is None:
        robot_cmd = None
    else:
        if not isinstance(robot_cmd_raw, dict):
            raise StructuredOutputError("robot_cmd must be null or object")

        normalized: Dict[str, Any] = {}
        for key, value in robot_cmd_raw.items():
            if key != key.lower():
                raise StructuredOutputError("robot_cmd keys must be lowercase")
            if key not in ALLOWED_ROBOT_KEYS:
                raise StructuredOutputError(f"unsupported robot_cmd key: {key}")
            normalized[key] = value

        if not _is_flat_dict(normalized):
            raise StructuredOutputError("robot_cmd must be a flat JSON object")

        if "intent" not in normalized or "action" not in normalized:
            raise StructuredOutputError(
                "robot_cmd must include intent and action when not null"
            )

        intent = normalized["intent"]
        action = normalized["action"]

        if not isinstance(intent, str) or not isinstance(action, str):
            raise StructuredOutputError("intent and action must be strings")

        if intent not in ALLOWED_INTENTS:
            raise StructuredOutputError(f"unsupported intent: {intent}")

        allowed_actions = INTENT_ACTIONS.get(intent)
        if allowed_actions is not None and action not in allowed_actions:
            raise StructuredOutputError(
                f"unsupported action '{action}' for intent '{intent}'"
            )

        robot_cmd = normalized

    return {
        "assistant_say": assistant_say.strip(),
        "robot_cmd": robot_cmd,
    }
