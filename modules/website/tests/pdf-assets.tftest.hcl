mock_provider "aws" {
  override_during = plan
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "559098897826"
      arn        = "arn:aws:iam::559098897826:role/synthetic-test"
      user_id    = "synthetic-test"
    }
  }
  mock_data "aws_route53_zone" {
    defaults = { zone_id = "ZSYNTHETIC", name = "ahara.io." }
  }
}

override_resource {
  target          = aws_acm_certificate.this
  override_during = plan
  values = {
    arn = "arn:aws:acm:us-east-1:559098897826:certificate/00000000-0000-0000-0000-000000000000"
    domain_validation_options = [{
      domain_name           = "pdf.ahara.io"
      resource_record_name  = "_synthetic.pdf.ahara.io"
      resource_record_type  = "CNAME"
      resource_record_value = "synthetic.acm-validations.aws."
    }]
  }
}

variables {
  prefix         = "pdfree"
  hostname       = "pdf.ahara.io"
  site_directory = "./tests/assets"
  encrypt        = false
}

run "pdf_assets" {
  command = plan
  assert {
    condition     = aws_cloudfront_distribution.this.price_class == "PriceClass_100"
    error_message = "Website consumers that omit price_class must retain their existing edge coverage."
  }
  assert {
    condition = (
      local.entry_js == null && local.entry_css == null &&
      length(aws_lambda_function.og) == 0 &&
      length(aws_lambda_permission.og_url) == 0 &&
      length(aws_lambda_permission.og_url_invoke) == 0 &&
      aws_cloudfront_distribution.this.default_root_object == "index.html"
    )
    error_message = "Static sites must use their built HTML without evaluating dynamic OG entry discovery."
  }
  assert {
    condition = (
      aws_s3_object.files["assets/index-app.js"].content_type == "application/javascript" &&
      aws_s3_object.files["assets/index-worker.js"].content_type == "application/javascript" &&
      aws_s3_object.files["assets/index-app.css"].content_type == "text/css" &&
      aws_s3_object.files["assets/index-worker.css"].content_type == "text/css"
    )
    error_message = "Static sites must retain all scripts and styles even when multiple filenames match the OG entry patterns."
  }
  assert {
    condition     = aws_s3_bucket.this.bucket == "pdfree-frontend-559098897826"
    error_message = "The website bucket must remain account-scoped."
  }
  assert {
    condition = (
      aws_s3_object.files["worker.mjs"].content_type == "application/javascript" &&
      aws_s3_object.files["map.bcmap"].content_type == "application/octet-stream" &&
      aws_s3_object.files["font.pfb"].content_type == "application/octet-stream" &&
      aws_s3_object.files["profile.icc"].content_type == "application/vnd.iccprofile"
    )
    error_message = "PDF.js workers and binary resources must receive usable MIME types."
  }
  assert {
    condition = (
      aws_s3_object.files["ocr/lang/eng.traineddata.gz"].content_type == "application/gzip" &&
      aws_s3_object.files["ocr/lang/eng.traineddata.gz"].content_encoding == null &&
      aws_s3_object.files["ocr/lang/eng.traineddata.gz"].cache_control == "public, max-age=31536000, immutable"
    )
    error_message = "Compressed OCR language data must upload as a gzip file without HTTP content encoding so the OCR worker can decode it."
  }
  assert {
    condition = (
      aws_s3_object.files["sw.js"].cache_control == "no-cache" &&
      aws_s3_object.files["worker.mjs"].cache_control == "public, max-age=31536000, immutable"
    )
    error_message = "Service-worker updates must revalidate while versioned PDF assets remain immutable."
  }
}

run "expanded_edge_coverage" {
  command = plan
  variables {
    price_class = "PriceClass_200"
  }
  assert {
    condition     = aws_cloudfront_distribution.this.price_class == "PriceClass_200"
    error_message = "Website consumers must be able to select expanded edge coverage."
  }
}

run "global_edge_coverage" {
  command = plan
  variables {
    price_class = "PriceClass_All"
  }
  assert {
    condition     = aws_cloudfront_distribution.this.price_class == "PriceClass_All"
    error_message = "Website consumers must be able to select all CloudFront regions."
  }
}

run "invalid_edge_coverage" {
  command = plan
  variables {
    price_class = "PriceClass_300"
  }
  expect_failures = [var.price_class]
}

run "dynamic_og_entry" {
  command = plan
  variables {
    site_directory = "./tests/og-assets"
    vpc = {
      private_subnet_ids = ["subnet-synthetic"]
      lambda_sg_id       = "sg-synthetic"
    }
    og_artifact = {
      bucket = "synthetic-platform-artifacts"
      key    = "og-server.zip"
    }
    og_config = {
      site_name = "Existing OpenGraph site"
      defaults = {
        title       = "Existing entry contract"
        description = "Keep the dynamic renderer's entry paths unchanged."
      }
    }
  }
  assert {
    condition = (
      aws_lambda_permission.og_url[0].action == "lambda:InvokeFunctionUrl" &&
      aws_lambda_permission.og_url[0].principal == "*" &&
      aws_lambda_permission.og_url[0].function_url_auth_type == "NONE" &&
      aws_lambda_permission.og_url_invoke[0].action == "lambda:InvokeFunction" &&
      aws_lambda_permission.og_url_invoke[0].principal == "*" &&
      aws_lambda_permission.og_url_invoke[0].invoked_via_function_url == true
    )
    error_message = "Public OG origins require both URL grants, with InvokeFunction restricted to Function URL requests."
  }
  assert {
    condition = (
      aws_lambda_function.og[0].environment[0].variables["ENTRY_JS"] == "/assets/index-app.js" &&
      aws_lambda_function.og[0].environment[0].variables["ENTRY_CSS"] == "/assets/index-app.css"
    )
    error_message = "Dynamic OpenGraph sites must keep their existing entry discovery contract."
  }
  assert {
    condition = (
      !contains(keys(aws_s3_object.files), "index.html") &&
      contains(keys(aws_s3_object.files), "assets/chunk-index-dependency.js") &&
      aws_cloudfront_distribution.this.default_root_object == null
    )
    error_message = "Dynamic sites must keep serving HTML through the OG origin and uploading dependency chunks to S3."
  }
}

run "pipeline_data_origin" {
  command = plan
  variables {
    data_origin  = { domain_name = "atlas-data.s3.us-east-1.amazonaws.com", origin_path = "/published" }
    spa_fallback = false
  }
  assert {
    condition = (
      aws_cloudfront_distribution.this.ordered_cache_behavior[0].path_pattern == "/data/v1/channel.json" &&
      aws_cloudfront_distribution.this.ordered_cache_behavior[0].max_ttl == 0 &&
      aws_cloudfront_distribution.this.ordered_cache_behavior[1].path_pattern == "/data/*" &&
      aws_cloudfront_distribution.this.ordered_cache_behavior[1].compress == false &&
      length(aws_cloudfront_distribution.this.custom_error_response) == 0
    )
    error_message = "Data channels must never cache, range archives must remain uncompressed, and missing data must retain errors."
  }
  assert {
    condition     = alltrue([for key in keys(aws_s3_object.files) : !startswith(key, "data/")])
    error_message = "Website Terraform must not manage pipeline output objects."
  }
}

run "versioned_recording" {
  command = plan
  assert {
    condition = (
      aws_s3_object.files["audio/instrument-1.mp3"].content_type == "audio/mpeg" &&
      aws_s3_object.files["audio/instrument-1.mp3"].cache_control == "public, max-age=31536000, immutable"
    )
    error_message = "Versioned MP3 sample banks need the audio/mpeg MIME type and immutable caching."
  }
}

run "markdown_page" {
  command = plan
  assert {
    condition     = aws_s3_object.files["guide.md"].content_type == "text/markdown"
    error_message = "Markdown pages served beside the site need the text/markdown MIME type."
  }
}
