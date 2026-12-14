"""Every message the server can show a person must have a Dutch and a Papiamentu text in the app.

The app translates what the server says by looking the English message up in app/assets/i18n/*.json (messages with
a variable part are templates: "Not a valid barcode: {}"). A new HTTPException or user-facing error with no entry
here fails this test; add the two translations and run `python3 tools/i18n.py check` in app/."""
import ast
import json
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "server" / "app"
USER_FACING = {"CodexError", "ValueError", "ContributeError", "ImportError_", "SecuroError", "BillError"}


def _render(node):
    if isinstance(node, ast.Constant) and isinstance(node.value, str):
        return node.value
    if isinstance(node, ast.JoinedStr):
        return "".join(v.value if isinstance(v, ast.Constant) else "{}" for v in node.values)
    return None


def server_messages() -> dict[str, str]:
    found: dict[str, str] = {}
    for path in APP.rglob("*.py"):
        for node in ast.walk(ast.parse(path.read_text())):
            text = None
            if isinstance(node, ast.Call) and getattr(node.func, "id", getattr(node.func, "attr", "")) == "HTTPException":
                detail = node.args[1] if len(node.args) >= 2 else next((k.value for k in node.keywords if k.arg == "detail"), None)
                text = _render(detail) if detail is not None else None
            elif isinstance(node, ast.Raise) and isinstance(node.exc, ast.Call):
                name = getattr(node.exc.func, "id", getattr(node.exc.func, "attr", ""))
                if name in USER_FACING and node.exc.args:
                    text = _render(node.exc.args[0])
            if text:
                found.setdefault(text, f"{path.relative_to(APP)}:{node.lineno}")
    return found


def test_the_extraction_finds_the_messages():
    msgs = server_messages()
    assert len(msgs) > 80 and "Wrong email or password" in msgs and "Not a valid barcode: {}" in msgs


@pytest.mark.parametrize("lang", ["nl", "pap"])
def test_every_server_message_is_translated(lang):
    table = json.loads((ROOT / "app" / "assets" / "i18n" / f"{lang}.json").read_text())
    missing = {text: where for text, where in server_messages().items() if text not in table}
    assert not missing, f"no {lang} translation for: {json.dumps(missing, indent=1, ensure_ascii=False)}"
