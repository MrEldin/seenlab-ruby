# frozen_string_literal: true

# SEENLAB_KEY=sl_xxxxxxxxxx ruby -Ilib examples/example.rb

require "seenlab"

seenlab = Seenlab.new(ENV["SEENLAB_KEY"], debug: true)
seenlab.signup("example-customer", country: "DE")
seenlab.track("example-customer", "example event")
# what is left is sent when Ruby exits
