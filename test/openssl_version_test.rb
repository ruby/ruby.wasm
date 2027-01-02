require "test-unit"
require "tmpdir"
require_relative "../lib/ruby_wasm"

class OpenSSLVersionTest < Test::Unit::TestCase
  def product(env = {})
    saved = env.keys.to_h { |k| [k, ENV[k]] }
    env.each { |k, v| ENV[k] = v }
    target = RubyWasm::Target.new("wasm32-unknown-wasip1")
    RubyWasm::OpenSSLProduct.new("/build", target, nil)
  ensure
    saved.each { |k, v| ENV[k] = v }
  end

  def test_unset_builds_the_default
    p = product("RUBY_WASM_OPENSSL_VERSION" => nil)
    assert_equal RubyWasm::OpenSSLProduct::OPENSSL_VERSION, p.version
    assert_equal "openssl-#{p.version}-wasm32-unknown-wasip1", p.name
  end

  def test_empty_builds_the_default
    p = product("RUBY_WASM_OPENSSL_VERSION" => "")
    assert_equal RubyWasm::OpenSSLProduct::OPENSSL_VERSION, p.version
  end

  def test_a_chosen_version_names_the_build_and_its_directory
    p = product("RUBY_WASM_OPENSSL_VERSION" => "9.9.9")
    assert_equal "openssl-9.9.9-wasm32-unknown-wasip1", p.name
    assert_equal "/build/wasm32-unknown-wasip1/openssl-9.9.9", p.product_build_dir
    assert_equal "https://github.com/openssl/openssl/releases/download/openssl-9.9.9/openssl-9.9.9.tar.gz",
                 p.tarball_url
  end

  def test_the_checksum_is_checked_when_given
    Dir.mktmpdir do |dir|
      path = File.join(dir, "openssl.tar.gz")
      File.binwrite(path, "openssl")
      good = Digest::SHA256.hexdigest("openssl")
      assert_nothing_raised { RubyWasm::OpenSSLProduct.verify_sha256(path, good) }
      assert_nothing_raised { RubyWasm::OpenSSLProduct.verify_sha256(path, nil) }
      error = assert_raise(RuntimeError) { RubyWasm::OpenSSLProduct.verify_sha256(path, "0" * 64) }
      assert_match(/openssl\.tar\.gz: sha256 is \h{64}, expected 0{64}/, error.message)
    end
  end
end
