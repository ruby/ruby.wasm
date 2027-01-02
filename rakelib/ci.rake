def latest_build_sources
  BUILD_SOURCES
    .filter_map do |name|
      config = RubyWasm::CLI.build_config_aliases(LIB_ROOT)[name]
      src = config[:src]
      case src[:type]
      when "github"
        url = "repos/#{src[:repo]}/commits/#{src[:rev]}"
        revision = JSON.parse(`gh api #{url}`)
        [name, revision["sha"]]
      when "tarball"
        nil
      else
        raise "#{src[:type]} is not supported to pin source revision"
      end
    end
    .to_h
end

def release_note
  output = <<EOS
| channel | source |
|:-------:|:------:|
EOS

  BUILD_SOURCES.each do |name|
    config = RubyWasm::CLI.build_config_aliases(LIB_ROOT)[name]
    source = config[:src]
    case source[:type]
    when "github"
      output +=
        "| #{name} | [`#{source[:repo]}@#{source[:rev]}`](https://github.com/ruby/ruby/tree/#{source[:rev]}) |\n"
    when "tarball"
      output += "| #{name} | #{source[:url]} |\n"
    else
      raise "unknown source type: #{source[:type]}"
    end
  end
  output
end

# Lists the Ruby versions that changed since the latest stable release.
def ruby_updates_note
  path = "lib/ruby_wasm/ruby_releases.json"
  tag = `gh release view --json tagName --jq .tagName`.strip
  previous =
    `gh api -H "Accept: application/vnd.github.raw+json" "repos/{owner}/{repo}/contents/#{path}?ref=#{tag}"`
  # Releases up to 2.11.1 don't have the file.
  return "" unless $?.success?

  previous = JSON.parse(previous)
  changes =
    JSON
      .parse(File.read(path))
      .filter_map do |series, release|
        from = previous.dig(series, "version")
        to = release["version"]
        next if from == to
        from ? "- Ruby #{from} → #{to}\n" : "- Ruby #{to} (new)\n"
      end
  changes.empty? ? "" : "## Ruby updates\n\n#{changes.join}\n"
end

# Returns true if the version is on npm afterwards.
def npm_publish(tarball, tag)
  require "open3"
  cmd = ["npm", "publish", "--tag", tag, tarball]
  puts cmd.join(" ")
  output, status = Open3.capture2e(*cmd)
  puts output
  # The version already exists when a failed release job is re-run.
  status.success? || output.include?("cannot publish over the previously")
end

def rake_task_matrix
  require "pathname"
  ruby_cache_keys = {}
  BUILD_TASKS.each { |build| ruby_cache_keys[build.name] = build.hexdigest }
  build_entries =
    BUILD_TASKS.map do |build|
      # wasm32-unknown-icp is an alias of wasm32-unknown-wasip1 (same host,
      # toolchain and flags), so it builds in the same image.
      builder = build.target
      builder = "wasm32-unknown-wasip1" if builder == "wasm32-unknown-icp"
      {
        task: "build:#{build.name}",
        artifact:
          Pathname.new(build.artifact).relative_path_from(LIB_ROOT).to_s,
        artifact_name: File.basename(build.artifact, ".tar.gz"),
        builder: builder,
        rubies_cache_key: ruby_cache_keys[build.name]
      }
    end
  npm_entries =
    NPM_PACKAGES.map do |pkg|
      package_json =
        JSON.parse(
          File.read("packages/npm-packages/#{pkg[:name]}/package.json")
        )
      entry = {
        task: "npm:#{pkg[:name]}",
        prerelease: "npm:configure_prerelease",
        artifact: "packages/npm-packages/#{pkg[:name]}/#{pkg[:name]}-*.tgz",
        artifact_name: "npm-#{pkg[:name]}",
        # Skip publishing packages with `"private": true`
        should_publish: !package_json["private"],
        builder: pkg[:target],
        rubies_cache_key: npm_pkg_rubies_cache_key(pkg)
      }
      # Run tests only if the package has 'test' script
      if package_json["scripts"] && package_json["scripts"]["test"]
        entry[:test] = "npm:#{pkg[:name]}:check"
      end
      entry
    end
  standalone_entries =
    STANDALONE_PACKAGES.map do |pkg|
      {
        task: "standalone:#{pkg[:name]}",
        artifact: "packages/standalone/#{pkg[:name]}/dist",
        artifact_name: "standalone-#{pkg[:name]}",
        builder: "wasm32-unknown-wasip1",
        rubies_cache_key: ruby_cache_keys[pkg[:build]]
      }
    end
  { build: build_entries, npm: npm_entries, standalone: standalone_entries }
end

namespace :ci do
  task :rake_task_matrix do
    content = JSON.generate(rake_task_matrix.flat_map { |_, entries| entries })
    output = "ci_matrix.json"
    File.write("#{output}", content)
    puts "Created \"#{output}\""
  end

  task :pin_build_manifest do
    content = JSON.generate({ ruby_revisions: latest_build_sources })
    File.write("build_manifest.json", content)
  end

  desc "Fetch artifacts of a run of GitHub Actions"
  task :fetch_artifacts, [:run_id] do |t, args|
    RubyWasm::Toolchain.check_executable("gh")

    artifacts =
      JSON.load(
        `gh api repos/{owner}/{repo}/actions/runs/#{args[:run_id]}/artifacts`
      )
    matrix = rake_task_matrix.flat_map { |_, entries| entries }
    release_artifacts = matrix.map { |entry| entry[:artifact_name] }
    artifacts =
      artifacts["artifacts"].filter { release_artifacts.include?(_1["name"]) }
    mkdir_p "release"
    Dir.chdir("release") do
      artifacts.each do |artifact|
        url = artifact["archive_download_url"]
        sh "gh api #{url} > #{artifact["name"]}.zip"
        mkdir_p artifact["name"]
        sh "unzip #{artifact["name"]}.zip -d #{artifact["name"]}"
        rm "#{artifact["name"]}.zip"
      end
    end
  end

  desc "Prune old caches in GitHub Actions"
  task :prune_caches, [:days] do |_, args|
    RubyWasm::Toolchain.check_executable("gh")

    days = (args[:days] || 1).to_i
    repo = ENV["GITHUB_REPOSITORY"] || "ruby/ruby.wasm"
    cutoff = (Time.now.utc - days * 86_400).iso8601

    puts "Deleting caches last accessed before #{cutoff}…"

    page = 1
    deleted = 0

    loop do
      resp = `gh api -H 'Accept: application/vnd.github+json' "/repos/#{repo}/actions/caches?per_page=100&page=#{page}"`
      raise "gh api failed" unless $?.success?

      data = JSON.parse(resp)
      caches = data["actions_caches"]

      old = caches.select { |c| c["last_accessed_at"] < cutoff }
      old.each do |c|
        id = c["id"]
        system("gh api -X DELETE /repos/#{repo}/actions/caches/#{id}")
        deleted += 1
      end

      break if caches.size < 100
      page += 1
    end

    puts "Deleted #{deleted} caches older than #{days} days."
  end

  desc "Publish artifacts as a GitHub Release"
  task :publish, [:tag] do |t, args|
    RubyWasm::Toolchain.check_executable("gh")

    nightly = /^\d{4}-\d{2}-\d{2}-.$/.match?(args[:tag])
    matrix = rake_task_matrix
    files =
      matrix
        .flat_map { |_, entries| entries }
        .map { |entry| "release/#{entry[:artifact_name]}/*" }
    note = nightly ? release_note : ruby_updates_note + release_note
    File.write("release/note.md", note)
    npm_tag = nightly ? "next" : "latest"
    failed =
      matrix[:npm]
        .select { |task| task[:should_publish] }
        .map { |task| task[:artifact_name] }
        .reject do |artifact|
          tarball = Dir.glob("release/#{artifact}/*").first
          tarball && npm_publish(tarball, npm_tag)
        end

    if system("gh", "release", "view", args[:tag], out: File::NULL)
      puts "GitHub release #{args[:tag]} already exists"
    else
      sh %Q(gh release create #{args[:tag]} --title #{args[:tag]} --notes-file release/note.md #{nightly ? "--prerelease" : ""} #{files.join(" ")})
    end

    # Report npm failures last, so that they don't hold back the other packages.
    unless failed.empty?
      message = "Failed to publish to npm: #{failed.join(", ")}"
      raise message unless nightly
      puts "::warning::#{message}"
    end
  end
end
