#!/bin/bash
# Writes a tiny local podcast (feed.xml, two short MP3s, artwork) for testing Podcasts.
# usage: scripts/make-demo-podcast.sh <dir> [port]   then: (cd <dir> && python3 -m http.server <port>)
set -e
dir=${1:?dir}; port=${2:-8765}; mkdir -p "$dir"; cd "$dir"
FF=$(command -v ffmpeg || echo /usr/local/bin/ffmpeg)
$FF -y -loglevel error -f lavfi -i "sine=frequency=440:duration=20" -codec:a libmp3lame -b:a 64k ep1.mp3
$FF -y -loglevel error -f lavfi -i "sine=frequency=660:duration=25" -codec:a libmp3lame -b:a 64k ep2.mp3
$FF -y -loglevel error -f lavfi -i "color=c=0x3a76d6:s=600x600" -frames:v 1 art.jpg
cat > feed.xml <<XML
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
<channel>
  <title>Glir Test Cast</title>
  <link>http://localhost:$port/</link>
  <description>A tiny local show for testing Glir's Podcasts page.</description>
  <itunes:author>Test Author</itunes:author>
  <itunes:image href="http://localhost:$port/art.jpg"/>
  <itunes:category text="Technology"/>
  <item><title>Second Episode: Tones</title><guid>ep-2</guid><pubDate>Tue, 10 Jun 2025 04:00:00 GMT</pubDate>
    <enclosure url="http://localhost:$port/ep2.mp3" length="200000" type="audio/mpeg"/><itunes:duration>0:25</itunes:duration>
    <description>Six hundred sixty hertz of pure sine.</description></item>
  <item><title>First Episode: Hello</title><guid>ep-1</guid><pubDate>Tue, 03 Jun 2025 04:00:00 GMT</pubDate>
    <enclosure url="http://localhost:$port/ep1.mp3" length="160000" type="audio/mpeg"/><itunes:duration>20</itunes:duration>
    <description>Four hundred forty hertz.</description></item>
  <item><title>Zeroth Episode: Prologue</title><guid>ep-0</guid><pubDate>Tue, 27 May 2025 04:00:00 GMT</pubDate>
    <enclosure url="http://localhost:$port/ep1.mp3?v=0" length="160000" type="audio/mpeg"/><itunes:duration>20</itunes:duration></item>
</channel></rss>
XML
echo done
