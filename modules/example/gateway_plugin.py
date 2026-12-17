"""What this vendor package adds to the gateway.

Declarations only: module names relative to this package. Importing this file
must import nothing else. The gateway reads it at runtime; see MODULES.md for
every declaration it understands.

YAML connectors under service_extensions/ need no declaration here.
"""

#: Hook modules. The gateway imports them after its own hooks, so each
#: ``@register_hook`` name is known before an action runs.
HOOK_MODULES = (
    "hooks.example",
)
