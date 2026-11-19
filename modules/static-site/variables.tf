variable "name" {
  description = "Short name, used for the bucket and CloudFront resources (lowercase, dashes)."
  type        = string
}

variable "source_dir" {
  description = "Folder holding the site's files (index.html at its root)."
  type        = string
}

variable "domain" {
  description = "Custom domain like fadetheory.com. Empty = use the free CloudFront address."
  type        = string
  default     = ""
}

variable "zone_id" {
  description = "Route 53 hosted zone id for the domain (required when domain is set)."
  type        = string
  default     = ""
}

variable "api_base" {
  description = "Base URL of the studio API, written into pages in place of __API_BASE__. Empty = pages run in preview mode."
  type        = string
  default     = ""
}
