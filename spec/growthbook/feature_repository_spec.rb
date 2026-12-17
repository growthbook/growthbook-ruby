# frozen_string_literal: true

require_relative '../spec_helper'
require 'growthbook'
require 'json'

RSpec.describe Growthbook::FeatureRepository do
  describe '.initialize' do
    subject do
      described_class.new(
        endpoint: 'https://cdn.growthbook.io/api/features/key-abc123',
        decryption_key: nil
      )
    end

    its(:endpoint) { is_expected.to eq('https://cdn.growthbook.io/api/features/key-abc123') }
    its(:decryption_key) { is_expected.to be_nil }

    context 'when provided a decryption key' do
      subject do
        described_class.new(
          endpoint: 'https://cdn.growthbook.io/api/features/key-abc123',
          decryption_key: 'some-key'
        )
      end

      its(:endpoint) { is_expected.to eq('https://cdn.growthbook.io/api/features/key-abc123') }
      its(:decryption_key) { is_expected.to eq('some-key') }
    end
  end

  describe '#fetch' do
    context 'when not using a decryption key' do
      subject(:fetch_response) do
        described_class.new(
          endpoint: endpoint,
          decryption_key: nil
        ).fetch
      end

      let(:endpoint) { 'https://cdn.growthbook.io/api/features/sdk-acme-donuts' }
      let(:json_response) do
        <<~JSON
          {
            "status": 200,
            "features": {
              "banner_text": {
                "defaultValue": "Welcome to Acme Donuts!",
                "rules": [
                  {
                    "condition": { "country": "france" },
                    "force": "Bienvenue au Beignets Acme !"
                  },
                  {
                    "condition": { "country": "spain" },
                    "force": "¡Bienvenidos y bienvenidas a Donas Acme!"
                  }
                ]
              },
              "dark_mode": {
                "defaultValue": false,
                "rules": [
                  {
                    "condition": { "loggedIn": true },
                    "force": true,
                    "coverage": 0.5,
                    "hashAttribute": "id"
                  }
                ]
              },
              "donut_price": {
                "defaultValue": 2.5,
                "rules": [{ "condition": { "employee": true }, "force": 0 }]
              },
              "meal_overrides_gluten_free": {
                "defaultValue": {
                  "meal_type": "standard",
                  "dessert": "Strawberry Cheesecake"
                },
                "rules": [
                  {
                    "condition": {
                      "dietaryRestrictions": { "$elemMatch": { "$eq": "gluten_free" } }
                    },
                    "force": { "meal_type": "gf", "dessert": "French Vanilla Ice Cream" }
                  }
                ]
              }
            },
            "dateUpdated": "2023-04-03T07:35:12.621Z"
          }
        JSON
      end

      before do
        stub_request(:get, endpoint)
          .to_return(status: 200, body: json_response, headers: {})
      end

      it 'returns parsed JSON from the response features' do
        expect(fetch_response['banner_text']['defaultValue']).to eq('Welcome to Acme Donuts!')
      end

      context 'when provided a misconfigured URL' do
        subject(:fetch_response) do
          described_class.new(
            endpoint: endpoint,
            decryption_key: nil
          ).fetch
        end

        let(:endpoint) { 'hello! this is not a URL' }

        it { is_expected.to be_nil }
      end

      context 'when the network request fails' do
        before do
          stub_request(:get, endpoint)
            .to_return(status: 500, body: '💥 Boom!', headers: {})
        end

        it { is_expected.to be_nil }
      end

      context 'when the parsing fails' do
        before do
          stub_request(:get, endpoint)
            .to_return(status: 200, body: '🤨 some unparsable response', headers: {})
        end

        it { is_expected.to be_nil }
      end
    end

    context 'when provided a decryption key' do
      subject(:fetch_response) do
        described_class.new(
          endpoint: endpoint,
          decryption_key: 'BhB1wORFmZLTDjbvstvS8w=='
        ).fetch
      end

      let(:endpoint) { 'https://cdn.growthbook.io/api/features/sdk-862b5mHcP9XPugqD' }
      let(:json_response) do
        <<~JSON
          {
            "status": 200,
            "features": {},
            "dateUpdated": "2023-04-03T16:09:00.800Z",
            "encryptedFeatures": "Utj/Xwn7YaTXX8vHosRFQg==.yYuNdFoTv1aebOyhC7lTUpNSUW9toE4nSTMATKaT3mGwrzUUMrGg/3uJ0edpxRdoZcAD778+eDBlT9+i/wc+eMzBTK9KkEWSZG/hljlZjRP8zVbfggm/yy1E87xsGl1JnSkQ+iRyMTsrdEvvo2AkoQqFbmEOvOklcYAIZTMaYsgCOi+9BRbI1s6HLpI/kCE4kcuhePY0b20oWrpDL++wDQ=="
          }
        JSON
      end

      before do
        stub_request(:get, endpoint)
          .to_return(status: 200, body: json_response, headers: {})
      end

      it 'returns decrypted parsed JSON from the response encryptedFeatures' do
        expect(fetch_response['greeting']['rules'][0]).to eq(
          {
            'condition' => { 'country' => 'france' },
            'force'     => 'bonjour'
          }
        )
      end

      context 'when the network request fails' do
        before do
          stub_request(:get, endpoint)
            .to_return(status: 500, body: '💥 Boom!', headers: {})
        end

        it { is_expected.to be_nil }
      end

      context 'when the parsing fails' do
        before do
          stub_request(:get, endpoint)
            .to_return(status: 200, body: '🤨 some unparsable response', headers: {})
        end

        it { is_expected.to be_nil }
      end

      context 'when the decryption fails' do
        let(:json_response) do
          <<~JSON
            {
              "status": 200,
              "features": {},
              "dateUpdated": "2023-04-03T16:09:00.800Z",
              "encryptedFeatures": "Utj/Xwn7YaTXX8vHosRFQg==.yYuNdFoTv1aebOyh_NOPE_NOPE_NOPE_4nSTMATKaT3mGwrzUUMrGg/3uJ0edpxRdoZcAD778+eDBlT9+i/wc+eMzBTK9KkEWSZG/hljlZjRP8zVbfggm/yy1E87xsGl1JnSkQ+iRyMTsrdEvvo2AkoQqFbmEOvOklcYAIZTMaYsgCOi+9BRbI1s6HLpI/kCE4kcuhePY0b20oWrpDL++wDQ=="
            }
          JSON
        end

        it { is_expected.to be_nil }
      end
    end
  end

  describe '#fetch!' do
    context 'when provided a misconfigured URL' do
      subject(:fetch_response) do
        described_class.new(
          endpoint: endpoint,
          decryption_key: nil
        ).fetch!
      end

      let(:endpoint) { 'hello! this is not a URL' }

      it 'raises a FeatureFetchError' do
        expect { fetch_response }.to raise_error Growthbook::FeatureRepository::FeatureFetchError
      end
    end

    context 'when not using a decryption key' do
      subject(:fetch_response) do
        described_class.new(
          endpoint: endpoint,
          decryption_key: nil
        ).fetch!
      end

      let(:endpoint) { 'https://cdn.growthbook.io/api/features/sdk-acme-donuts' }
      let(:json_response) do
        <<~JSON
          {
            "status": 200,
            "features": {
              "banner_text": {
                "defaultValue": "Welcome to Acme Donuts!",
                "rules": [
                  {
                    "condition": { "country": "france" },
                    "force": "Bienvenue au Beignets Acme !"
                  },
                  {
                    "condition": { "country": "spain" },
                    "force": "¡Bienvenidos y bienvenidas a Donas Acme!"
                  }
                ]
              },
              "dark_mode": {
                "defaultValue": false,
                "rules": [
                  {
                    "condition": { "loggedIn": true },
                    "force": true,
                    "coverage": 0.5,
                    "hashAttribute": "id"
                  }
                ]
              },
              "donut_price": {
                "defaultValue": 2.5,
                "rules": [{ "condition": { "employee": true }, "force": 0 }]
              },
              "meal_overrides_gluten_free": {
                "defaultValue": {
                  "meal_type": "standard",
                  "dessert": "Strawberry Cheesecake"
                },
                "rules": [
                  {
                    "condition": {
                      "dietaryRestrictions": { "$elemMatch": { "$eq": "gluten_free" } }
                    },
                    "force": { "meal_type": "gf", "dessert": "French Vanilla Ice Cream" }
                  }
                ]
              }
            },
            "dateUpdated": "2023-04-03T07:35:12.621Z"
          }
        JSON
      end

      before do
        stub_request(:get, endpoint)
          .to_return(status: 200, body: json_response, headers: {})
      end

      it 'returns parsed JSON from the response features' do
        expect(fetch_response['banner_text']['defaultValue']).to eq('Welcome to Acme Donuts!')
      end

      context 'when the network request fails' do
        before do
          stub_request(:get, endpoint)
            .to_return(status: 500, body: '💥 Boom!', headers: {})
        end

        it 'raises a FeatureFetchError' do
          expect { fetch_response }.to raise_error Growthbook::FeatureRepository::FeatureFetchError
        end
      end

      context 'when the parsing fails' do
        before do
          stub_request(:get, endpoint)
            .to_return(status: 200, body: '🤨 some unparsable response', headers: {})
        end

        it 'raises a FeatureParseError' do
          expect { fetch_response }.to raise_error Growthbook::FeatureRepository::FeatureParseError
        end
      end
    end

    context 'when provided a decryption key' do
      subject(:fetch_response) do
        described_class.new(
          endpoint: endpoint,
          decryption_key: 'BhB1wORFmZLTDjbvstvS8w=='
        ).fetch!
      end

      let(:endpoint) { 'https://cdn.growthbook.io/api/features/sdk-862b5mHcP9XPugqD' }
      let(:json_response) do
        <<~JSON
          {
            "status": 200,
            "features": {},
            "dateUpdated": "2023-04-03T16:09:00.800Z",
            "encryptedFeatures": "Utj/Xwn7YaTXX8vHosRFQg==.yYuNdFoTv1aebOyhC7lTUpNSUW9toE4nSTMATKaT3mGwrzUUMrGg/3uJ0edpxRdoZcAD778+eDBlT9+i/wc+eMzBTK9KkEWSZG/hljlZjRP8zVbfggm/yy1E87xsGl1JnSkQ+iRyMTsrdEvvo2AkoQqFbmEOvOklcYAIZTMaYsgCOi+9BRbI1s6HLpI/kCE4kcuhePY0b20oWrpDL++wDQ=="
          }
        JSON
      end

      before do
        stub_request(:get, endpoint)
          .to_return(status: 200, body: json_response, headers: {})
      end

      it 'returns decrypted parsed JSON from the response encryptedFeatures' do
        expect(fetch_response['greeting']['rules'][0]).to eq(
          {
            'condition' => { 'country' => 'france' },
            'force'     => 'bonjour'
          }
        )
      end

      context 'when the network request fails' do
        before do
          stub_request(:get, endpoint)
            .to_return(status: 500, body: '💥 Boom!', headers: {})
        end

        it 'raises a FeatureFetchError' do
          expect { fetch_response }.to raise_error Growthbook::FeatureRepository::FeatureFetchError
        end
      end

      context 'when the parsing fails' do
        before do
          stub_request(:get, endpoint)
            .to_return(status: 200, body: '🤨 some unparsable response', headers: {})
        end

        it 'raises a FeatureParseError' do
          expect { fetch_response }.to raise_error Growthbook::FeatureRepository::FeatureParseError
        end
      end

      context 'when the decryption fails' do
        let(:json_response) do
          <<~JSON
            {
              "status": 200,
              "features": {},
              "dateUpdated": "2023-04-03T16:09:00.800Z",
              "encryptedFeatures": "Utj/Xwn7YaTXX8vHosRFQg==.yYuNdFoTv1aebOyh_NOPE_NOPE_NOPE_4nSTMATKaT3mGwrzUUMrGg/3uJ0edpxRdoZcAD778+eDBlT9+i/wc+eMzBTK9KkEWSZG/hljlZjRP8zVbfggm/yy1E87xsGl1JnSkQ+iRyMTsrdEvvo2AkoQqFbmEOvOklcYAIZTMaYsgCOi+9BRbI1s6HLpI/kCE4kcuhePY0b20oWrpDL++wDQ=="
            }
          JSON
        end

        it 'raises a FeatureParseError' do
          expect { fetch_response }.to raise_error Growthbook::FeatureRepository::FeatureParseError
        end
      end
    end
  end

  describe '#fetch! success detection' do
    subject(:repository) do
      described_class.new(endpoint: endpoint, decryption_key: decryption_key)
    end

    let(:endpoint) { 'https://cdn.growthbook.io/api/features/sdk-repeat' }
    let(:decryption_key) { nil }

    it 'uses its own response when another fetch starts before it returns' do
      features = { 'flag' => { 'defaultValue' => true } }
      stub_request(:get, endpoint)
        .to_return(status: 200, body: JSON.generate('features' => features))
        .then.to_return do
          Fiber.yield
          { status: 500 }
        end
      parses = 0
      allow(JSON).to receive(:parse).and_wrap_original do |parse, *args|
        result = parse.call(*args)
        parses += 1
        Fiber.yield if parses == 1
        result
      end

      first = Fiber.new { repository.fetch! }
      second = Fiber.new { repository.fetch }
      first.resume
      second.resume

      expect(first.resume).to eq(features)
      expect(second.resume).to be_nil
      expect(repository.features_json).to eq(features)
    end

    it 'raises a FeatureParseError when features is an array and keeps the last hash' do
      stub_request(:get, endpoint)
        .to_return(
          status: 200,
          body: '{"features": {"flag": {"defaultValue": true}}, "savedGroups": {"admins": ["a"]}}'
        )
        .then
        .to_return(status: 200, body: '{"features": [], "savedGroups": {"other": ["b"]}}')

      expect(repository.fetch!).to eq('flag' => { 'defaultValue' => true })
      expect { repository.fetch! }.to raise_error Growthbook::FeatureRepository::FeatureParseError
      expect(repository.fetch).to be_nil
      expect(repository.features_json).to eq('flag' => { 'defaultValue' => true })
      expect(repository.saved_groups_json).to eq('admins' => ['a'])
    end

    context 'when the payload has no features defined yet' do
      before do
        stub_request(:get, endpoint)
          .to_return(status: 200, body: '{"status": 200, "features": {}}', headers: {})
      end

      it 'returns an empty hash' do
        expect(repository.fetch!).to eq({})
      end
    end

    context 'when the decrypted features are an array' do
      let(:decryption_key) { 'BhB1wORFmZLTDjbvstvS8w==' }

      it 'raises a FeatureParseError and keeps the last hash' do
        stub_request(:get, endpoint)
          .to_return(status: 200, body: '{"encryptedFeatures": "good"}')
          .then
          .to_return(status: 200, body: '{"encryptedFeatures": "bad", "savedGroups": {"other": ["b"]}}')
        allow(Growthbook::DecryptionUtil).to receive(:decrypt)
                                               .and_return('{"flag":{"defaultValue":true}}', '[]')

        expect(repository.fetch!).to eq('flag' => { 'defaultValue' => true })
        expect { repository.fetch! }.to raise_error Growthbook::FeatureRepository::FeatureParseError
        expect(repository.fetch).to be_nil
        expect(repository.features_json).to eq('flag' => { 'defaultValue' => true })
        expect(repository.saved_groups_json).to eq({})
      end
    end

    context 'when a later encrypted payload cannot be parsed' do
      let(:decryption_key) { 'BhB1wORFmZLTDjbvstvS8w==' }
      let(:good_body) do
        iv = 'a' * 16
        cipher = OpenSSL::Cipher.new('aes-128-cbc').encrypt
        cipher.key = Base64.decode64(decryption_key)
        cipher.iv = iv
        data = cipher.update('{"flag": {"defaultValue": true}}') + cipher.final
        JSON.generate('encryptedFeatures' => "#{Base64.strict_encode64(iv)}.#{Base64.strict_encode64(data)}")
      end

      before do
        stub_request(:get, endpoint)
          .to_return({ status: 200, body: good_body }, { status: 200, body: 'not json' })
        repository.fetch!
      end

      it 'raises a FeatureParseError instead of returning the previous features' do
        expect { repository.fetch! }.to raise_error Growthbook::FeatureRepository::FeatureParseError
      end
    end

    context 'when a later request fails at the network level' do
      before do
        stub_request(:get, endpoint)
          .to_return(status: 200, body: '{"features": {"flag": {"defaultValue": true}}}')
          .then.to_raise(SocketError)
        repository.fetch!
      end

      it 'raises a FeatureFetchError' do
        expect { repository.fetch! }.to raise_error Growthbook::FeatureRepository::FeatureFetchError
      end
    end
  end

  describe '#saved_groups_json' do
    subject(:repository) do
      described_class.new(endpoint: endpoint, decryption_key: decryption_key)
    end

    before do
      stub_request(:get, endpoint)
        .to_return(status: 200, body: json_response, headers: {})
    end

    context 'when the payload includes savedGroups' do
      let(:decryption_key) { nil }
      let(:endpoint) { 'https://cdn.growthbook.io/api/features/sdk-with-groups' }
      let(:json_response) do
        <<~JSON
          {
            "status": 200,
            "features": {},
            "savedGroups": { "admins": ["user-1", "user-2"], "beta": [123, 456] }
          }
        JSON
      end

      it 'exposes the parsed saved groups' do
        repository.fetch
        expect(repository.saved_groups_json).to eq(
          'admins' => %w[user-1 user-2],
          'beta'   => [123, 456]
        )
      end
    end

    context 'when the payload has no savedGroups' do
      let(:decryption_key) { nil }
      let(:endpoint) { 'https://cdn.growthbook.io/api/features/sdk-no-groups' }
      let(:json_response) { '{ "status": 200, "features": {} }' }

      it 'defaults to an empty hash' do
        repository.fetch
        expect(repository.saved_groups_json).to eq({})
      end
    end

    context 'when the payload includes encryptedSavedGroups' do
      let(:decryption_key) { 'BhB1wORFmZLTDjbvstvS8w==' }
      let(:endpoint) { 'https://cdn.growthbook.io/api/features/sdk-encrypted-groups' }
      let(:json_response) do
        <<~JSON
          {
            "status": 200,
            "features": {},
            "encryptedFeatures": "Utj/Xwn7YaTXX8vHosRFQg==.yYuNdFoTv1aebOyhC7lTUpNSUW9toE4nSTMATKaT3mGwrzUUMrGg/3uJ0edpxRdoZcAD778+eDBlT9+i/wc+eMzBTK9KkEWSZG/hljlZjRP8zVbfggm/yy1E87xsGl1JnSkQ+iRyMTsrdEvvo2AkoQqFbmEOvOklcYAIZTMaYsgCOi+9BRbI1s6HLpI/kCE4kcuhePY0b20oWrpDL++wDQ==",
            "encryptedSavedGroups": "jUmZ+agHSAI5JKtNty1zqQ==.rkUx/e1//+46KeWjlZQGb4rtj/1t6FUVpkrCQJiyEJ/+qmsrAEsVh7tLRZA+eskF"
          }
        JSON
      end

      it 'exposes the decrypted saved groups' do
        repository.fetch
        expect(repository.saved_groups_json).to eq(
          'admins' => %w[user-1 user-2],
          'beta'   => [123, 456]
        )
      end
    end
  end

  describe 'request headers' do
    let(:endpoint) { 'https://cdn.growthbook.io/api/features/sdk-headers' }
    let(:json_response) { '{ "status": 200, "features": { "flag": { "defaultValue": true } } }' }

    it 'defaults to no extra headers' do
      repo = described_class.new(endpoint: endpoint, decryption_key: nil)

      expect(repo.request_headers).to eq({})
    end

    it 'sends the configured headers with the request' do
      stub = stub_request(:get, endpoint)
               .with(headers: { 'Authorization' => 'Bearer token', 'X-Tenant' => 'acme' })
               .to_return(status: 200, body: json_response)

      described_class.new(
        endpoint: endpoint,
        decryption_key: nil,
        request_headers: { 'Authorization' => 'Bearer token', 'X-Tenant' => 'acme' }
      ).fetch

      expect(stub).to have_been_requested
    end

    it 'sends the configured headers from fetch! too' do
      # Only matches with the header, so a request without it gets no stubbed response
      stub_request(:get, endpoint)
        .with(headers: { 'Authorization' => 'Bearer token' })
        .to_return(status: 200, body: json_response)

      repo = described_class.new(endpoint: endpoint, decryption_key: nil, request_headers: { 'Authorization' => 'Bearer token' })

      expect(repo.fetch!).to eq('flag' => { 'defaultValue' => true })
    end

    it 'still parses the payload when headers are configured' do
      stub_request(:get, endpoint).to_return(status: 200, body: json_response)

      repo = described_class.new(endpoint: endpoint, decryption_key: nil, request_headers: { 'Authorization' => 'Bearer token' })

      expect(repo.fetch).to eq('flag' => { 'defaultValue' => true })
    end

    it 'stringifies names and values' do
      repo = described_class.new(endpoint: endpoint, decryption_key: nil, request_headers: { 'X-Tenant': 42 })

      expect(repo.request_headers).to eq('X-Tenant' => '42')
    end

    it 'treats nil as no headers' do
      repo = described_class.new(endpoint: endpoint, decryption_key: nil, request_headers: nil)

      expect(repo.request_headers).to eq({})
    end

    described_class::RESERVED_HEADERS.each do |reserved|
      it "rejects the SDK-managed #{reserved} header" do
        expect { described_class.new(endpoint: endpoint, decryption_key: nil, request_headers: { reserved => 'x' }) }
          .to raise_error(ArgumentError, /managed by the SDK/)
      end
    end

    it 'rejects a reserved header whatever its casing' do
      expect { described_class.new(endpoint: endpoint, decryption_key: nil, request_headers: { 'ACCEPT-Encoding' => 'br' }) }
        .to raise_error(ArgumentError, /managed by the SDK/)
    end

    it 'allows a header the SDK does not set' do
      repo = described_class.new(endpoint: endpoint, decryption_key: nil, request_headers: { 'Cache-Control' => 'no-cache' })

      expect(repo.request_headers).to eq('Cache-Control' => 'no-cache')
    end

    it 'allows overriding the user agent' do
      repo = described_class.new(endpoint: endpoint, decryption_key: nil, request_headers: { 'User-Agent' => 'acme/1.0' })

      expect(repo.request_headers).to eq('User-Agent' => 'acme/1.0')
    end

    it 'cannot be mutated past the checks after construction' do
      repo = described_class.new(endpoint: endpoint, decryption_key: nil, request_headers: { 'X-A' => '1' })

      expect { repo.request_headers['Accept-Encoding'] = 'br' }.to raise_error(FrozenError)
    end

    it 'keeps header values out of inspect' do
      repo = described_class.new(endpoint: endpoint, decryption_key: nil, request_headers: { 'Authorization' => 'Bearer SUPERSECRET' })

      expect(repo.inspect).to include('Authorization=[REDACTED]')
      expect(repo.inspect).not_to include('SUPERSECRET')
    end

    it 'rejects a header name containing CR or LF' do
      expect { described_class.new(endpoint: endpoint, decryption_key: nil, request_headers: { "X-Evil: injected\r\nX-Smuggled" => 'yes' }) }
        .to raise_error(ArgumentError, /not a valid header name/)
    end

    it 'rejects a header name outside the HTTP token grammar' do
      expect { described_class.new(endpoint: endpoint, decryption_key: nil, request_headers: { 'X,Comma' => '1' }) }
        .to raise_error(ArgumentError, /not a valid header name/)
    end

    it 'stores a padded header name stripped' do
      repo = described_class.new(endpoint: endpoint, decryption_key: nil, request_headers: { ' X-Tenant ' => 'acme' })

      expect(repo.request_headers.keys).to eq(['X-Tenant'])
    end

    it 'rejects a value containing CR or LF' do
      expect { described_class.new(endpoint: endpoint, decryption_key: nil, request_headers: { 'X-Token' => "secret\n" }) }
        .to raise_error(ArgumentError, /cannot contain CR or LF/)
    end

    it 'rejects a nil value rather than sending an empty header' do
      expect { described_class.new(endpoint: endpoint, decryption_key: nil, request_headers: { 'X-Token' => nil }) }
        .to raise_error(ArgumentError, /has no value/)
    end

    it 'rejects a blank header name' do
      expect { described_class.new(endpoint: endpoint, decryption_key: nil, request_headers: { '  ' => 'x' }) }
        .to raise_error(ArgumentError, /cannot be blank/)
    end
  end
end
