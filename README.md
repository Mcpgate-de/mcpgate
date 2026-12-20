# mcpgate — Privacy-First Self-Hosted MCP Gateway

> Connect Claude, ChatGPT, Codex, Gemini, and any MCP-compatible agent to **50+ enterprise tools** (Jira, GitLab, GitHub, Notion, Confluence, Slack, Google Workspace, Microsoft 365, HubSpot, Pipedrive, Windmill, Google Cloud Logging, Google Ads, Grafana, Sentry, Figma, Miro, …) through a single self-hosted MCP gateway. Built-in **PII pseudonymization** with on-prem rehydration, **two-layer policy hooks** (company + user, YAML, hot-reloaded), and a gateway-served **Context Map** so your agents answer with your company's wiring instead of guessing. Tool payloads pass through and are kept only where a feature needs them (see [Compliance & Safety](#compliance--safety)). BSL 1.1 license ([free in production for up to 5 users](COMMERCIAL.md)).

[Website](https://mcpgate.de) · [Docs](https://mcpgate.de/docs/) · [Demo](https://demo.mcpgate.de) · [Pricing](https://mcpgate.de/pricing/) · [Compare](https://mcpgate.de/compare/) · [Docker Hub](https://hub.docker.com/r/mcpgate/mcpgate)

[![License: BSL 1.1](https://img.shields.io/badge/License-BSL%201.1-blue.svg)](LICENSE) [![Self-hosted](https://img.shields.io/badge/deployment-self--hosted-green.svg)](https://mcpgate.de/docs/quickstart/) [![Docker](https://img.shields.io/badge/docker-mcpgate%2Fmcpgate-2496ED.svg?logo=docker)](https://hub.docker.com/r/mcpgate/mcpgate)

![mcpgate connects AI clients — Claude, Codex, ChatGPT — to your daily work tools (Jira, Confluence, GitHub, M365, Notion, Slack, Grafana, Figma, Google Workspace, GitLab, Sentry, and more) through a single self-hosted MCP gateway.](hero-constellation.jpg)

This repository contains the self-hosting distribution for mcpgate: Docker Compose, configuration templates, hooks, and operations docs. Published container images are released via the CI/CD pipeline connected to this repository.

![One question. Three services. One answer.](demo.gif)

A PM finishes a user interview and asks Claude to consolidate his notes in Notion. (Works the same with ChatGPT, Codex, or any MCP-compatible agent.) After reviewing them, he saves the key takeaways to the insights database and frames an opportunity for the next product meeting. What used to take the rest of the day is done in 15 minutes.

Weeks later, the product team decides to prioritize that opportunity. With the notes, the insights and the designs in context, the AI drafts Jira tickets for the refinement. Hooks handle the boring parts — converting Markdown to Jira's ADF format, enforcing required fields, and blocking accidental overwrites. Design, development, QA — everyone picks up where the last person left off, with full context.

mcpgate connects your tools to your AI — Notion, Jira, GitLab, Figma, HubSpot, Pipedrive, Windmill, and many more. 50+ integrations are built in, and you can add your own through OpenAPI import. Company hooks enforce your policies, while user hooks let individuals fine-tune rules directly from their AI client — hot-reloaded in seconds. mcpgate works as an MCP gateway, but also as a gate: your rules, your data. Eliminate loops between teams, safely manage context across handoffs, and let your team focus on building.

AI transformation is happening. Your tools, your data, and your context need to be connected — mcpgate is how you do it on your terms.

## Quick Start

```bash
docker compose up -d
open http://localhost:8642
```

No `.env` file is needed. The setup wizard walks you through login, branding, team, and connecting services. Secrets are auto-generated on first start.

The port is open only on this machine (`127.0.0.1:8642`). For other users, put a reverse proxy with TLS in front of it and set `BASE_URL` in `.env` (see [self-hosting](https://mcpgate.de/docs/self-hosting/)). Open the ports 80 and 443 of the server for the proxy. It needs them to get the TLS certificate and to serve HTTPS.

After each change in `.env`, run `docker compose up -d`. `docker compose restart` does not read `.env` again.

### The first sign-in

**With your own Google OAuth client** (`GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` in `.env`):

1. In the Google Cloud console, add the authorized redirect URI `<BASE_URL>/auth/callback`.
2. Write the address of the first admin in `ADMIN_USERS`. Use the exact address of the account that you select at the Google sign-in.
3. To admit your colleagues, write your company domain in `COMPANY_DOMAINS`, for example `COMPANY_DOMAINS=example.com`. A public mail domain, such as gmail.com, is not possible there. An admin invites such an address under `/admin/team`.

Without `ADMIN_USERS` and `COMPANY_DOMAINS`, the gateway admits nobody. With your own sign-in client (Google or OIDC), the gateway uses no setup token.

**With the mcpgate login broker** (no own sign-in client): on a new instance without `ADMIN_USERS`, the first Google/Microsoft sign-in asks for a setup token, so that only the operator can become the first admin. At the first start, the gateway writes the token once to the container log:

```bash
docker compose logs mcpgate | grep "setup token"
```

If the line is not in the log (for example, after Docker created the container again), write your address in `ADMIN_USERS` and run `docker compose up -d`. Then the sign-in does not ask for a token.

### The setup wizard on a server without a browser

The port of the gateway is open on the server only (`127.0.0.1:8642`). To open the setup wizard from your computer, make an SSH tunnel to the server:

```bash
ssh -N -L 8642:127.0.0.1:8642 admin@gateway.example.com
```

Replace `admin@gateway.example.com` with your login and your server. The command shows nothing and keeps the tunnel open until you stop it with Ctrl+C. While it runs, open `http://localhost:8642` in the browser on your computer. The tunnel does not open a port on the server.

### Give secrets to the gateway

A client ID, a client secret or an API key gets into the gateway in one of two ways:

- **In the setup wizard.** Open the wizard through the SSH tunnel (see above) or through your HTTPS address. Each service card names the values that it needs. The gateway writes them to `gateway.env` in the `gateway-data` volume.
- **In `.env` on the server.** Connect to the server with SSH. Write the values into the `.env` file next to `docker-compose.yaml`, for example `GOOGLE_CLIENT_ID=...` and `GOOGLE_CLIENT_SECRET=...`. Then run `docker compose up -d`. A value in `.env` wins over a value from the wizard.

Do not paste a secret into a chat with an AI client. The chat sends it to the AI provider.

### Create the Google OAuth app

Google sign-in with your own client and the Google services (Gmail, Calendar, Drive and more) use one OAuth app in your Google Cloud project. Create it in the [Google Cloud console](https://console.cloud.google.com/). The console calls this area **Google Auth Platform** (before: OAuth consent screen).

1. Select a project, or create one.
2. Under **APIs & Services → Library**, enable the APIs that you want to use, for example the Gmail API, the Google Calendar API and the Google Drive API. `config/setup_catalog.yaml` lists them.
3. Open **Google Auth Platform**. Under **Branding**, enter the app name and a support email address.
4. Under **Audience**, select the user type:
   - **Internal**: only the accounts of your Google Workspace (or Cloud Identity) organization can use the app. This type is available only for a project in such an organization.
   - **External**: any Google account can use the app. Select it if a guest or a private Gmail account must connect.
5. If you selected **External**: keep the publishing status **Testing**. Under **Audience → Test users**, add each account that uses the gateway (100 at most).
6. Under **Clients**, click **Create client**. Select the application type **Web application**. Under **Authorized redirect URIs**, add `<BASE_URL>/auth/callback`, for example `https://gateway.example.com/auth/callback`. The sign-in and every Google service use this one URI. Click **Create**.
7. Copy the client ID and the client secret at once. The console shows the full secret one time only. Give them to the gateway as `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` (see [Give secrets to the gateway](#give-secrets-to-the-gateway)).

**Gmail and the 7-day limit.** Google classes most Gmail scopes as restricted, for example `gmail.readonly`, `gmail.modify` and `gmail.compose`. This has these effects:

- **External, status Testing:** Google ends the access of a test user 7 days after the consent, the refresh token included. This applies to every scope other than name, email address and profile, not only to Gmail. After 7 days, the user connects the Google service again.
- **External, status In production:** an app that asks for a restricted scope needs the verification by Google, if no exception of Google applies. An app that gets restricted data through a server, as the gateway does, also needs a security assessment (CASA), and again at least every 12 months.
- **Internal:** the app needs no verification for restricted scopes, because only your organization uses it. An admin of the organization can have to approve the app.

Our recommendation: if all users are in one Google Workspace organization, use **Internal**. For an install that only your own account uses, Google also offers the Personal mode for a new app (see the link below). For a small team with guests or private accounts, use **External** with the status **Testing** and test users, and connect again every 7 days. Google documents this in [Manage app audience](https://support.google.com/cloud/answer/15549945) and in [Restricted scope verification](https://developers.google.com/identity/protocols/oauth2/production-readiness/restricted-scope-verification).

> **New here?** Clone the repo to get the pre-configured `docker-compose.yaml`:
> ```bash
> git clone https://gitlab.com/mcpgate/mcpgate.git && cd mcpgate
> ```
> Or copy the `docker-compose.yaml` from [mcpgate.de/docs/quickstart](https://mcpgate.de/docs/quickstart).

> **Already have an `.env`?** It still works — environment variables take priority over wizard config.

## Connect your AI

After setup, connect your AI client from the dashboard:

### Claude — Company-wide (recommended)

Configure once at [**claude.ai/admin-settings/connectors**](https://claude.ai/admin-settings/connectors):

```
Name: mcpgate
URL:  https://your-gateway-url/mcp
```

### Claude Code

```bash
claude mcp add mcpgate https://your-gateway-url/mcp -s user -t http
```

### ChatGPT

Settings → Apps → Add App → OAuth → enter your MCP URL.

### Codex / Gemini CLI

```bash
codex mcp add mcpgate --url https://your-gateway-url/mcp
gemini mcp add --transport http mcpgate https://your-gateway-url/mcp
```

## Architecture

```mermaid
flowchart TB
    AI["Claude · ChatGPT · Codex · Gemini · Any MCP Agent"]
    
    AI -- "MCP Protocol (tool calls)" --> Auth

    subgraph GW["mcpgate"]
        Auth["Authentication — OAuth / OIDC"]
        Pre["Pre-Hooks — validate · inject · transform"]
        Exec["Action Executor — YAML-defined, per-service"]
        Post["Post-Hooks — instruct · notify"]

        Auth --> Pre --> Exec --> Post
    end

    Post --> Services

    Services["Slack · Jira · Confluence · GitLab · GitHub\nGoogle Workspace · Microsoft 365 · Notion · Figma · HubSpot\nGrafana · Sentry · Metabase · Amplitude · BigQuery · Windmill · Google Cloud Logging\nGoogle Search Console · Sistrix · Google Ads · Pipedrive · …"]
```

**How a request flows:**

1. AI sends a tool call via MCP (e.g. `jira_write_actions` → `create_issue`)
2. mcpgate authenticates the user via OAuth/OIDC
3. **Pre-hooks** run: validate permissions, block destructive actions, transform data (e.g. Markdown → Jira ADF)
4. Action executes against the service API using per-user OAuth tokens
5. **Post-hooks** run: cap response size, add display hints — and optionally **chain follow-up actions** (e.g. post a Slack notification after a Jira issue is created)
6. Result returns to the AI client

## Authentication

| Method | Use case |
|--------|----------|
| **Broker login** | Google/Microsoft sign-in without your own OAuth app (default) |
| **OIDC SSO** | Your own identity provider (Google, Microsoft, Okta, Keycloak, Auth0). New users provisioned automatically &mdash; no separate user table to maintain. |
| **Magic Links** | Email-based login for external collaborators |

SSO and service credentials are configured through the setup wizard or `.env`. See `.env.example` for the full reference.

## Services

Enable a service by entering credentials in the setup wizard or `.env`. Built-in services start hidden: an admin switches each one on under **Admin → Services**. The table below is the **curated** surface — many services also expose a long tail of auto-generated actions that the agent discovers on demand (see [Dynamic discovery](https://mcpgate.de/docs/concepts/dynamic-discovery/)).

### Productivity & Collaboration

| Service | What your agent can do |
|---------|-------------------------|
| **Google Workspace** | Gmail, Calendar, Drive, Docs, Sheets, Slides |
| **Microsoft 365** | Outlook, Teams, OneDrive, SharePoint, Calendar, Excel |
| **Slack** | Search messages, read channels, post messages, manage reminders |
| **Notion** | Pages, databases, blocks, comments, file uploads |
| **Notion MCP** | Notion's hosted MCP server — full-content and Notion AI search |
| **Confluence** | Spaces, pages, comments, CQL search |

### Engineering & Operations

| Service | What your agent can do |
|---------|-------------------------|
| **Jira** | Create/update issues, transitions, worklogs, sprints, comments |
| **GitLab** | Issues, merge requests, pipelines, deployments, CI/CD variables, code search |
| **GitHub** | Issues, pull requests, releases, code search across repositories |
| **Bitbucket** | Repositories, branches, commits, pull requests and pipelines on Bitbucket Cloud |
| **AWS (SES)** | SES delivery, suppression list and message insights, CloudWatch metrics, SNS topics (read-only) |
| **Jenkins** | Builds, pipelines, job triggers, log reading |
| **Sentry** | Error tracking, issue queries, releases, statistics |
| **LambdaTest** | Real-device and browser test runs, session logs, flaky tests and Test Manager — via the hosted LambdaTest (TestMu AI) MCP server |
| **WebDriver (Appium / Selenium)** | Find, type into and tap elements of a running Appium or Selenium session on a device grid or your own hub; a typed placeholder reaches the device as the real value |
| **Grafana** | Dashboards, Loki log search, alert history, metrics |
| **Google Cloud Logging** | Read Cloud Logging entries and Cloud Audit Logs (who did what, when) for the GCP projects your account can access |
| **Google Admin SDK Reports** | Google Workspace audit activities — who created, edited, moved or deleted which file, when (admin-only) |
| **Windmill** | Trigger scripts, flows and endpoints in your Windmill instance — via Windmill's hosted MCP server |
| **Bug & Feature Reports** | Let users file bug reports and feature requests via the agent |
| **AI Models** | Language-model completions for automations — any OpenAI-compatible endpoint, hosted or local |

### Marketing, SEO & Analytics

| Service | What your agent can do |
|---------|-------------------------|
| **Google Search Console** | Search analytics, URL inspection, sitemap list (read-only) |
| **Sistrix** | Visibility Index, keyword rankings, SERP changes, competitor backlinks |
| **BigQuery** | SQL queries against your data warehouse (Adjust, GA exports, business reports) |
| **Google Ads** | Performance reporting, keyword planning, and changes to campaigns, budgets, ad groups, ads and criteria |
| **Apple Ads** | App Store and Apple Maps ad campaigns, ad groups, keywords, creatives and reports |
| **Awin** | Affiliate transactions, publisher and creative performance, commission validation and offers |
| **Google Analytics** | GA4 traffic, engagement and conversion reports, realtime data |
| **Google Tag Manager** | Containers, workspaces, tags, triggers, variables — publishing stays a human step in the GTM UI |
| **Bing Webmaster** | Bing/Copilot search performance, query & page stats, crawl/index data |
| **Amplitude** | Charts, active users, cohorts, experiments, session replays |
| **Metabase** | BI dashboards, native SQL, schema exploration |
| **Metabase MCP** | Metabase's own MCP server — questions, metrics, dashboards and collections |
| **Power BI** | Workspaces, semantic models, DAX queries, refreshes and schedules |
| **Power BI MCP** | Microsoft's Fabric IQ MCP server — find reports and semantic models, query them with DAX (read-only) |

### Sales & CRM

| Service | What your agent can do |
|---------|-------------------------|
| **HubSpot** | Contacts, companies, deals, tickets, engagement activities — via HubSpot's MCP server |
| **Pipedrive** | Deals, persons, organizations, activities, pipelines, leads, notes |
| **Zoho MCP** | Zoho CRM, Desk, Books, Projects and more through your own Zoho MCP server |
| **Shopware MCP** | Products, orders and customers of your Shopware 6 shops, limited by the ACL role of the integration |

### Design & Creative

| Service | What your agent can do |
|---------|-------------------------|
| **Figma** | Files, components, styles, comments, dev resources |
| **Figma MCP** | Figma's hosted MCP server — design-to-code context, design tokens, write-to-canvas |
| **Miro** | Boards, diagrams, docs, comments, widgets (via the official Miro MCP server) |
| **Supernova** | Design tokens, components, documentation |
| **Supernova MCP** | Supernova's hosted MCP server — design tokens, components, documentation and assets |

### Workplace & Content

| Service | What your agent can do |
|---------|-------------------------|
| **WordPress** | Posts, pages, Yoast SEO metadata (multi-instance) |
| **Transifex** | Translation projects, strings, languages, reviews |
| **Transifex MCP** | Transifex's own MCP server — projects, file uploads, tasks, screenshots, language statistics |
| **Storyblok MCP** | Components, schemas, stories and assets through Storyblok's MCP server |
| **Pimcore MCP** | Products, assets and data objects through your Pimcore MCP server |
| **S3 Archive** | Document revisions in an S3 bucket with Object Lock |
| **S3 Storage** | List, read and add files in each person's own S3 bucket |
| **Home Assistant** | Office sensors, heating control |
| **Joan** | Desk & meeting room booking |
| **Apple Business** | Organisation devices, Managed Apple Accounts, Blueprints, device management services |

### App Stores

| Service | What your agent can do |
|---------|-------------------------|
| **AppStore Connect** | App reviews, ratings, versions, builds, TestFlight testers |
| **Google Play** | Android app reviews and replies, ratings, release tracks (read) |
| **Google Play Vitals** | Android crash rate, ANR rate, errors and performance metrics (daily) |
| **Google Play Reports** | Play Console download reports — installs, store performance, acquisitions (CSV) |
| **AppFollow** | Store rankings, keyword research, reviews and ratings across iOS and Android |

Plus self-management tools (gateway config, issue reporting) and OpenAPI import for anything else. See [`docs/services/`](https://mcpgate.de/docs/services/) for the current list.

## Context Map

CI/CD for what your AI knows about your company. A curated Markdown corpus — which systems and repos exist, who owns what, how things connect — served from the gateway to every connected AI client. The gateway syncs and serves it; AI runs on the consumers, not on the map itself.

- **Anchor** — point the gateway at a git repo (audited, diffable, revertable) or paste content inline (zero git). A configurable poll keeps it fresh; an optional webhook with a per-tenant secret triggers immediate reindex. A content-push REST endpoint lets other systems POST entries directly.
- **`company_context_read`** — the MCP tool that serves the map. It appears after an admin switches the Context Map service on, for roles that may use it. BM25 search over the page index; fetch a single page by id. A one-line session-hint nudges the model to consult the map for *where does X live / who owns it / how does it connect* questions instead of guessing.
- **Freshness rides every tool response** — a tiny version-key compare on each tool call; on change, the tag-scoped delta attaches to the tool's response once per session per change. Covers passthrough tools too (Jira, Slack, Notion, GitLab, …), so a working session notices a mid-session map change on its very next call — no client interrupt, no re-send.
- **Gap feed** — `company_context_read` queries that come back empty are logged to a bounded, de-duplicated, PII-scrubbed feed with frequency aggregation. The raw material for proposing new pages; nothing is written automatically.
- **`company_context_write`** — AI agents can correct stale pages directly. Every write (inline edit, content-push REST, `company_context_write`) passes the same gate: leak-scan + size/format validation + attribution. In repo mode the gateway commits and pushes through its own identity; the served copy reindexes immediately.
- **Operator-only by default** — the `company_context_read` / `company_context_write` tools and the freshness beacon are hidden from `external` / `viewer` roles. The admin viewer is XSS-hardened; the gateway adds its own git token only for your configured GitLab host and for GitHub, and refuses a write that would leave the repo checkout.

The whole point: shared organisational knowledge that personal AI memory can't solve, in plain text you own, kept fresh because the gateway notices when it gets used and what it misses.

See [`docs/admin/context-map/`](https://mcpgate.de/docs/admin/context-map/) for the full operator reference.

## Compliance & Safety

Built-in safeguards that don't need configuration:

- **PII Sanitization with Pseudonym Rehydration** — detected emails, phone numbers, IBANs, card numbers and IP addresses in tool results are replaced with stable pseudonyms, then rehydrated when the agent calls a tool. On by default; an admin can set a service to cleartext. Person names in running text need the optional NER container and the option "Baseline + name detection"; without it, the gateway finds only names that have a label or are on your term list. A result above the inline limit (64 KB by default) goes to the user as a download and is not scanned for personal data. The mapping stays on your infrastructure, encrypted at rest, and expires 24 hours after its last update. Preserves write-flows that simple redaction would break.
- **Write-Safety Defaults** — actions with a large reach (deleting a container such as a project or folder, bulk deletes, raw API writes, money, devices, security controls) are refused until the call is confirmed, by default with `confirmed=true`. Deleting a single item is not stopped by this gate; the AI client decides. Large results become a download instead of filling the context.
- **Payloads pass through** — mcpgate keeps the content of a tool call only where a feature needs it, for a limited time or until someone deletes it. Examples: files in transfer and large results (minutes, up to 1 hour for an upload), document reviews (24 hours), and reports or notes that a user files on purpose. It also keeps encrypted OAuth tokens, the encrypted pseudonym mapping (24 hours, Redis) and an audit log of gateway events (SQLite in `/app/data`, user and IP identifiers hashed, 90-day retention). All of it stays on your own infrastructure, except bug reports that you choose to send to mcpgate.
- **Multiple replicas** — can run as several replicas behind your load balancer, if all of them use the same Redis and the same `/app/data` volume. Config changes from the admin pages then reach the other replicas without a restart.

## How mcpgate compares

The MCP-gateway space is crowded. The [`e2b-dev/awesome-mcp-gateways`](https://github.com/e2b-dev/awesome-mcp-gateways) catalog (April 2026) lists **21 open-source** and **23 commercial** entries, and that list isn't exhaustive — it doesn't include all the AI-runtime projects that ship gateway functionality. Most projects overlap on the routing surface; the meaningful differences are in license, deployment story, and what they do beyond routing.

A quick read against three named neighbors (stars and forks: GitHub API, 2026-12-17; feature rows: [our comparison](https://mcpgate.de/compare/), checked against the vendors' docs on 2026-11-15):

| | mcpgate | [Obot](https://github.com/obot-platform/obot) | [Docker MCP Gateway](https://github.com/docker/mcp-gateway) | [IBM ContextForge](https://github.com/IBM/mcp-context-forge) |
|---|---|---|---|---|
| License | BSL 1.1 (free in production ≤5 users; Apache 2.0 four years after each release) | MIT | MIT | Apache-2.0 |
| Stage of life (stars / forks, 2026-12-17) | public since March 2026 | 1,285 / 272 | 1,672 / 312 | 5,022 / 1,052 |
| Self-hosted | ✅ | ✅ | ✅ (Docker CLI plugin) | ✅ |
| **PII pseudonymization with rehydration** | ✅ built-in | ❌ (redaction only, one way) | ❌ (a found secret blocks the call) | ❌ (plugin redacts, hashes or tokenizes; no restore documented) |
| **User-level policy hooks** | ✅ YAML, hot-reloaded | ❌ (operator RBAC) | ❌ (profile allowlists) | RBAC via JWT scopes (operator) |
| Built-in service integrations | 50+ (hand-written native YAML + official-MCP proxies) | curated set | composes from Docker MCP catalog (300+) | federated MCP / A2A / REST / gRPC |
| OAuth / DCR / PKCE / static-bearer / no-auth | unified | OAuth 2.1 | depends per server in catalog | unified, JWT-scoped |
| Kubernetes-native | possible, no official Helm chart | ✅ Helm chart | Docker-only (CE / Desktop) | ✅ + Helm + AWS / Azure / GCP / IBM Cloud / OpenShift |

The ❌ cells above are about what each project *ships out of the box*, not an architectural ceiling — Obot, Docker MCPG, and ContextForge are all open enough that any of those features can be built on top of them with engineering investment. The trade-off is who does the engineering and who carries the maintenance. Each comparison page on the website walks through that trade-off explicitly.

Detailed honest comparisons live on the website:
- [mcpgate vs Obot](https://mcpgate.de/compare/mcpgate-vs-obot/)
- [mcpgate vs Docker MCP Gateway](https://mcpgate.de/compare/mcpgate-vs-docker-mcp-gateway/)
- [mcpgate vs IBM ContextForge](https://mcpgate.de/compare/mcpgate-vs-ibm-context-forge/)
- [mcpgate vs Mintive (was MintMCP)](https://mcpgate.de/compare/mcpgate-vs-mintmcp/)
- [All comparisons](https://mcpgate.de/compare/)

Where another project is the better fit for your team, we say so.

## Hooks

Cross-cutting hooks (loop guard, PII pipeline, secret scan) live in `config/tool_hooks.yaml`. Service-specific hooks live inline in each service's action definitions (`modules/builtin/<service>/actions.yaml` in the image). Hook types:

- **Policy** (validation): destructive action confirmation, API endpoint guards, transition checks
- **Enrichment** (mutation): Markdown → ADF conversion, text normalization, auto-linking, templates
- **Post-processing** (observability): response capping, cross-service automation, auth error handling

Hooks handle deterministic guarantees — format conversion, write-safety, audit, PII handling. For preference- and workflow-shaped instructions (team templates, individual style), the MCP standard's emerging **Skills** mechanism ([SKILL.md format](https://agentskills.io)) is the right place. Hooks enforce; skills personalize.

> The MCP community works on a similar idea under the name **interceptors**. The first proposal ([SEP-1763](https://github.com/modelcontextprotocol/modelcontextprotocol/issues/1763)) is closed; an [experimental extension](https://github.com/modelcontextprotocol/experimental-ext-interceptors) follows SEP-2624. mcpgate hooks do not implement that protocol today.

Hot-reload without restart:

```bash
curl -X POST http://localhost:8642/admin/reload \
  -H "Cookie: mcpgate_session=YOUR_ADMIN_SESSION"
```

See [OPERATIONS.md](OPERATIONS.md) for details.

## Customization

Branding, access control, and hooks are configurable through the setup wizard or config files. White-label the dashboard with your company name, logo, and colors.

### Your own modules

Fork this repository to add your own connectors on top of the prebuilt image. The gateway is not rebuilt.

- **YAML connector:** put the file in `modules/custom/` and mount the directory (see `docker-compose.yaml`). No build.
- **Python module:** a package under `modules/<name>/`, built as one layer on the public image:

```bash
docker compose -f docker-compose.yaml -f docker-compose.modules.yaml up -d --build
```

`modules/example/` is a working example. `ci/` holds CI templates that verify the image signature, test the modules and push the image to your registry. See [MODULES.md](MODULES.md).

## Updates

```bash
git pull && docker compose pull && docker compose up -d
```

If you cloned this repository, `git pull` gets the current `docker-compose.yaml`. If you changed the file, `git pull` stops: merge your change first. If your file still has the fixed Redis password, the update gives Redis a generated password one time. The Redis data stays.

For updates without downtime, see [Updates without downtime (blue/green)](OPERATIONS.md#updates-without-downtime-bluegreen).

## Configuration Reference

For advanced configuration, create a `.env` file from the template:

```bash
cp .env.example .env
```

See `.env.example` for all available options including OIDC, service credentials, AI features, and error reporting.

## Operations

See [OPERATIONS.md](OPERATIONS.md) for health checks, metrics, hot-reload, extensions, and troubleshooting.

## Support

Contact hello@mcpgate.de

## License

Business Source License 1.1. See [LICENSE](LICENSE).

Free in production for up to 5 users, for your own internal business operations or personal use. Development, testing and evaluation are free with any number of users. Production use with more than 5 users, production use of a feature that the [pricing page](https://mcpgate.de/pricing/) lists only for a plan you have not licensed, and offering mcpgate as a hosted service, managed service or commercial product, require a commercial license. Every installation runs every feature, so you can evaluate all of them. Each release converts to Apache 2.0 four years after its publication. See [COMMERCIAL.md](COMMERCIAL.md).
