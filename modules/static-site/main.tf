# One website: private S3 bucket -> CloudFront (HTTPS, security headers) -> optional custom domain.
# Used once for the studio's own site and once per client.

terraform {
  required_providers {
    aws = {
      source                = "hashicorp/aws"
      configuration_aliases = [aws.use1]
    }
  }
}

locals {
  has_domain = var.domain != ""
  aliases    = local.has_domain ? [var.domain, "www.${var.domain}"] : []
  files      = fileset(var.source_dir, "**")
  types = {
    html  = "text/html; charset=utf-8", css = "text/css", js = "application/javascript", json = "application/json",
    svg   = "image/svg+xml", png = "image/png", jpg = "image/jpeg", jpeg = "image/jpeg", webp = "image/webp",
    gif   = "image/gif", ico = "image/x-icon", txt = "text/plain", xml = "application/xml", pdf = "application/pdf",
    woff2 = "font/woff2", mp4 = "video/mp4"
  }
}

locals {
  site_url  = local.has_domain ? "https://${var.domain}" : "https://${aws_cloudfront_distribution.site.domain_name}"
  templated = ["html", "xml", "txt", "json"]
  ext       = { for f in local.files : f => lower(element(split(".", f), length(split(".", f)) - 1)) }
  rendered = {
    for f in local.files : f => replace(replace(file("${var.source_dir}/${f}"), "__API_BASE__", var.api_base), "__SITE_URL__", local.site_url)
    if contains(local.templated, local.ext[f])
  }
}

# ---------------------------------------------------------------- storage
resource "aws_s3_bucket" "site" {
  bucket_prefix = "${var.name}-"
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "site" {
  bucket                  = aws_s3_bucket.site.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "site" {
  bucket = aws_s3_bucket.site.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# Every overwrite keeps the old copy for 30 days: an "undo" for any client change.
resource "aws_s3_bucket_versioning" "site" {
  bucket = aws_s3_bucket.site.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "site" {
  bucket = aws_s3_bucket.site.id
  rule {
    id     = "expire-old-versions"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
  }
  depends_on = [aws_s3_bucket_versioning.site]
}

resource "aws_s3_bucket_server_side_encryption_configuration" "site" {
  bucket = aws_s3_bucket.site.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_object" "files" {
  for_each     = local.files
  bucket       = aws_s3_bucket.site.id
  key          = each.value
  content_type = lookup(local.types, local.ext[each.value], "application/octet-stream")

  # Text pages get the API base and the site's own address written in; everything else is uploaded as-is.
  content = contains(local.templated, local.ext[each.value]) ? local.rendered[each.value] : null
  source  = contains(local.templated, local.ext[each.value]) ? null : "${var.source_dir}/${each.value}"
  etag    = contains(local.templated, local.ext[each.value]) ? md5(local.rendered[each.value]) : filemd5("${var.source_dir}/${each.value}")
}

# ---------------------------------------------------------------- certificate (CloudFront needs it in us-east-1)
resource "aws_acm_certificate" "cert" {
  count                     = local.has_domain ? 1 : 0
  provider                  = aws.use1
  domain_name               = var.domain
  subject_alternative_names = ["www.${var.domain}"]
  validation_method         = "DNS"
  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "validation" {
  for_each = local.has_domain ? {
    for o in aws_acm_certificate.cert[0].domain_validation_options : o.domain_name => o
  } : {}
  zone_id         = var.zone_id
  name            = each.value.resource_record_name
  type            = each.value.resource_record_type
  records         = [each.value.resource_record_value]
  ttl             = 300
  allow_overwrite = true
}

resource "aws_acm_certificate_validation" "cert" {
  count                   = local.has_domain ? 1 : 0
  provider                = aws.use1
  certificate_arn         = aws_acm_certificate.cert[0].arn
  validation_record_fqdns = [for r in aws_route53_record.validation : r.fqdn]
}

# ---------------------------------------------------------------- CDN
resource "aws_cloudfront_origin_access_control" "oac" {
  name                              = "${var.name}-oac"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

# Short cache so a client's edit shows up within ~5 minutes, no manual invalidation needed.
resource "aws_cloudfront_cache_policy" "site" {
  name        = "${var.name}-cache"
  min_ttl     = 0
  default_ttl = 300
  max_ttl     = 3600
  parameters_in_cache_key_and_forwarded_to_origin {
    enable_accept_encoding_gzip   = true
    enable_accept_encoding_brotli = true
    cookies_config {
      cookie_behavior = "none"
    }
    headers_config {
      header_behavior = "none"
    }
    query_strings_config {
      query_string_behavior = "none"
    }
  }
}

resource "aws_cloudfront_response_headers_policy" "security" {
  name = "${var.name}-security"
  security_headers_config {
    strict_transport_security {
      access_control_max_age_sec = 31536000
      include_subdomains         = true
      override                   = true
    }
    content_type_options {
      override = true
    }
    frame_options {
      frame_option = "DENY"
      override     = true
    }
    referrer_policy {
      referrer_policy = "strict-origin-when-cross-origin"
      override        = true
    }
  }
}

# Pretty URLs: /menu -> /menu/index.html, and www -> bare domain.
resource "aws_cloudfront_function" "router" {
  name    = "${var.name}-router"
  runtime = "cloudfront-js-2.0"
  publish = true
  code    = <<-JS
    function handler(event) {
      var r = event.request;
      var host = r.headers.host ? r.headers.host.value : "";
      if (host.indexOf("www.") === 0) {
        return { statusCode: 301, statusDescription: "Moved", headers: { location: { value: "https://" + host.slice(4) + r.uri } } };
      }
      if (r.uri.endsWith("/")) { r.uri += "index.html"; }
      else if (r.uri.indexOf(".") === -1) { r.uri += "/index.html"; }
      return r;
    }
  JS
}

resource "aws_cloudfront_distribution" "site" {
  enabled             = true
  comment             = var.name
  default_root_object = "index.html"
  aliases             = local.aliases
  price_class         = "PriceClass_100" # US/Canada/Europe edges only: cheapest
  http_version        = "http2and3"
  is_ipv6_enabled     = true

  origin {
    origin_id                = "s3"
    domain_name              = aws_s3_bucket.site.bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.oac.id
  }

  default_cache_behavior {
    target_origin_id           = "s3"
    viewer_protocol_policy     = "redirect-to-https"
    allowed_methods            = ["GET", "HEAD"]
    cached_methods             = ["GET", "HEAD"]
    compress                   = true
    cache_policy_id            = aws_cloudfront_cache_policy.site.id
    response_headers_policy_id = aws_cloudfront_response_headers_policy.security.id
    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.router.arn
    }
  }

  custom_error_response {
    error_code         = 403
    response_code      = 404
    response_page_path = "/index.html"
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = !local.has_domain
    acm_certificate_arn            = local.has_domain ? aws_acm_certificate_validation.cert[0].certificate_arn : null
    ssl_support_method             = local.has_domain ? "sni-only" : null
    minimum_protocol_version       = local.has_domain ? "TLSv1.2_2021" : "TLSv1"
  }
}

# Only this CloudFront distribution may read the bucket.
data "aws_iam_policy_document" "bucket" {
  statement {
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.site.arn}/*"]
    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [aws_cloudfront_distribution.site.arn]
    }
  }
}

resource "aws_s3_bucket_policy" "site" {
  bucket     = aws_s3_bucket.site.id
  policy     = data.aws_iam_policy_document.bucket.json
  depends_on = [aws_s3_bucket_public_access_block.site]
}

# ---------------------------------------------------------------- DNS
resource "aws_route53_record" "alias" {
  for_each = local.has_domain ? toset(flatten([for n in local.aliases : ["${n}|A", "${n}|AAAA"]])) : toset([])
  zone_id  = var.zone_id
  name     = split("|", each.value)[0]
  type     = split("|", each.value)[1]
  alias {
    name                   = aws_cloudfront_distribution.site.domain_name
    zone_id                = aws_cloudfront_distribution.site.hosted_zone_id
    evaluate_target_health = false
  }
}
