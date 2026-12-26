require "test-unit"
require "tmpdir"
require_relative "../lib/ruby_wasm/build/product/ruby_source"
require_relative "../lib/ruby_wasm"
require_relative "../lib/ruby_wasm/cli"

class BuildSourceChecksumTest < Test::Unit::TestCase
  def with_file(content)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "ruby.tar.gz")
      File.binwrite(path, content)
      yield path
    end
  end

  def test_a_matching_checksum_passes
    with_file("ruby") do |path|
      expected = Digest::SHA256.hexdigest("ruby")
      assert_nothing_raised { RubyWasm::BuildSource.verify_sha256(path, expected) }
    end
  end

  def test_an_uppercase_checksum_passes
    with_file("ruby") do |path|
      expected = Digest::SHA256.hexdigest("ruby").upcase
      assert_nothing_raised { RubyWasm::BuildSource.verify_sha256(path, expected) }
    end
  end

  def test_a_different_checksum_stops_the_build
    with_file("ruby") do |path|
      error = assert_raise(RuntimeError) { RubyWasm::BuildSource.verify_sha256(path, "0" * 64) }
      assert_match(/ruby\.tar\.gz: sha256 is \h{64}, expected 0{64}/, error.message)
    end
  end

  def test_no_checksum_is_not_checked
    with_file("ruby") do |path|
      assert_nothing_raised { RubyWasm::BuildSource.verify_sha256(path, nil) }
    end
  end

  def test_every_tarball_source_states_a_checksum
    RubyWasm::CLI.build_config_aliases(File.expand_path("..", __dir__)).each_value do |config|
      src = config[:src]
      next unless src[:type] == "tarball"
      assert_match(/\A\h{64}\z/, src[:sha256], "#{config[:name]} states no sha256")
    end
  end
end
