require "test-unit"
require_relative "../rakelib/ruby_update_release"

class RubyUpdateReleaseTest < Test::Unit::TestCase
  UPDATES = [
    RubyUpdater::Update.new(
      from: "4.0.10",
      to: "4.0.11",
      post: "/en/news/ruby-4-0-11-released/"
    ),
    RubyUpdater::Update.new(from: "3.4.13", to: "3.4.14")
  ]

  def body(unreleased: [], included: false)
    RubyUpdateRelease.body(
      UPDATES,
      run_url: "https://example.com/run",
      unreleased:,
      included:
    )
  end

  def test_describes_the_updates
    assert_equal "Update Ruby to 4.0.11, 3.4.14",
                 RubyUpdateRelease.title(UPDATES)
    assert_equal <<~BODY, body
      - Ruby 4.0.10 → 4.0.11 ([news](https://www.ruby-lang.org/en/news/ruby-4-0-11-released/))
      - Ruby 3.4.13 → 3.4.14

      Tests: https://example.com/run
    BODY
  end

  def test_describes_unreleased_changes
    assert_match(/- Fix\n\nSo this update is only/, body(unreleased: ["Fix"]))
    assert_match(
      /- Fix\n\nThey will be released/,
      body(unreleased: ["Fix"], included: true)
    )
  end

  def test_next_version_follows_the_latest_stable_release
    tags = %w[2.9.4 2.11.9 2.11.10 2.11.2 2026-12-31-a 3.0.0-beta1]
    assert_equal "2.11.11", RubyUpdateRelease.next_version(tags)
  end

  def test_published_files
    published = %w[
      Cargo.lock
      Rakefile
      ext/ruby_wasm/src/lib.rs
      lib/ruby_wasm/cli.rb
      packages/npm-packages/ruby-wasm-wasi/README.md
      rakelib/packaging.rake
    ]
    unpublished = %w[
      .github/workflows/build.yml
      README.md
      docs/cheat_sheet.md
      lib/ruby_wasm/ruby_releases.json
      rakelib/ci.rake
      test/ruby_updater_test.rb
    ]
    assert_equal published,
                 RubyUpdateRelease.published_files(published + unpublished)
  end
end
