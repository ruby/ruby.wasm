require "json"
require "open3"
require_relative "ruby_updater"

# Turns new Ruby patch releases into a pull request and then into a release of
# ruby.wasm. Used by .github/workflows/ruby-update.yml.
class RubyUpdateRelease
  RELEASES_JSON = "lib/ruby_wasm/ruby_releases.json"
  ENVIRONMENT = "ruby-release"
  BOT_NAME = "github-actions[bot]"
  BOT_EMAIL = "41898282+github-actions[bot]@users.noreply.github.com"

  # Changes to these files don't affect the published packages.
  UNPUBLISHED =
    %r{
    \A(?:
      \.github/ | docs/ | test/ | rakelib/(?!packaging\.rake) | [^/]+\.md\z |
      Gemfile\z | #{Regexp.escape(RELEASES_JSON)}\z
    )
  }x

  def self.published_files(paths)
    paths.grep_v(UNPUBLISHED)
  end

  def self.title(updates)
    "Update Ruby to #{updates.map(&:to).join(", ")}"
  end

  def self.next_version(tags)
    latest = latest_version(tags)
    major, minor, patch = latest.split(".").map(&:to_i)
    "#{major}.#{minor}.#{patch + 1}"
  end

  def self.latest_version(tags)
    tags.grep(/\A\d+\.\d+\.\d+\z/).max_by { |tag| Gem::Version.new(tag) } or
      raise "No release tag found"
  end

  def self.body(updates, run_url:, unreleased:, included:)
    list =
      updates.map do |update|
        news =
          " ([news](https://www.ruby-lang.org#{update.post}))" if update.post
        "- Ruby #{update.from} → #{update.to}#{news}"
      end
    text = "#{list.join("\n")}\n\nTests: #{run_url}\n"
    return text if unreleased.empty?

    text << "\n`main` also has these unreleased changes:\n\n"
    text << unreleased.map { |commit| "- #{commit}\n" }.join
    text << "\n"
    text << if included
      "They will be released together with this update.\n"
    else
      "So this update is only tested, not released. To release everything " \
        "together, run the \"Update Ruby\" workflow with \"Release other " \
        "changes too\".\n"
    end
  end

  # base:: the branch to update. Only updates of main are really released.
  # force:: test the update again even if it has a pull request already
  # include_unreleased:: release the other changes on the branch too
  def initialize(base:, force: false, include_unreleased: false)
    @base = base
    @head = base == "main" ? "ruby-update" : "#{base}-ruby-update"
    @force = force
    @include_unreleased = include_unreleased
  end

  def propose(updater = RubyUpdater.fetch)
    current = JSON.parse(File.read(RELEASES_JSON))
    open_issues(updater, current)

    updates = updater.updates(current)
    return puts("All Ruby versions are up to date") if updates.empty?
    title = self.class.title(updates)
    puts title

    pulls = pull_requests
    if !@force && (known = pulls.find { |pull| pull["title"] == title })
      return puts("Already proposed: #{known["url"]} (#{known["state"]})")
    end

    updates.each { |update| RubyUpdater.verify_download(update) }
    pull = pulls.find { |candidate| candidate["state"] == "OPEN" }
    base_sha = run("git", "rev-parse", "HEAD").strip
    unreleased = unreleased_commits(base_sha)
    sha = push_update(RubyUpdater.apply(current, updates), title, pull)
    body =
      self.class.body(
        updates,
        run_url: run_url,
        unreleased: unreleased,
        included: @include_unreleased
      )
    number = write_pull_request(pull, title, body)
    cancel_older_runs

    release = unreleased.empty? || @include_unreleased
    summary("#{title}: #{repo_url}/pull/#{number}")
    summary(body)
    output(
      "number" => number,
      "sha" => sha,
      "base-sha" => base_sha,
      "release" => release
    )
  end

  # Merges the tested pull request and starts the release. Can be run again if
  # it fails halfway.
  def release(number:, sha:, base_sha:)
    check_reviewers
    pull = view_pull_request(number)
    unless pull["headRefOid"] == sha
      raise "##{number} has changed since it was tested (#{sha})"
    end

    fetch
    if pull["state"] == "OPEN"
      # The approval was given for what was on the branch back then.
      check_unchanged(base_sha, "origin/#{@base}")
      pull = merge(number, sha)
    end
    raise "##{number} is #{pull["state"]}" unless pull["state"] == "MERGED"

    fetch
    merged = pull.dig("mergeCommit", "oid")
    check_unchanged(merged, "origin/#{@base}")
    tags = run("git", "tag").split
    latest = self.class.latest_version(tags)
    if system("git", "merge-base", "--is-ancestor", merged, latest)
      return summary("##{number} is already released in #{latest}")
    end

    version = self.class.next_version(tags)
    if @base == "main"
      # npm and RubyGems only accept packages from release.yml.
      run(
        *%w[gh workflow run release.yml --ref main -f type=stable],
        "-f",
        "tag-name=#{version}"
      )
      summary(
        "Merged ##{number} and started the release of #{version}: " \
          "#{repo_url}/actions/workflows/release.yml"
      )
    else
      summary("Merged ##{number}. Not releasing #{version} from #{@base}")
    end
  end

  private

  def open_issues(updater, current)
    updater
      .new_series(current)
      .each { |series| open_issue("Add Ruby #{series}", <<~BODY) }
        Ruby #{series} is out, but ruby.wasm has no package for it yet.

        - [ ] Follow [Adding Support for a New Ruby Version](#{repo_url}/blob/main/CONTRIBUTING.md#adding-support-for-a-new-ruby-version)
        - [ ] Publish the first version of the new npm package by hand, then set up trusted publishing for `release.yml`
        - [ ] Add the version to `RUBY_VERSIONS` in `build-gems.yml` once `rb_sys` supports it, and to the matrix in `verify-release.yml`
      BODY
    updater
      .ended_series(current)
      .each { |series| open_issue("Drop Ruby #{series}", <<~BODY) }
        Ruby #{series} has reached its end of life and gets no more updates. ruby.wasm still builds and publishes it.
      BODY
  end

  # A closed issue counts too: somebody has decided about it.
  def open_issue(title, body)
    return puts("Skipping the issue \"#{title}\"") unless @base == "main"
    issues =
      json(
        *%w[gh issue list --state all --limit 100 --json title --search],
        "in:title \"#{title}\""
      )
    return if issues.any? { |issue| issue["title"] == title }
    puts run("gh", "issue", "create", "--title", title, "--body", body)
  end

  # Newest first. Branches with the same name in forks are not ours.
  def pull_requests
    json(
      *%w[gh pr list --state all --limit 100],
      "--head",
      @head,
      "--base",
      @base,
      "--json",
      "number,title,state,url,isCrossRepository"
    ).reject { |pull| pull["isCrossRepository"] }
  end

  def unreleased_commits(sha)
    latest = self.class.latest_version(run("git", "tag").split)
    run("git", "rev-list", "#{latest}..#{sha}")
      .split
      .select { |commit| published_changes("#{commit}^", commit).any? }
      .map { |commit| run("git", "log", "-1", "--format=%s", commit).strip }
  end

  def published_changes(from, to)
    # Without --no-renames, a file moved to docs/ would hide its old path.
    self.class.published_files(
      run("git", "diff", "--no-renames", "--name-only", from, to).split("\n")
    )
  end

  def check_unchanged(from, to)
    changes = published_changes(from, to)
    return if changes.empty?
    raise "#{@base} has changed since this update was tested. " \
            "Run the workflow again. Changed files: #{changes.join(", ")}"
  end

  # Starts over from the base branch, unless somebody has added commits to the
  # open pull request, such as a fix for the new Ruby version.
  def push_update(releases, title, pull)
    run("git", "config", "user.name", BOT_NAME)
    run("git", "config", "user.email", BOT_EMAIL)
    remote_sha = run("git", "ls-remote", "origin", "refs/heads/#{@head}")[/\h+/]
    start = "HEAD"
    if pull && remote_sha
      run("git", "fetch", "origin", remote_sha)
      emails =
        run("git", "log", "--format=%ae", "HEAD..#{remote_sha}").split("\n")
      start = remote_sha if emails.any? { |email| email != BOT_EMAIL }
    end
    run("git", "checkout", "-B", @head, start)
    File.write(RELEASES_JSON, JSON.pretty_generate(releases) + "\n")
    unless system("git", "diff", "--quiet", "--", RELEASES_JSON)
      run("git", "commit", "-m", title, "--", RELEASES_JSON)
    end
    # Fails if somebody pushes at the same time.
    lease = "--force-with-lease=refs/heads/#{@head}:#{remote_sha}"
    run("git", "push", lease, "origin", "HEAD:refs/heads/#{@head}")
    run("git", "rev-parse", "HEAD").strip
  end

  def write_pull_request(pull, title, body)
    if pull
      number = pull["number"].to_s
      run("gh", "pr", "edit", number, "--title", title, "--body", body)
      return number
    end
    url =
      run(
        *%w[gh pr create --base],
        @base,
        "--head",
        @head,
        "--title",
        title,
        "--body",
        body
      )
    url[%r{/pull/(\d+)}, 1] or raise "Unexpected output: #{url}"
  end

  # They may wait for an approval that would no longer have an effect.
  def cancel_older_runs
    runs =
      json(
        *%w[gh run list --workflow ruby-update.yml --limit 50 --branch],
        @base,
        "--json",
        "databaseId,status"
      )
    runs.each do |other|
      id = other["databaseId"].to_s
      next if other["status"] == "completed" || id == ENV["GITHUB_RUN_ID"]
      system("gh", "run", "cancel", id) or puts("::warning::Can't cancel #{id}")
    end
  end

  # GitHub creates a missing environment without any protection.
  def check_reviewers
    environment = json("gh", "api", "repos/#{repo}/environments/#{ENVIRONMENT}")
    rules = environment["protection_rules"].map { |rule| rule["type"] }
    return if rules.include?("required_reviewers")
    raise "The environment #{ENVIRONMENT} has no required reviewers"
  end

  def view_pull_request(number)
    json(*%w[gh pr view --json state,headRefOid,mergeCommit], number.to_s)
  end

  # GitHub sometimes reports an error although it has merged.
  def merge(number, sha)
    system(*%w[gh pr merge --squash --match-head-commit], sha, number.to_s)
    view_pull_request(number)
  end

  def fetch
    refspec = "+refs/heads/#{@base}:refs/remotes/origin/#{@base}"
    run("git", "fetch", "--tags", "origin", refspec)
  end

  def repo = ENV.fetch("GITHUB_REPOSITORY")

  def repo_url = "#{ENV.fetch("GITHUB_SERVER_URL")}/#{repo}"

  def run_url = "#{repo_url}/actions/runs/#{ENV.fetch("GITHUB_RUN_ID")}"

  def output(values)
    File.write(
      ENV.fetch("GITHUB_OUTPUT"),
      values.map { |key, value| "#{key}=#{value}\n" }.join,
      mode: "a"
    )
  end

  def summary(text)
    puts text
    File.write(ENV.fetch("GITHUB_STEP_SUMMARY"), "#{text}\n\n", mode: "a")
  end

  def json(*command) = JSON.parse(run(*command))

  def run(*command)
    output, status = Open3.capture2(*command)
    raise "Failed: #{command.join(" ")}" unless status.success?
    output
  end
end
