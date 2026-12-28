#!/usr/bin/env ruby

gem_home = Gem.paths.home

puts "fixing bundle installed gems in #{gem_home}"

# Install gems from git repos.  This makes the assumption that there is a <gem_name>.gemspec and
# you can simply gem build + gem install the resulting gem, so nothing fancy.  This does not use
# rake install since we need --conservative --minimal-deps in order to not install duplicate gems.
#
bundler_gems_path = File.join(gem_home, "bundler", "gems", "*")
puts "Looking for git gems in: #{bundler_gems_path}"

Dir[bundler_gems_path].each do |gempath|
  puts "Found gem path: #{gempath}"
  matches = File.basename(gempath).match(/.*-[A-Fa-f0-9]{12}/)
  next unless matches

  gemspec_files = Dir[File.join(gempath, "*.gemspec")]
  puts "Found gemspec files: #{gemspec_files.inspect}"

  next if gemspec_files.empty?

  gem_name = File.basename(gemspec_files.first, ".gemspec")
  # FIXME: should strip any valid ruby platform off of the gem_name if it matches

  next unless gem_name

  puts "re-installing #{gem_name}..."

  Dir.chdir(gempath) do
    # Use full path to gem command for Windows compatibility
    gem_cmd = File.join(RbConfig::CONFIG["bindir"], "gem")

    build_cmd = "\"#{gem_cmd}\" build #{gem_name}.gemspec"
    puts "Running: #{build_cmd}"
    raise "gem build failed for #{gem_name}" unless system(build_cmd)

    install_cmd = "\"#{gem_cmd}\" install #{gem_name}*.gem --conservative --minimal-deps --no-document"
    puts "Running: #{install_cmd}"
    raise "gem install failed for #{gem_name}" unless system(install_cmd)
  end

  # Verify the gem was installed using the correct gem command (not PATH's gem)
  gem_cmd = File.join(RbConfig::CONFIG["bindir"], "gem")
  puts "Verifying #{gem_name} installation..."
  # Use --exact to match only the specific gem name (avoids 'chef' matching 'chef-utils')
  installed_gems = `"#{gem_cmd}" list --exact #{gem_name}`.chomp
  if installed_gems.include?(gem_name)
    puts "#{gem_name} installed successfully: #{installed_gems}"
  else
    raise "#{gem_name} installation verification failed!"
  end
end

# Handle default gem conflicts with bundled gems.
# Ruby 3.1.7 ships these as default gems. Remove their default gemspecs so only the newer
# versions remain installed (avoids vulnerable versions and ambiguous multi-version specs).
# default gem => { default: default version to remove, install: version to install }
# When :install is omitted, the version resolved in Gemfile.lock is used.
default_gem_list = {
  resolv: { default: "0.2.1", install: "0.2.3" }, # CVE-2025-24294
  uri: { default: "0.12.4" },
  erb: { default: "2.2.3" },   # CVE-2026-41316
  zlib: { default: "2.1.1" },  # CVE-2026-27820
  cgi: { default: "0.3.7" },   # newer cgi is pulled in by erb
}

lockfile_path = File.expand_path("Gemfile.lock", __dir__)
lockfile = File.read(lockfile_path)

default_gem_list.each do |gem_name, versions|
  version = versions[:default]
  install_version = versions[:install] || lockfile[/^    #{gem_name} \(([^)]+)\)$/, 1]
  raise "#{gem_name} not found in #{lockfile_path}" unless install_version

  puts "Checking #{gem_name} gem installation..."
  gem_info = `gem info #{gem_name}`

  # Check if the old default version exists
  if gem_info.include?("default):") && gem_info.match?(/#{gem_name} \([0-9., ]*#{version}[0-9., ]*\)/)
    puts "Found default #{gem_name} (#{version}), removing gemspec and upgrading..."

    # Windows: Ruby runs from omnibus-toolchain during build, need to check all gem paths
    # Linux/macOS: Extract path directly from gem info output
    if RUBY_PLATFORM =~ /mswin|mingw|windows/
      Gem.path.each do |gem_path|
        gemspec_path = File.join(gem_path, "specifications", "default", "#{gem_name}-#{version}.gemspec")

        if File.exist?(gemspec_path)
          puts "Removing default #{gem_name} gemspec: #{gemspec_path}"
          File.delete(gemspec_path)
        end
      end
    else
      # Extract the default gem path from gem info output
      default_path = gem_info.match(/default\): (.+)$/)[1]

      if default_path
        gemspec_path = File.join(default_path.strip, "specifications", "default", "#{gem_name}-#{version}.gemspec")

        if File.exist?(gemspec_path)
          puts "Removing default #{gem_name} gemspec: #{gemspec_path}"
          File.delete(gemspec_path)
        end
      end
    end

    # Install the newer version to the embedded gem path
    puts "Installing #{gem_name} (#{install_version}) gem to #{gem_home}..."
    system("gem install #{gem_name} -v #{install_version} --install-dir #{gem_home} --no-document") || raise("gem install #{gem_name} failed")
    puts "#{gem_name} gem installed successfully"
  else
    puts "#{gem_name} (#{version}) not found as default gem, skipping"
  end
end
