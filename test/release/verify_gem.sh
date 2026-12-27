#!/usr/bin/env bash
# Installs the published gems and packs a Ruby program with `rbwasm pack`.
# Usage: verify_gem.sh <version> <expected platform of the ruby_wasm gem>
set -euo pipefail

version="$1"
platform="$2"
script_dir="$(cd "$(dirname "$0")" && pwd)"
workdir="$(mktemp -d)"
trap 'rm -rf "$workdir"' EXIT
cd "$workdir"

# RubyGems can take a while to serve a new version.
fetch() {
  for _ in $(seq 60); do
    gem fetch "$1" --version "$version" --platform "$2" && [ -f "$3" ] && return
    sleep 15
  done
  echo "$3 is not available on RubyGems" >&2
  return 1
}
suffix="$([ "$platform" = ruby ] || echo "-$platform")"
fetch js ruby "js-$version.gem"
fetch ruby_wasm "$platform" "ruby_wasm-$version$suffix.gem"

# Let RubyGems choose the platform, as it does for users.
gem install ruby_wasm --version "$version" --no-document
test -d "$(gem env gemdir)/gems/ruby_wasm-$version$suffix"

release="https://github.com/ruby/ruby.wasm/releases/download/$version"
name="ruby-4.0-wasm32-unknown-wasip1-minimal"
curl -fsSL --retry 5 "$release/$name.tar.gz" | tar xz
mkdir app
echo 'puts "packed by ruby_wasm"' > app/main.rb
rbwasm pack "$name/usr/local/bin/ruby" --dir ./app::/app -o app.wasm
output="$(node --no-warnings "$script_dir/run_wasi.mjs" app.wasm /app/main.rb)"
echo "$output"
[ "$output" = "packed by ruby_wasm" ]
