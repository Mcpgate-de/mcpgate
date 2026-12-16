"""Check a built image: the gateway loads every module of this repository.

Runs inside the image, with the gateway's own code:
    docker run --rm -i --entrypoint python <image> - < ci/check_image.py
Exit code 1 names each problem.
"""

import importlib
import sys
from pathlib import Path

import yaml

from src.service_extensions import loader
from src.vendor_plugins import declared_callables, declared_entry_map, declared_modules, vendor_packages

problems = []

packages = vendor_packages()
print("vendor packages:", ", ".join(packages) or "none")

# A broken gateway_plugin.py, or a declared module or callable that does not import.
for name in ("HOOK_MODULES", "KEY_POLICY_OWNERS", "RESEAL_OWNERS"):
    try:
        for module in declared_modules(name, strict=True):
            importlib.import_module(module)
    except Exception as exc:  # noqa: BLE001
        problems.append(f"{name}: {type(exc).__name__}: {exc}")
for name in ("STARTUP", "ROUTES"):
    try:
        declared_callables(name, strict=True)
    except Exception as exc:  # noqa: BLE001
        problems.append(f"{name}: {type(exc).__name__}: {exc}")
for name in ("SERVICE_TOOLS", "HEARTBEATS", "TRANSFER_AUTH", "TRANSFER_ENV_BASES", "SYNTHESIZERS"):
    for key, value in declared_entry_map(name).items():
        if isinstance(value, BaseException):
            problems.append(f"{name}: {key}: {type(value).__name__}: {value}")

# Import the gateway's hook registry, which also imports HOOK_MODULES.
from src.service_extensions.hooks import list_hooks  # noqa: E402

extensions = loader.load_all_extensions()

expected = set()
roots = [Path("/app/modules") / p / "service_extensions" for p in packages] + [Path("/app/modules/custom")]
for root in roots:
    for path in sorted(root.rglob("*.yaml")) if root.is_dir() else ():
        if path.name.startswith("_"):
            continue
        service = (yaml.safe_load(path.read_text()) or {}).get("service")
        if service:
            expected.add(service)

for service in sorted(expected):
    if service not in extensions:
        problems.append(f"service {service}: not loaded")
    else:
        print(f"service {service}: {len(extensions[service].get('actions') or {})} actions")

for rejected in loader.get_rejected_files():
    if rejected.get("service") in expected or rejected.get("service") is None:
        problems.append(f"refused {rejected.get('path')}: {rejected.get('reason')}")

for warning in loader.get_validation_warnings():
    if any(warning.startswith(f"{s}.") or warning.startswith(f"{s}:") for s in expected):
        print("warning:", warning)

hooks = set(list_hooks())
for service in sorted(expected & set(extensions)):
    for action_name, action in (extensions[service].get("actions") or {}).items():
        for phase in ("pre", "post"):
            for entry in (action.get("hooks") or {}).get(phase, []) or []:
                hook = entry if isinstance(entry, str) else (entry.get("name") or next(iter(entry)))
                if hook not in hooks:
                    problems.append(f"{service}.{action_name}: hook {hook} is not registered")

if problems:
    print("\n".join(f"PROBLEM: {p}" for p in problems))
    sys.exit(1)
print("image check: ok")
