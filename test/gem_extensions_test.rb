require "test-unit"
require "tmpdir"
require_relative "../lib/ruby_wasm"
require_relative "../lib/ruby_wasm/cli"

class GemExtensionsTest < Test::Unit::TestCase
  class CLI < RubyWasm::CLI
    def do_build_with_force_ruby_platform(options)
      derive_packager(options)
    end
  end

  def build(*values)
    args = values.flat_map { |value| ["--gem-extensions", value] }
    CLI.new(stdout: $stdout, stderr: $stderr).build(args)
  end

  def test_overrides_are_per_gem_and_last_setting_wins
    Dir.mktmpdir do |dir|
      paths = %w[generator/extconf.rb parser/extconf.rb]
      paths.each do |path|
        Dir.mkdir(File.join(dir, File.dirname(path)))
        File.write(File.join(dir, path), "")
      end
      spec = Struct.new(:name, :full_name, :full_gem_path, :extensions)
      json = spec.new("json", "json-1", dir, paths)
      racc = spec.new("racc", "racc-1", dir, ["extconf.rb"])
      packager = build("json=", "racc=", "json=#{paths.join(",")}")
      assert_equal [], packager.extensions_for(racc)
      assert_equal paths, packager.extensions_for(json)
      assert_equal ["extconf.rb"], build.extensions_for(racc)

      names = paths.map do |path|
        selected = build("json=#{path}")
        selected.define_singleton_method(:specs) { [json] }
        strategy = RubyWasm::Packager::Core::StaticLinking.new(selected)
        assert_equal [[json, [path]]], strategy.specs_with_extensions
        strategy.name
      end
      assert_not_equal(*names)
      assert_raise(ArgumentError) { build("json=missing/extconf.rb").extensions_for(json) }
    end
  end

  def test_invalid_arguments
    ([""] + %w[racc =extconf.rb racc=../extconf.rb racc=/extconf.rb racc=extconf.rb,]).each do |value|
      assert_raise(OptionParser::InvalidArgument) { build(value) }
    end
  end
end
