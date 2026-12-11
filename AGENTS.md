# ahara-tf-patterns

Reusable Terraform modules for the Ahara platform ecosystem.

## Architecture

This repo contains these modules under `modules/`:

- **platform-context** — Data-only module that discovers shared platform resources via tag-based lookups (VPC, ALB, subnets, security groups, Route53) and SSM parameters (Cognito, RDS). Used internally by all other modules and directly by projects needing raw platform references.

- **lambda** — Creates a single standardized Lambda function. Hardcoded: `provided.al2023` runtime, `bootstrap` handler, `x86_64`, 256 MB, VPC in private subnets with platform Lambda SG, CloudWatch log group with 14-day retention. Accepts a bare binary path (zips automatically). Configurable knobs are intentionally narrow: timeout, memory, reserved concurrency, environment variables, optional Lambda layers, optional X-Ray tracing mode, and `vpn_access` for TrueNAS/WireGuard connectivity. Used internally by `alb-api` and directly by projects for non-ALB Lambdas.

- **alb-api** — The primary API module. Takes a `prefix` (project IAM scope), `hostname`, and a map of Lambda functions with their routes. Creates everything: Lambda functions (via `lambda` module), shared IAM role, ALB target groups, listener rules with optional `jwt-validation` (plus required claims through `jwt_claims`, for example the app's `client_id`, or per route through `routes[].jwt_claims`, for example `aud` and `ahara_apps` on an MCP route), optional RFC 9728 protected resource metadata (`protected_resource`), ACM certificate, DNS record. Supports multiple Lambdas per hostname, mixed auth/unauth routes, extra managed role policies, and shared/per-Lambda environment variables.

- **website** — Deploys a site to CloudFront + S3. Takes a `prefix` (project IAM scope), `hostname`, and `site_directory`. Handles an account-scoped `${prefix}-frontend-${account_id}` S3 bucket with public access block, CloudFront OAC, ACM certificate, Route53 A/AAAA records, runtime config injection via `config.js`, MIME type mapping, smart cache control, and CloudFront invalidation on deploy. Optional KMS encryption. When `og_config` is set, deploys the platform OG server Lambda as a second CloudFront origin for dynamic HTML with per-route OpenGraph meta tags.

- **cognito-app** — Registers an app client with the shared Cognito user pool. Auto-selects SPA mode (no secret) or server mode (with secret, OAuth code grant) based on whether `callback_urls` is provided. Publishes client ID to SSM for cross-project discovery.

- **edge** — CloudFront in front of an `alb-api` hostname that accepts Ahara API keys. Runs the ahara-auth key swapper (Lambda@Edge, from SSM `/ahara-auth/edge-swapper/qualified-arn`) on viewer requests and on origin responses. On origin responses it adds `WWW-Authenticate: Bearer resource_metadata="https://<hostname>/.well-known/oauth-protected-resource"` to 401s that lack the header; the product serves that document. The distribution forwards every viewer header including Host with caching off, reuses `alb-api`'s `certificate_arn`, and owns the hostname's A/AAAA records (set `dns_record = false` on `alb-api`). The key itself is checked by `alb-api` key rules (`key_auth` plus a per-route `key_priority`). The deployer needs the `edge` bundle in ahara-infra.

- **pipeline** — Creates client-owned Standard workflows, Scheduler, delivery DLQ/alarm and a shared registry item. Takes native ASL and worker ARNs. Platform-context discovers shared table and alarm identifiers when `pipelines_enabled = true`. Shared status recording lives in ahara-infra; processing lives in client repositories.

`lambda` also accepts a prebuilt ZIP using `package_file`, with `runtime` and
`handler` inputs. Their defaults preserve existing `provided.al2023`/`bootstrap`
binary callers. Native dependency builds belong to the client.

## Resource Discovery

Platform resources are discovered via tags, not SSM where possible:

| Tag | Resource |
|-----|----------|
| `vpc:role = "ahara"` | VPC |
| `lb:role = "ahara"` | ALB |
| `subnet:access = "private"` | Private subnets |
| `sg:role = "lambda"` + `sg:scope = "ahara"` | Shared Lambda SG |
| `sg:role = "vpn-client"` + `sg:scope = "ahara"` | VPN client SG (opt-in) |
| `sg:role` + `sg:scope` (others) | Various security groups |
| Route53 zone by name `ahara.io.` | DNS zone |

SSM supplies Cognito/RDS details, the OG artifact location, and opt-in pipeline table/alarm discovery.

## Module Composition

`alb-api` calls `platform-context` and `lambda` internally. `lambda` calls `platform-context` for VPC/SG. Projects call `alb-api` for HTTP APIs and `lambda` directly for non-HTTP functions, reusing the IAM role from `alb-api` outputs.

## Standards Enforced

Binary callers default to `provided.al2023` and `bootstrap`; prebuilt ZIP callers can specify another managed runtime and handler. All retain `x86_64`, private VPC subnets, the platform Lambda SG and 14-day log retention. Runtime observability uses standard Lambda controls: `tracing_mode = "Active"` enables X-Ray, `layers` accepts collector layers, and environment variables configure OTLP exporters. VPN access is opt-in through `vpn_access = true` and WireGuard ingress rules.

## Naming and IAM

Modules take an explicit `prefix` parameter (not derived from hostname). The prefix MUST match the project's registered prefix in `ahara-control`, since the deployer role's IAM scopes all resources to `{prefix}-*`. The `hostname` parameter is used only for the FQDN (DNS, ACM, CloudFront alias) and never for resource naming.

## Route53 zone resolution

`website` and `alb-api` look up the Route53 zone by taking the last two labels of `hostname`. This works for both apex domains (`ahara.io` → zone `ahara.io`) and subdomains (`api.tastebase.ahara.io` → zone `ahara.io`). For delegated subzones or multi-label TLDs (`.co.uk`, etc.), pass an explicit `zone_name`.

## Multiple hostnames on one website

The `website` module accepts an optional `aliases` list. Each alias is added to the CloudFront distribution, covered by the ACM cert as a SAN, and pointed at the distribution via Route53 A/AAAA records in the appropriate zone. Aliases can span multiple Route53 zones — each hostname's zone is auto-derived independently from its last 2 labels. Existing single-hostname consumers are unaffected (default `aliases = []`, no state churn for the primary hostname's records).
