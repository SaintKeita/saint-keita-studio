"""Assemble the hosted studio site from src/: wrap the page in a full document with SEO tags,
and copy the Fade Theory demo under /work so it opens from the studio's own domain."""
import pathlib, re, shutil

root = pathlib.Path(__file__).resolve().parent.parent
body = (root / "src/studio.html").read_text(encoding="utf-8")
title = re.search(r"<title>(.*?)</title>", body).group(1)
desc = re.search(r'<meta name="description" content="(.*?)">', body).group(1)
fonts = re.search(r'<link rel="stylesheet"[^>]*>', body).group(0)
body = re.sub(r'^<title>.*?</title>\n|^<meta name="(claude:viewport-fit-sides|description)"[^>]*>\n|^<link rel="stylesheet"[^>]*>\n', "", body, flags=re.M)

head = f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>{title}</title>
<meta name="description" content="{desc}">
<link rel="canonical" href="__SITE_URL__/">
<link rel="icon" href="/favicon.svg" type="image/svg+xml">
<meta name="theme-color" content="#0a0a0b">
<meta property="og:type" content="website">
<meta property="og:site_name" content="Saint Keita Studio">
<meta property="og:title" content="Saint Keita Studio · Websites for the DMV">
<meta property="og:description" content="{desc}">
<meta property="og:url" content="__SITE_URL__/">
<meta property="og:image" content="__SITE_URL__/og.png">
<meta property="og:image:width" content="1200">
<meta property="og:image:height" content="630">
<meta name="twitter:card" content="summary_large_image">
<script type="application/ld+json">{{"@context":"https://schema.org","@type":"ProfessionalService","name":"Saint Keita Studio","description":"{desc}","url":"__SITE_URL__/","areaServed":["Washington, DC","Maryland","Virginia"],"address":{{"@type":"PostalAddress","addressRegion":"MD","addressCountry":"US"}}}}</script>
{fonts}
<style>:root{{padding-top:env(safe-area-inset-top);padding-bottom:env(safe-area-inset-bottom)}}</style>
</head>
<body>
"""
(root / "sites/studio/index.html").write_text(head + body + "\n</body>\n</html>\n", encoding="utf-8")
work = root / "sites/studio/work/fade-theory"
work.mkdir(parents=True, exist_ok=True)
shutil.copy(root / "sites/fade-theory/index.html", work / "index.html")
print("built sites/studio")
