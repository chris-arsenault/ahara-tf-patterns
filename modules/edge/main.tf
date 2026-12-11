# CloudFront in front of an alb-api hostname, running the ahara-auth key
# swapper on every viewer request and on origin responses, where it adds the
# protected resource metadata challenge to 401s. Requests and responses pass through
# uncached with all viewer headers, including Host, so the ALB rules and the
# product see the same request as without the distribution. The ALB stays the
# only token checker.

locals {
  # AWS managed policies.
  caching_disabled_policy_id = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad"
  all_viewer_policy_id       = "216adef6-5c7f-47e4-b989-5492eafa07d3"

  hostname_labels = split(".", var.hostname)
  zone_name = coalesce(
    var.zone_name,
    join(".", slice(local.hostname_labels, length(local.hostname_labels) - 2, length(local.hostname_labels)))
  )
}

data "aws_route53_zone" "this" {
  name         = "${local.zone_name}."
  private_zone = false
}

data "aws_ssm_parameter" "swapper" {
  count = var.swapper == null ? 1 : 0
  name  = "/ahara-auth/edge-swapper/qualified-arn"
}

locals {
  swapper_arn = var.swapper == null ? nonsensitive(data.aws_ssm_parameter.swapper[0].value) : var.swapper.qualified_arn
}

resource "aws_cloudfront_distribution" "this" {
  enabled         = true
  comment         = "${var.hostname} with Ahara API key swapping"
  aliases         = [var.hostname]
  http_version    = "http2and3"
  is_ipv6_enabled = true
  price_class     = var.price_class

  origin {
    origin_id   = "alb"
    domain_name = var.alb.dns_name

    custom_origin_config {
      http_port                = 80
      https_port               = 443
      origin_protocol_policy   = "https-only"
      origin_ssl_protocols     = ["TLSv1.2"]
      origin_read_timeout      = var.origin_read_timeout
      origin_keepalive_timeout = 60
    }
  }

  default_cache_behavior {
    target_origin_id         = "alb"
    viewer_protocol_policy   = "redirect-to-https"
    allowed_methods          = ["DELETE", "GET", "HEAD", "OPTIONS", "PATCH", "POST", "PUT"]
    cached_methods           = ["GET", "HEAD"]
    cache_policy_id          = local.caching_disabled_policy_id
    origin_request_policy_id = local.all_viewer_policy_id
    compress                 = false

    lambda_function_association {
      event_type   = "viewer-request"
      lambda_arn   = local.swapper_arn
      include_body = false
    }

    # Adds the RFC 9728 WWW-Authenticate challenge to the ALB's bare 401.
    # Viewer-response functions do not run for origin statuses of 400 and
    # above; origin-response functions run for every origin response.
    lambda_function_association {
      event_type   = "origin-response"
      lambda_arn   = local.swapper_arn
      include_body = false
    }
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    acm_certificate_arn      = var.certificate_arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }
}

resource "aws_route53_record" "this" {
  for_each = toset(["A", "AAAA"])
  zone_id  = data.aws_route53_zone.this.zone_id
  name     = var.hostname
  type     = each.value

  alias {
    name                   = aws_cloudfront_distribution.this.domain_name
    zone_id                = aws_cloudfront_distribution.this.hosted_zone_id
    evaluate_target_health = false
  }
}
