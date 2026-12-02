# frozen_string_literal: true

require 'digest'
require 'net/http'
require 'uri'

module Growthbook
  # Optional class for fetching features from the GrowthBook API
  class FeatureRepository
    DEFAULT_CACHE_MUTEX = Mutex.new
    private_constant :DEFAULT_CACHE_MUTEX

    class << self
      # Cache shared by every repository that was not given one explicitly.
      #
      # Repositories are usually built per request, so a per-instance cache
      # would be empty on every fetch and the TTL would never take effect.
      def default_cache
        DEFAULT_CACHE_MUTEX.synchronize { @default_cache ||= Growthbook::InMemoryFeatureCache.new }
      end

      # Mainly useful in tests, where a shared cache otherwise leaks payloads
      # between examples
      def default_cache=(cache)
        DEFAULT_CACHE_MUTEX.synchronize { @default_cache = cache }
      end
    end

    # [String] The SDK endpoint
    attr_reader :endpoint

    # [String, nil] Optional key for decrypting an encrypted payload
    attr_reader :decryption_key

    # Parsed features JSON
    attr_reader :features_json

    # Parsed saved groups JSON (used by the $inGroup/$notInGroup operators)
    attr_reader :saved_groups_json

    # [Integer, nil] Seconds a fetched payload stays cached (nil = never expires)
    attr_reader :ttl

    def initialize(endpoint:, decryption_key:, ttl: 60, cache: nil)
      @endpoint = endpoint
      @decryption_key = decryption_key
      @features_json = {}
      @saved_groups_json = {}
      @ttl = ttl
      # false disables caching outright; nil means "no preference", which is the shared default
      @cache = cache == false ? Growthbook::FeatureCache.new : cache || self.class.default_cache
    end

    # @param force [true, false] Skip the cached entry and refetch, overwriting it. The supported
    #   way to get a fresh payload, including past an entry another repository wrote to the
    #   shared cache - a repository's own ttl governs what it writes, not what it reads.
    def fetch(force: false)
      cached = force ? nil : cached_features
      return cached unless cached.nil?

      _, features = fetch_with_body
      features
    end

    def fetch!
      # A cache hit populates features_json without an HTTP response, so it is
      # returned before the response-based checks below
      cached = cached_features
      return cached unless cached.nil?

      body, features = fetch_with_body

      raise FeatureFetchError if body.nil?
      raise FeatureParseError unless features.is_a?(Hash)

      features
    end

    private

    def fetch_with_body
      res = Net::HTTP.get_response(URI(endpoint))
      body = res.body if res.is_a?(Net::HTTPSuccess)
      return [nil, nil] if body.nil?

      features = if use_decryption?
        parsed_decrypted_response(body)
      else
        parsed_plain_text_response(body)
      end

      store_in_cache if features.is_a?(Hash)

      [body, features]
    rescue StandardError
      [body, nil]
    end

    # Loads a cached payload into features_json/saved_groups_json and returns
    # the features, or nil on a miss. A failing cache store is treated as a miss
    # so a broken backend falls through to the API instead of hiding features.
    def cached_features
      cached = @cache.get(cache_key)
      return nil unless cached.is_a?(Hash) && cached['features'].is_a?(Hash)

      @features_json = cached['features']
      @saved_groups_json = cached['savedGroups'] || {}
      @features_json
    rescue StandardError
      nil
    end

    # A failing cache store must not discard a payload that was fetched and parsed
    def store_in_cache
      @cache.set(cache_key, { 'features' => @features_json, 'savedGroups' => @saved_groups_json }, @ttl)
    rescue StandardError
      nil
    end

    # The decryption key is part of the key because the cache is shared: two
    # repositories on the same endpoint with different keys store different
    # payloads, and keying on the endpoint alone would let one serve the other's
    # entry - including handing an undecrypted, empty payload to the repository
    # that does have a key. Digested so the key itself is never part of a cache
    # key that might be inspected or logged.
    def cache_key
      return endpoint if decryption_key.nil?

      "#{endpoint}||#{Digest::SHA256.hexdigest(decryption_key)}"
    end

    def use_decryption?
      !decryption_key.nil?
    end

    def parsed_plain_text_response(body)
      parsed = parsed_response(body)
      return nil if parsed.nil?

      features = parsed['features']
      return nil unless features.is_a?(Hash)

      @saved_groups_json = parsed['savedGroups'] || {}
      @features_json = features
    rescue StandardError
      nil
    end

    def parsed_decrypted_response(body)
      k = decryption_key
      return nil if k.nil?

      parsed = parsed_response(body)
      return nil if parsed.nil?

      decrypted_str = Growthbook::DecryptionUtil.decrypt(parsed['encryptedFeatures'], key: k)
      return nil if decrypted_str.nil?

      features = JSON.parse(decrypted_str)
      return nil unless features.is_a?(Hash)

      @saved_groups_json = decrypted_saved_groups(parsed, k)
      @features_json = features
    rescue StandardError
      nil
    end

    def decrypted_saved_groups(parsed, key)
      if parsed['encryptedSavedGroups']
        decrypted = Growthbook::DecryptionUtil.decrypt(parsed['encryptedSavedGroups'], key: key)
        return JSON.parse(decrypted) unless decrypted.nil?
      end

      parsed['savedGroups'] || {}
    end

    def parsed_response(body)
      JSON.parse(body)
    rescue StandardError
      {}
    end

    class FeatureFetchError < StandardError; end

    class FeatureParseError < StandardError; end
  end
end
