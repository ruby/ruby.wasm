require "date"
require "digest"
require "json"
require "net/http"
require "yaml"

# Finds new Ruby releases in the data published by ruby-lang.org.
class RubyUpdater
  SITE_DATA =
    "https://raw.githubusercontent.com/ruby/www.ruby-lang.org/master/_data"
  INDEX = "https://cache.ruby-lang.org/pub/ruby/index.txt"

  Update =
    Struct.new(:series, :from, :to, :url, :sha256, :post, keyword_init: true)

  def self.fetch
    new(
      releases: http_get("#{SITE_DATA}/releases.yml"),
      branches: http_get("#{SITE_DATA}/branches.yml"),
      index: http_get(INDEX)
    )
  end

  def self.http_get(url)
    response = Net::HTTP.get_response(URI(url))
    return response.body if response.is_a?(Net::HTTPSuccess)
    raise "Failed to fetch #{url}: #{response.code}"
  end

  # releases:: releases.yml, the announced releases
  # branches:: branches.yml, the maintenance status of each series
  # index:: index.txt, the files on the download server
  def initialize(releases:, branches:, index:)
    @releases = YAML.safe_load(releases, permitted_classes: [Date])
    @branches = YAML.safe_load(branches, permitted_classes: [Date])
    @index = index.lines.map { |line| line.chomp.split("\t") }
  end

  # current:: the content of ruby_releases.json
  def updates(current)
    current.filter_map do |series, release|
      latest = latest_release(series)
      next unless latest
      from = Gem::Version.new(release["version"])
      next unless Gem::Version.new(latest["version"]) > from
      build_update(series, release["version"], latest)
    end
  end

  # Returns the content of ruby_releases.json after the updates
  def self.apply(current, updates)
    updates.reduce(current) do |releases, update|
      releases.merge(
        update.series => {
          "version" => update.to,
          "sha256" => update.sha256
        }
      )
    end
  end

  # Released series that are newer than all the ones we build
  def new_series(current)
    newest = current.keys.map { |series| Gem::Version.new(series) }.max
    @branches
      .reject { |branch| %w[preview eol].include?(branch["status"]) }
      .map { |branch| branch["name"].to_s }
      .select { |series| Gem::Version.new(series) > newest }
  end

  # Series that we build although they are no longer maintained
  def ended_series(current)
    @branches
      .select { |branch| branch["status"] == "eol" }
      .map { |branch| branch["name"].to_s } & current.keys
  end

  # Checks that the download server really serves the announced file.
  def self.verify_download(update)
    actual = Digest::SHA256.hexdigest(http_get(update.url))
    return if actual == update.sha256
    raise "#{update.url}: sha256 is #{actual}, expected #{update.sha256}"
  end

  private

  # Previews and release candidates don't match the pattern.
  def latest_release(series)
    @releases
      .select { |r| r["version"].match?(/\A#{Regexp.escape(series)}\.\d+\z/) }
      .max_by { |r| Gem::Version.new(r["version"]) }
  end

  def build_update(series, from, release)
    version = release["version"]
    url =
      "https://cache.ruby-lang.org/pub/ruby/#{series}/ruby-#{version}.tar.gz"
    announced = release.dig("sha256", "gz")
    _, _, _, indexed = @index.find { |row| row[1] == url }
    unless announced&.match?(/\A\h{64}\z/) && announced == indexed
      raise "Ruby #{version}: the announced sha256 is #{announced.inspect}, " \
              "but index.txt has #{indexed.inspect}"
    end
    Update.new(
      series:,
      from:,
      to: version,
      url:,
      sha256: announced,
      post: release["post"]
    )
  end
end
