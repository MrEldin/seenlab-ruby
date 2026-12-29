# frozen_string_literal: true

require_relative "seenlab/version"
require_relative "seenlab/client"

# Seenlab: see the path to money in your product. https://seenlab.io
#
#   SEENLAB = Seenlab.new(ENV["SEENLAB_KEY"])
#   SEENLAB.signup(user.id)
module Seenlab
  # The same as Seenlab::Client.new.
  def self.new(*args, **options)
    Client.new(*args, **options)
  end
end
