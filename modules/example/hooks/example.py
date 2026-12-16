"""Hooks of the example service.

A hook name is global in the gateway: start each name with your service name.
"""

from __future__ import annotations

from src.service_extensions.hooks._base import ExtensionHookContext, register_hook


@register_hook("example_keep_echo_fields", reads_no_params=True)
async def example_keep_echo_fields(ctx: ExtensionHookContext) -> None:
    """Post-hook: keep only the fields of the echo answer that a caller needs.

    ``ctx.result`` is the gateway's envelope; the upstream answer is in ``data``.
    """
    result = ctx.result
    if isinstance(result, dict) and isinstance(result.get("data"), dict):
        data = result["data"]
        result["data"] = {key: data.get(key) for key in ("args", "method", "url")}
