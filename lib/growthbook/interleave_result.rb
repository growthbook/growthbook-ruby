# frozen_string_literal: true

module Growthbook
  # The outcome of Growthbook::Context#interleave
  class InterleaveResult
    # @return [Array] The list to show, in order. Don't re-sort or filter it.
    attr_reader :result

    # @return [String, nil] The key of the ranker whose list was served when it
    #   was not interleaved. nil when interleaved, or when the fallback config was used.
    attr_reader :variation

    # @return [Symbol, nil] Why the list was not interleaved, nil when it was:
    #   :disabled, :no_experiment, :not_targeted, :no_hash_attribute, :ranker_failed or :no_item_id
    attr_reader :reason

    # @return [String] The ranking id that seeded the draft
    attr_reader :ranking_id

    # @return [Hash[String, String]] 'experiment_id' and 'ranking_id' to send with
    #   engagement events on the list. Empty when it was not interleaved.
    attr_reader :tracking_props

    def initialize(result:, in_experiment:, ranking_id:, variation: nil, reason: nil, tracking_props: {})
      @result = result
      @in_experiment = in_experiment
      @ranking_id = ranking_id
      @variation = variation
      @reason = reason
      @tracking_props = tracking_props
    end

    # @return [Boolean] true when the list was interleaved from both rankers
    def in_experiment?
      @in_experiment
    end

    alias in_experiment in_experiment?

    # The properties to log with an engagement event on one item of the list,
    # e.g. a click: the item's id and, when the list was interleaved, the
    # experiment and ranking ids the analysis joins on.
    #
    # @param item_id [String]
    # @return [Hash[String, String]]
    def event_properties(item_id)
      { 'item_id' => item_id.to_s }.merge(@tracking_props)
    end
  end
end
