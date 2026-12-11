mock_provider "aws" {
  mock_data "aws_route53_zone" {
    defaults = { zone_id = "Z123" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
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

mock_provider "archive" {
  mock_data "archive_file" {
    defaults = { output_path = "bootstrap.zip", output_base64sha256 = "synthetic" }
  }
}

variables {
  prefix   = "example"
  hostname = "api.example.ahara.io"
  vpc      = { private_subnet_ids = ["subnet-test"], lambda_sg_id = "sg-test", vpn_client_sg_id = "sg-vpn" }
  alb      = { dns_name = "alb.example.com", zone_id = "ZALB", listener_arn = "arn:aws:elasticloadbalancing:us-east-1:123456789012:listener/app/x/y/z" }
  cognito  = { issuer = "https://cognito-idp.us-east-1.amazonaws.com/pool", jwks = "https://cognito-idp.us-east-1.amazonaws.com/pool/.well-known/jwks.json" }
  lambdas = {
    api = {
      binary = "tests/bootstrap"
      routes = [
        { priority = 101, paths = ["/health"], authenticated = false, key_priority = 90 },
        { priority = 102, paths = ["/*"], key_priority = 91 },
      ]
    }
  }
}

run "defaults_keep_existing_behavior" {
  command = plan

  assert {
    condition     = length(aws_route53_record.this) == 1 && length(aws_lb_listener_rule.key) == 0
    error_message = "Without key_auth, the module keeps its DNS record and adds no key rules."
  }

  assert {
    condition     = length(aws_lb_listener_rule.this["api-1"].action[0].jwt_validation[0].additional_claim) == 0
    error_message = "Without jwt_claims, the Cognito rule checks only the issuer, as before."
  }
}

run "app_claims_and_key_rules" {
  command = plan

  variables {
    jwt_claims = [{ name = "client_id", values = ["web-client"] }]
    key_auth   = { issuer = "https://api.account.ahara.io", jwks = "https://api.account.ahara.io/.well-known/jwks.json", audience = "https://api.example.ahara.io" }
    dns_record = false
  }

  assert {
    condition     = one(aws_lb_listener_rule.this["api-1"].action[0].jwt_validation[0].additional_claim).values == toset(["web-client"])
    error_message = "jwt_claims must reach the Cognito rule."
  }

  assert {
    condition     = keys(aws_lb_listener_rule.key) == ["api-1"]
    error_message = "Only authenticated routes with key_priority get a key rule."
  }

  assert {
    condition     = aws_lb_listener_rule.key["api-1"].priority == 91 && aws_lb_listener_rule.key["api-1"].action[0].jwt_validation[0].issuer == "https://api.account.ahara.io"
    error_message = "The key rule must use its own priority and the key issuer."
  }

  assert {
    condition = anytrue([
      for c in aws_lb_listener_rule.key["api-1"].condition :
      length(c.http_header) == 1 && one(c.http_header).http_header_name == "X-Ahara-Auth" && one(c.http_header).values == toset(["key"])
    ])
    error_message = "The key rule must match only requests the edge swapper marked."
  }

  assert {
    condition = anytrue([
      for claim in aws_lb_listener_rule.key["api-1"].action[0].jwt_validation[0].additional_claim :
      claim.name == "aud" && claim.values == toset(["https://api.example.ahara.io"])
    ])
    error_message = "The key rule must check the product audience."
  }

  assert {
    condition     = length(aws_route53_record.this) == 0
    error_message = "dns_record = false leaves the hostname record to the edge module."
  }
}

run "agent_route_claims_and_protected_resource" {
  command = plan

  variables {
    jwt_claims = [{ name = "client_id", values = ["web-client"] }]
    lambdas = {
      api = {
        binary = "tests/bootstrap"
        routes = [
          { priority = 101, paths = ["/api/*"] },
          {
            priority = 102
            paths    = ["/mcp"]
            jwt_claims = [
              { name = "aud", values = ["https://api.example.ahara.io"] },
              { name = "ahara_apps", format = "string-array", values = ["example"] },
            ]
          },
        ]
      }
    }
    protected_resource = { priority = 100 }
  }

  assert {
    condition     = one(aws_lb_listener_rule.this["api-0"].action[0].jwt_validation[0].additional_claim).name == "client_id"
    error_message = "Routes without their own claims use the module's jwt_claims."
  }

  assert {
    condition = toset([
      for c in aws_lb_listener_rule.this["api-1"].action[0].jwt_validation[0].additional_claim : "${c.name}:${c.format}"
    ]) == toset(["aud:single-string", "ahara_apps:string-array"])
    error_message = "A route's own jwt_claims replace the module's."
  }

  assert {
    condition = jsondecode(aws_lb_listener_rule.protected_resource[0].action[0].fixed_response[0].message_body) == {
      resource                 = "https://api.example.ahara.io"
      authorization_servers    = ["https://cognito-idp.us-east-1.amazonaws.com/pool"]
      bearer_methods_supported = ["header"]
      scopes_supported         = ["openid", "profile", "email"]
    }
    error_message = "The metadata names the hostname as resource and the pool issuer as authorization server."
  }
}
