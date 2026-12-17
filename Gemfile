# frozen_string_literal: true

source 'https://rubygems.org'

gemspec

# Type checking only runs on modern Ruby, so these live here rather than in the gemspec:
# Bundler resolves every gemspec development dependency, and the Ruby 2.5 test job
# (gemfiles/ruby25.gemfile) could not install them.
group :typecheck do
  # rbs is pinned to 3.4.x: steep 1.6.0 hangs on rbs 3.6+ (UntypedFunction)
  gem 'rbs', '~> 3.4.0'
  gem 'steep', '~> 1.6.0'
end
