variable "region" {
  type    = string
  default = "us-east-2"
}

variable "studio_domain" {
  description = "The studio's domain, e.g. saintkeitastudio.com, once you own it in Route 53. Empty = free CloudFront address."
  type        = string
  default     = ""
}

variable "lead_email" {
  description = "Where new quote requests are emailed. Confirm the subscription email AWS sends."
  type        = string
  default     = ""
}

variable "clients" {
  description = "One entry per client. The key is the folder under sites/ that holds their files."
  type = map(object({
    domain = optional(string, "")
  }))
  default = {}
}
