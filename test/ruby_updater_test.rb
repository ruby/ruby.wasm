require "test-unit"
require_relative "../rakelib/ruby_updater"

class RubyUpdaterTest < Test::Unit::TestCase
  def sha(version)
    Digest::SHA256.hexdigest(version)
  end

  def url(version)
    "https://cache.ruby-lang.org/pub/ruby/#{version[/\A\d+\.\d+/]}/ruby-#{version}.tar.gz"
  end

  def updater(versions, branches: { "4.0" => "normal maintenance" }, index: {})
    RubyUpdater.new(
      releases:
        versions
          .map { |v| { "version" => v, "sha256" => { "gz" => sha(v) } } }
          .to_yaml,
      branches:
        branches
          .map { |name, status| { "name" => name.to_f, "status" => status } }
          .to_yaml,
      index:
        versions
          .map do |v|
            "ruby-#{v}\t#{url(v)}\tsha1\t#{index.fetch(v, sha(v))}\t\n"
          end
          .join
    )
  end

  def current(*versions)
    versions.to_h do |v|
      [v[/\A\d+\.\d+/], { "version" => v, "sha256" => sha(v) }]
    end
  end

  def test_finds_the_latest_patch_release_of_each_series
    updates =
      updater(%w[4.0.9 4.0.10 4.0.2 3.4.13 3.4.14]).updates(
        current("4.0.9", "3.4.13")
      )
    assert_equal [%w[4.0 4.0.9 4.0.10], %w[3.4 3.4.13 3.4.14]],
                 updates.map { |u| [u.series, u.from, u.to] }
    assert_equal url("4.0.10"), updates.first.url
    assert_equal sha("4.0.10"), updates.first.sha256
  end

  def test_is_up_to_date
    assert_empty updater(%w[4.0.9 4.0.10]).updates(current("4.0.10"))
  end

  def test_never_downgrades
    assert_empty updater(%w[4.0.9]).updates(current("4.0.10"))
  end

  def test_ignores_previews_and_other_series
    versions = %w[4.0.10 4.0.11-rc1 4.1.0 4.1.0-preview1 14.0.11]
    assert_empty updater(versions).updates(current("4.0.10"))
  end

  def test_rejects_checksums_that_differ
    updater = updater(%w[4.0.10], index: { "4.0.10" => "0" * 64 })
    error = assert_raise(RuntimeError) { updater.updates(current("4.0.9")) }
    assert_match(/Ruby 4\.0\.10: .* index\.txt has "0{64}"/, error.message)
  end

  def test_rejects_a_release_that_is_not_on_the_download_server
    updater =
      RubyUpdater.new(
        releases: [
          { "version" => "4.0.10", "sha256" => { "gz" => sha("4.0.10") } }
        ].to_yaml,
        branches: [].to_yaml,
        index: "name\turl\tsha1\tsha256\tsha512\n"
      )
    error = assert_raise(RuntimeError) { updater.updates(current("4.0.9")) }
    assert_match(/index\.txt has nil/, error.message)
  end

  def test_finds_new_and_ended_series
    updater =
      updater(
        [],
        branches: {
          "4.2" => "preview",
          "4.1" => "normal maintenance",
          "4.0" => "normal maintenance",
          "3.4" => "security maintenance",
          "3.3" => "eol",
          "3.2" => "eol"
        }
      )
    current = current("4.0.10", "3.3.14")
    assert_equal %w[4.1], updater.new_series(current)
    assert_equal %w[3.3], updater.ended_series(current)
  end
end
