locals {
  prefix = var.prefix

  # Default zone is the last two labels of the hostname.
  # Override via var.zone_name for delegated subzones or multi-label TLDs.
  hostname_labels = split(".", var.hostname)
  zone_name = coalesce(
    var.zone_name,
    join(".", slice(local.hostname_labels, length(local.hostname_labels) - 2, length(local.hostname_labels)))
  )

  # Flatten routes so we can for_each over them
  routes = merge([
    for fn_key, fn in var.lambdas : {
      for i, route in fn.routes :
      "${fn_key}-${i}" => merge(route, { fn_key = fn_key })
    }
  ]...)
}

data "aws_route53_zone" "this" {
  name         = "${local.zone_name}."
  private_zone = false
}

# --- IAM role (shared across all Lambdas in this module) ---

data "aws_iam_policy_document" "assume" {
  statement {
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
    actions = ["sts:AssumeRole"]
  }
}

resource "aws_iam_role" "lambda" {
  name               = "${local.prefix}-lambda"
  assume_role_policy = data.aws_iam_policy_document.assume.json
}

resource "aws_iam_role_policy_attachment" "basic" {
  role       = aws_iam_role.lambda.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy_attachment" "vpc" {
  role       = aws_iam_role.lambda.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaVPCAccessExecutionRole"
}

resource "aws_iam_role_policy_attachment" "extra" {
  for_each   = toset(var.managed_policy_arns)
  role       = aws_iam_role.lambda.name
  policy_arn = each.value
}

resource "aws_iam_role_policy" "inline" {
  count  = length(var.iam_policy)
  name   = "${local.prefix}-lambda"
  role   = aws_iam_role.lambda.id
  policy = var.iam_policy[0]
}

# --- Lambda functions ---

module "lambda" {
  source   = "../lambda"
  for_each = var.lambdas

  name              = "${local.prefix}-${each.key}"
  binary            = each.value.binary
  package_file      = each.value.package_file
  runtime           = each.value.runtime
  handler           = each.value.handler
  timeout           = each.value.timeout
  memory_size       = each.value.memory_size
  ephemeral_storage = each.value.ephemeral_storage
  role_arn          = aws_iam_role.lambda.arn
  environment       = merge(var.environment, each.value.environment)
  vpc               = var.vpc
  layers            = each.value.layers

  reserved_concurrent_executions = each.value.reserved_concurrent_executions
  tracing_mode                   = each.value.tracing_mode
}

# --- ALB target groups ---

resource "aws_lb_target_group" "this" {
  for_each    = var.lambdas
  name        = "${local.prefix}-${each.key}-tg"
  target_type = "lambda"
}

resource "aws_lambda_permission" "alb" {
  for_each      = var.lambdas
  statement_id  = "AllowALBInvoke"
  action        = "lambda:InvokeFunction"
  function_name = module.lambda[each.key].function_name
  principal     = "elasticloadbalancing.amazonaws.com"
  source_arn    = aws_lb_target_group.this[each.key].arn
}

resource "aws_lb_target_group_attachment" "this" {
  for_each         = var.lambdas
  target_group_arn = aws_lb_target_group.this[each.key].arn
  target_id        = module.lambda[each.key].function_arn
  depends_on       = [aws_lambda_permission.alb]
}

# --- ALB listener rules ---

resource "aws_lb_listener_rule" "this" {
  for_each     = local.routes
  listener_arn = var.alb.listener_arn
  priority     = each.value.priority

  condition {
    host_header {
      values = [var.hostname]
    }
  }

  condition {
    path_pattern {
      values = each.value.paths
    }
  }

  dynamic "condition" {
    for_each = each.value.methods != null ? [1] : []
    content {
      http_request_method {
        values = each.value.methods
      }
    }
  }

  dynamic "action" {
    for_each = each.value.authenticated ? [1] : []
    content {
      type = "jwt-validation"

      jwt_validation {
        issuer        = var.cognito.issuer
        jwks_endpoint = var.cognito.jwks

        dynamic "additional_claim" {
          for_each = each.value.jwt_claims != null ? each.value.jwt_claims : var.jwt_claims
          content {
            name   = additional_claim.value.name
            format = additional_claim.value.format
            values = additional_claim.value.values
          }
        }
      }
    }
  }

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.this[each.value.fn_key].arn
  }
}

# --- Protected resource metadata (RFC 9728) ---

resource "aws_lb_listener_rule" "protected_resource" {
  count        = var.protected_resource == null ? 0 : 1
  listener_arn = var.alb.listener_arn
  priority     = var.protected_resource.priority

  condition {
    host_header {
      values = [var.hostname]
    }
  }

  condition {
    path_pattern {
      values = var.protected_resource.paths
    }
  }

  action {
    type = "fixed-response"

    fixed_response {
      content_type = "application/json"
      status_code  = "200"
      message_body = jsonencode({
        resource                 = coalesce(var.protected_resource.resource, "https://${var.hostname}")
        authorization_servers    = [coalesce(var.protected_resource.authorization_server, var.cognito.issuer)]
        bearer_methods_supported = ["header"]
        scopes_supported         = var.protected_resource.scopes
      })
    }
  }
}

# --- Ahara API key rules ---
# The edge key swapper exchanges an API key for a JWT from the key issuer and
# marks the request with X-Ahara-Auth: key, after stripping any client copy.
# This rule sits ahead of the route's Cognito rule and checks that issuer and
# the product audience. A key-issuer JWT without the marker falls through to
# the Cognito rule and fails its issuer check.

locals {
  key_routes = var.key_auth == null ? {} : {
    for name, route in local.routes : name => route
    if route.authenticated && route.key_priority != null
  }
}

resource "aws_lb_listener_rule" "key" {
  for_each     = local.key_routes
  listener_arn = var.alb.listener_arn
  priority     = each.value.key_priority

  condition {
    host_header {
      values = [var.hostname]
    }
  }

  condition {
    path_pattern {
      values = each.value.paths
    }
  }

  condition {
    http_header {
      http_header_name = "X-Ahara-Auth"
      values           = ["key"]
    }
  }

  dynamic "condition" {
    for_each = each.value.methods != null ? [1] : []
    content {
      http_request_method {
        values = each.value.methods
      }
    }
  }

  action {
    type = "jwt-validation"

    jwt_validation {
      issuer        = var.key_auth.issuer
      jwks_endpoint = var.key_auth.jwks

      additional_claim {
        name   = "aud"
        format = "single-string"
        values = [var.key_auth.audience]
      }

      additional_claim {
        name   = "token_use"
        format = "single-string"
        values = ["access"]
      }
    }
  }

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.this[each.value.fn_key].arn
  }
}

# --- TLS certificate ---

resource "aws_acm_certificate" "this" {
  domain_name       = var.hostname
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "cert_validation" {
  for_each = {
    for dvo in aws_acm_certificate.this.domain_validation_options :
    dvo.domain_name => {
      name  = dvo.resource_record_name
      type  = dvo.resource_record_type
      value = dvo.resource_record_value
    }
  }

  zone_id         = data.aws_route53_zone.this.zone_id
  name            = each.value.name
  type            = each.value.type
  ttl             = 60
  records         = [each.value.value]
  allow_overwrite = true
}

resource "aws_acm_certificate_validation" "this" {
  certificate_arn         = aws_acm_certificate.this.arn
  validation_record_fqdns = [for r in aws_route53_record.cert_validation : r.fqdn]
}

resource "aws_lb_listener_certificate" "this" {
  listener_arn    = var.alb.listener_arn
  certificate_arn = aws_acm_certificate_validation.this.certificate_arn
}

# --- DNS ---

# Existing callers keep their record in place under its counted address.
moved {
  from = aws_route53_record.this
  to   = aws_route53_record.this[0]
}

resource "aws_route53_record" "this" {
  count   = var.dns_record ? 1 : 0
  zone_id = data.aws_route53_zone.this.zone_id
  name    = var.hostname
  type    = "A"

  alias {
    name                   = var.alb.dns_name
    zone_id                = var.alb.zone_id
    evaluate_target_health = true
  }
}
