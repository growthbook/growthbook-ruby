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

    # Overriding this breaks the response rather than configuring the request: Net::HTTP asks for
    # gzip and decodes it for us, and a value set here turns that decoding off, so the body
    # arrives encoded, JSON.parse fails, and fetch returns nil with nothing to go on.
    #
    # Nothing else is reserved. Headers this SDK does not set - Cache-Control and If-None-Match
    # among them, since there is no ETag or caching layer here - are the caller's to send, and a
    # gateway that mandates one should not fail at construction.
    RESERVED_HEADERS = %w[accept-encoding].freeze

    # The HTTP token grammar (RFC 7230). Net::HTTP checks values for CR/LF but not names, so
    # without this a name built from untrusted input can split the request.
    HEADER_NAME = /\A[!\#$%&'*+\-.^_`|~0-9A-Za-z]+\z/.freeze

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

    # Header values are redacted: they are usually gateway credentials, and the default inspect
    # puts them wherever an object gets dumped - logger.debug(repo), an exception reporter that
    # serialises ivars, a console session.
    def inspect
      redacted = request_headers.keys.map { |name| "#{name}=[REDACTED]" }.join(', ')

      "#<#{self.class.name} endpoint=#{endpoint.inspect} request_headers={#{redacted}}>"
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
      # Through get_response rather than Net::HTTP.get_response, so fetch and fetch! both
      # send the configured request headers
      res = get_response(URI(endpoint))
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
        name = validated_header_name(name)
        raise ArgumentError, "#{name} is managed by the SDK and cannot be set as a request header" if RESERVED_HEADERS.include?(name.downcase)

        validated[name] = validated_header_value(name, value)
      end.freeze
    end

    # Stored stripped, because a name is checked after trimming and a stray space is an easy YAML
    # or ENV artefact - sent as-is it becomes an obs-fold continuation of the previous header and
    # strict gateways answer 400
    def validated_header_name(name)
      name = name.to_s.strip
      raise ArgumentError, 'request header names cannot be blank' if name.empty?
      raise ArgumentError, "#{name.inspect} is not a valid header name" unless HEADER_NAME.match?(name)

      name
    end

    # Refused here rather than left to Net::HTTP, which raises from inside fetch where the rescue
    # turns it into a nil indistinguishable from a network failure
    def validated_header_value(name, value)
      raise ArgumentError, "the #{name} request header has no value" if value.nil?

      value = value.to_s
      raise ArgumentError, "the #{name} request header value cannot contain CR or LF (a trailing newline is the usual cause)" if value.match?(/[\r\n]/)

      value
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
