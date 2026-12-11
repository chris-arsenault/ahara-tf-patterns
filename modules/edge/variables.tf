variable "hostname" {
  description = "Product hostname already served by alb-api (with dns_record = false there). This module owns its DNS record."
  type        = string
}

variable "certificate_arn" {
  description = "Validated us-east-1 ACM certificate for hostname, typically alb-api's certificate_arn output."
  type        = string
}

variable "alb" {
  description = "ALB context, typically from platform-context.alb."
  type = object({
    dns_name = string
  })
}

variable "swapper" {
  description = "The key swapper to associate. Products leave this null to read SSM /ahara-auth/edge-swapper/qualified-arn; ahara-auth passes its own function, which that parameter describes and which does not exist before its first apply. An object, so the choice is known at plan time even when the ARN is not."
  type = object({
    qualified_arn = string
  })
  default = null
}

variable "zone_name" {
  description = "Route53 zone name. Defaults to the last two labels of hostname."
  type        = string
  default     = null
}

variable "origin_read_timeout" {
  description = "Seconds CloudFront waits for each response packet from the ALB (1-120). Long-lived streams need heartbeats more often than this."
  type        = number
  default     = 60
}

variable "price_class" {
  description = "CloudFront price class."
  type        = string
  default     = "PriceClass_100"
}
