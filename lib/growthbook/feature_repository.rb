# frozen_string_literal: true

require 'net/http'
require 'uri'

module Growthbook
  # Optional class for fetching features from the GrowthBook API
  class FeatureRepository
    # Seconds to wait before giving up on a request. Ruby's own default is 60s,
    # which is far too long to block on in a request path.
    DEFAULT_TIMEOUT = 2

    # [String] The SDK endpoint
    attr_reader :endpoint

    # [String, nil] Optional key for decrypting an encrypted payload
    attr_reader :decryption_key

    # Parsed features JSON
    attr_reader :features_json

    # Parsed saved groups JSON (used by the $inGroup/$notInGroup operators)
    attr_reader :saved_groups_json

    # [Numeric] Seconds to wait for the connection to open
    attr_reader :open_timeout

    # [Numeric] Seconds to wait for the response to be read
    attr_reader :read_timeout

    # [Numeric] Seconds to wait for the request to be written (Ruby 2.6+; ignored on 2.5,
    # where Net::HTTP has no write timeout)
    attr_reader :write_timeout

    def initialize(endpoint:, decryption_key:, open_timeout: DEFAULT_TIMEOUT, read_timeout: DEFAULT_TIMEOUT, write_timeout: DEFAULT_TIMEOUT)
      @endpoint = endpoint
      @decryption_key = decryption_key
      @features_json = {}
      @saved_groups_json = {}
      @open_timeout = normalize_timeout(:open_timeout, open_timeout)
      @read_timeout = normalize_timeout(:read_timeout, read_timeout)
      @write_timeout = normalize_timeout(:write_timeout, write_timeout)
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
      uri = URI(endpoint)
      res = http_client(uri).get(uri.request_uri)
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

    # An explicit client rather than Net::HTTP.get_response, which leaves every
    # timeout at Ruby's own 60s
    def http_client(uri)
      # hostname, not host: an IPv6 literal comes back from host wrapped in
      # brackets, which Net::HTTP cannot connect to
      http = Net::HTTP.new(uri.hostname, uri.port)
      http.use_ssl = uri.scheme == 'https'
      http.open_timeout = @open_timeout
      http.read_timeout = @read_timeout
      # Left at Ruby's own 60s otherwise, so a configured timeout would not cover a connection
      # that accepts but never drains the socket. Net::HTTP only has it from Ruby 2.6, and the
      # NoMethodError on 2.5 would be swallowed by fetch_with_body, failing every fetch.
      http.write_timeout = @write_timeout if http.respond_to?(:write_timeout=)
      http
    end

    # nil has to be resolved before any comparison: it would mean "wait forever" if it reached
    # Net::HTTP. Everything else is accepted as given, including fractions - Net::HTTP takes them,
    # and half a second is reasonable against a proxy on the same network. Zero and negatives are
    # refused rather than clamped: Net::HTTP stores them as-is and their meaning is ambiguous
    # between failing instantly and not timing out at all.
    def normalize_timeout(name, seconds)
      seconds = DEFAULT_TIMEOUT if seconds.nil?
      raise ArgumentError, "#{name} must be a positive number of seconds, got #{seconds.inspect}" unless seconds.is_a?(Numeric) && seconds.positive?

      seconds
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
