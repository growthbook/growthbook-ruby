# frozen_string_literal: true

require 'securerandom'

module Growthbook
  # Team-draft interleaving: compares two rankers by merging their lists into
  # one and recording which ranker contributed each item. See Context#interleave.
  module Interleave
    FEATURE_PREFIX = '$interleave:'

    # Merges two rankers' lists of item ids. Each round both rankers pick their
    # highest item that isn't placed yet, in the order the block gives for the
    # round: 0 when the first ranker picks first. A shared top is placed once as
    # a tie, and items left after one ranker runs out are not competitive.
    #
    # @param ids_a [Array<String>] The first ranker's item ids, in order
    # @param ids_b [Array<String>] The second ranker's item ids, in order
    # @param max_items [Integer, nil] Caps the result when positive
    # @yieldparam round [Integer]
    # @yieldreturn [Integer] 0 or 1, the ranker that picks first in the round
    # @return [Array<Array(Integer, Integer, Boolean)>] Ranker, index in its list and competitive, per position
    def self.team_draft(ids_a, ids_b, max_items = nil, &first_picker)
      Draft.new([ids_a, ids_b], max_items.is_a?(Integer) && max_items.positive? ? max_items : nil).run(&first_picker)
    end

    # Which ranker picks first in a round: one hash per round, split at the
    # midpoint, so an even coin flip.
    #
    # @return [Integer] 0 or 1
    def self.first_picker(seed, ranking_id, round)
      n = Growthbook::Util.get_hash(seed: seed, value: "#{ranking_id}:#{round}", version: 2) || 0
      n < 0.5 ? 0 : 1
    end

    # The default id of an item: strings and numbers are their own ids, a Hash
    # has 'id' or :id, and other objects have #id. '' when there is none.
    #
    # @return [String]
    def self.default_item_id(item)
      id = if item.is_a?(Hash)
        item.key?('id') ? item['id'] : item[:id]
      elsif scalar_id?(item) || !item.respond_to?(:id)
        item
      else
        item.id
      end
      scalar_id?(id) ? format_id(id) : ''
    end

    # @return [String] A string, symbol or number written as an id. A Float is
    #   written like JavaScript's String(), and an Integer exactly, so 64-bit ids
    #   don't lose digits.
    def self.format_id(id)
      return Growthbook::Util.js_number_to_s(id) if id.is_a?(Float)

      id.to_s
    end

    def self.scalar_id?(value)
      value.is_a?(String) || value.is_a?(Symbol) || value.is_a?(Integer) || value.is_a?(Float)
    end

    # A hash attribute's value as the exposure records it, and whether it
    # identifies a user. Like the JS SDK, nil, false, 0, NaN and '' don't.
    #
    # @return [Array(String, Boolean)]
    def self.hash_value(value)
      case value
      when nil, false then ['', false]
      when String then [value, !value.empty?]
      when Integer, Float then [Growthbook::Util.js_number_to_s(value), !value.zero? && !value.to_f.nan?]
      when Hash then ['[object Object]', true]
      when Array then [value.map { |v| v.nil? ? '' : hash_value(v)[0] }.join(','), true]
      else [value.to_s, true]
      end
    end

    # @return [Boolean] Whether JavaScript treats the value as true
    def self.truthy?(value)
      return false if value.nil? || value == false || value == ''
      return !value.zero? && !value.to_f.nan? if value.is_a?(Integer) || value.is_a?(Float)

      true
    end

    # @return [Hash[String, Array<InterleaveRanker>]]
    def self.rankers(interleavings, features)
      out = {}
      interleavings.each do |key, definition|
        rankers = rankers_of(key, definition, features)
        out[key] = rankers unless rankers.empty?
      end
      out
    end

    # @return [Array<InterleaveRanker>]
    def self.rankers_for_key(interleavings, features, key)
      interleavings.key?(key) ? rankers_of(key, interleavings[key], features) : []
    end

    # A definition that outlived its flag would only ever serve the first ranker
    def self.rankers_of(key, definition, features)
      variations = variations_of(definition)
      return [] unless variations.length == 2 && features.key?(FEATURE_PREFIX + key)

      variations.map { |v| InterleaveRanker.new(v['key'], deep_copy(v['config'])) }
    end

    # @return [Array<Hash>] The definition's rankers, each a Hash
    def self.variations_of(definition)
      variations = definition.is_a?(Hash) ? definition['variations'] : nil
      return [] unless variations.is_a?(Array)

      variations.map { |v| v.is_a?(Hash) ? v : {} }
    end

    # A copy of JSON data, so callers can't change the payload through it
    def self.deep_copy(value)
      case value
      when Hash then value.transform_values { |v| deep_copy(v) }
      when Array then value.map { |v| deep_copy(v) }
      when String then value.dup
      else value
      end
    end

    # JSON data with string keys, e.g. from JSON.parse(symbolize_names: true)
    def self.stringify(value)
      case value
      when Hash then value.each_with_object({}) { |(k, v), out| out[k.to_s] = stringify(v) }
      when Array then value.map { |v| stringify(v) }
      else value
      end
    end

    private_class_method :rankers_of, :scalar_id?

    # internal use only
    # One team draft over two rankers' lists of ids
    class Draft
      def initialize(lists, max_items)
        @lists = lists
        @max_items = max_items
        @picks = []
        @taken = {}
        @cursors = [0, 0]
      end

      def run
        round = 0
        loop do
          a = next_index(0)
          b = next_index(1)
          return leftovers(a.nil? ? 1 : 0, a.nil? ? b : a) if a.nil? || b.nil?

          first = yield(round) == 1 ? 1 : 0
          first_index, second_index = first == 1 ? [b, a] : [a, b]
          if @lists[0][a] == @lists[1][b]
            # A shared top is placed once and credited to neither ranker, so the
            # two items placed below are always distinct
            return @picks if capped?(1)

            place(first, first_index, false)
            @cursors[1 - first] = second_index + 1
          elsif capped?(2)
            # An earlier tie can leave a single slot. Filling it beats returning
            # a short list, and non-competitive keeps the fill out of the analysis.
            place(first, first_index, false) unless capped?(1)
            return @picks
          else
            place(first, first_index, true)
            place(1 - first, second_index, true)
          end
          round += 1
        end
      end

      private

      # One ranker is out of items. The other's remainder isn't competitive.
      def leftovers(ranker, index)
        # @type var current: Integer?
        current = index
        until current.nil? || capped?(1)
          place(ranker, current, false)
          current = next_index(ranker)
        end
        @picks
      end

      # The index of the ranker's highest item that isn't placed, or nil
      def next_index(ranker)
        list = @lists[ranker]
        cursor = @cursors[ranker]
        cursor += 1 while cursor < list.length && @taken.key?(list[cursor])
        @cursors[ranker] = cursor
        cursor < list.length ? cursor : nil
      end

      def place(ranker, index, competitive)
        @taken[@lists[ranker][index]] = true
        @cursors[ranker] = index + 1
        @picks << [ranker, index, competitive]
      end

      # A round places two items, so it can't be run with one slot left
      def capped?(count)
        max_items = @max_items
        !max_items.nil? && @picks.length + count > max_items
      end
    end

    # internal use only
    # One Context#interleave call
    class Runner
      def initialize(context, key:, fallback_config:, ranking_id:, enabled:, max_items:, get_item_id:, parallel:, get_list:)
        @context = context
        @key = key
        @fallback_config = fallback_config
        @ranking_id = ranking_id.nil? || ranking_id.to_s.empty? ? SecureRandom.uuid : ranking_id.to_s
        @enabled = enabled
        @max_items = max_items.is_a?(Integer) && max_items.positive? ? max_items : nil
        @get_item_id = get_item_id
        @parallel = parallel
        @get_list = get_list
      end

      def call
        definition = @context.interleavings[@key]
        @variations = Interleave.variations_of(definition)

        # QA mode and a disabled context stop experiments
        return serve(@variations.empty? ? nil : 0, :disabled) if @enabled == false || !@context.enabled || @context.qa_mode
        return serve(nil, :no_experiment) unless @variations.length == 2

        flag = @context.eval_feature(FEATURE_PREFIX + @key).value
        hash_attribute = definition['hashAttribute'].to_s
        hash_value, has_hash_value = Interleave.hash_value(@context.attributes[hash_attribute])
        unless flag.is_a?(Hash) && Interleave.truthy?(flag['interleave'])
          # Without the hash attribute the flag's rule is skipped too, and the
          # missing attribute is the cause worth reporting
          reason = has_hash_value ? :not_targeted : :no_hash_attribute
          # A flag that isn't interleaving serves its value, a ranker's key
          return serve(flag.is_a?(String) ? variation_index(flag) : 0, reason)
        end
        return serve(0, :no_hash_attribute) unless has_hash_value

        lists, error = fetch_lists
        if error
          # A broken ranker shouldn't take the other one's list down with it
          warn("GrowthBook: interleave ranker #{variation_key(1).inspect} of #{@key.inspect} raised #{error.class}, serving the first ranker")
          return not_interleaved(variation_key(0), :ranker_failed, lists[0])
        end

        ids = lists.map { |list| list.map { |item| item_id(item) } }
        if ids.any? { |list| list.any?(&:empty?) }
          warn("GrowthBook: interleave needs an id for every item of #{@key.inspect}, serving the first ranker")
          return not_interleaved(variation_key(0), :no_item_id, lists[0])
        end

        interleaved(definition, lists, ids, hash_attribute, hash_value)
      end

      def self.warn_no_consumer
        return if @warned_no_consumer

        @warned_no_consumer = true
        warn('GrowthBook: interleave exposures are not being recorded, set on_interleave_exposure')
      end

      private

      # Drafts the list, reports the exposure and returns the result
      def interleaved(definition, lists, ids, hash_attribute, hash_value)
        seed = definition['seed'].to_s
        picks = Interleave.team_draft(ids[0], ids[1], @max_items) { |round| Interleave.first_picker(seed, @ranking_id, round) }
        items = []
        meta = []
        picks.each_with_index do |(ranker, index, competitive), position|
          items << lists[ranker][index]
          meta << {
            'itemId'      => ids[ranker][index],
            'variation'   => variation_key(ranker),
            'position'    => position,
            'competitive' => competitive
          }
        end

        tracking_key = definition['trackingKey']
        report(
          'timestamp'     => (Time.now.to_f * 1000).to_i,
          'experimentId'  => tracking_key,
          'rankingId'     => @ranking_id,
          'hashAttribute' => hash_attribute,
          'hashValue'     => hash_value,
          'items'         => meta
        )

        InterleaveResult.new(
          result: items,
          in_experiment: true,
          ranking_id: @ranking_id,
          tracking_props: { 'experiment_id' => tracking_key, 'ranking_id' => @ranking_id }
        )
      end

      def variation_key(index)
        @variations[index]['key']
      end

      def variation_index(key)
        @variations.index { |v| v['key'] == key }
      end

      # Serves one ranker's list, or the fallback config's for nil
      def serve(index, reason)
        return not_interleaved(nil, reason, list_for(@fallback_config)) if index.nil?

        not_interleaved(variation_key(index), reason, list_for(Interleave.deep_copy(@variations[index]['config'])))
      end

      def not_interleaved(variation, reason, items)
        InterleaveResult.new(result: cap(items), in_experiment: false, ranking_id: @ranking_id, variation: variation, reason: reason)
      end

      def cap(items)
        max_items = @max_items
        max_items.nil? ? items : items.first(max_items)
      end

      def list_for(config)
        list = @get_list.call(config)
        raise TypeError, "interleave block must return an Array, got #{list.class}" unless list.is_a?(Array)

        list
      end

      # Both rankers' lists, and the second ranker's error. The first ranker's
      # error is raised: it is the default, so nothing is left to serve.
      def fetch_lists
        control = Interleave.deep_copy(@variations[0]['config'])
        treatment = Interleave.deep_copy(@variations[1]['config'])
        return fetch_in_parallel(control, treatment) if @parallel

        first = list_for(control)
        second, error = settle(treatment)
        [[first, second || []], error]
      end

      def fetch_in_parallel(control, treatment)
        thread = Thread.new do
          Thread.current.report_on_exception = false
          settle(treatment)
        end
        finished = false
        begin
          first = list_for(control)
          finished = true
        ensure
          # Nothing is served without the first list, so the second ranker is
          # stopped rather than waited for, e.g. past a Timeout
          thread.kill unless finished
        end
        second, error = thread.value
        [[first, second || []], error]
      end

      def settle(config)
        [list_for(config), nil]
      rescue StandardError => e
        [nil, e]
      end

      def item_id(item)
        return Interleave.default_item_id(item) if @get_item_id.nil?

        id = @get_item_id.call(item)
        id.nil? ? '' : Interleave.format_id(id)
      end

      # Exposure logging must never break serving
      def report(exposure)
        callback = @context.on_interleave_exposure
        if callback.respond_to?(:on_interleave_exposure)
          callback.on_interleave_exposure(exposure)
        elsif callback.respond_to?(:call)
          callback.call(exposure)
        else
          Runner.warn_no_consumer
        end
      rescue StandardError => e
        warn("GrowthBook: interleave exposure callback raised #{e.class}")
      end
    end
  end
end
