# frozen_string_literal: true

module Growthbook
  # Extendable class that can be used as the interleave exposure callback.
  # A lambda or any other object that responds to `call` works too.
  class InterleaveExposureCallback
    # Called once per interleaved list, with no deduplication.
    #
    # @param _exposure [Hash] 'timestamp' (milliseconds), 'experimentId',
    #   'rankingId', 'hashAttribute', 'hashValue' and 'items', each item with
    #   'itemId', 'variation', 'position' and 'competitive'
    def on_interleave_exposure(_exposure); end
  end
end
