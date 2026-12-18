# Your own modules

This repository is a template. Fork it, add your modules, and run the prebuilt
mcpgate image with them. You do not rebuild the gateway.

## The two kinds of module

| Kind | Where | Build | Use it for |
|------|-------|-------|------------|
| YAML connector | `modules/custom/<service>.yaml` or `modules/custom/<service>/actions.yaml` | No | A REST API that the declarative YAML format can describe |
| Python module (vendor package) | `modules/<name>/` | Yes, one layer on the public image | Hooks, Python tools, routes, Python packages |

The gateway loads both at startup. A file name that starts with `_` is skipped.

### YAML connector, no build

1. Put the file in `modules/custom/`.
2. In `docker-compose.yaml`, remove the `#` in front of the `./modules/custom` mount.
3. Run `docker compose up -d`.

A YAML connector can bind the hooks of the gateway. It cannot bring its own Python code.

### Python module

`modules/example/` is a complete example. It has one connector with one read
action against a public echo API (`https://httpbin.org`), and one post-hook
in Python.

```
modules/<name>/
  __init__.py                 the package
  gateway_plugin.py           declarations only (see below)
  service_extensions/*.yaml   the connectors of this package
  hooks/*.py                  hook modules, declared in HOOK_MODULES
  requirements.txt            Python packages, pinned with hashes (may be empty)
```

The directory name must be a Python identifier. `builtin`, `demo` and `custom`
are reserved. The gateway imports the package as `modules.<name>`.

## The module contract

The gateway finds a vendor package by its two files `__init__.py` and
`gateway_plugin.py`. It loads every `service_extensions/*.yaml` of the package
with no declaration.

`gateway_plugin.py` holds declarations only: tuples or dicts of module names
relative to the package. Importing it must import nothing else. The gateway
reads these names:

| Name | Shape | The gateway |
|------|-------|-------------|
| `HOOK_MODULES` | `("hooks.x",)` | imports each module after its own hooks, so `@register_hook` names exist before an action runs |
| `SERVICE_TOOLS` | `{service: "module:Class"}` | uses the class for `run_python_method` actions of that service |
| `ROUTES` | `("module:register",)` | calls each function with the FastAPI app |
| `STARTUP` | `("module:start",)` | calls each function once at startup with `redis_client`, `home_assistant`, `dependencies_available`; it returns the async callables to await at shutdown |
| `HEARTBEATS` | `{component: "module:ATTR"}` | reads the heartbeat of a background task for `/health` |
| `KEY_POLICY_OWNERS` | `("module",)` | imports the modules that declare the policy of their Redis keys |
| `RESEAL_OWNERS` | `("module",)` | imports the modules that register keys to seal at startup |
| `TRANSFER_AUTH`, `TRANSFER_ENV_BASES`, `SYNTHESIZERS` | `{name: "module:attr"}` | uses them for file transfers of the package's services |
| `FEATURES` | `("name",)` | shows an optional feature |
| `BASELINE_SERVICES` | `("service",)` | connects the service for every user with the operator's key |

Rules:

- Start each hook name with your service name. A hook name is global; the
  last registration wins.
- A post-hook gets the gateway's envelope in `ctx.result`. The upstream answer
  is in `ctx.result["data"]` (see `modules/example/hooks/example.py`).
- Do not use the name of a built-in service. The gateway merges files of the
  same service, so your actions would mix with the built-in ones.
- The contract is the gateway's own interface. It can change in a new release.
  The image check in CI (`ci/check_image.py`) runs the gateway's loader and
  shows a break before you deploy.

## A module that somebody else delivers

A supplier can deliver a module as its own small image that holds only the
package in `/module/`. Add it at the end of the last stage of your
`Dockerfile`, before the line `USER appuser`:

```dockerfile
COPY --from=<registry>/<module>:<version>@sha256:<digest> /module/ /app/modules/<name>/
```

The supplier builds it like this:

```dockerfile
FROM scratch
COPY <name>/ /module/
```

If the module image is private (for example a module that your license
includes), the GitLab CI template can pull it only when an `ARG` line names
it with its digest. Use this form instead of the `COPY --from=<image>` line:

```dockerfile
# before the first FROM
ARG MODULE_<NAME>_IMAGE=<registry>/<module>:<version>@sha256:<digest>
FROM ${MODULE_<NAME>_IMAGE} AS module_<name>
# at the end of the last stage, before USER appuser
COPY --from=module_<name> /module/ /app/modules/<name>/
```

See [Edge channel and licensed modules](#edge-channel-and-licensed-modules).

A module runs with all rights of the gateway. Use only modules from a supplier
you trust, and check the signature if the supplier signs the image. If the
module needs Python packages, the supplier must tell you; add them to a
`requirements.txt` as described below.

## Python packages

Write the direct dependencies of a module into `modules/<name>/requirements.in`.
Then generate `requirements.txt` with hashes:

```bash
uv pip compile modules/<name>/requirements.in --generate-hashes --python-version 3.14 \
  -o modules/<name>/requirements.txt
```

The public image has no pip. The `Dockerfile` installs the packages in a stage
on the same Python base and copies the result into the image. The install uses
`--require-hashes`. It also uses the package versions of the gateway as
constraints: if a module needs another version of a package that the gateway
has, the build stops.

## Build and run

```bash
docker compose -f docker-compose.yaml -f docker-compose.modules.yaml up -d --build
curl -s http://localhost:8642/health
```

Or build the image alone: `docker build -t my-mcpgate .`

The build copies all of `modules/` into the image, `modules/custom/` too.
The `ARG MCPGATE_IMAGE` line selects the gateway release by tag and digest.

## Test

```bash
pip install --require-hashes -r tests/requirements.txt
python -m pytest -q tests
```

`tests/test_modules.py` checks every package and connector file without the
gateway: the declared modules exist, each action has `endpoint`, `method`,
`mode` and `response`, and each hook with the service prefix is registered.

Then check the built image with the gateway's own loader:

```bash
docker run --rm -i --entrypoint python my-mcpgate - < ci/check_image.py
```

It prints each service with its number of actions and ends with
`image check: ok`. Exit code 1 names each problem.

## CI

| File | For |
|------|-----|
| `ci/gitlab-ci-template.yml` | GitLab: `include: [{local: ci/gitlab-ci-template.yml}]` in your `.gitlab-ci.yml` |
| `ci/github-actions.yml` | GitHub: copy it to `.github/workflows/` |

Both run these steps:

1. Verify the signature of the base image with `cosign.pub` (cosign 3.1.4).
2. Run the tests.
3. Build the image, run the image check, and push the image to your registry.

For private base images, the GitLab template first gets read-only logins
(see [Edge channel and licensed modules](#edge-channel-and-licensed-modules)).

The defaults push to the registry of your project with the CI job token.
For another registry, set the variables that the file names. Keep a password
in a masked CI variable or a secret, never in the file.

### Edge channel and licensed modules

The images of the `edge` channel and the modules that a license includes are
private. Only the GitLab template (`ci/gitlab-ci-template.yml`) can pull them.
`ci/github-actions.yml` works with public images only.

1. In your gateway, open Admin > Subscription > Updates and access and click
   "Set up CI access". The gateway writes the masked and protected variable
   `MCPGATE_CI_KEY` into your GitLab project. Do not set or copy it by hand.
2. Set `MCPGATE_CHANNEL` to `edge`, or set `MCPGATE_MODULES` to the module
   names (separated by spaces), or both.
3. Point `ARG MCPGATE_IMAGE` (and each module `ARG`) at the image and digest
   that you get from mcpgate.

On each run, `ci/mcpgate_access.sh` exchanges the key for read-only logins
that are valid for one day at most. It keeps no login after the job.
Limits:

- The key is a protected variable. A pipeline on an unprotected branch has no
  key: `verify-base-image` skips the private base and `build-image` stops.
- `verify-base-image` checks the signature of `MCPGATE_IMAGE` only, not the
  signature of a module image.
- If the license service is not reachable, the job stops with a message.
  Your running gateway is not affected.
- The button writes only to a project on the GitLab instance that your
  gateway is connected to.
- With `MCPGATE_CHANNEL=stable` and no modules, nothing changes and the
  template calls no service.

### Verify the signature yourself

mcpgate signs each release with cosign. `cosign.pub` in this repository is the
release key. It is also at https://mcpgate.de/cosign.pub. Use cosign 2.6.5 or
later; older versions do not find the signatures.

```bash
cosign verify --key cosign.pub "$(sed -n 's/^ARG MCPGATE_IMAGE=//p' Dockerfile)"
```

## Upgrade

- **The gateway:** Renovate (`renovate.json`) opens a pull request that
  changes the tag and the digest of `MCPGATE_IMAGE`, and the digest of the
  Python base. CI then verifies the signature, tests and builds. Merge it.
  Without Renovate, change the `ARG MCPGATE_IMAGE` line yourself.
  Renovate cannot read the private images of the `edge` channel and of
  licensed modules. Change those `ARG` lines yourself.
- **This template:** merge the upstream repository into your fork.

  ```bash
  git remote add upstream https://gitlab.com/mcpgate/mcpgate.git
  git fetch upstream
  git merge upstream/main
  ```

  Keep your own work in `modules/`, in your own CI file and in `.env`. Then
  a merge seldom has a conflict.

## Known limitations

- **Search:** `gateway_search_actions` finds the actions of your modules from
  gateway v2.0.4793 on. With an older image the actions work and appear in the
  tools of their service, but the search does not list them.
- The CI templates download `cosign-linux-amd64`. On an arm64 runner, use the
  arm64 binary and its checksum from the cosign release.
