"""Static checks of the modules in this repository, without the gateway.

Every vendor package under modules/ and every YAML file under modules/custom/
is checked. The image check (ci/check_image.py) then loads them in the gateway.
"""

from __future__ import annotations

import ast
import re
from pathlib import Path

import pytest
import yaml

ROOT = Path(__file__).resolve().parent.parent
MODULES = ROOT / "modules"
NOT_VENDOR = {"builtin", "demo", "custom"}
METHODS = {"GET", "POST", "PUT", "PATCH", "DELETE"}

PACKAGES = sorted(
    p for p in MODULES.iterdir()
    if p.is_dir() and p.name not in NOT_VENDOR and (p / "gateway_plugin.py").is_file()
)
YAML_FILES = sorted(
    [f for p in PACKAGES for f in (p / "service_extensions").glob("*.yaml")]
    + list((MODULES / "custom").glob("*.yaml"))
    + list((MODULES / "custom").glob("*/*.yaml"))
)
YAML_FILES = [f for f in YAML_FILES if not f.name.startswith("_")]


def _ids(paths):
    return [str(p.relative_to(ROOT)) for p in paths]


def _plugin_declarations(package: Path) -> dict:
    """The top-level assignments of gateway_plugin.py, read without importing it."""
    tree = ast.parse((package / "gateway_plugin.py").read_text())
    out = {}
    for node in tree.body:
        if isinstance(node, ast.Assign):
            targets = [t.id for t in node.targets if isinstance(t, ast.Name)]
        elif isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name):
            targets = [node.target.id]
        elif isinstance(node, ast.Expr) and isinstance(node.value, ast.Constant):
            continue  # docstring
        elif isinstance(node, ast.ImportFrom) and node.module == "__future__":
            continue
        else:
            raise AssertionError(f"{package.name}/gateway_plugin.py holds more than declarations: "
                                 f"line {node.lineno}")
        for name in targets:
            out[name] = ast.literal_eval(node.value)
    return out


def _module_exists(package: Path, dotted: str) -> bool:
    rel = Path(*dotted.split("."))
    return (package / rel.with_suffix(".py")).is_file() or (package / rel / "__init__.py").is_file()


def _registered_hooks(package: Path) -> set:
    names = set()
    for source in package.rglob("*.py"):
        names |= set(re.findall(r"@register_hook\(\s*[\"']([^\"']+)[\"']", source.read_text()))
    return names


def test_there_is_something_to_check():
    assert PACKAGES or YAML_FILES


@pytest.mark.parametrize("package", PACKAGES, ids=_ids(PACKAGES))
def test_a_package_is_importable_by_the_gateway(package):
    assert (package / "__init__.py").is_file()
    assert package.name.isidentifier(), "the directory name must be a Python identifier"


@pytest.mark.parametrize("package", PACKAGES, ids=_ids(PACKAGES))
def test_every_declared_module_exists(package):
    for name, value in _plugin_declarations(package).items():
        entries = value.values() if isinstance(value, dict) else value
        if name in {"FEATURES", "BASELINE_SERVICES"}:
            continue  # plain names, not modules
        for entry in entries:
            module = entry.partition(":")[0]
            assert _module_exists(package, module), f"{name}: {entry} has no file"


@pytest.mark.parametrize("path", YAML_FILES, ids=_ids(YAML_FILES))
def test_a_connector_file_has_the_shape_the_loader_needs(path):
    data = yaml.safe_load(path.read_text())
    assert isinstance(data, dict), "the top level must be a mapping"
    assert data.get("service"), "the file needs a 'service' key"
    auth = data.get("auth")
    if auth is not None:
        assert isinstance(auth, dict) and auth.get("type"), "'auth' needs a 'type' (use 'none' for no credential)"
    actions = data.get("actions") or {}
    assert actions or data.get("tools"), "the file defines no actions"
    for name, action in actions.items():
        where = f"{data['service']}.{name}"
        for key in ("endpoint", "method", "mode", "response"):
            assert key in action, f"{where}: missing '{key}'"
        assert str(action["method"]).upper() in METHODS, f"{where}: invalid method"
        assert action["mode"] in ("read", "write"), f"{where}: mode must be read or write"
        assert "://" not in str(action["endpoint"]), f"{where}: endpoint must be relative to base_url"
        assert not isinstance((action.get("params") or {}).get("required"), list), \
            f"{where}: put 'required' at the action level, not under 'params'"


def test_every_bound_hook_is_registered_in_its_package():
    for package in PACKAGES:
        registered = _registered_hooks(package)
        for path in (package / "service_extensions").glob("*.yaml"):
            data = yaml.safe_load(path.read_text()) or {}
            for name, action in (data.get("actions") or {}).items():
                for phase in ("pre", "post"):
                    for entry in (action.get("hooks") or {}).get(phase, []):
                        if isinstance(entry, str):
                            hook = entry
                        else:  # {name: <hook>, ...} or {<hook>: {config}}
                            hook = entry.get("name") or next(iter(entry))
                        # A hook of the gateway itself is not in the package; only
                        # a hook with the package's service prefix must be here.
                        if hook.startswith(f"{data['service']}_"):
                            assert hook in registered, f"{name}: hook {hook} is not registered"
