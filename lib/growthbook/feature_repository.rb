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

    def initialize(endpoint:, decryption_key:)
      @endpoint = endpoint
      @decryption_key = decryption_key
      @snapshot = [{}, {}]
      @snapshot_date = nil
      @lock = Mutex.new
      # Guards starting the stream, so concurrent readers in a freshly forked worker can't each start one
      @sse_lock = Mutex.new
      @sse_supported = false
      @sse_client = nil
      @sse_pid = nil
      @sse_restart = nil
      @at_exit_registered = false
    end

    # Parsed features JSON
    def features_json
      snapshot[0]
    end

    # Parsed saved groups JSON (used by the $inGroup/$notInGroup operators)
    def saved_groups_json
      snapshot[1]
    end

    # [features_json, saved_groups_json] from the same update. Prefer this over calling
    # the two readers separately while auto refresh is running.
    def snapshot
      restart_after_fork
      @snapshot
    end

    # Whether the last fetch said the server can stream updates (`x-sse-support: enabled`)
    def sse_supported?
      @sse_supported
    end

    # Keeps features up to date by listening to the server's Server-Sent Events stream.
    # Call fetch first: streaming starts only if that response said the server supports it.
    #
    # @param streaming_host [String, nil] Base URL of the stream when it differs from the API host
    # @param headers [Hash] Extra request headers for the stream
    # @param on_update [Proc, nil] Called with (features_json, saved_groups_json) after each update
    # @return [true, false] Whether streaming was started
    def start_auto_refresh(streaming_host: nil, headers: {}, on_update: nil)
      unless sse_supported?
        warn('GrowthBook SSE: not starting, the last fetch did not report x-sse-support: enabled')
        return false
      end

      @sse_lock.synchronize { start_streaming(streaming_host, headers, on_update) }
      true
    end

    def stop_auto_refresh
      client = @sse_client
      @sse_client = nil
      @sse_restart = nil
      # A client copied by fork shares the parent's socket, so it is dropped rather than closed
      client.stop if !client.nil? && @sse_pid == Process.pid
    end

    def auto_refreshing?
      restart_after_fork
      client = @sse_client
      !client.nil? && client.running?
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
      return [nil, nil] unless res.is_a?(Net::HTTPSuccess)

      # Only a successful response speaks for the server; a 5xx from a proxy usually lacks the header
      @sse_supported = res['x-sse-support'] == 'enabled'
      body = res.body
      return [nil, nil] if body.nil?

      [body, apply_body(body)]
    rescue StandardError
      [body, nil]
    end

    # Applies a payload pushed by the SSE stream, exactly as if fetch had returned it
    def apply_payload(json)
      apply_body(json)
    rescue StandardError
      nil
    end

    # Parses and publishes one payload. Serialized so a fetch and an SSE event applying
    # payloads at the same time can't interleave.
    def apply_body(body)
      @lock.synchronize do
        use_decryption? ? parsed_decrypted_response(body) : parsed_plain_text_response(body)
      end
    end

    # Doesn't re-check sse_supported?, so a forked child restarts the stream its parent ran.
    # Callers hold @sse_lock.
    def start_streaming(streaming_host, headers, on_update)
      # Built before any state is kept, so a bad URL raises here and not again in every forked child
      client = @sse_client ||= Growthbook::SSEClient.new(
        url: streaming_url(streaming_host),
        headers: headers,
        on_event: ->(event) { handle_sse_event(event, on_update) },
        # Events are not replayed, so fetch whatever changed while there was no stream: since the
        # last fetch the first time (or, in a forked child, since the fork), since the drop after that
        on_connect: -> { handle_sse_event({ type: 'features-updated', data: '' }, on_update) }
      )
      @sse_restart = -> { start_streaming(streaming_host, headers, on_update) }
      @sse_pid = Process.pid
      register_at_exit
      client.start
    end

    # After a fork (Puma, Unicorn) the stream thread lives on only in the parent, so a
    # child process starts its own stream the first time it reads features
    def restart_after_fork
      return if @sse_pid.nil? || @sse_pid == Process.pid

      # Re-checked under the lock: another thread may have restarted it while this one waited
      @sse_lock.synchronize { restart_stream unless @sse_pid == Process.pid }
    end

    # Runs inside a read, so a failure is reported rather than raised: the features stay readable
    def restart_stream
      @sse_pid = Process.pid
      @sse_client = nil
      @sse_restart&.call
    rescue StandardError => e
      warn("GrowthBook SSE: could not restart the stream after fork: #{e.class}: #{e.message}")
    end

    # Closes the stream when the process exits instead of letting the socket drop
    def register_at_exit
      return if @at_exit_registered

      @at_exit_registered = true
      at_exit { stop_auto_refresh }
    end

    # Turns .../api/features/<key> into .../sub/<key>, keeping any path prefix of a proxy
    def streaming_url(streaming_host)
      uri = URI(endpoint)
      match = %r{\A(.*)/api/features/([^/]+)/?\z}.match(uri.path)
      raise ArgumentError, "Can't derive a stream URL from #{endpoint}, expected .../api/features/<key>" if match.nil?

      prefix = match[1].to_s
      client_key = match[2].to_s
      return "#{streaming_host.chomp('/')}/sub/#{client_key}" unless streaming_host.nil?

      uri.path = "#{prefix}/sub/#{client_key}"
      uri.query = nil
      uri.to_s
    end

    # "features" carries the new payload; "features-updated" only says to fetch it
    def handle_sse_event(event, on_update)
      case event[:type]
      when 'features' then apply_payload(event[:data])
      when 'features-updated' then fetch
      else return
      end

      features, saved_groups = snapshot
      on_update&.call(features, saved_groups)
    end

    def use_decryption?
      !decryption_key.nil?
    end

    def parsed_plain_text_response(body)
      parsed = parsed_response(body)
      return nil if parsed.nil?

      features = parsed['features']
      return nil unless features.is_a?(Hash)

      publish(features, parsed['savedGroups'] || {}, parsed['dateUpdated'])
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

      publish(features, decrypted_saved_groups(parsed, k), parsed['dateUpdated'])
    rescue StandardError
      nil
    end

    # Swaps features and saved groups in a single assignment, so a reader never sees
    # the features of one payload next to the saved groups of another.
    #
    # A payload older than the one already published is dropped: a fetch that was in flight
    # while the stream delivered a newer payload must not roll it back. Payloads without
    # dateUpdated are always applied. Callers hold @lock.
    def publish(features, saved_groups, date_updated = nil)
      return @snapshot[0] if stale?(date_updated)

      @snapshot = [features, saved_groups]
      @snapshot_date = date_updated.is_a?(String) ? date_updated : nil
      features
    end

    # dateUpdated is an ISO 8601 UTC timestamp, so two of them compare correctly as strings
    def stale?(date_updated)
      current = @snapshot_date
      return false unless date_updated.is_a?(String) && !current.nil?

      date_updated < current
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
