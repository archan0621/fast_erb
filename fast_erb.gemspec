Gem::Specification.new do |spec|
  spec.name = "fast_erb"
  spec.version = "0.3.1"
  spec.summary = "Accelerate ERB rendering, view helpers and repeated partials in Rails"
  spec.authors = ["fast_erb contributors"]
  spec.homepage = "https://github.com/archan0621/fast_erb"
  spec.metadata = {
    "source_code_uri" => spec.homepage,
    "documentation_uri" => "#{spec.homepage}/blob/v#{spec.version}/README.md"
  }
  spec.files = Dir["lib/**/*.rb", "ext/fast_erb/*.{rb,c,h}", "README.md", "docs/*.md"]
  spec.extensions = ["ext/fast_erb/extconf.rb"]
  spec.required_ruby_version = ">= 3.2"
  spec.add_dependency "actionview", "~> 8.1.0"
  spec.add_dependency "railties", "~> 8.1.0"
end
