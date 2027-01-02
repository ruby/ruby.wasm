require "json"
require "optparse"
require "rbconfig"

module RubyWasm
  class CLI
    def initialize(stdout:, stderr:)
      @stdout = stdout
      @stderr = stderr
    end

    def run(args)
      available_commands = %w[build pack]
      parser =
        OptionParser.new do |opts|
          opts.banner = <<~USAGE
          Usage: rbwasm [options...] [command]

          Available commands: #{available_commands.join(", ")}
        USAGE
          opts.version = RubyWasm::VERSION
          opts.on("-h", "--help", "Prints this help") do
            @stderr.puts opts
            exit
          end
          opts.on("--log-level LEVEL", "Log level") do |level|
            RubyWasm.log_level = level.to_sym
          end
        end
      parser.order!(args)

      command = args.shift
      case command
      when "build"
        build(args)
      when "pack"
        pack(args)
      else
        @stderr.puts "Unknown command: #{command}"
        @stderr.puts parser
        exit
      end
    end

    def build(args)
      # @type var options: cli_options
      options = {
        save_temps: false,
        remake: false,
        reconfigure: false,
        clean: false,
        ruby_version: "3.3",
        target_triplet: "wasm32-unknown-wasip1",
        profile: "full",
        stdlib: true,
        without_stdlib_components: [],
        dest_dir: nil,
        disable_gems: false,
        gem_extensions: {},
        gemfile: nil,
        patches: [],
      }
      OptionParser
        .new do |opts|
          opts.banner = "Usage: rbwasm build [options]"
          opts.on("-h", "--help", "Prints this help") do
            @stdout.puts opts
            exit
          end

          opts.on("--save-temps", "Save temporary files") do
            options[:save_temps] = true
          end

          opts.on("--ruby-version VERSION", "Ruby version") do |version|
            options[:ruby_version] = version
          end

          opts.on("--target TRIPLET", "Target triplet") do |triplet|
            options[:target_triplet] = triplet
          end

          opts.on(
            "--build-profile PROFILE",
            "Build profile. full or minimal"
          ) { |profile| options[:profile] = profile }

          opts.on("--remake", "Re-execute make for Ruby") do
            options[:remake] = true
          end

          opts.on("--reconfigure", "Re-execute configure for Ruby") do
            options[:reconfigure] = true
          end

          opts.on("--clean", "Clean build artifacts") { options[:clean] = true }

          opts.on("-o", "--output FILE", "Output file") do |file|
            options[:output] = file
          end

          opts.on("--[no-]stdlib", "Include stdlib") do |stdlib|
            options[:stdlib] = stdlib
          end

          opts.on("--without-stdlib COMPONENT", "Exclude stdlib component") do |component|
            options[:without_stdlib_components] << component
          end

          opts.on(
            "--gem-extensions GEM=PATH[,PATH...]",
            "Replace a gem's static extensions with gem-relative extconf.rb paths.",
            "Use GEM= to skip all its extensions. Last setting per gem wins."
          ) do |value|
            name, paths = value.split("=", 2)
            raise OptionParser::InvalidArgument, value if !name || name.empty? || !paths
            extensions = paths.split(",", -1)
            extensions.each do |path|
              if File.absolute_path?(path) || path.split("/").include?("..") || File.basename(path) != "extconf.rb"
                raise OptionParser::InvalidArgument, path
              end
            end
            options[:gem_extensions][name] = extensions
          end

          opts.on("--disable-gems", "Disable gems") do
            options[:disable_gems] = true
          end

          opts.on("--dest-dir PATH", "(Experimental) Destination directory") do |path|
            options[:dest_dir] = path
          end

          opts.on("-p", "--patch PATCH", "Apply a patch") do |patch|
            options[:patches] << patch
          end

          opts.on("--format FORMAT", "Output format") do |format|
            options[:format] = format
          end

          opts.on("--print-ruby-cache-key", "Print Ruby cache key") do
            options[:print_ruby_cache_key] = true
          end
        end
        .parse!(args)

      __skip__ = if defined?(Bundler)
        Bundler.settings.temporary(force_ruby_platform: true) do
          do_build_with_force_ruby_platform(options)
        end
      else
        do_build_with_force_ruby_platform(options)
      end
    end

    def do_build_with_force_ruby_platform(options)
      verbose = RubyWasm.logger.level == :debug
      executor = RubyWasm::BuildExecutor.new(verbose: verbose)

      packager = self.derive_packager(options)

      if options[:print_ruby_cache_key]
        self.do_print_ruby_cache_key(packager)
        exit
      end

      unless options[:output]
        @stderr.puts "Output file is not specified"
        exit 1
      end

      require "tmpdir"

      if dest_dir = options[:dest_dir]
        self.do_build(executor, dest_dir, packager, options)
      elsif options[:save_temps]
        tmpdir = Dir.mktmpdir
        self.do_build(executor, tmpdir, packager, options)
        @stderr.puts "Temporary files are saved to #{tmpdir}"
        exit
      else
        Dir.mktmpdir do |tmpdir|
          self.do_build(executor, tmpdir, packager, options)
        end
      end
    end

    def pack(args)
      self.require_extension
      RubyWasmExt::WasiVfs.run_cli([$0, "pack", *args])
    end

    private

    def build_config(options)
      # @type var config: Packager::build_config
      config = compute_build_alias(options)
      config[:target] = options[:target_triplet]
      case options[:profile]
      when "full"
        config[:default_exts] = config[:all_default_exts] || ""
        env_additional_exts = ENV["RUBY_WASM_ADDITIONAL_EXTS"] || ""
        unless env_additional_exts.empty?
          config[:default_exts] += "," + env_additional_exts
        end
      when "minimal"
        config[:default_exts] = ""
      else
        RubyWasm.logger.error "Unknown profile: #{options[:profile]} (available: full, minimal)"
        exit 1
      end
      config[:suffix] = "-#{options[:profile]}"
      config
    end

    def compute_build_alias(options)
      src_name = options[:ruby_version]
      aliases = self.class.build_config_aliases(root)
      config = aliases[src_name]
      if config.nil?
        if File.directory?(src_name)
          # Treat as a local source if the given name is a source directory.
          RubyWasm.logger.debug "Using local source: #{src_name}"
          if options[:patches].any?
            RubyWasm.logger.warn "Patches specified through --patch are ignored for local sources"
          end
          # FIXME: We should have a way to specify extensions to be included by users.
          # For now, assume all default extensions available in the head revision are available.
          # @type var patches: Array[String]
          patches = []
          return(
            {
              name: "local",
              src: {
                name: "local",
                type: "local",
                path: src_name,
                patches: patches
              },
              all_default_exts: RubyWasm::Packager::ALL_DEFAULT_EXTS,
              wasi_sdk_version: aliases.fetch("head").fetch(:wasi_sdk_version)
            }
          )
        end
        # Otherwise, it's an unknown source.
        raise(
          "Unknown Ruby source: #{src_name} (available: #{aliases.keys.join(", ")} or a local directory)"
        )
      end
      # Apply user-specified patches in addition to bundled patches.
      config[:src][:patches].concat(options[:patches])
      config
    end

    # The Ruby releases to build. `rake ruby:update` updates this file.
    RUBY_RELEASES_PATH = File.expand_path("../ruby_releases.json", __FILE__)

    def self.tarball_source(series)
      release = JSON.parse(File.read(RUBY_RELEASES_PATH)).fetch(series)
      {
        type: "tarball",
        url:
          "https://cache.ruby-lang.org/pub/ruby/#{series}/ruby-#{release["version"]}.tar.gz",
        sha256: release["sha256"]
      }
    end

    # Retrieves the alias definitions for the Ruby sources.
    def self.build_config_aliases(root)
      # @type var aliases: Array[RubyWasm::Packager::build_source]
      aliases = [
        {
          name: "head",
          src: {
            type: "github",
            repo: "ruby/ruby",
            rev: "master"
          },
          all_default_exts: RubyWasm::Packager::ALL_DEFAULT_EXTS,
          wasi_sdk_version: "24.0"
        },
        {
          name: "4.1",
          src: tarball_source("4.1"),
          all_default_exts:
            "cgi/escape,continuation,coverage,date,digest/blake3,digest/bubblebabble,digest,digest/crc32,digest/md5,digest/rmd160,digest/sha1,digest/sha2,etc,fcntl,json,json/generator,json/parser,objspace,psych,rbconfig/sizeof,ripper,stringio,strscan,zlib,openssl",
          wasi_sdk_version: "24.0"
        },
        {
          name: "4.0",
          src: tarball_source("4.0"),
          all_default_exts:
            "cgi/escape,continuation,coverage,date,digest/bubblebabble,digest,digest/md5,digest/rmd160,digest/sha1,digest/sha2,etc,fcntl,json,json/generator,json/parser,objspace,pathname,psych,rbconfig/sizeof,ripper,stringio,strscan,monitor,zlib,openssl",
          wasi_sdk_version: "24.0"
        },
        {
          name: "3.4",
          src: tarball_source("3.4"),
          all_default_exts:
            "cgi/escape,continuation,coverage,date,digest/bubblebabble,digest,digest/md5,digest/rmd160,digest/sha1,digest/sha2,etc,fcntl,json,json/generator,json/parser,objspace,pathname,psych,rbconfig/sizeof,ripper,stringio,strscan,monitor,zlib,openssl",
          wasi_sdk_version: "22.0"
        },
        {
          name: "3.3",
          src: tarball_source("3.3"),
          all_default_exts:
            "bigdecimal,cgi/escape,continuation,coverage,date,dbm,digest/bubblebabble,digest,digest/md5,digest/rmd160,digest/sha1,digest/sha2,etc,fcntl,fiber,gdbm,json,json/generator,json/parser,nkf,objspace,pathname,psych,racc/cparse,rbconfig/sizeof,ripper,stringio,strscan,monitor,zlib,openssl",
          wasi_sdk_version: "22.0"
        }
      ]

      # Set the name in the source config.
      aliases.each { |config| config[:src][:name] = config[:name] }

      # Apply bundled and user-specified `<root>/patches` directories.
      aliases.each do |config|
        patches_dirs = [bundled_patches_path, File.join(root, "patches")]
        config[:src][:patches] = patches_dirs
          .flat_map do |patches_dir|
            Dir[File.join(patches_dir, config[:name], "*.patch")].map do |p|
              File.expand_path(p)
            end
          end
          .uniq
      end

      aliases_by_name = aliases.to_h { |config| [config[:name], config] }

      # Pin the revisions based on build_manifest.json if available.
      build_manifest = File.join(root, "build_manifest.json")
      if File.exist?(build_manifest)
        begin
          manifest = JSON.parse(File.read(build_manifest))
          manifest["ruby_revisions"].each do |name, rev|
            source = aliases_by_name[name][:src]
            next unless source[:type] == "github"
            # @type var source: RubyWasm::Packager::build_source_github
            source[:rev] = rev
          end
        rescue StandardError => e
          RubyWasm.logger.warn "Failed to load build_manifest.json: #{e}"
          raise e
        end
      end
      aliases_by_name
    end

    # Retrieves the root directory of the Ruby project.
    def root
      __skip__ =
        @root ||=
          begin
            if explicit = ENV["RUBY_WASM_ROOT"]
              File.expand_path(explicit)
            elsif defined?(Bundler)
              Bundler.root
            else
              Dir.pwd
            end
          rescue Bundler::GemfileNotFound
            Dir.pwd
          end
    end

    # Path to the directory containing the bundled patches, which is shipped
    # as part of ruby_wasm gem to backport fixes or try experimental features
    # before landing them to the ruby/ruby repository.
    def self.bundled_patches_path
      dir = __dir__
      raise "Unexpected directory structure, no __dir__!??" unless dir
      lib_source_root = File.join(dir, "..", "..")
      File.join(lib_source_root, "patches")
    end

    def derive_packager(options)
      __skip__ = definition = nil
      features = RubyWasm::FeatureSet.derive_from_env
      if !options[:gem_extensions].empty? && features.support_dynamic_linking?
        raise OptionParser::InvalidArgument, "--gem-extensions requires static linking"
      end
      # The head ruby & dynamic linking uses "bundle" command to build gems instead of in-process integration.
      use_in_process_gem_building = !(options[:ruby_version] == "head" && features.support_dynamic_linking?)
      __skip__ = if defined?(Bundler) && !options[:disable_gems] && use_in_process_gem_building
        begin
          # Silence Bundler UI if --print-ruby-cache-key is specified not to bother the JSON output.
          level = options[:print_ruby_cache_key] ? :silent : Bundler.ui.level
          old_level = Bundler.ui.level
          Bundler.ui.level = level
          definition = Bundler.definition
        ensure
          Bundler.ui.level = old_level
        end
      end
      RubyWasm.logger.info "Using Gemfile: #{definition.gemfiles.map(&:to_s).join(", ")}" if definition
      RubyWasm::Packager.new(
        root, build_config(options), definition,
        features: features,
        gem_extensions: options[:gem_extensions],
      )
    end

    def do_print_ruby_cache_key(packager)
      ruby_core_build = packager.ruby_core_build
      require "digest"
      digest = Digest::SHA256.new
      # The build system key is used to invalidate the cache when the build system is updated.
      build_system_key = 1
      digest.update(build_system_key.to_s)
      ruby_core_build.cache_key(digest)
      hexdigest = digest.hexdigest
      require "json"
      @stdout.puts JSON.generate(
                     hexdigest: hexdigest,
                     artifact: ruby_core_build.artifact
                   )
    end

    def do_build(executor, tmpdir, packager, options)
      self.require_extension
      wasm_bytes = packager.package(executor, tmpdir, options)
      RubyWasm.logger.info "Size: #{SizeFormatter.format(wasm_bytes.size)}"
      case options[:output]
      when "-"
        @stdout.write wasm_bytes
      else
        File.binwrite(options[:output], wasm_bytes)
        RubyWasm.logger.debug "Wrote #{options[:output]}"
      end
    end

    def require_extension
      # Tries to require the extension for the given Ruby version first
      begin
        RUBY_VERSION =~ /(\d+\.\d+)/
        require_relative "#{Regexp.last_match(1)}/ruby_wasm.so"
      rescue LoadError
        require_relative "ruby_wasm.so"
      end
    end
  end
end
