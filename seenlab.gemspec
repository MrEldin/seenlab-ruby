require_relative "lib/seenlab/version"

Gem::Specification.new do |s|
  s.name        = "seenlab"
  s.version     = Seenlab::VERSION
  s.summary     = "See the path to money in your product: sign-up, trial, payment. For Rails and any Ruby."
  s.authors     = ["Seenlab"]
  s.homepage    = "https://seenlab.io"
  s.license     = "MIT"
  s.files       = Dir["lib/**/*.rb"] + %w[README.md LICENSE CHANGELOG.md]
  s.required_ruby_version = ">= 2.6"
  s.metadata = {
    "source_code_uri" => "https://github.com/MrEldin/seenlab-ruby",
    "changelog_uri" => "https://github.com/MrEldin/seenlab-ruby/blob/main/CHANGELOG.md",
    "rubygems_mfa_required" => "true"
  }
end
