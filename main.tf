terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.80, < 7.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = ">= 2.4"
    }
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { Project = "saint-keita-studio", ManagedBy = "terraform" }
  }
}

# CloudFront certificates must live in us-east-1.
provider "aws" {
  alias  = "use1"
  region = "us-east-1"
  default_tags {
    tags = { Project = "saint-keita-studio", ManagedBy = "terraform" }
  }
}

data "aws_route53_zone" "studio" {
  count = var.studio_domain == "" ? 0 : 1
  name  = var.studio_domain
}

data "aws_route53_zone" "client" {
  for_each = { for k, c in var.clients : k => c if c.domain != "" }
  name     = each.value.domain
}

# ---------------------------------------------------------------- the studio's own site
module "studio" {
  source     = "./modules/static-site"
  providers  = { aws = aws, aws.use1 = aws.use1 }
  name       = "sks-studio"
  source_dir = "${path.module}/sites/studio"
  domain     = var.studio_domain
  zone_id    = var.studio_domain == "" ? "" : data.aws_route53_zone.studio[0].zone_id
  api_base   = aws_apigatewayv2_api.api.api_endpoint
}

# ---------------------------------------------------------------- one site per client: add an entry, apply
module "client" {
  source     = "./modules/static-site"
  for_each   = var.clients
  providers  = { aws = aws, aws.use1 = aws.use1 }
  name       = "sks-${each.key}"
  source_dir = "${path.module}/sites/${each.key}"
  domain     = each.value.domain
  zone_id    = each.value.domain == "" ? "" : data.aws_route53_zone.client[each.key].zone_id
  api_base   = aws_apigatewayv2_api.api.api_endpoint
}
