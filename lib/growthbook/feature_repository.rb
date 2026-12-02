# frozen_string_literal: true

require 'net/http'
require 'uri'

module Growthbook
  # Optional class for fetching features from the GrowthBook API
  class FeatureRepository
    # [String] The SDK endpoint
    attr_reader :endpoint

    # [String, nil] Optional key for decrypting an encrypted payload
    attr_reader :decryption_key

    # Parsed features JSON
    attr_reader :features_json

    # Parsed saved groups JSON (used by the $inGroup/$notInGroup operators)
    attr_reader :saved_groups_json

    # Parsed contextual bandits JSON, keyed by the ref a feature rule points at
    attr_reader :contextual_bandits_json

    def initialize(endpoint:, decryption_key:)
      @endpoint = endpoint
      @decryption_key = decryption_key
      @features_json = {}
      @saved_groups_json = {}
      @contextual_bandits_json = {}
    end

    def fetch
      _, features = fetch_with_body
      features
    end

    def fetch!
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

      [body, features]
    rescue StandardError
      [body, nil]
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
      @contextual_bandits_json = parsed['contextualBandits'] || {}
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
      @contextual_bandits_json = decrypted_contextual_bandits(parsed, k)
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

    def decrypted_contextual_bandits(parsed, key)
      if parsed['encryptedContextualBandits']
        decrypted = Growthbook::DecryptionUtil.decrypt(parsed['encryptedContextualBandits'], key: key)
        return JSON.parse(decrypted) unless decrypted.nil?
      end

      parsed['contextualBandits'] || {}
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
