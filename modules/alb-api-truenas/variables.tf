variable "hostname" {
  description = "Custom domain for the TrueNAS-backed API/app"
  type        = string
}

variable "zone_name" {
  description = "Route53 zone name. Defaults to the last two labels of hostname. Override for delegated subzones or multi-label TLDs."
  type        = string
  default     = null
}

variable "routes" {
  description = "ALB listener routes forwarded to the TrueNAS/reverse-proxy target group"
  type = list(object({
    priority      = number
    paths         = list(string)
    methods       = optional(list(string))
    authenticated = optional(bool, true)
    # Claims this route's Cognito rule requires instead of the module's
    # jwt_claims, e.g. client_id, ahara_apps, and token_use.
    jwt_claims = optional(list(object({
      name   = string
      format = optional(string, "single-string")
      values = list(string)
    })))
  }))
}

variable "target_group_arn" {
  description = "Existing ALB target group ARN for the TrueNAS/reverse-proxy target"
  type        = string
}

variable "alb" {
  description = "ALB context, typically from platform-context.alb or ahara-infra network outputs"
  type = object({
    arn          = optional(string)
    dns_name     = string
    zone_id      = string
    listener_arn = string
  })
}

variable "cognito" {
  description = "Cognito context, required only when one or more routes have authenticated = true"
  type = object({
    issuer = string
    jwks   = string
  })
  default = null
}

variable "jwt_claims" {
  description = "Claims every authenticated route also requires, beyond issuer and expiry. Every pool token passes an issuer-only rule, so set client_id, ahara_apps, and token_use = access to accept only this app's tokens. Up to 10 claims; format is single-string, string-array or space-separated-values."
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
