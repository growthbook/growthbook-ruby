# frozen_string_literal: true

require 'set'

module Growthbook
  # Context object passed into the GrowthBook constructor.
  class Context # rubocop:disable Metrics/ClassLength
    # @return [true, false] Switch to globally disable all experiments. Default true.
    attr_accessor :enabled

    # @return [String] The URL of the current page
    attr_accessor :url

    # @return [true, false, nil] If true, random assignment is disabled and only explicitly forced variations are used.
    attr_accessor :qa_mode

    # @return [Growthbook::TrackingCallback] An object that responds to `on_experiment_viewed(GrowthBook::InlineExperiment, GrowthBook::InlineExperimentResult)`
    attr_accessor :listener

    # @return [Growthbook::FeatureUsageCallback] An object that responds to `on_feature_usage(String, Growthbook::FeatureResult)`
    attr_accessor :on_feature_usage

    # @return [Growthbook::InterleaveExposureCallback, #call, nil] Called once per interleaved list
    #   with the exposure Hash, see #interleave
    attr_accessor :on_interleave_exposure

    # @return [Hash] Map of user attributes that are used to assign variations
    attr_reader :attributes

    # @return [Hash] Feature definitions (usually pulled from an API or cache)
    attr_reader :features

    # @return [Hash] Force specific experiments to always assign a specific variation (used for QA)
    attr_reader :forced_variations

    # @return [Hash[String, Growthbook::InlineExperimentResult]] Tracked impressions
    attr_reader :impressions

    # @return [Hash[String, Any]] Forced feature values
    attr_reader :forced_features

    # @return [Hash[String, Array]] Saved groups, used by the $inGroup/$notInGroup operators
    attr_reader :saved_groups

    # @return [Hash[String, Hash]] Interleaving experiment definitions, keyed by experiment key
    attr_reader :interleavings

    # @return [Array<String>, nil] The remote saved groups the user is in, resolved by the app.
    #   nil means unresolved, which is not the same as no groups: rules using remote
    #   groups then fail, "not in group" included. See #add_remote_saved_groups.
    attr_reader :remote_group_ids

    # @return [Growthbook::StickyBucketService] Sticky bucket service for sticky bucketing
    attr_reader :sticky_bucket_service

    # @return [String] The attributes that identify users. If omitted, this will be inferred from the feature definitions
    attr_reader :sticky_bucket_identifier_attributes

    # @return [String] The attributes that are used to assign sticky buckets
    attr_reader :sticky_bucket_assignment_docs

    # @return [Boolean] If true, the context is using derived sticky bucket attributes
    attr_reader :using_derived_sticky_bucket_attributes

    # @return [Hash[String, String]] The attributes that are used to assign sticky buckets
    attr_reader :sticky_bucket_attributes

    def initialize(options = {})
      @features = {}
      @attributes = {}
      @forced_variations = {}
      @forced_features = {}
      @attributes = {}
      @enabled = true
      @impressions = {}
      @sticky_bucket_assignment_docs = {}
      @saved_groups = {}
      @interleavings = {}
      @remote_group_ids = nil

      features = {}
      attributes = {}
      remote_group_ids = nil
      decryption_key = nil
      interleave_options = {}

      symbolized_options = options.transform_keys(&:to_sym)

      symbolized_options.each do |key, value|
        case key
        when :enabled
          @enabled = value
        when :attributes
          attributes = value
        when :url
          @url = value
        when :decryption_key
          decryption_key = value
        when :encrypted_features
          decrypted = decrypted_features_from_options(symbolized_options)
          features = decrypted unless decrypted.nil?
        when :features
          features = value
        when :forced_variations, :forcedVariations
          self.forced_variations = value
        when :forced_features
          self.forced_features = value
        when :qa_mode, :qaMode
          @qa_mode = value
        when :listener
          @listener = value
        when :on_feature_usage
          @on_feature_usage = value
        when :on_interleave_exposure
          @on_interleave_exposure = value
        when :interleavings, :encrypted_interleavings
          interleave_options[key] = value
        when :sticky_bucket_service
          @sticky_bucket_service = value
        when :sticky_bucket_identifier_attributes
          @sticky_bucket_identifier_attributes = value
        when :saved_groups, :savedGroups
          @saved_groups = value || {}
        when :remote_group_ids, :remoteGroupIds
          remote_group_ids = value
        else
          warn("Unknown context option: #{key}")
        end
      end

      self.interleavings = interleave_options[:interleavings]
      encrypted_interleavings = interleave_options[:encrypted_interleavings]
      if encrypted_interleavings
        # Undecryptable interleavings leave the plain ones, as FeatureRepository does
        decrypted = decrypted_interleavings(encrypted_interleavings, decryption_key)
        self.interleavings = decrypted unless decrypted.nil?
      end
      @using_derived_sticky_bucket_attributes = !@sticky_bucket_identifier_attributes
      self.attributes = attributes
      self.remote_group_ids = remote_group_ids
      self.features = features
    end

    def features=(features)
      @features = {}

      return if features.nil?

      features.each do |k, v|
        # Convert to a Feature object if it's not already
        v = Growthbook::Feature.new(v) unless v.is_a? Growthbook::Feature

        @features[k.to_s] = v
      end

      refresh_sticky_buckets
    end

    def attributes=(attrs)
      @attributes = stringify_keys(attrs || {})
      @condition_attributes = RemoteSavedGroups.with_ids(@attributes, @remote_group_ids)

      refresh_sticky_buckets
    end

    # Sets the remote saved groups the user is in. A remote saved group keeps its
    # members outside the payload, so the app resolves the user's groups and passes
    # their ids here, or uses #add_remote_saved_groups. Conditions read them as the
    # `__gb_remoteGroupIds` attribute, over any value the attributes set for it.
    #
    # Pass nil while the groups are unresolved: rules that use remote groups then
    # fail, including "not in group". Don't pass [] for that: it means "in no
    # group", so "not in group" rules match.
    #
    # @param ids [Array<String>, nil]
    def remote_group_ids=(ids)
      @remote_group_ids = ids&.map(&:to_s)
      @condition_attributes = RemoteSavedGroups.with_ids(@attributes, @remote_group_ids)
    end

    def saved_groups=(saved_groups)
      @saved_groups = saved_groups || {}
    end

    # @param interleavings [Hash, nil] The payload's `interleavings` section
    def interleavings=(interleavings)
      @interleavings = interleavings.is_a?(Hash) ? Growthbook::Interleave.stringify(interleavings) : {}
    end

    # Looks up the user's remote saved groups with resolver and sets them as
    # #remote_group_ids. Leaves the context unchanged when the payload has no
    # remote groups or the resolver raises.
    #
    # Requires a saved group references v2 payload for the group metadata. With
    # inline/v1 payloads, resolve membership in the app and set #remote_group_ids
    # directly instead.
    #
    # @param resolver [#call] Called with the attributes the payload's remote groups
    #   use (keyed by attributeKey) and the groups (hashes with 'id', 'attributeKey'
    #   and, for a derived group, 'valuesFrom'). Returns the ids of the groups the
    #   user is in. See Growthbook::RedisResolver.
    # @return [Growthbook::Context] self
    def add_remote_saved_groups(resolver)
      saved_groups = @saved_groups
      # No remote entries doesn't mean no remote rules: payloads for SDKs without
      # remote support check __gb_remoteGroupIds directly. Leaving it unset makes
      # those rules fail closed; [] would let every "not in group" rule match.
      return self if RemoteSavedGroups.groups(saved_groups).empty?

      ids = RemoteSavedGroups.resolve(@attributes, saved_groups, resolver)
      # A new payload set during the lookup can add groups the result doesn't
      # cover, and a missing group would pass "not in group" rules. Look up once
      # more for the new payload.
      unless @saved_groups.equal?(saved_groups)
        return self if RemoteSavedGroups.groups(@saved_groups).empty?

        ids = RemoteSavedGroups.resolve(@attributes, @saved_groups, resolver)
      end
      self.remote_group_ids = ids
      self
    rescue StandardError => e
      # The class only: messages can hold attribute values, such as a Redis key
      warn("GrowthBook: could not resolve remote saved groups (#{e.class})")
      self
    end

    def forced_variations=(forced_variations)
      @forced_variations = stringify_keys(forced_variations || {})
    end

    def forced_features=(forced_features)
      @forced_features = stringify_keys(forced_features || {})
    end

    def eval_feature(key)
      RemoteSavedGroups.warn_if_missing_ids(@attributes, @remote_group_ids, @saved_groups)
      _eval_feature(key, Set.new)
    end

    def run(exp)
      RemoteSavedGroups.warn_if_missing_ids(@attributes, @remote_group_ids, @saved_groups)
      _run(exp)
    end

    def on?(key)
      eval_feature(key).on
    end

    def off?(key)
      eval_feature(key).off
    end

    # Merges the lists of an interleaving experiment's two rankers into one with
    # team-draft interleaving, and reports the impression to #on_interleave_exposure.
    # The same payload and ranking_id always give the same list.
    #
    # The list is not interleaved, and nothing is reported, when the experiment
    # isn't in the payload, its targeting excludes the user, the user has no
    # value for its hash attribute, the context is disabled or in QA mode, the
    # second ranker raises or an item has no id. One ranker's list is served
    # then, and the result's reason says why.
    #
    # @param key [String] The interleaving experiment's key
    # @param fallback_config [Object] Passed to the block when no ranker's config
    #   can be used, e.g. before the experiment starts or after it stops
    # @param ranking_id [String, nil] One id per query or impression. It seeds the
    #   draft, so reusing it (e.g. across pages) replays the same list. Defaults to a UUID
    # @param enabled [Boolean, nil] false skips interleaving for this call, e.g. for a
    #   sort the user picked, and serves the first ranker's list. nil is like true.
    # @param max_items [Integer, nil] Caps the returned list
    # @param get_item_id [#call, nil] Returns an item's id. Defaults to the item
    #   itself for strings and numbers, then `item['id']`, `item[:id]` or `item.id`
    # @param parallel [Boolean] Fetch the second ranker's list on its own thread
    #   while the first is fetched. Off by default: the block then runs on another
    #   thread, e.g. with its own database connection and without request-local state.
    #   When the first ranker raises, or the call is interrupted, the second thread is killed.
    # @yieldparam config [Object] A ranker's config, as authored in GrowthBook
    # @yieldreturn [Array] That ranker's list, in order
    # @return [Growthbook::InterleaveResult]
    # @raise [StandardError] What the block raised for the list being served
    def interleave(key:, fallback_config:, ranking_id: nil, enabled: true, max_items: nil, get_item_id: nil, parallel: false, &get_list)
      raise ArgumentError, 'interleave needs a block that returns a ranker\'s list' unless get_list

      Growthbook::Interleave::Runner.new(
        self,
        key: key.to_s,
        fallback_config: fallback_config,
        ranking_id: ranking_id,
        enabled: enabled,
        max_items: max_items,
        get_item_id: get_item_id,
        parallel: parallel,
        get_list: get_list
      ).call
    end

    # The rankers of every interleaving experiment in the payload, control first.
    # For pre-computing rankings in a background job: nothing is evaluated or
    # reported. An experiment without exactly two rankers, or without its
    # `$interleave:` feature, is left out.
    #
    # @return [Hash[String, Array<Growthbook::InterleaveRanker>]]
    def interleave_rankers
      Growthbook::Interleave.rankers(@interleavings, @features)
    end

    # The rankers of one interleaving experiment, as #interleave_rankers gives them.
    #
    # @param key [String]
    # @return [Array<Growthbook::InterleaveRanker>] Empty when the experiment can't be interleaved
    def interleave_rankers_for_key(key)
      Growthbook::Interleave.rankers_for_key(@interleavings, @features, key.to_s)
    end

    def feature_value(key, fallback = nil)
      value = eval_feature(key).value
      value.nil? ? fallback : value
    end

    private

    def _eval_prereqs(parent_conditions, stack)
      parent_conditions.each do |parent_condition|
        parent_res = _eval_feature(parent_condition['id'], stack)

        return 'cyclic' if parent_res.source == 'cyclicPrerequisite'

        next if parent_condition_passes?(parent_res.value, parent_condition['condition'])
        return 'gate' if parent_condition['gate']

        return 'fail'
      end
      'pass'
    end

    def _eval_feature(key, stack)
      # Forced in the context
      return get_feature_result(key.to_s, @forced_features[key.to_s], 'override', nil, nil) if @forced_features.key?(key.to_s)

      # Return if we can't find the feature definition
      feature = get_feature(key)
      return get_feature_result(key.to_s, nil, 'unknownFeature', nil, nil) unless feature

      return get_feature_result(key.to_s, nil, 'cyclicPrerequisite', nil, nil) if stack.include?(key.to_s)

      # Work on a copy so sibling prerequisite evaluations don't pollute each
      # other's path (matches the by-value stack semantics of the other SDKs)
      stack = stack.dup
      stack.add(key.to_s)

      feature.rules.each do |rule|
        if rule.parent_conditions&.length&.positive?
          prereq_res = _eval_prereqs(rule.parent_conditions, stack)
          case prereq_res
          when 'gate'
            return get_feature_result(key.to_s, nil, 'prerequisite', nil, nil)
          when 'cyclic'
            # Warning already logged in this case
            return get_feature_result(key.to_s, nil, 'cyclicPrerequisite', nil, nil)
          when 'fail'
            next
          end
        end

        # Targeting condition
        next if rule.condition && !condition_passes?(rule.condition)

        # If there are filters for who is included (e.g. namespaces)
        next if rule.filters && filtered_out?(rule.filters || [])

        # If this is a percentage rollout, skip if not included
        if rule.force?
          seed = rule.seed || key
          hash_attribute = rule.hash_attribute || 'id'
          included_in_rollout = included_in_rollout?(
            seed: seed.to_s,
            hash_attribute: hash_attribute,
            fallback_attribute: rule.fallback_attribute,
            range: rule.range,
            coverage: rule.coverage,
            hash_version: rule.hash_version
          )
          next unless included_in_rollout

          return get_feature_result(key.to_s, rule.force, 'force', nil, nil, rule.id)
        end
        # Experiment rule
        next unless rule.experiment?

        exp = rule.to_experiment(key)
        next if exp.nil?

        result = _run(exp, key)

        next unless result.in_experiment && !result.passthrough

        return get_feature_result(key.to_s, result.value, 'experiment', exp, result, rule.id)
      end

      # Fallback
      get_feature_result(key.to_s, feature.default_value.nil? ? nil : feature.default_value, 'defaultValue', nil, nil)
    end

    def _run(exp, feature_id = '') # rubocop:disable Metrics/AbcSize
      key = exp.key

      # 1. If experiment doesn't have enough variations, return immediately
      return get_experiment_result(exp, -1, hash_used: false, feature_id: feature_id) if exp.variations.length < 2

      # 2. If context is disabled, return immediately
      return get_experiment_result(exp, -1, hash_used: false, feature_id: feature_id) unless @enabled

      # 3. If forced via URL querystring
      override_url = @url
      unless override_url.nil?
        qs_override = Util.get_query_string_override(key, override_url, exp.variations.length)
        return get_experiment_result(exp, qs_override, hash_used: false, feature_id: feature_id) unless qs_override.nil?
      end

      # 4. If variation is forced in the context, return the forced value
      if @forced_variations.key?(key.to_s)
        return get_experiment_result(
          exp,
          @forced_variations[key.to_s],
          hash_used: false,
          feature_id: feature_id
        )
      end

      # 5. Exclude if not active
      return get_experiment_result(exp, -1, hash_used: false, feature_id: feature_id) unless exp.active

      # 6. Get hash_attribute/value and return if empty
      hash_attribute, hash_value_raw = get_hash_attribute(exp.hash_attribute, experiment_fallback_attribute(exp))
      hash_value = hash_string(hash_value_raw)
      return get_experiment_result(exp, -1, hash_used: false, feature_id: feature_id) if hash_value.empty?

      assigned = -1

      found_sticky_bucket = false
      sticky_bucket_version_is_blocked = false
      if sticky_bucket_service && !exp.disable_sticky_bucketing
        sticky_bucket = _get_sticky_bucket_variation(
          exp.key,
          exp.bucket_version,
          exp.min_bucket_version,
          exp.meta,
          exp.hash_attribute,
          exp.fallback_attribute
        )
        found_sticky_bucket = sticky_bucket['variation'].to_i >= 0
        assigned = sticky_bucket['variation'].to_i
        sticky_bucket_version_is_blocked = sticky_bucket['versionIsBlocked']
      end

      # Some checks are not needed if we already have a sticky bucket
      unless found_sticky_bucket
        # 7. Exclude if user is filtered out (used to be called "namespace")
        if exp.filters
          return get_experiment_result(exp, -1, hash_used: false, feature_id: feature_id) if filtered_out?(exp.filters || [])
        elsif exp.namespace && !Growthbook::Util.in_namespace?(hash_value, exp.namespace)
          return get_experiment_result(exp, -1, hash_used: false, feature_id: feature_id)
        end

        # 8. Exclude if condition is false
        if exp.condition && !condition_passes?(exp.condition)
          return get_experiment_result(
            exp,
            -1,
            hash_used: false,
            feature_id: feature_id
          )
        end

        # 8.01 Exclude if parent conditions are not met
        if exp.parent_conditions
          prereq_res = _eval_prereqs(exp.parent_conditions, Set.new)
          return get_experiment_result(exp, -1, hash_used: false, feature_id: feature_id) if %w[gate fail cyclic].include?(prereq_res)
        end
      end

      # 9. Get bucket ranges and choose variation
      seed = exp.seed || key || ''
      n = Growthbook::Util.get_hash(seed: seed, value: hash_value, version: exp.hash_version || 1)
      return get_experiment_result(exp, -1, hash_used: false, feature_id: feature_id) if n.nil?

      unless found_sticky_bucket
        ranges = exp.ranges || Growthbook::Util.get_bucket_ranges(
          exp.variations.length,
          exp.coverage,
          exp.weights
        )
        assigned = Growthbook::Util.choose_variation(n, ranges)
      end

      # Unenroll if any prior sticky buckets are blocked by version
      return get_experiment_result(exp, -1, hash_used: false, feature_id: feature_id, sticky_bucket_used: true) if sticky_bucket_version_is_blocked

      # 10. Return if not in experiment
      return get_experiment_result(exp, -1, hash_used: false, feature_id: feature_id) if assigned.negative?

      # 11. Experiment has a forced variation
      return get_experiment_result(exp, exp.force, hash_used: false, feature_id: feature_id) unless exp.force.nil?

      # 12. Exclude if in QA mode
      return get_experiment_result(exp, -1, hash_used: false, feature_id: feature_id) if @qa_mode

      # 13. Build the result object
      result = get_experiment_result(exp, assigned, hash_used: true, feature_id: feature_id, bucket: n, sticky_bucket_used: found_sticky_bucket)

      # 13.5 Persist sticky bucket
      if sticky_bucket_service && !exp.disable_sticky_bucketing
        assignment = {
          _get_sticky_bucket_experiment_key(exp.key, exp.bucket_version) => result.key.to_s
        }

        data = _generate_sticky_bucket_assignment_doc(hash_attribute, hash_value, assignment)
        doc = data['doc']
        if doc && data['changed']
          @sticky_bucket_assignment_docs ||= {}
          @sticky_bucket_assignment_docs[data['key']] = doc
          sticky_bucket_service.save_assignments(doc)
        end
      end

      # 14. Fire tracking callback
      track_experiment(exp, result)

      # 15. Return the result
      result
    end

    def stringify_keys(hash)
      new_hash = {}
      hash.each do |key, value|
        new_hash[key.to_s] = value
      end
      new_hash
    end

    # A malformed prerequisite condition never matches, rather than raising into the app
    def parent_condition_passes?(parent_value, condition)
      Growthbook::Conditions.eval_condition({ 'value' => parent_value }, condition || {}, @saved_groups)
    rescue StandardError
      false
    end

    # A condition that raises, such as a malformed one, fails rather than breaking evaluation
    def condition_passes?(condition)
      return false if condition.nil?

      Growthbook::Conditions.eval_condition(@condition_attributes, condition, @saved_groups)
    rescue StandardError
      false
    end

    def get_experiment_result(experiment, variation_index = -1, hash_used: false, feature_id: '', bucket: nil, sticky_bucket_used: false)
      in_experiment = true
      if variation_index.negative? || variation_index >= experiment.variations.length
        variation_index = 0
        in_experiment = false
      end

      hash_attribute, hash_value = get_hash_attribute(experiment.hash_attribute, experiment_fallback_attribute(experiment))
      meta = experiment.meta ? experiment.meta[variation_index] : {}

      result = Growthbook::InlineExperimentResult.new(
        {
          key: meta['key'] || variation_index,
          in_experiment: in_experiment,
          variation_id: variation_index,
          value: experiment.variations[variation_index],
          hash_used: hash_used,
          hash_attribute: hash_attribute,
          hash_value: hash_value,
          feature_id: feature_id,
          bucket: bucket,
          name: meta['name'],
          sticky_bucket_used: sticky_bucket_used
        }
      )

      result.passthrough = true if meta['passthrough']

      result
    end

    def get_feature_result(key, value, source, experiment, experiment_result, rule_id = '')
      res = Growthbook::FeatureResult.new(value, source, experiment, experiment_result, rule_id)

      track_feature_usage(key, res)

      res
    end

    def track_feature_usage(key, feature_result)
      return unless on_feature_usage.respond_to?(:on_feature_usage)
      return if feature_result.source == 'override'

      on_feature_usage.on_feature_usage(key, feature_result)
    end

    def get_feature(key)
      return @features[key.to_sym] if @features.key?(key.to_sym)
      return @features[key.to_s] if @features.key?(key.to_s)

      nil
    end

    # Returns the hash attribute and its raw value ('' when missing). Like JS,
    # only a non-empty string or a finite, non-zero number identifies a user;
    # anything else counts as missing, and then the fallback attribute is tried
    # with the same rule.
    def get_hash_attribute(attr, fallback_attr)
      attr = 'id' if attr.nil? || attr == ''

      val = get_attribute(attr)
      val = '' unless hashable?(val)

      # If no match, try fallback
      if val == '' && fallback_attr && hashable?(get_attribute(fallback_attr))
        val = get_attribute(fallback_attr)
        attr = fallback_attr
      end

      [attr, val]
    end

    def hashable?(value)
      return value != '' if value.is_a?(String)
      return value != 0 && value.to_f.finite? if value.is_a?(Integer) || value.is_a?(Float)

      false
    end

    # Formats a hash value like JS String(): 1.0 as "1"
    def hash_string(value)
      return value if value.is_a?(String)
      return Growthbook::Util.js_number_to_s(value) if value.is_a?(Integer) || value.is_a?(Float)

      ''
    end

    # Experiments only use their fallback attribute with sticky bucketing, like JS
    def experiment_fallback_attribute(experiment)
      experiment.fallback_attribute if @sticky_bucket_service && !experiment.disable_sticky_bucketing
    end

    def get_attribute(key)
      return '' if key.nil?

      return @attributes[key.to_sym] if @attributes.key?(key.to_sym)
      return @attributes[key.to_s] if @attributes.key?(key.to_s)

      ''
    end

    def track_experiment(experiment, result)
      return if listener.nil?

      @listener.on_experiment_viewed(experiment, result) if @listener.respond_to?(:on_experiment_viewed)
      @impressions[experiment.key] = result unless experiment.key.nil?
    end

    def included_in_rollout?(seed:, hash_attribute:, fallback_attribute:, hash_version:, range:, coverage:)
      return true if range.nil? && coverage.nil?
      return false if range.nil? && coverage&.zero?

      _, hash_value_raw = get_hash_attribute(hash_attribute, fallback_attribute)

      hash_value = hash_string(hash_value_raw)

      return false if hash_value.empty?

      n = Growthbook::Util.get_hash(seed: seed, value: hash_value, version: hash_version || 1)
      return false if n.nil?

      return Growthbook::Util.in_range?(n, range) if range
      # Half-open, like in_range?, so a coverage of k/10000 includes exactly k hash buckets
      return n < coverage if coverage

      true
    end

    def filtered_out?(filters)
      filters.any? do |filter|
        _, hash_value_raw = get_hash_attribute(filter['attribute'], nil)
        hash_value = hash_string(hash_value_raw)

        # Like JS, a user without a hash value is filtered out
        if hash_value.empty?
          true
        else
          n = Growthbook::Util.get_hash(seed: filter['seed'] || '', value: hash_value, version: filter['hashVersion'] || 2)

          return true if n.nil?

          filter['ranges'].none? { |range| Growthbook::Util.in_range?(n, range) }
        end
      end
    end

    def decrypted_features_from_options(options)
      decrypted_features = DecryptionUtil.decrypt(options[:encrypted_features], key: options[:decryption_key])

      return nil if decrypted_features.nil?

      JSON.parse(decrypted_features)
    rescue StandardError
      nil
    end

    # The decrypted interleavings, or nil with a warning when they don't decrypt to an object
    def decrypted_interleavings(encrypted, decryption_key)
      decrypted = DecryptionUtil.decrypt(encrypted, key: decryption_key)
      interleavings = decrypted.nil? ? nil : JSON.parse(decrypted)
      return interleavings if interleavings.is_a?(Hash)

      warn('GrowthBook: could not decrypt the interleavings, check the decryption key')
      nil
    rescue StandardError
      warn('GrowthBook: could not decrypt the interleavings, check the decryption key')
      nil
    end

    def _derive_sticky_bucket_identifier_attributes
      attributes = Set.new
      @features.each do |_key, feature|
        feature.rules.each do |rule|
          if rule.variations
            attributes.add(rule.hash_attribute || 'id')
            attributes.add(rule.fallback_attribute) if rule.fallback_attribute
          end
        end
      end
      attributes.to_a
    end

    def _get_sticky_bucket_attributes
      attributes = {}
      @sticky_bucket_identifier_attributes = _derive_sticky_bucket_identifier_attributes if @using_derived_sticky_bucket_attributes

      return attributes unless @sticky_bucket_identifier_attributes

      @sticky_bucket_identifier_attributes.each do |attr|
        _, hash_value = get_hash_attribute(attr, nil)
        attributes[attr] = hash_string(hash_value)
      end
      attributes
    end

    def _get_sticky_bucket_assignments(attr = nil, fallback = nil)
      merged = {}

      attr, hash_value = get_hash_attribute(attr, nil)
      key = "#{attr}||#{hash_string(hash_value)}"
      merged = @sticky_bucket_assignment_docs[key]['assignments'] if @sticky_bucket_assignment_docs.key?(key)

      if fallback
        _, hash_value = get_hash_attribute(fallback, nil)
        key = "#{fallback}||#{hash_string(hash_value)}"
        if @sticky_bucket_assignment_docs.key?(key)
          @sticky_bucket_assignment_docs[key]['assignments'].each do |k, v|
            merged[k] = v unless merged.key?(k)
          end
        end
      end

      merged
    end

    def _is_blocked(assignments, experiment_key, min_bucket_version)
      return false if min_bucket_version.zero?

      (0...min_bucket_version).each do |i|
        blocked_key = _get_sticky_bucket_experiment_key(experiment_key, i)
        return true if assignments.key?(blocked_key)
      end
      false
    end

    def _get_sticky_bucket_variation(experiment_key, bucket_version = nil, min_bucket_version = nil, meta = nil, hash_attribute = nil, fallback_attribute = nil)
      bucket_version ||= 0
      min_bucket_version ||= 0
      meta ||= []

      id = _get_sticky_bucket_experiment_key(experiment_key, bucket_version)

      assignments = _get_sticky_bucket_assignments(hash_attribute, fallback_attribute)
      if _is_blocked(assignments, experiment_key, min_bucket_version)
        return {
          'variation'        => -1,
          'versionIsBlocked' => true
        }
      end

      variation_key = assignments[id]
      return { 'variation' => -1 } unless variation_key

      variation = meta.find_index { |v| v['key'] == variation_key } || -1
      return { 'variation' => -1 } if variation.negative?

      { 'variation' => variation }
    end

    def _get_sticky_bucket_experiment_key(experiment_key, bucket_version = 0)
      "#{experiment_key}__#{bucket_version}"
    end

    def refresh_sticky_buckets(force: false)
      return unless @sticky_bucket_service

      attributes = _get_sticky_bucket_attributes
      return if !force && attributes == @sticky_bucket_attributes

      @sticky_bucket_attributes = attributes
      @sticky_bucket_assignment_docs = @sticky_bucket_service.get_all_assignments(attributes)
    end

    def _generate_sticky_bucket_assignment_doc(attribute_name, attribute_value, assignments)
      key = "#{attribute_name}||#{attribute_value}"
      existing_assignments = @sticky_bucket_assignment_docs[key]&.fetch('assignments', {})

      if existing_assignments
        new_assignments = existing_assignments.merge(assignments)
        existing_json = existing_assignments.to_json
        new_json = new_assignments.to_json
        changed = existing_json != new_json
      else
        changed = true
        new_assignments = assignments
      end

      {
        'key'     => key,
        'doc'     => {
          'attributeName'  => attribute_name,
          'attributeValue' => attribute_value,
          'assignments'    => new_assignments
        },
        'changed' => changed
      }
    end
  end
end
