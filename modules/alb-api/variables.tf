variable "prefix" {
  description = "Project resource prefix (must match the deployer IAM scope, e.g. 'tastebase')"
  type        = string
}

variable "hostname" {
  description = "Custom domain for the API (e.g. api.tastebase.ahara.io)"
  type        = string
}

variable "zone_name" {
  description = "Route53 zone name. Defaults to the last two labels of hostname. Override for delegated subzones or multi-label TLDs."
  type        = string
  default     = null
}

variable "lambdas" {
  description = "Map of Lambda function name suffix → configuration"
  type = map(object({
    binary            = optional(string)
    package_file      = optional(string)
    runtime           = optional(string, "provided.al2023")
    handler           = optional(string, "bootstrap")
    timeout           = optional(number, 30)
    memory_size       = optional(number, 256)
    ephemeral_storage = optional(number, 512)
    routes = list(object({
      priority      = number
      paths         = list(string)
      methods       = optional(list(string))
      authenticated = optional(bool, true)
      # Listener priority of this route's API key rule; needs key_auth and
      # must be lower (earlier) than priority.
      key_priority = optional(number)
      # Claims this route's Cognito rule requires instead of the module's
      # jwt_claims, e.g. aud and ahara_apps on an MCP route whose tokens come
      # from chat agents, while web routes check the SPA client_id.
      jwt_claims = optional(list(object({
        name   = string
        format = optional(string, "single-string")
        values = list(string)
      })))
    }))
    environment                    = optional(map(string), {})
    reserved_concurrent_executions = optional(number)
    layers                         = optional(list(string), [])
    tracing_mode                   = optional(string)
  }))
}

variable "environment" {
  description = "Environment variables shared across all Lambdas"
  type        = map(string)
  default     = {}
}

variable "iam_policy" {
  description = "Optional inline IAM policy JSON for additional permissions beyond basic execution and VPC access. Wrap a single policy in a list: [jsonencode(...)] or [data.x.json]. Empty list = no inline policy."
  type        = list(string)
  default     = []
}

variable "managed_policy_arns" {
  description = "Optional extra managed IAM policy ARNs for the shared Lambda role, for example AWS observability policies."
  type        = list(string)
  default     = []
}

variable "vpc" {
  description = "VPC context, typically from platform-context.vpc. Forwarded to the internal lambda module."
  type = object({
    private_subnet_ids = list(string)
    lambda_sg_id       = string
    vpn_client_sg_id   = string
  })
}

variable "alb" {
  description = "ALB context, typically from platform-context.alb. Used to attach listener rules and DNS alias records. arn is optional (unused by this module, retained for consistency with platform-context's grouped output)."
  type = object({
    arn          = optional(string)
    dns_name     = string
    zone_id      = string
    listener_arn = string
  })
}

variable "protected_resource" {
  description = "Serve RFC 9728 protected resource metadata at /.well-known/oauth-protected-resource (and /.well-known/oauth-protected-resource/mcp by default). MCP clients read it after a 401 to find where to sign in. Defaults to resource = https://<hostname> and authorization_server = var.cognito.issuer; set resource to the full MCP URL and authorization_server to SSM /ahara-auth/agent-issuer for CIMD clients."
  type = object({
    priority             = number
    scopes               = optional(list(string), ["openid", "profile", "email"])
    resource             = optional(string)
    authorization_server = optional(string)
    paths                = optional(list(string), ["/.well-known/oauth-protected-resource", "/.well-known/oauth-protected-resource/mcp"])
  })
  default = null
}

variable "key_auth" {
  description = "Accept Ahara API keys on authenticated routes that set key_priority. issuer and jwks come from SSM /ahara-auth/key-issuer and /ahara-auth/key-jwks; audience is this product's base URL as registered in the ahara-auth app registry (https://<hostname>). Requests reach the key rule only through the edge module, which swaps the key for a JWT."
  type = object({
    issuer   = string
    jwks     = string
    audience = string
  })
  default = null
}

variable "dns_record" {
  description = "Create the hostname's A record pointing at the ALB. Set false when the edge module fronts the hostname with CloudFront and owns the record."
  type        = bool
  default     = true
}

variable "jwt_claims" {
  description = "Claims every authenticated route also requires, beyond issuer and expiry. Every pool token passes an issuer-only rule, so set client_id (and token_use = access) to accept only this app's tokens. Up to 10 claims; format is single-string, string-array or space-separated-values."
  type = list(object({
    name   = string
    format = optional(string, "single-string")
    values = list(string)
  }))
  default = []

  validation {
    condition     = length(var.jwt_claims) <= 10
    error_message = "The ALB checks at most 10 additional claims."
  }
}

variable "cognito" {
  description = "Cognito context, required only when one or more routes have authenticated = true. Typically from platform-context.cognito."
  type = object({
    issuer = string
    jwks   = string
  })
  default = null
}
