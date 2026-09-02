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

    # [Hash[String, String]] Extra headers sent with every request
    attr_reader :request_headers

    # Headers the SDK sets for itself. Letting a caller override them would break request
    # semantics rather than configure them, so they are refused up front instead of silently
    # winning or losing against the SDK's own value.
    RESERVED_HEADERS = %w[user-agent if-none-match cache-control].freeze

    # @param endpoint [String] The SDK endpoint
    # @param decryption_key [String, nil] Optional key for decrypting an encrypted payload
    # @param request_headers [Hash, nil] Extra headers to send, e.g. for a gateway in front of
    #   GrowthBook that expects an authentication header
    def initialize(endpoint:, decryption_key:, request_headers: nil)
      @endpoint = endpoint
      @decryption_key = decryption_key
      @features_json = {}
      @saved_groups_json = {}
      @request_headers = validated_request_headers(request_headers)
    end

    def fetch
      uri = URI(endpoint)
      res = get_response(uri)

      @response = res.is_a?(Net::HTTPSuccess) ? res.body : nil

      return nil if response.nil?

      if use_decryption?
        parsed_decrypted_response
      else
        parsed_plain_text_response
      end
    rescue StandardError
      nil
    end

    def fetch!
      fetch

      raise FeatureFetchError if response.nil?
      raise FeatureParseError if features_json.nil? || features_json.empty?

      features_json
    end

    private

    attr_reader :response

    def get_response(uri)
      request = Net::HTTP::Get.new(uri.request_uri)
      request_headers.each { |name, value| request[name] = value }

      # hostname, not host: an IPv6 literal comes back from host wrapped in brackets, which
      # Net::HTTP cannot connect to
      http = Net::HTTP.new(uri.hostname, uri.port)
      http.use_ssl = uri.scheme == 'https'

      http.request(request)
    end

    def validated_request_headers(headers)
      return {} if headers.nil?

      headers.each_with_object({}) do |(name, value), validated|
        name = name.to_s
        raise ArgumentError, 'request header names cannot be blank' if name.strip.empty?
        raise ArgumentError, "#{name} is managed by the SDK and cannot be set as a request header" if RESERVED_HEADERS.include?(name.downcase)

        validated[name] = value.to_s
      end
    end

    def use_decryption?
      !decryption_key.nil?
    end

    def parsed_plain_text_response
      parsed = parsed_response
      return nil if parsed.nil?

      @saved_groups_json = parsed['savedGroups'] || {}
      @features_json = parsed['features']
    rescue StandardError
      nil
    end

    def parsed_decrypted_response
      k = decryption_key
      return nil if k.nil?

      parsed = parsed_response
      return nil if parsed.nil?

      @saved_groups_json = decrypted_saved_groups(parsed, k)

      decrypted_str = Growthbook::DecryptionUtil.decrypt(parsed['encryptedFeatures'], key: k)
      @features_json = JSON.parse(decrypted_str) unless decrypted_str.nil?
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

    def parsed_response
      res = response
      return {} if res.nil?

      JSON.parse(res)
    rescue StandardError
      {}
    end

    class FeatureFetchError < StandardError; end

    class FeatureParseError < StandardError; end
  end
end
