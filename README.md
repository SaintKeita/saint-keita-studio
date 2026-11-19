# Saint Keita Studio — infrastructure

Everything that runs the studio, in Terraform: the studio's own website with a working quote form, and a
reusable module that puts each client's site live on AWS with one entry in a config file.

```mermaid
flowchart LR
  V((Visitor)) --> CF[CloudFront<br/>HTTPS · security headers · edge cache]
  CF -->|Origin Access Control| S3[(Private S3 bucket<br/>versioned 30 days)]
  V -->|quote form · bookings · page views| API[HTTP API<br/>throttled per route] --> L[Lambda]
  L --> DDB[(DynamoDB<br/>leads · bookings · stats)]
  L --> SNS[SNS] --> E[📧 You]
  R53[Route 53 + ACM<br/>custom domain] -.-> CF
```

## What's in it

| | |
|---|---|
| `modules/static-site` | One website: private S3 bucket that only CloudFront can read, HTTPS (free ACM certificate on a custom domain), HSTS / nosniff / no-framing headers, pretty URLs, `www` → bare domain, a 5-minute cache so edits show up fast, and 30 days of file versions as an undo button. |
| `main.tf` | The studio site, plus one module per entry in `clients`. |
| `api.tf` | One HTTP API and one Lambda: `POST /lead` (quote form → DynamoDB + email, honeypot drops bots), `POST /hit` + `GET /stats` (cookie-free page-view counts), `GET /slots` + `POST /book` (appointment booking; a conditional write makes double-booking impossible). Form routes are throttled tighter than page views. |
| `lambda/api.py` | The API, with unit tests in `lambda/test_api.py` (`pytest lambda`). |
| `src/studio.html` + `scripts/build.py` | Edit the studio page in `src/`, then `python scripts/build.py` writes `sites/studio/` with SEO tags (description, Open Graph preview, structured data) and copies the demo under `/work`. |
| `sites/studio` | The hosted studio site: page, favicon, link-preview image, `robots.txt`, `sitemap.xml`, and an unlisted visitor report at `/stats/` (kept out of search engines). |
| `sites/fade-theory` | A demo client site (a made-up barbershop) with live booking, labeled as a concept. |

## Run it

```powershell
copy terraform.tfvars.example terraform.tfvars   # put your email in lead_email
terraform init
terraform apply      # ~5 min, CloudFront is the slow part
terraform output     # studio_url and client_urls
```
Confirm the email from AWS so quote requests reach you.

## Add a client

1. Put their site in `sites/<client-name>/` (copy `fade-theory` as a starting point).
2. Add a line to `clients` in `terraform.tfvars`: `client-name = {}`, or `client-name = { domain = "theirshop.com" }`
   once their domain's hosted zone is in your Route 53.
3. `terraform apply`. It's live.

## Custom domain

Buy it in **Route 53 → Registered domains** (about $15/year for .com; Route 53 creates the hosted zone for you), set
`studio_domain`, and apply again. Terraform issues the certificate, validates it through DNS and points the domain at CloudFront.

## Cost

| | Monthly |
|---|---|
| Each site (S3 + CloudFront at small-business traffic) | ~$0–1 |
| Route 53 hosted zone, per domain | $0.50 |
| API: leads, bookings, stats (Lambda, DynamoDB, SNS) | ~$0 |

At $30–50 per client per month, hosting is about 2% of the price.
