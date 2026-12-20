# syntax=docker/dockerfile:1
#
# Your modules as one layer on top of the prebuilt mcpgate image.
# The gateway is not rebuilt. Only Python modules need this build:
# a YAML-only connector can be mounted into /app/modules/custom instead.
#
#   docker build -t my-mcpgate .
#
# Renovate (renovate.json) bumps both image references.

ARG MCPGATE_IMAGE=mcpgate/mcpgate:v2.0.4873@sha256:a4f63472d12d73b4327fa30730fbe3371bad6035d231711f1be45fb064fd8012
# The Python base of the gateway image. Keep the same Python minor version.
ARG PYTHON_IMAGE=python:3.14-slim@sha256:03d49e06b761277805c529646a538515c22d7b1e2240fc62b704b0e027a2ae2e

# The package versions of the gateway, as pip constraints.
FROM ${MCPGATE_IMAGE} AS gateway
RUN python - > /tmp/gateway-constraints.txt <<'EOF'
import importlib.metadata as m
print("\n".join(sorted({f"{d.metadata['Name']}=={d.version}" for d in m.distributions()})))
EOF

# The public image has no pip: install the module packages on the same Python base.
FROM ${PYTHON_IMAGE} AS deps
COPY --from=gateway /tmp/gateway-constraints.txt /tmp/gateway-constraints.txt
RUN --mount=type=bind,source=modules,target=/src/modules <<'EOF'
set -eu
mkdir -p /install
reqs=""
for f in /src/modules/*/requirements.txt; do
    if [ -f "$f" ] && grep -qvE '^[[:space:]]*(#|$)' "$f"; then reqs="$reqs -r $f"; fi
done
if [ -n "$reqs" ]; then
    pip install --no-cache-dir --disable-pip-version-check --require-hashes \
        --prefix=/install -c /tmp/gateway-constraints.txt $reqs
fi
EOF

FROM ${MCPGATE_IMAGE}
COPY --from=deps /install /usr/local
# The code belongs to root, as in the base image: the running gateway cannot change it.
USER root
COPY modules/ /app/modules/
RUN <<'EOF'
set -eu
chmod -R a+rX,go-w /app/modules
for d in /app/modules/*/; do
    if [ -f "${d}gateway_plugin.py" ]; then python -m compileall -q "$d"; fi
done
EOF
USER appuser
