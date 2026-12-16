require "digest"
require_relative "./product"

module RubyWasm
  class OpenSSLProduct < AutoconfProduct
    attr_reader :target

    OPENSSL_VERSION = "3.5.0"
    OPENSSL_SHA256 = "RUBY_WASM_OPENSSL_SHA256=809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03"

    def initialize(build_dir, target, toolchain)
      @build_dir = build_dir
      @target = target
      @version = env_value("RUBY_WASM_OPENSSL_VERSION") || OPENSSL_VERSION
      @sha256 = env_value("RUBY_WASM_OPENSSL_SHA256") || OPENSSL_SHA256
      super(target, toolchain)
    end

    attr_reader :version

    def product_build_dir
      File.join(@build_dir, target.to_s, "openssl-#{version}")
    end

    def destdir
      File.join(product_build_dir, "opt")
    end

    def install_root
      File.join(destdir, "usr", "local")
    end

    def name
      "openssl-#{version}-#{target}"
    end

    # Checks a downloaded tarball against an expected SHA-256, if one is given.
    def self.verify_sha256(path, expected)
      return if expected.nil?
      actual = Digest::SHA256.file(path).hexdigest
      return if actual == expected.downcase
      raise "#{File.basename(path)}: sha256 is #{actual}, expected #{expected}"
    end

    def configure_args
      args = %w[
        gcc
        -static
        -no-asm
        -no-threads
        -no-afalgeng
        -no-ui-console
        -no-tests
        -no-sock
        -no-dgram
        --libdir=lib
        -Wl,--allow-undefined
      ]
      if @toolchain.wasi_sysroot?
        args.concat %w[
                      -D_WASI_EMULATED_SIGNAL
                      -D_WASI_EMULATED_PROCESS_CLOCKS
                      -D_WASI_EMULATED_MMAN
                      -D_WASI_EMULATED_GETPID
                      -DNO_CHMOD
                      -DHAVE_FORK=0
                    ]
      end

      if @target.pic?
        args << "-fPIC"
      end

      args + tools_args
    end

    def build(executor)
      return if File.exist?(File.join(install_root, "lib", "libssl.a"))

      executor.mkdir_p File.dirname(product_build_dir)
      executor.rm_rf product_build_dir
      executor.mkdir_p product_build_dir
      tarball_path =
        File.join(product_build_dir, "openssl-#{version}.tar.gz")
      executor.system "curl",
                      "-o",
                      tarball_path,
                      "-L",
                      "https://github.com/openssl/openssl/releases/download/openssl-#{version}/openssl-#{version}.tar.gz"
      self.class.verify_sha256(tarball_path, @sha256)
      executor.system "tar",
                      "xzf",
                      tarball_path,
                      "-C",
                      product_build_dir,
                      "--strip-components=1"

      executor.system "./Configure", *configure_args, chdir: product_build_dir
      # Use "install_sw" instead of "install" because it tries to install docs and it's very slow.
      # OpenSSL build system doesn't have well support for parallel build, so force -j1.
      executor.system "make",
                      "-j1",
                      "install_dev",
                      "DESTDIR=#{destdir}",
                      chdir: product_build_dir
    end

    private

    def env_value(name)
      value = ENV[name]
      value.nil? || value.empty? ? nil : value
    end
  end
end
