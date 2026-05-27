require_relative "lib/llv/version"

Gem::Specification.new do |spec|
  spec.name        = "llv"
  spec.version     = Llv::VERSION
  spec.authors     = ["Jamie Lawrence"]
  spec.email       = ["jamie@ideasasylum.com"]
  spec.summary     = "Local Rails log viewer that groups lines by request or job."
  spec.description = "Tails a Rails development.log, groups lines by request_id or ActiveJob id, " \
                     "and renders a master/detail view in a browser or terminal."
  spec.license     = "MIT"

  spec.required_ruby_version = ">= 3.2"

  spec.files       = Dir["lib/**/*", "bin/*", "README.md"]
  spec.bindir      = "bin"
  spec.executables = ["llv"]
  spec.require_paths = ["lib"]

  spec.add_dependency "sinatra", "~> 4.0"
  spec.add_dependency "puma", "~> 6.0"
  spec.add_dependency "rackup", "~> 2.1"
  spec.add_dependency "listen", "~> 3.9"
  spec.add_dependency "launchy", "~> 3.0"
  spec.add_dependency "bubbletea", "~> 0.1"
  spec.add_dependency "lipgloss", "~> 0.2"
end
