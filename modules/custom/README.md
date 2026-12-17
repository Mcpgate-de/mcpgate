# YAML-only connectors

Put a connector file here as `<service>.yaml` or `<service>/actions.yaml`.
The gateway loads it at startup. No image build is necessary.

- With the public image: mount this directory (see `docker-compose.yaml`).
- With your own image (`Dockerfile`): the build copies this directory into the image.

A file name that starts with `_` is skipped. See `MODULES.md`.
