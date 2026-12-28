#!/usr/bin/env bash
set -euo pipefail

AWS_PROFILE="${AWS_PROFILE:-Googly}"
BUCKET="bookfort-app-landing-821954754445-ue1"
DISTRIBUTION_ID="E10DDDJCBY75HP"

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
LANDING_DIR="$ROOT_DIR/landing"

python3 "$ROOT_DIR/scripts/build_landing.py"
# New routes must be readable by this distribution in the S3 bucket policy.
routes=()
while IFS= read -r slug; do
  routes+=("/$slug")
done < <(python3 -c 'import sys,xml.etree.ElementTree as ET
for url in list(ET.parse(sys.argv[1]).getroot())[3:]:
    print(url[0].text.split("/")[-1])' "$LANDING_DIR/sitemap.xml")
test "${#routes[@]}" -gt 0

echo "Uploading static assets to s3://$BUCKET/assets/ ..."
aws --profile "$AWS_PROFILE" s3 sync "$LANDING_DIR/assets" "s3://$BUCKET/assets" \
  --exclude ".*" \
  --cache-control "public,max-age=86400"

echo "Uploading styles.css ..."
aws --profile "$AWS_PROFILE" s3 cp "$LANDING_DIR/styles.css" "s3://$BUCKET/styles.css" \
  --content-type "text/css; charset=utf-8" \
  --cache-control "public,max-age=300"

for route in "${routes[@]}"; do
  aws --profile "$AWS_PROFILE" s3 cp "$ROOT_DIR/build/landing$route" "s3://$BUCKET$route" \
    --content-type "text/html; charset=utf-8" --cache-control "no-cache"
done

aws --profile "$AWS_PROFILE" s3 cp "$LANDING_DIR/robots.txt" "s3://$BUCKET/robots.txt" \
  --content-type "text/plain; charset=utf-8" --cache-control "public,max-age=300"
aws --profile "$AWS_PROFILE" s3 cp "$LANDING_DIR/sitemap.xml" "s3://$BUCKET/sitemap.xml" \
  --content-type "application/xml; charset=utf-8" --cache-control "public,max-age=300"

echo "Uploading HTML pages (index.html, privacy, terms) ..."
aws --profile "$AWS_PROFILE" s3 cp "$LANDING_DIR/privacy.html" "s3://$BUCKET/privacy" \
  --content-type "text/html; charset=utf-8" \
  --cache-control "no-cache"

aws --profile "$AWS_PROFILE" s3 cp "$LANDING_DIR/terms.html" "s3://$BUCKET/terms" \
  --content-type "text/html; charset=utf-8" \
  --cache-control "no-cache"

aws --profile "$AWS_PROFILE" s3 cp "$LANDING_DIR/index.html" "s3://$BUCKET/index.html" \
  --content-type "text/html; charset=utf-8" \
  --cache-control "no-cache"

echo "Creating CloudFront invalidation for $DISTRIBUTION_ID ..."
aws --profile "$AWS_PROFILE" cloudfront create-invalidation \
  --distribution-id "$DISTRIBUTION_ID" \
  --paths "/" "/index.html" "/styles.css" "/privacy" "/terms" "/robots.txt" "/sitemap.xml" "/assets/*" "${routes[@]}"

echo "Done! bookfort.app deployment submitted."
