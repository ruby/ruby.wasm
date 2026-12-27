namespace :verify_release do
  def npm_package_available?(name, version)
    require "net/http"
    base = "https://registry.npmjs.org/#{name}"
    metadata = Net::HTTP.get_response(URI(base))
    return false unless metadata.is_a?(Net::HTTPSuccess)
    return false unless JSON.parse(metadata.body)["versions"].key?(version)

    # The tarball can appear later than the metadata.
    tarball = URI("#{base}/-/#{name.split("/").last}-#{version}.tgz")
    Net::HTTP
      .start(tarball.host, tarball.port, use_ssl: true) do |http|
        http.head(tarball.path)
      end
      .is_a?(Net::HTTPSuccess)
  rescue SocketError,
         SystemCallError,
         Timeout::Error,
         OpenSSL::SSL::SSLError => e
    warn "Failed to check #{name}: #{e.message}"
    false
  end

  # npm can take several minutes to serve a version it has accepted.
  def wait_for_npm_package(name, version, deadline)
    until npm_package_available?(name, version)
      raise "#{name}@#{version} is not available on npm" if Time.now > deadline
      puts "Waiting for #{name}@#{version}"
      sleep 15
    end
  end

  # The version in the source tarball's name, or nil for a git source.
  def expected_ruby_version(channel)
    src = RubyWasm::CLI.build_config_aliases(LIB_ROOT)[channel][:src]
    src[:url]&.slice(%r{/ruby-([^/]+)\.tar\.gz\z}, 1)
  end

  desc "Install the npm packages of a released version and run Ruby in them"
  task :npm, [:version] do |_, args|
    require "tmpdir"
    version = args[:version] or raise "version is required"

    packages =
      NPM_PACKAGES.filter_map do |pkg|
        path = "packages/npm-packages/#{pkg[:name]}/package.json"
        package_json = JSON.parse(File.read(path))
        next if package_json["private"]
        pkg.merge(npm_name: package_json["name"])
      end
    deadline = Time.now + 30 * 60
    packages.each do |pkg|
      wait_for_npm_package(pkg[:npm_name], version, deadline)
    end

    script = File.expand_path("test/release/smoke.mjs", LIB_ROOT)
    packages.each do |pkg|
      # Only the WASI packages with a Ruby binary can run the script.
      next unless pkg[:ruby_version] && pkg[:target] == "wasm32-unknown-wasip1"
      Dir.mktmpdir do |dir|
        cp script, dir
        Dir.chdir(dir) do
          sh "npm", "init", "--yes", out: File::NULL
          sh "npm",
             "install",
             "#{pkg[:npm_name]}@#{version}",
             "@ruby/wasm-wasi@#{version}"
          sh "node",
             "smoke.mjs",
             pkg[:npm_name],
             version,
             expected_ruby_version(pkg[:ruby_version]).to_s
        end
      end
    end
  end
end
