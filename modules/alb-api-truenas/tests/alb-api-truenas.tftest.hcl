mock_provider "aws" {
  mock_data "aws_route53_zone" {
    defaults = { zone_id = "Z123" }
  }
  override_during = plan
  mock_resource "aws_acm_certificate" {
    defaults = {
      arn = "arn:aws:acm:us-east-1:123456789012:certificate/test"
      domain_validation_options = [{
        domain_name           = "api.example.ahara.io"
        resource_record_name  = "_x.api.example.ahara.io."
        resource_record_type  = "CNAME"
        resource_record_value = "_y.acm-validations.aws."
      }]
    }
  }
  mock_resource "aws_acm_certificate_validation" {
    defaults = { certificate_arn = "arn:aws:acm:us-east-1:123456789012:certificate/test" }
  }
}

variables {
  hostname         = "api.example.ahara.io"
  target_group_arn = "arn:aws:elasticloadbalancing:us-east-1:123456789012:targetgroup/ahara-proxy-tg/1234"
  alb              = { dns_name = "alb.example.com", zone_id = "ZALB", listener_arn = "arn:aws:elasticloadbalancing:us-east-1:123456789012:listener/app/x/y/z" }
  cognito          = { issuer = "https://cognito-idp.us-east-1.amazonaws.com/pool", jwks = "https://cognito-idp.us-east-1.amazonaws.com/pool/.well-known/jwks.json" }
  routes = [
    { priority = 171, paths = ["/api/*"], methods = ["OPTIONS"], authenticated = false },
    { priority = 172, paths = ["/api/*"], authenticated = true },
  ]
}

run "defaults_keep_existing_behavior" {
  command = plan

  assert {
    condition     = length(aws_lb_listener_rule.this["1"].action[0].jwt_validation[0].additional_claim) == 0
    error_message = "Without jwt_claims, the Cognito rule checks only the issuer, as before."
  }
}

run "module_level_jwt_claims" {
  command = plan

  variables {
    jwt_claims = [
      { name = "client_id", values = ["web-client"] },
      { name = "ahara_apps", format = "string-array", values = ["airwave"] },
      { name = "token_use", values = ["access"] },
    ]
  }

  assert {
    condition = toset([
      for c in aws_lb_listener_rule.this["1"].action[0].jwt_validation[0].additional_claim :
      "${c.name}:${c.format}:${join(",", sort(tolist(c.values)))}"
      ]) == toset([
      "client_id:single-string:web-client",
      "ahara_apps:string-array:airwave",
      "token_use:single-string:access",
    ])
    error_message = "Module-level jwt_claims must reach authenticated listener rules."
  }
}

run "route_level_jwt_claims_override_module_claims" {
  command = plan

  variables {
    jwt_claims = [{ name = "client_id", values = ["web-client"] }]
    routes = [
      { priority = 171, paths = ["/api/*"], authenticated = true },
      {
        priority      = 172
        paths         = ["/admin/*"]
        authenticated = true
        jwt_claims = [
          { name = "client_id", values = ["web-client"] },
          { name = "ahara_apps", format = "string-array", values = ["airwave"] },
          { name = "token_use", values = ["access"] },
        ]
      },
    ]
  }

  assert {
    condition     = one(aws_lb_listener_rule.this["0"].action[0].jwt_validation[0].additional_claim).name == "client_id"
    error_message = "Routes without their own jwt_claims inherit module-level jwt_claims."
  }

  assert {
    condition = toset([
      for c in aws_lb_listener_rule.this["1"].action[0].jwt_validation[0].additional_claim : "${c.name}:${c.format}"
    ]) == toset(["client_id:single-string", "ahara_apps:string-array", "token_use:single-string"])
    error_message = "A route's own jwt_claims replace the module-level jwt_claims."
  }
}
