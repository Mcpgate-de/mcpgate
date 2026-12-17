# Operations Guide

Day-2 operations for your mcpgate deployment.

## Endpoints

| Endpoint | Method | Auth | Purpose |
|----------|--------|------|---------|
| `/health` | GET | None | Health check (Redis status, version) |
| `/metrics` | GET | None, or `METRICS_BEARER_TOKEN` | Prometheus metrics. Off by default, see [Prometheus Metrics](#prometheus-metrics) |
| `/connections` | GET | Session | User dashboard (service connections) |
| `/admin/reload` | POST | Admin | Hot-reload all config files |
| `/admin/services` | GET | Admin | Services and imported extensions |
| `/admin/import/openapi` | GET | Admin | Import from an OpenAPI spec |

## Health Check

```bash
curl http://localhost:8642/health
```

```json
{
  "status": "healthy",
  "version": "<image version>",
  "components": {
    "redis": {"status": "up", "latency_ms": 1.0},
    "pii_config": {"status": "ok"},
    "tool_gate": {"status": "ok"}
  }
}
```

- `healthy` — all components up
- `degraded` — a component has a problem, for example Redis. HTTP 200, so the container is not restarted. While Redis is down, the gateway cannot check sessions or MCP tokens: sign-in, admin pages and tool calls fail until Redis answers again
- `starting` — HTTP 503 for a short time while a new process starts

Use in Docker Compose healthcheck (already configured in `docker-compose.yaml`):
```yaml
healthcheck:
  test: ["CMD", "curl", "-sf", "http://localhost:3001/health"]
  interval: 10s
  timeout: 5s
  retries: 3
```

## Prometheus Metrics

By default `/metrics` is not served: the app port answers 404, so a reverse proxy cannot publish the page by accident. To switch it on, set a separate port in `.env` and restart the container with `docker compose up -d`:

```bash
METRICS_PORT=9464
# Optional: the scraper must send "Authorization: Bearer <token>"
# METRICS_BEARER_TOKEN=
```

Do not publish that port in `docker-compose.yaml`; scrape it over the container network. To test it (add the `Authorization` header if you set a token):

```bash
docker compose exec mcpgate curl -s http://localhost:9464/metrics
```

`METRICS_ON_APP_PORT=true` serves the page on the app port instead. Use it only behind a proxy that blocks `/metrics`, or with `METRICS_BEARER_TOKEN`. `METRICS_PORT` wins when both are set.

Main metrics (the page lists all of them). The prefix is `mcpgate` unless you set `METRICS_PREFIX` or `SERVICE_NAME`:

| Metric | Type | Labels | Description |
|--------|------|--------|-------------|
| `mcpgate_http_requests_total` | Counter | method, endpoint, status_code | Total HTTP requests |
| `mcpgate_http_request_duration_seconds` | Histogram | method, endpoint | Request latency |
| `mcpgate_mcp_connections_active` | Gauge | — | Active MCP connections |
| `mcpgate_mcp_requests_total` | Counter | tool_name, status, action, client_type | MCP tool calls |
| `mcpgate_mcp_request_duration_seconds` | Histogram | tool_name, action | MCP tool call latency |
| `mcpgate_oauth_requests_total` | Counter | provider, status | OAuth requests |
| `mcpgate_connector_requests_total` | Counter | connector_type, status | Requests to connected services |

### Grafana Dashboard

Add your gateway as a Prometheus scrape target. Prometheus must be on the same container network:

```yaml
# prometheus.yml
scrape_configs:
  - job_name: 'mcpgate'
    static_configs:
      - targets: ['mcpgate:9464']  # METRICS_PORT
    metrics_path: /metrics
    scrape_interval: 15s
```

## Config Hot-Reload

The image ships its config files under `/app/config`. To customize one, mount your copy over it in `docker-compose.yaml`:

```yaml
    volumes:
      - gateway-data:/app/data
      - ./config/tool_hooks.yaml:/app/config/tool_hooks.yaml:ro
      - ./config/access_control.yaml:/app/config/access_control.yaml:ro
```

A mounted file replaces the file in the image, also after an update. `tool_hooks.yaml` binds built-in protections such as the PII scrub, so an old copy switches off the hooks that a newer image adds. Start from the file of your running image, and compare again after each update:

```bash
docker compose cp mcpgate:/app/config/tool_hooks.yaml config/tool_hooks.yaml
```

If you mount `access_control.yaml`, the admin team page cannot save sign-in domains; edit your copy instead. Reload without restart:

```bash
# Reload ALL configs (extensions, hooks, access control, etc.)
curl -X POST http://localhost:8642/admin/reload \
  -H "Cookie: mcpgate_session=YOUR_SESSION"
```

```json
{
  "success": true,
  "message": "Config reloaded in 831.8ms",
  "duration_ms": 831.8,
  "reloaded": {
    "extensions": {"status": "ok", "services": ["..."], "total_actions": 1234},
    "tool_hooks": {"status": "ok"},
    "access_control": {"status": "ok", "domains": 2, "guests": 0},
    "api_versions": {"status": "ok"},
    "unsupported_services": {"status": "ok"}
  },
  "errors": []
}
```

What gets reloaded:
- `modules/builtin/<service>/actions.yaml` — YAML action definitions and their service hooks
- Imported extensions in `/app/data/extensions` (or `EXTENSIONS_DATA_DIR`)
- `config/tool_hooks.yaml` — cross-cutting pre/post hook pipeline
- `config/access_control.yaml` — domains, guests, roles
- `config/api_versions.yaml` — API versions

### CI/CD Integration

`/admin/reload` accepts only the session cookie of a signed-in admin. It accepts no bearer token, and a request with an `Authorization` header is refused. Changes to `tool_hooks.yaml` and `access_control.yaml` are picked up without a reload call (the gateway checks the modification time). For other files, restart the container or call the endpoint with an admin session:

```bash
curl -X POST https://your-gateway/admin/reload \
  -H "Cookie: mcpgate_session=$ADMIN_SESSION"
```

For blue/green deployments, call both containers:

```bash
for host in blue:3001 green:3001; do
  curl -s -X POST "http://$host/admin/reload" \
    -H "Cookie: mcpgate_session=$ADMIN_SESSION"
done
```

## Extension Management

### Import from OpenAPI

The admin dashboard can import service definitions from an OpenAPI 3.x or Swagger 2.0 spec:

1. Go to `/admin/import/openapi`
2. Enter the OpenAPI spec URL
3. Select actions to import
4. Click "Import" — saved to disk + hot-reloaded

### Disable / Enable / Delete

```bash
# Disable an imported extension (prefix with _)
curl -X POST http://localhost:8642/admin/extensions/api/disable-file \
  -H "Cookie: mcpgate_session=YOUR_SESSION" \
  -H "Content-Type: application/json" \
  -d '{"filename": "statuspage_imported.yaml"}'

# Re-enable it
curl -X POST http://localhost:8642/admin/extensions/api/enable-file \
  -H "Cookie: mcpgate_session=YOUR_SESSION" \
  -H "Content-Type: application/json" \
  -d '{"filename": "_statuspage_imported.yaml"}'

# Permanently delete (imported files only)
curl -X POST http://localhost:8642/admin/extensions/api/delete-file \
  -H "Cookie: mcpgate_session=YOUR_SESSION" \
  -H "Content-Type: application/json" \
  -d '{"filename": "statuspage_imported.yaml"}'
```

## Logging

The gateway outputs structured JSON logs to stdout:

```json
{"timestamp": "2026-03-27 08:00:00,123", "logger": "src.mcp.tool_executor", "level": "INFO", "message": "MCP tool call: jira_write_actions.create_issue"}
```

### Log Levels

Set via `LOG_LEVEL` environment variable:

| Level | What you see |
|-------|-------------|
| `ERROR` | Only errors |
| `WARNING` | Errors + warnings |
| `INFO` | Normal operations (default) |
| `DEBUG` | Everything (verbose, for troubleshooting) |

To change the level without a restart, use **Admin → Logging** (`/admin/logging`). If `LOG_LEVEL` is set in `.env`, that value wins and the admin page cannot save another one: change it in `.env` and run `docker compose up -d`, which recreates the container.

### Structured Fields

Every log entry contains:
- `timestamp` — `YYYY-MM-DD HH:MM:SS,mmm` in Europe/Berlin time, without a UTC offset
- `logger` — Source module
- `level` — ERROR/WARNING/INFO/DEBUG
- `message` — Human-readable description
- `taskName` — Async task context (for tracing)

## Persistence

| Data | Storage | Survives restart? |
|------|---------|------------------|
| User sessions | Redis | Yes (until TTL expires) |
| OAuth tokens | Redis (encrypted) | Yes |
| Generated secrets, wizard config | `gateway-data` volume (`/app/data/gateway.env`) | Yes |
| Audit log (90-day retention) | `gateway-data` volume (`/app/data/audit.db`, SQLite) | Yes |
| Imported extensions | `gateway-data` volume (`/app/data/extensions`, or `EXTENSIONS_DATA_DIR`) | Yes |
| Config files | Baked into the image (`/app/config`), or your own mounted copies | Yes |
| Prometheus metrics | In-memory | No (reset on restart) |
| Logs | stdout | Depends on Docker log driver |

### Backup

What to back up:
1. The `gateway-data` volume — generated secrets (including `ENCRYPTION_KEY`), wizard config, audit log, imported extensions
2. `.env` and any config files you mount — if you use them
3. Redis data — sessions and encrypted OAuth tokens

Without the `ENCRYPTION_KEY` from the `gateway-data` volume (or `.env`), the stored OAuth tokens cannot be decrypted and users must reconnect their services.

```bash
# Backup the gateway-data volume (mounted at /app/data in the mcpgate container)
docker run --rm --volumes-from "$(docker compose ps -q mcpgate)" -v "$PWD":/backup alpine \
  tar czf /backup/gateway-data-$(date +%Y%m%d).tar.gz -C /app/data .

# Backup .env and mounted config files, if you use them
tar czf config-backup-$(date +%Y%m%d).tar.gz .env config/

# Backup Redis (RDB snapshot and AOF files; Redis requires the password).
# If .env sets REDIS_PASSWORD, set the same value in this shell first: the shell does not read .env.
docker compose exec redis redis-cli -a "${REDIS_PASSWORD:-mcpgate-default-pw}" BGSAVE
docker run --rm --volumes-from "$(docker compose ps -q redis)" -v "$PWD":/backup alpine \
  tar czf /backup/redis-data-$(date +%Y%m%d).tar.gz -C /data .
```

## Updates

```bash
docker compose pull
docker compose up -d
```

Check `/health` for the running version. If you mount your own config files, compare them with the files of the new image: an old copy still loads, but it lacks the hooks and rules that the new version adds.

## Troubleshooting

### Gateway won't start

```bash
docker compose logs mcpgate | head -50
```

Common issues:
- `Invalid ENCRYPTION_KEY` — the key must be base64 of 32 bytes. Generate one with: `python3 -c "import base64,secrets; print(base64.b64encode(secrets.token_bytes(32)).decode())"`
- Redis connection failed — check `REDIS_URL` and that Redis container is running

### Service shows "Not Connected"

1. Check that the service credentials are set in the setup wizard or in `.env`
2. Go to `/connections` and click "Connect"
3. Complete the OAuth flow in the popup

### Config changes not applied

```bash
curl -X POST http://localhost:8642/admin/reload \
  -H "Cookie: mcpgate_session=YOUR_SESSION"
```

If still not working, check file permissions on the volume mount.
