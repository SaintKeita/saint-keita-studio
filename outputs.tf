output "studio_url" {
  value = module.studio.url
}

output "client_urls" {
  value = { for k, m in module.client : k => m.url }
}

output "leads_table" {
  value = aws_dynamodb_table.leads.name
}
