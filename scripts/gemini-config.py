"""Load only the external inputs for one Gemini task."""

import os
from pathlib import Path
import re
import sys
import tomllib

BUCKET = "TF_STATE_BUCKET"
ACCOUNT = "TF_SERVICE_ACCOUNT"
BUDGET = "TF_VAR_monthly_budget"
EMAIL = r"[a-zA-Z0-9_+%-]+(?:\.[a-zA-Z0-9_+%-]+)*@(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,63}"
PATTERNS = {
    BUCKET: r"[a-z0-9][a-z0-9._-]{1,220}[a-z0-9]",
    ACCOUNT: r"[a-zA-Z0-9._-]+@[a-zA-Z0-9.-]+\.gserviceaccount\.com",
    "TF_VAR_project_id": r"[a-z][a-z0-9-]{4,28}[a-z0-9]",
    "TF_VAR_inference_principal": rf"user:(?!.*(?i:\.gserviceaccount\.com)$){EMAIL}",
    "TF_VAR_billing_account_id": r"[A-Z0-9]{6}-[A-Z0-9]{6}-[A-Z0-9]{6}",
    "TF_VAR_budget_email": EMAIL,
}
ALL = (*PATTERNS, BUDGET)
TERRAFORM = tuple(key for key in ALL if key != ACCOUNT)
FIELDS = {
    "init": (BUCKET,),
    "adc": (ACCOUNT,),
    "plan": TERRAFORM,
    "apply": TERRAFORM,
}


def read_config():
    home = Path(os.environ["HOME"])
    if not home.is_absolute():
        raise ValueError

    # Only an absent entry permits legacy inputs. A dangling link is an error.
    root = home / ".config/yororaji/infra-config-private"
    config = root / "google-cloud-terraform/config.toml"
    path = home.resolve(strict=True)
    for part in config.relative_to(home).parts:
        path = path / part
        try:
            path.lstat()
        except FileNotFoundError:
            return None
        path = path.resolve(strict=True)

    root = root.resolve(strict=True)
    checkout = Path(__file__).resolve().parents[1]
    if (root.is_relative_to(checkout) or path.is_relative_to(checkout)
            or not path.is_relative_to(root) or not path.is_file()):
        raise ValueError
    with path.open("rb") as stream:
        data = tomllib.load(stream)
    env = data["env"]
    if set(data) != {"env"} or not isinstance(env, dict) or env.keys() - set(ALL):
        raise ValueError
    return env


def validated(key, value):
    if key == BUDGET:
        if type(value) is int and 0 < value < 2**63:
            return str(value)
    elif isinstance(value, str) and re.fullmatch(PATTERNS[key], value):
        return value
    raise ValueError


action = sys.argv[1]
try:
    env = read_config()
    if env is not None:
        selected = {key: validated(key, env[key]) for key in FIELDS[action]}
        # Keep unused legacy values out of the command environment as well.
        for key in ALL:
            os.environ.pop(key, None)
        os.environ.update(selected)
except (OSError, ValueError, KeyError, RuntimeError):
    sys.exit("Invalid external Gemini configuration.")

os.execv("scripts/gemini.sh", ["scripts/gemini.sh", *sys.argv[1:]])
