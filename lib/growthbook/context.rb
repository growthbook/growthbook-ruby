# frozen_string_literal: true

require 'json'
require 'set'

module Growthbook
  # Context object passed into the GrowthBook constructor.
  #
  # A Context is not thread-safe: evaluation updates impressions, sticky buckets and the event
  # dedupe history without locking. Create one per request (or per thread) rather than sharing a
  # single instance between threads, e.g. under Puma or Sidekiq. Sharing one can send duplicate
  # Feature Evaluated and Experiment Viewed events and mix up results between users.
  class Context # rubocop:disable Metrics/ClassLength
    # How many unit/experiment/variation assignments are remembered to dedupe Experiment Viewed.
    # The least recently seen is forgotten first, so a long-lived context can't grow without bound.
    TRACKED_EXPERIMENTS_LIMIT = 10_000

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

    # @return [#call, nil] Receives every event as `call(event_name, properties, user_context)`, where
    #   user_context is `{ attributes:, url: }`: the SDK's own Feature Evaluated and Experiment Viewed
    #   events, and any sent with #log_event
    attr_accessor :event_logger

    # @return [String, nil] The SDK client key, used by plugins (e.g. to send events to GrowthBook)
    attr_reader :client_key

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
      @remote_group_ids = nil
      @tracked_feature_usage = {}
      @tracked_experiments = {}
      @event_subscribers = []
      @destroy_callbacks = []
      @destroyed = false

      features = {}
      attributes = {}
      remote_group_ids = nil
      plugins = []

      symbolized_options = options.transform_keys(&:to_sym)

      symbolized_options.each do |key, value| # rubocop:disable Metrics/BlockLength
        case key
        when :enabled
          @enabled = value
        when :attributes
          attributes = value
        when :url
          @url = value
        when :decryption_key
          nil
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
        when :event_logger
          @event_logger = value
        when :client_key, :clientKey
          @client_key = value
        when :plugins
          plugins = value || []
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

      @using_derived_sticky_bucket_attributes = !@sticky_bucket_identifier_attributes
      self.attributes = attributes
      self.remote_group_ids = remote_group_ids
      self.features = features
      apply_plugins(plugins)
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
      attributes = stringify_keys(attrs || {})
      # Feature usage is deduped per user, so different attributes start a fresh history, like the
      # Kotlin SDK. Experiment Viewed needs no reset: its dedupe key includes the hash value.
      @tracked_feature_usage = {} unless attributes == @attributes
      @attributes = attributes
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

    def feature_value(key, fallback = nil)
      value = eval_feature(key).value
      value.nil? ? fallback : value
    end

    # Send a custom event to the event logger, along with the current attributes and url
    #
    # @param event_name [String] The name of the event
    # @param properties [Hash] Any properties of the event
    def log_event(event_name, properties = {})
      if @destroyed
        warn('Cannot log event to destroyed GrowthBook context')
        return
      end

      # A plugin's subscription would otherwise hide that the app's own logger gets nothing
      if !@event_logger.nil? && !@event_logger.respond_to?(:call)
        warn('GrowthBook event logger must respond to #call')
      elsif !event_receivers?
        warn('No event logger configured')
      end
      return unless event_receivers?

      emit_event(event_name, properties || {}, report_logger_errors: true)
    end

    # Internal - first-party plugins only.
    #
    # Subscribes to the events the event logger receives - Feature Evaluated, Experiment Viewed and
    # #log_event - without taking the event_logger slot, which belongs to the app: a plugin that
    # set it would replace the app's logger, and be replaced in turn by a later `event_logger=`.
    # Subscribers get the same deduped events, called as `call(event_name, properties, user_context)`,
    # before the event logger. Overrides are not reported, and an error raised by a subscriber is
    # rescued and reported with a warning, as in the TS SDK. #destroy removes every subscriber, as in the TS
    # SDK, and a context that is already destroyed ignores new ones with a warning.
    #
    # Subscribing a subscriber that is already subscribed (compared with ==) has no effect, and
    # the function it returns does nothing, so it can't remove the existing subscription.
    #
    # @param subscriber [#call, nil] The subscriber, or pass a block
    # @return [Proc] Call it to unsubscribe
    def _subscribe_events(subscriber = nil, &block)
      raise ArgumentError, 'Pass a GrowthBook event subscriber or a block, not both' if subscriber && block

      receiver = subscriber || block
      raise ArgumentError, 'GrowthBook event subscriber must respond to #call' if receiver.nil? || !receiver.respond_to?(:call)

      if @destroyed
        warn('Cannot subscribe to events of destroyed GrowthBook context')
        return -> {}
      end
      return -> {} if @event_subscribers.include?(receiver)

      @event_subscribers << receiver
      lambda do
        @event_subscribers.delete(receiver)
        nil
      end
    end

    # Register a block to run when the context is destroyed, e.g. to flush queued events.
    # On a context that is already destroyed the block would never run, so it is ignored with a warning.
    def on_destroy(&block)
      raise ArgumentError, 'on_destroy requires a block' unless block

      if @destroyed
        warn('Cannot register on_destroy callback on destroyed GrowthBook context')
        return
      end

      @destroy_callbacks << block
      nil
    end

    # @return [true, false] Whether #destroy has been called
    def destroyed?
      @destroyed
    end

    # Run the #on_destroy callbacks, then release the impressions and the event dedupe history.
    #
    # Features can still be evaluated afterwards, as in the TS SDK. That evaluation still sends
    # Feature Evaluated and Experiment Viewed to the event logger and starts a new dedupe history,
    # but no longer reaches plugins: their event subscriptions are removed, as in the TS SDK.
    # Only #log_event and #on_destroy are ignored, so stop using the context once it is destroyed.
    def destroy
      @destroyed = true

      # Callbacks run first, so they can still read the data cleared below
      callbacks = @destroy_callbacks
      @destroy_callbacks = []
      callbacks.each do |callback|
        callback.call
      rescue StandardError => e
        warn("GrowthBook on_destroy callback raised: #{e.class}: #{e.message}")
      end

      @impressions = {}
      @tracked_feature_usage = {}
      @tracked_experiments = {}
      @event_subscribers = []
      nil
    end

    private

    # Plugins run last, once the context is fully set up. The whole list is checked before any
    # plugin runs. Like in the TS SDK, an error raised by a plugin propagates, so a broken plugin
    # fails loudly when the context is created; the context is destroyed first, so the plugins
    # that already ran can release what they started (threads, queues) in their on_destroy.
    def apply_plugins(plugins)
      raise ArgumentError, "GrowthBook plugins must be an Array, got #{plugins.class}" unless plugins.is_a?(Array)

      invalid = plugins.reject { |plugin| plugin.respond_to?(:call) }
      raise ArgumentError, "GrowthBook plugin must respond to #call, got #{invalid.first.class}" unless invalid.empty?

      begin
        plugins.each { |plugin| plugin.call(self) }
      rescue Exception # rubocop:disable Lint/RescueException
        destroy
        raise
      end
    end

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
      return if feature_result.source == 'override'

      invoke_callback { on_feature_usage.on_feature_usage(key, feature_result) } if on_feature_usage.respond_to?(:on_feature_usage)
      log_feature_evaluated(key, feature_result)
    end

    # Sent once per feature, and again only when its value changes, like the TS SDK
    def log_feature_evaluated(key, feature_result)
      return unless event_receivers?

      value = dedupe_value(feature_result.value)
      return if @tracked_feature_usage[key] == value

      @tracked_feature_usage[key] = value

      properties = {
        'feature'     => key,
        'source'      => feature_result.source,
        'value'       => feature_result.value,
        'ruleId'      => feature_result.source == 'defaultValue' ? '$default' : feature_result.rule_id.to_s,
        'variationId' => feature_result.experiment_result ? feature_result.experiment_result.key : ''
      }
      emit_event(Growthbook::EVENT_FEATURE_EVALUATED, properties)
    end

    # Sent once per unit, experiment and variation, with the same parts as the TS SDK's
    # getExperimentDedupeKey. They are kept apart rather than concatenated, so different
    # assignments can't produce the same key.
    def log_experiment_viewed(experiment, result)
      return unless event_receivers?

      dedupe_key = [result.hash_attribute, result.hash_value, experiment.key, result.variation_id]
      return if experiment_tracked?(dedupe_key)

      properties = {
        'experimentId'  => experiment.key,
        'variationId'   => result.key,
        'hashAttribute' => result.hash_attribute,
        'hashValue'     => result.hash_value
      }
      emit_event(Growthbook::EVENT_EXPERIMENT_VIEWED, properties)
    end

    def event_receivers?
      @event_logger.respond_to?(:call) || !@event_subscribers.empty?
    end

    # The plugins' subscribers first, then the app's event logger. Every receiver but the last
    # gets a shallow copy of the properties, so reassigning a key can't change what the next one
    # gets. Nested values are shared, which is why the app's logger goes last: the tracking plugin
    # serializes an event as it queues it, before the logger can touch it. This differs from the
    # TS SDK, which calls the event logger before the Experiment Viewed subscribers.
    #
    # The list is copied so a receiver can unsubscribe while the event is delivered. A receiver
    # that destroys the context stops the delivery to the remaining subscribers, not to the logger.
    #
    # An error raised by a subscriber is always reported, like in the TS SDK. One raised by the
    # event logger is reported for #log_event only, and ignored during evaluation like the other
    # callbacks (see #invoke_callback).
    def emit_event(event_name, properties, report_logger_errors: false)
      subscribers = @event_subscribers.dup
      logger = @event_logger
      logger = nil unless logger.respond_to?(:call)
      # @type var receivers: Array[event_receiver]
      receivers = logger ? subscribers + [logger] : subscribers
      last = receivers.length - 1

      receivers.each_with_index do |receiver, index|
        is_logger = index >= subscribers.length
        next if @destroyed && !is_logger

        receiver.call(event_name, index == last ? properties : properties.dup, tracking_user_context)
      rescue StandardError => e
        warn("GrowthBook #{is_logger ? 'event logger' : 'event subscriber'} raised: #{e.class}: #{e.message}") if !is_logger || report_logger_errors
      end
    end

    # Remembers the key and reports whether it was already there. A hit moves the key to the end
    # (Hash keeps insertion order), so the least recently seen key is the one evicted.
    def experiment_tracked?(dedupe_key)
      tracked = !@tracked_experiments.delete(dedupe_key).nil?
      @tracked_experiments[dedupe_key] = true
      return true if tracked

      @tracked_experiments.shift if @tracked_experiments.size > TRACKED_EXPERIMENTS_LIMIT
      false
    end

    # Compared serialized, like the TS SDK's JSON.stringify. NaN and Infinity can't be JSON, so they
    # fall back to inspect rather than raising out of evaluation.
    def dedupe_value(value)
      value.to_json
    rescue StandardError
      value.inspect
    end

    # A deep copy of the attributes, so a receiver that changes a nested value can't change the
    # attributes the context targets with, or what the next receiver gets
    def tracking_user_context
      { attributes: deep_copy(@attributes), url: @url }
    end

    def deep_copy(value)
      case value
      when Hash
        copy = value.dup
        copy.each { |key, nested| copy[key] = deep_copy(nested) }
        copy
      when Array
        value.map { |nested| deep_copy(nested) }
      when String
        value.dup
      else
        value
      end
    end

    # Callbacks are the host app's code, often an analytics client, and a failure there must not
    # break evaluation. Like the TS SDK's safeCall, the error is ignored.
    def invoke_callback
      yield
    rescue StandardError
      nil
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
      log_experiment_viewed(experiment, result)

      return if listener.nil?

      invoke_callback { @listener.on_experiment_viewed(experiment, result) } if @listener.respond_to?(:on_experiment_viewed)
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
