namespace :ruby do
  desc "Update to the latest patch release of each Ruby version"
  task :update do
    require_relative "ruby_updater"

    path = RubyWasm::CLI::RUBY_RELEASES_PATH
    current = JSON.parse(File.read(path))
    updater = RubyUpdater.fetch

    updates = updater.updates(current)
    updates.each do |update|
      RubyUpdater.verify_download(update)
      puts "Ruby #{update.from} -> #{update.to}"
    end
    current = RubyUpdater.apply(current, updates)
    if updates.empty?
      puts "All Ruby versions are up to date"
    else
      File.write(path, JSON.pretty_generate(current) + "\n")
    end

    updater
      .new_series(current)
      .each { |series| puts "Ruby #{series} is out, but not built yet" }
    updater
      .ended_series(current)
      .each { |series| puts "Ruby #{series} has reached its end of life" }
  end

  # The steps of .github/workflows/ruby-update.yml
  update_release = -> do
    require_relative "ruby_update_release"
    RubyUpdateRelease.new(
      base: ENV.fetch("GITHUB_REF_NAME"),
      force: ENV["GITHUB_EVENT_NAME"] == "workflow_dispatch",
      include_unreleased: ENV["INCLUDE_UNRELEASED"] == "true"
    )
  end

  task(:propose_update) { update_release.call.propose }

  task :release_update, %i[number sha base_sha] do |_, args|
    update_release.call.release(**args.to_h)
  end
end
