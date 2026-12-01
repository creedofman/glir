#!/bin/bash
# Writes canned lookup answers (invented book, synthetic cover) for GLIR_LOOKUP_STUB, so the Look Up Audiobook
# sheet can be shown without any network access or real catalogue data.
# Usage: scripts/make-book-lookup-stub.sh <out-dir>
set -e
OUT="${1:?out dir}"; mkdir -p "$OUT"
cat > "$OUT/audible.json" <<'J'
{"products":[{"asin":"B0DEMO0001","title":"The Lantern Road","subtitle":"Book One of the Lantern Cycle",
 "authors":[{"name":"Wren Halloway"}],"narrators":[{"name":"Idris Marlowe"}],
 "series":[{"title":"The Lantern Cycle","sequence":"1"}],"release_date":"2019-05-14",
 "publisher_summary":"<p>A ferry, a locked gate, and a road lit by lanterns that nobody remembers lighting. An invented story for Glir's demo screenshots.</p>",
 "product_images":{"500":"https://example.invalid/cover.jpg"}}]}
J
cat > "$OUT/audnexus.json" <<'J'
{"asin":"B0DEMO0001","title":"The Lantern Road","authors":[{"name":"Wren Halloway"}],"narrators":[{"name":"Idris Marlowe"}],
 "seriesPrimary":{"name":"The Lantern Cycle","position":"1"},"releaseDate":"2019-05-14T00:00:00.000Z",
 "summary":"A ferry, a locked gate, and a road lit by lanterns that nobody remembers lighting. An invented story for Glir's demo screenshots.",
 "image":"https://example.invalid/cover.jpg"}
J
echo '{"docs":[{"title":"The Lantern Road","author_name":["Wren Halloway"],"first_publish_year":2019}]}' > "$OUT/openlibrary.json"
echo '{"data":{"search":{"results":"{\"hits\":[]}"}}}' > "$OUT/hardcover.json"
ffmpeg -nostdin -hide_banner -loglevel error -y -f lavfi -i "gradients=size=500x500:c0=0x2a4d69:c1=0xe8c170" -frames:v 1 -q:v 3 "$OUT/cover.jpg"
echo "lookup stub in $OUT"
