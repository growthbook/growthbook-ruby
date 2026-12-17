# frozen_string_literal: true

module Growthbook
  # One ranker of an interleaving experiment: its key, which is the variation
  # reported on exposures, and its config as authored in GrowthBook.
  class InterleaveRanker
    # @return [String]
    attr_reader :key

    # @return [Object] Usually a Hash with string keys
    attr_reader :config

    def initialize(key, config)
      @key = key
      @config = config
    end

    def ==(other)
      other.is_a?(InterleaveRanker) && other.key == @key && other.config == @config
    end

    alias eql? ==

    def hash
      [@key, @config].hash
    end
  end
end
