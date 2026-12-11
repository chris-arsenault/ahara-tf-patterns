mock_provider "aws" {
  mock_data "aws_route53_zone" {
    defaults = { zone_id = "Z123" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { value = "arn:aws:lambda:us-east-1:123456789012:function:ahara-auth-edge-swapper:7" }
  }
}

variables {
  hostname        = "api.example.ahara.io"
  certificate_arn = "arn:aws:acm:us-east-1:123456789012:certificate/test"
  alb             = { dns_name = "alb.example.com" }
}

run "products_read_the_swapper_from_ssm" {
  command = plan

  assert {
    condition     = length(data.aws_ssm_parameter.swapper) == 1
    error_message = "Without swapper, the module reads the ahara-auth SSM contract."
  }

  assert {
    condition = toset([
      for a in aws_cloudfront_distribution.this.default_cache_behavior[0].lambda_function_association : a.event_type
    ]) == toset(["viewer-request", "origin-response"])
    error_message = "The swapper must run on viewer requests (key exchange) and origin responses (401 challenge)."
  }

  assert {
    condition = alltrue([
      for a in aws_cloudfront_distribution.this.default_cache_behavior[0].lambda_function_association :
      a.lambda_arn == "arn:aws:lambda:us-east-1:123456789012:function:ahara-auth-edge-swapper:7"
    ])
    error_message = "Both associations use the published swapper version."
  }
}

run "ahara_auth_passes_its_own_swapper" {
  command = plan

  variables {
    swapper = { qualified_arn = "arn:aws:lambda:us-east-1:123456789012:function:ahara-auth-edge-swapper:8" }
  }

  assert {
    condition     = length(data.aws_ssm_parameter.swapper) == 0
    error_message = "A passed swapper skips the SSM read."
  }

  assert {
    condition = alltrue([
      for a in aws_cloudfront_distribution.this.default_cache_behavior[0].lambda_function_association :
      a.lambda_arn == "arn:aws:lambda:us-east-1:123456789012:function:ahara-auth-edge-swapper:8"
    ])
    error_message = "Both associations use the passed swapper."
  }
}
