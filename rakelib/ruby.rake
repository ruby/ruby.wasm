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
      current[update.series] = {
        "version" => update.to,
        "sha256" => update.sha256
      }
      puts "Ruby #{update.from} -> #{update.to}"
    end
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
end
